#import <Foundation/Foundation.h>
#import <dlfcn.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <os/lock.h>
#import <sys/utsname.h>
#import <Security/Security.h>
#import <StoreKit/StoreKit.h>
#import <AuthenticationServices/AuthenticationServices.h>
#import <SafariServices/SafariServices.h>

#import "fishhook.h"
#import "ApolloCommon.h"
#import "ApolloDeviceGeometry.h"
#import "ApolloDeviceIdentity.h"
#import "ApolloRedditMediaUpload.h"
#import "ApolloDeletedCommentsData.h"
#import "ApolloImageUploadHost.h"
#import "ApolloImgChestUpload.h"
#import "ApolloMediaAutoplay.h"
#import "ApolloRedgifsTokenRefresh.h"
#import "ApolloNotificationBackend.h"
#import "ApolloUsageHeartbeat.h"
#import "ApolloUpdateChecker.h"
#import "ApolloWebJSONRouteUpdates.h"
#import "ApolloPushNotifications.h"
#import "ApolloBarkNotifications.h"
#import "ApolloLiquidGlassIconSelectionState.h"
#import "ApolloState.h"
#import "ApolloPiPPolicy.h"
#import "ApolloDuoRail.h"
#import "ApolloDuoCompatibility.h"
#import "ApolloTranslation.h"
#import "ApolloRedgifsMissingDuration.h"
#import "ApolloRedgifsErrorCards.h"
#import "Tweak.h"
#import "settings/CustomAPIViewController.h"
#import "settings/ApolloSetupAssistant.h"
#import "settings/ApolloSetupPreset.h"
#import "settings/ApolloAutomaticBackup.h"
#import "Version.h"
#import "UserDefaultConstants.h"
#import "ApolloPostFilterStore.h"
#import "ApolloShowHiddenPosts.h"
#import "Defaults.h"
#import "ApolloMarkdownToolbarGif.h"
#import "ApolloWebAuthViewController.h"
#import "settings/ApolloSettingsRouter.h"
#import "ApolloToast.h"
#import "ApolloWebJSON.h"
#import "ApolloHouston.h"
#import "ApolloWebJSONRoutes.h"
#import "ApolloWebSessionStore.h"
#import "ApolloReduceRateLimiting.h"
#import "ApolloSuspensionBanner.h"
#import "ApolloWebSessionLoginViewController.h"
#import "ApolloMessageDraftStore.h"
#import "ApolloAccountCredentials.h"
#import "ApolloAnimeTrackerAuth.h"
#import "ApolloRedditTracking.h"
#import "ApolloPerAccountFavorites.h"
#import "ApolloFavoritesSorting.h"
#import "ApolloSubredditInfoCache.h"
#import "ApolloNativeSubredditIcons.h"
#import "ApolloAICloudBridge.h"
#import "crash/ApolloCrashManager.h"
#import "crash/ApolloCrashContext.h"
#import "crash/ApolloCrashPromptCoordinator.h"

// MARK: - Sideload Fixes

static NSDictionary *stripGroupAccessAttr(CFDictionaryRef attributes) {
    NSMutableDictionary *newAttributes = [[NSMutableDictionary alloc] initWithDictionary:(__bridge id)attributes];
    [newAttributes removeObjectForKey:(__bridge id)kSecAttrAccessGroup];
    return newAttributes;
}

// Ultra/Pro status: Valet (SharedGroupValet) stores these in the keychain.
// Key names are obfuscated. Valet's internal service name includes the full initializer description.
static NSString *const kValetServiceSubstring = @"com.christianselig.Apollo";

// Map of obfuscated Valet account keys -> override values (from RE of isApolloUltraEnabled/isApolloProEnabled)
static NSString *ValetOverrideValue(NSString *account) {
    static NSDictionary *overrideMap;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        overrideMap = @{
            @"meganotifs":              @"affirmative", // Ultra
            @"seconds_since2":          @"1473982",     // Pro
            @"rep_seconds_since2":      @"1473982",     // Pro (alternate?)
            @"rep_seconds_after2":      @"1482118",     // SPCA Animals icon pack
        };
    });
    return overrideMap[account];
}

static BOOL IsValetQuery(NSDictionary *query) {
    NSString *service = query[(__bridge id)kSecAttrService];
    return service && [service containsString:kValetServiceSubstring];
}

#if APOLLO_SIM_BUILD
// Simulator only: drafts use their own service so they never enter device
// Valet self-heal. Route that exact service through the persisted simulator
// shim because ad-hoc simulator apps have no Keychain entitlement.
static BOOL IsMessageDraftQuery(NSDictionary *query) {
    return [query[(__bridge id)kSecAttrService] isEqualToString:ApolloMessageDraftKeychainService];
}
#endif

static BOOL IsUltraProOverrideKey(NSDictionary *query) {
    NSString *account = query[(__bridge id)kSecAttrAccount];
    if (!account) return NO;
    if (!IsValetQuery(query)) return NO;
    return ValetOverrideValue(account) != nil;
}

static NSData *OverrideDataForAccount(NSString *account) {
    NSString *value = ValetOverrideValue(account);
    return [value dataUsingEncoding:NSUTF8StringEncoding];
}

#if APOLLO_SIM_BUILD
// MARK: - Simulator keychain shim (Valet virtualization)
//
// Why this exists: Apollo's AccountManager loads logged-in accounts on launch from the
// keychain via Valet, and the *entire* load is gated behind `Valet.canAccessKeychain()`.
// In the simulator the app is ad-hoc signed with NO `application-identifier` /
// `keychain-access-groups` entitlement, so securityd has no keychain access group to file
// items under and rejects every Sec* call with errSecMissingEntitlement (-34018) — even
// after we strip kSecAttrAccessGroup. canAccessKeychain returns NO, the load is skipped, and
// AccountManager prunes every account. Adding the entitlement is a dead end (iOS-26's
// simulator refuses to launch an ad-hoc app carrying it; there's no profile to back it).
//
// Fix: virtualize the keychain for Valet's queries with a plist-backed store in the app
// container — a store the sandboxed sim build CAN read and write. add/copy/update/delete all
// hit this store instead of the (broken) real keychain, so canAccessKeychain's canary
// round-trips succeed and account reads/writes work. The store is seeded from a settings
// backup: `backupSettings` captures Apollo's real Valet keychain items on a device, and
// `scripts/run-in-sim.sh` stages them at ApolloKeychainSeed.plist for import here, so a
// restored backup signs straight in. Entirely sim-only; the device build is untouched and
// still uses the real keychain.

// The seed file run-in-sim.sh drops in from a backup's keychain.plist: an array of
// { service, account, data } dictionaries (Apollo's own keychain items, captured on device).
static NSString *SimKeychainSeedPath(void) {
    return [[NSHomeDirectory() stringByAppendingPathComponent:@"Library/Caches"]
                stringByAppendingPathComponent:@"ApolloKeychainSeed.plist"];
}

// The live virtual keychain: { "service\naccount" : valueData }, persisted to disk so account
// state (and Apollo's own writes) survive relaunch within the simulator.
static NSString *SimKeychainStorePath(void) {
    return [[NSHomeDirectory() stringByAppendingPathComponent:@"Library/Caches"]
                stringByAppendingPathComponent:@"ApolloSimKeychain.plist"];
}

static NSString *SimKeychainKey(NSString *service, NSString *account) {
    return [NSString stringWithFormat:@"%@\n%@", service ?: @"", account ?: @""];
}

static NSMutableDictionary<NSString *, NSData *> *SimKeychainStore(void) {
    static NSMutableDictionary *store;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSDictionary *disk = [NSDictionary dictionaryWithContentsOfFile:SimKeychainStorePath()];
        store = disk ? [disk mutableCopy] : [NSMutableDictionary dictionary];

        // One-time seed import from the staged backup keychain items.
        NSArray *seed = [NSArray arrayWithContentsOfFile:SimKeychainSeedPath()];
        if (seed.count) {
            NSUInteger imported = 0;
            for (NSDictionary *item in seed) {
                NSString *svc = item[@"service"];
                NSString *acct = item[@"account"];
                NSData *data = item[@"data"];
                if ([data isKindOfClass:[NSData class]] && (svc || acct)) {
                    store[SimKeychainKey(svc, acct)] = data;
                    imported++;
                }
            }
            // Consume the seed so Apollo's own writes own the store from here on.
            [[NSFileManager defaultManager] removeItemAtPath:SimKeychainSeedPath() error:nil];
            [store writeToFile:SimKeychainStorePath() atomically:YES];
            ApolloLog(@"[SimKeychain] seeded %lu item(s) from backup", (unsigned long)imported);
        }
    });
    return store;
}

static void SimKeychainPersist(void) {
    [SimKeychainStore() writeToFile:SimKeychainStorePath() atomically:YES];
}

// Build the SecItemCopyMatching result for stored data, honoring the query's return flags.
static OSStatus SimKeychainServe(NSDictionary *q, NSData *data, CFTypeRef *result) {
    if (!result) return errSecSuccess;
    if (q[(__bridge id)kSecReturnAttributes]) {
        NSMutableDictionary *attrs = [NSMutableDictionary dictionary];
        if (q[(__bridge id)kSecAttrAccount]) attrs[(__bridge id)kSecAttrAccount] = q[(__bridge id)kSecAttrAccount];
        if (q[(__bridge id)kSecAttrService]) attrs[(__bridge id)kSecAttrService] = q[(__bridge id)kSecAttrService];
        if (q[(__bridge id)kSecReturnData]) attrs[(__bridge id)kSecValueData] = data;
        *result = (__bridge_retained CFTypeRef)attrs;
    } else {
        *result = (__bridge_retained CFTypeRef)data;
    }
    return errSecSuccess;
}
#endif

// Real-keychain entry points captured by fishhook (see %ctor). The self-heal helpers and
// the replacements below call through these to reach Security.framework directly, bypassing
// our own replacements (no re-entrancy).
static void *SecItemCopyMatching_orig;
static void *SecItemAdd_orig;
static void *SecItemUpdate_orig;
static void *SecItemDelete_orig;

static OSStatus ApolloRealSecItemCopyMatching(NSDictionary *q, CFTypeRef *result) {
    return ((OSStatus (*)(CFDictionaryRef, CFTypeRef *))SecItemCopyMatching_orig)((__bridge CFDictionaryRef)q, result);
}
static OSStatus ApolloRealSecItemAdd(NSDictionary *q, CFTypeRef *result) {
    return ((OSStatus (*)(CFDictionaryRef, CFTypeRef *))SecItemAdd_orig)((__bridge CFDictionaryRef)q, result);
}
static OSStatus ApolloRealSecItemUpdate(NSDictionary *q, NSDictionary *attrs) {
    return ((OSStatus (*)(CFDictionaryRef, CFDictionaryRef))SecItemUpdate_orig)((__bridge CFDictionaryRef)q, (__bridge CFDictionaryRef)attrs);
}
static OSStatus ApolloRealSecItemDelete(NSDictionary *q) {
    return ((OSStatus (*)(CFDictionaryRef))SecItemDelete_orig)((__bridge CFDictionaryRef)q);
}

// One NON-INTERACTIVE enumeration of every generic-password keychain item (all access groups,
// synced included), returned as attribute+data dicts (nil on failure; the status is reported via
// outStatus). Shared by the recovery cache, the destructive-write guard, and the account
// diagnostics so they don't each re-declare the same MatchLimitAll query.
//
// kSecUseAuthenticationUISkip is essential here. This is an internal recovery/diagnostic sweep,
// not a user-requested secret access. Without it, Security.framework defaults to allowing UI and
// kSecReturnData makes an unscoped MatchLimitAll query attempt to decrypt ANY visible generic
// password. A stale or unrelated item protected by user-presence then presents "Enter iPhone
// Passcode for Apollo". Lifecycle snapshots run this sweep more than once, so approving one
// operation immediately led to another prompt (#770). Skipping protected rows preserves all
// ordinary Valet recovery data while guaranteeing this background path can never authenticate.
static NSArray<NSDictionary *> *ApolloCopyAllGenericPasswords(OSStatus *outStatus) {
    NSDictionary *q = @{
        (__bridge id)kSecClass:              (__bridge id)kSecClassGenericPassword,
        (__bridge id)kSecMatchLimit:         (__bridge id)kSecMatchLimitAll,
        (__bridge id)kSecReturnAttributes:   @YES,
        (__bridge id)kSecReturnData:         @YES,
        (__bridge id)kSecAttrSynchronizable: (__bridge id)kSecAttrSynchronizableAny,
        (__bridge id)kSecUseAuthenticationUI: (__bridge id)kSecUseAuthenticationUISkip,
    };
    CFTypeRef result = NULL;
    OSStatus st = ApolloRealSecItemCopyMatching(q, &result);
    if (outStatus) *outStatus = st;
    if (st != errSecSuccess || !result) { if (result) CFRelease(result); return nil; }
    return (__bridge_transfer NSArray *)result;
}

// A login-persistence diagnostic line: into os_log (current-session export) AND the cross-launch
// buffer in the container (survives force-quit, so the session that signed the user out is still
// in Export Debug Logs). Used by every [KeychainTrace]/[AccountSnapshot]/[KeychainSelfHeal]/
// [KeychainMirror] site below. Never pass secrets — only statuses, byte lengths, and disposition.
static void ApolloLoginDiag(NSString *fmt, ...) NS_FORMAT_FUNCTION(1, 2);
static void ApolloLoginDiag(NSString *fmt, ...) {
    va_list args;
    va_start(args, fmt);
    NSString *line = [[NSString alloc] initWithFormat:fmt arguments:args];
    va_end(args);
    ApolloLog(@"%@", line);
    ApolloAppendLoginDiag(line);
}

// MARK: - Device keychain mirror (failure-scoped fallback store)
//
// The self-heal above fixes the common case: a synced/duplicate Valet item the real keychain
// can still be coerced into writing. But some sideload/free-signer devices have a keychain
// that is *unusable* for Apollo's items entirely — securityd rejects every Sec* call with
// errSecMissingEntitlement (-34018) on a bad keychain-access-groups entitlement, or a
// migration-orphaned item that reads/updates/deletes as not-found yet still blocks an add.
// In those cases Valet's save silently fails and AccountManager wipes the signed-in account,
// so the user is logged out on the next cold launch.
//
// When (and only when) the real keychain cannot persist a Valet item, mirror its value to a
// file-protected plist in the app container and report success to Valet. A key that has a
// mirror entry is one the real keychain failed to hold, so the mirror is authoritative for
// it: reads are served from the mirror until a *real* write for that key later succeeds, at
// which point the mirror entry is dropped and the real keychain takes over again. Healthy
// devices never create an entry, so this is dormant unless the keychain is actually broken.
//
// Tradeoff: refresh tokens then live at rest under file protection rather than keychain
// protection. Apollo's own Backup Settings already exports these same items to a plain zip,
// and NSFileProtectionCompleteUntilFirstUserAuthentication keeps them encrypted at rest.
static NSString *ApolloKeychainMirrorPath(void) {
    return [[NSHomeDirectory() stringByAppendingPathComponent:@"Library"]
                stringByAppendingPathComponent:@"ApolloKeychainMirror.plist"];
}
static NSString *ApolloKeychainMirrorKey(NSString *service, NSString *account) {
    return [NSString stringWithFormat:@"%@\n%@", service ?: @"", account ?: @""];
}

// The mirror owns durable keychain fallback state, so reads and mutations stay
// serialized through one private queue. The write must complete before Valet is
// told it succeeded; making it asynchronous would risk acknowledging an account
// token that can still be lost on immediate process termination. A queue keeps
// that necessary file I/O out of an os_unfair_lock critical section.
static dispatch_queue_t ApolloMirrorQueue(void) {
    static dispatch_queue_t queue = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        queue = dispatch_queue_create("com.apolloreborn.keychain-mirror", DISPATCH_QUEUE_SERIAL);
    });
    return queue;
}

// Queue-owned. Each entry: mirrorKey -> { "service", "account", "data" }.
static NSMutableDictionary<NSString *, NSDictionary *> *sMirror;

static NSMutableDictionary *ApolloMirrorLoadOnQueue(void) {
    if (!sMirror) {
        NSDictionary *disk = [NSDictionary dictionaryWithContentsOfFile:ApolloKeychainMirrorPath()];
        sMirror = disk ? [disk mutableCopy] : [NSMutableDictionary dictionary];
    }
    return sMirror;
}

static BOOL ApolloMirrorPersistOnQueue(void) {
    NSString *path = ApolloKeychainMirrorPath();
    if (sMirror.count == 0) {
        NSError *removeError = nil;
        BOOL removed = [[NSFileManager defaultManager] removeItemAtPath:path error:&removeError];
        if (removed || ([removeError.domain isEqualToString:NSCocoaErrorDomain] &&
                        removeError.code == NSFileNoSuchFileError)) {
            return YES;
        }
        // If unlink is denied but atomic replacement is still permitted, an
        // empty plist is equally safe on the next launch and avoids reviving
        // credentials from the previous file contents.
        if ([@{} writeToFile:path atomically:YES]) {
            [[NSFileManager defaultManager]
                setAttributes:@{NSFileProtectionKey: NSFileProtectionCompleteUntilFirstUserAuthentication}
                 ofItemAtPath:path error:nil];
            return YES;
        }
        ApolloLoginDiag(@"[KeychainMirror] failed to remove empty mirror error=%@",
                        removeError.localizedDescription ?: @"unknown");
        return NO;
    }
    if ([sMirror writeToFile:path atomically:YES]) {
        // The mirror deliberately rides along in device backups (unlike keychain items, which
        // local unencrypted backups exclude): the account then survives device migration, where
        // sideloaded keychain items usually do not. Encrypted at rest via file protection.
        [[NSFileManager defaultManager]
            setAttributes:@{NSFileProtectionKey: NSFileProtectionCompleteUntilFirstUserAuthentication}
             ofItemAtPath:path error:nil];
        return YES;
    }
    return NO;
}

static NSData *ApolloMirrorGet(NSString *service, NSString *account) {
    NSString *key = ApolloKeychainMirrorKey(service, account);
    __block NSData *data = nil;
    dispatch_sync(ApolloMirrorQueue(), ^{
        NSDictionary *entry = ApolloMirrorLoadOnQueue()[key];
        data = [entry[@"data"] isKindOfClass:[NSData class]] ? entry[@"data"] : nil;
    });
    return data;
}

// Stash a value the real keychain refused to hold. Loud on purpose — a mirror engagement is
// the fingerprint of a broken keychain and should be visible in an uploaded log. failStatus is
// the OSStatus from the real keychain's final rejection, so a log distinguishes an
// entitlement rejection (-34018) from a still-colliding orphan (-25299) or other cause.
static BOOL ApolloMirrorPut(NSString *service, NSString *account, NSData *data, OSStatus failStatus) {
    if (![data isKindOfClass:[NSData class]]) return NO;
    NSString *key = ApolloKeychainMirrorKey(service, account);
    __block BOOL persisted = NO;
    dispatch_sync(ApolloMirrorQueue(), ^{
        NSMutableDictionary *store = ApolloMirrorLoadOnQueue();
        NSDictionary *previousEntry = store[key];
        store[key] = @{
            @"service": service ?: @"",
            @"account": account ?: @"",
            @"data":    data,
        };
        persisted = ApolloMirrorPersistOnQueue();
        // Never expose a value that Valet was told failed and that cannot
        // survive a cold launch. Restore the last durable authority (if any).
        if (!persisted) {
            if (previousEntry) store[key] = previousEntry;
            else [store removeObjectForKey:key];
        }
    });
    if (!persisted) {
        ApolloLoginDiag(@"[KeychainMirror] FAILED to persist fallback to %@; returning original keychain status=%d service=%@ account=%@",
                        ApolloKeychainMirrorPath(), (int)failStatus, service, account);
        return NO;
    }
    ApolloLoginDiag(@"[KeychainMirror] real keychain could not persist item (status=%d); mirrored %lu bytes to container service=%@ account=%@",
                    (int)failStatus, (unsigned long)data.length, service, account);
    return YES;
}

// A real write for this key finally landed — drop the mirror entry so the real keychain is
// authoritative again (lets a device recover out of mirror mode if the keychain starts working).
// Returns YES if a mirror entry was actually dropped.
static BOOL ApolloMirrorRemove(NSString *service, NSString *account) {
    NSString *key = ApolloKeychainMirrorKey(service, account);
    __block BOOL had = NO;
    __block BOOL persisted = YES;
    dispatch_sync(ApolloMirrorQueue(), ^{
        NSMutableDictionary *store = ApolloMirrorLoadOnQueue();
        had = store[key] != nil;
        if (had) {
            [store removeObjectForKey:key];
            persisted = ApolloMirrorPersistOnQueue();
            // A successful real-keychain write is the newest authority. Even
            // if stale-file cleanup fails, never restore the older mirror into
            // this process's read path and shadow the value that just landed.
        }
    });
    if (had && persisted) {
        ApolloLoginDiag(@"[KeychainMirror] real keychain took over item; dropped mirror service=%@ account=%@",
                        service, account);
    } else if (had) {
        ApolloLoginDiag(@"[KeychainMirror] real keychain took over item; stale disk cleanup failed but mirror remains suppressed in this process service=%@ account=%@",
                        service, account);
    }
    return had && persisted;
}

// Snapshot for Backup Settings, so a backup taken on a keychain-broken device still carries
// the account (the mirror is the only place the item exists there). Non-static: used by
// CustomAPIViewController's backup capture.
NSArray<NSDictionary *> *ApolloKeychainMirrorItemsForBackup(void) {
    __block NSArray *values = nil;
    dispatch_sync(ApolloMirrorQueue(), ^{
        values = [ApolloMirrorLoadOnQueue() allValues];
    });
    return values ?: @[];
}

// Build a SecItemCopyMatching result for mirrored/recovered data, honoring the query's return
// flags (same shape contract as the real keychain / the sim shim's SimKeychainServe).
// NOTE: a kSecReturnAttributes result carries only service/account/data — NOT accessibility,
// access group, or creation/modification dates. This is faithful for Valet's data reads (which
// is all that uses it), but an attribute-inspecting caller would be served an incomplete dict.
static OSStatus ApolloMirrorServe(NSDictionary *q, NSData *data, CFTypeRef *result) {
    if (!result) return errSecSuccess;
    if (q[(__bridge id)kSecReturnAttributes]) {
        NSMutableDictionary *attrs = [NSMutableDictionary dictionary];
        if (q[(__bridge id)kSecAttrAccount]) attrs[(__bridge id)kSecAttrAccount] = q[(__bridge id)kSecAttrAccount];
        if (q[(__bridge id)kSecAttrService]) attrs[(__bridge id)kSecAttrService] = q[(__bridge id)kSecAttrService];
        if (q[(__bridge id)kSecReturnData]) attrs[(__bridge id)kSecValueData] = data;
        *result = (__bridge_retained CFTypeRef)attrs;
    } else {
        *result = (__bridge_retained CFTypeRef)data;
    }
    return errSecSuccess;
}

// A single-item Valet read (service + account, not an enumeration) — the only shape the mirror
// can answer. kSecMatchLimitAll enumerations (e.g. backup capture) must fall through to the
// real keychain and pick up mirror items via ApolloKeychainMirrorItemsForBackup instead.
static BOOL ApolloIsSingleItemValetQuery(NSDictionary *query) {
    if (!IsValetQuery(query)) return NO;
    if (!query[(__bridge id)kSecAttrAccount]) return NO;
    id limit = query[(__bridge id)kSecMatchLimit];
    if (limit && [limit isEqual:(__bridge id)kSecMatchLimitAll]) return NO;
    return YES;
}

// MARK: - Scoped-read recovery via enumeration
//
// Confirmed root cause (device logs, two signers). On these keychains every SCOPED Valet read
// (service+account, MatchLimitOne) returns errSecItemNotFound (-25300), while an unscoped
// MatchLimitAll enumeration returns the very same item. Apollo's AccountManager reads
// 2RedditAccounts2 scoped, gets -25300, concludes "no accounts", and writes an empty ~219-byte
// array over the good account in BOTH the keychain and its NSUserDefaults mirror — logging the
// user out within ~1ms, on every launch/foreground. Every add returning -25299 (duplicate)
// confirms the item is physically present; the likely mechanism is a MatchLimitOne ambiguity
// over duplicate items across access groups. The exact cause doesn't change the remedy.
//
// Remedy: when a single-item Valet read still returns -25300 after synchronizable broadening,
// recover the item from a MatchLimitAll enumeration (which works here) and serve it — so
// Apollo's read succeeds and it never issues the wiping empty write. Self-reinforcing: a
// successful read prevents the empty write, so the good blob stays the newest item. A short-TTL
// cache keeps the tight websession-cookie read loop from re-enumerating on every call; any Valet
// write invalidates it so a later read reflects the newest value (incl. a genuine sign-out).
static os_unfair_lock sRecoverLock = OS_UNFAIR_LOCK_INIT;
static NSDictionary<NSString *, NSData *> *sRecoverCache;      // "service\naccount" -> newest data
static NSDictionary<NSString *, NSString *> *sRecoverGroupCache; // "service\naccount" -> its access group
static NSDictionary<NSString *, NSDictionary *> *sRecoverAttrCache; // "service\naccount" -> its attributes (never the value)
static CFAbsoluteTime sRecoverCacheBuiltAt = 0;
// Incremented by every Valet write. A keychain enumeration that began before
// an invalidation must not publish its now-stale result afterward.
static uint64_t sRecoverCacheGeneration = 0;
// Protected by sRecoverLock. Only one thread enumerates Security.framework at
// a time; other readers wait outside the unfair lock and retry the fresh cache.
static dispatch_group_t sRecoverRebuildGroup = nil;
static const CFTimeInterval kRecoverCacheTTL = 1.5;

// Security-framework enumeration can block and can itself enter system/runtime
// code. Build a completely independent snapshot without holding sRecoverLock;
// the caller generation-checks it before publication.
static void ApolloBuildRecoverCache(NSDictionary<NSString *, NSData *> **outCache,
                                    NSDictionary<NSString *, NSString *> **outGroups,
                                    NSDictionary<NSString *, NSDictionary *> **outAttrs) {
    NSMutableDictionary<NSString *, NSData *> *cache = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSString *, NSString *> *groups = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSString *, NSDictionary *> *attrs = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSString *, NSDate *> *newest = [NSMutableDictionary dictionary];
    for (NSDictionary *item in ApolloCopyAllGenericPasswords(NULL)) {
        NSString *service = item[(__bridge id)kSecAttrService];
        NSString *account = item[(__bridge id)kSecAttrAccount];
        NSData *data = item[(__bridge id)kSecValueData];
        if (![service isKindOfClass:[NSString class]] || ![account isKindOfClass:[NSString class]]) continue;
        if (![data isKindOfClass:[NSData class]]) continue;
        NSString *key = [NSString stringWithFormat:@"%@\n%@", service, account];
        id modAttr = item[(__bridge id)kSecAttrModificationDate];
        NSDate *mod = [modAttr isKindOfClass:[NSDate class]] ? modAttr : [NSDate distantPast];
        NSDate *prev = newest[key];
        // Keep the newest by modification date so a genuine later write (incl. an empty
        // sign-out blob) wins over an older duplicate.
        if (!prev || [mod compare:prev] != NSOrderedAscending) {
            cache[key] = data;
            id grp = item[(__bridge id)kSecAttrAccessGroup];
            groups[key] = [grp isKindOfClass:[NSString class]] ? grp : @"?";
            // Keep the item's attributes (never its value) so [KeychainAttrDiff] can print
            // what the item actually is beside what Valet asked for. The enumeration already
            // fetched these; we were throwing them away.
            NSMutableDictionary *itemAttrs = [item mutableCopy];
            [itemAttrs removeObjectForKey:(__bridge id)kSecValueData];
            attrs[key] = [itemAttrs copy];
            newest[key] = mod;
        }
    }
    if (outCache) *outCache = [cache copy];
    if (outGroups) *outGroups = [groups copy];
    if (outAttrs) *outAttrs = [attrs copy];
}

static void ApolloInvalidateRecoverCache(void) {
    os_unfair_lock_lock(&sRecoverLock);
    sRecoverCacheGeneration++;
    sRecoverCacheBuiltAt = 0;
    os_unfair_lock_unlock(&sRecoverLock);
}

// outGroup (optional) receives the access group the recovered item actually lives in, so a
// [KeychainRecover] log can compare it against the group Valet's scoped query targeted — the
// direct confirmation of the "account split across access groups" root cause.
// outAttrs (optional) receives the item's full attribute set (no value data), so [KeychainAttrDiff]
// can name *which* attribute made the scoped read miss — the access group is only one candidate,
// and nothing so far has measured the others on a real affected device.
static OSStatus ApolloValetRecoverRead(NSDictionary *query, CFTypeRef *result, NSString **outGroup, NSDictionary **outAttrs) {
    NSString *service = query[(__bridge id)kSecAttrService];
    NSString *account = query[(__bridge id)kSecAttrAccount];
    if (![service isKindOfClass:[NSString class]] || ![account isKindOfClass:[NSString class]]) return errSecItemNotFound;
    NSString *key = [NSString stringWithFormat:@"%@\n%@", service, account];

    NSData *data = nil;
    NSString *group = nil;
    NSDictionary *foundAttrs = nil;
    for (;;) {
        uint64_t generation = 0;
        BOOL needsRebuild = NO;
        BOOL ownsRebuild = NO;
        dispatch_group_t rebuildGroup = nil;

        os_unfair_lock_lock(&sRecoverLock);
        needsRebuild = !sRecoverCache ||
            CFAbsoluteTimeGetCurrent() - sRecoverCacheBuiltAt > kRecoverCacheTTL;
        if (!needsRebuild) {
            data = sRecoverCache[key];
            group = sRecoverGroupCache[key];
            foundAttrs = sRecoverAttrCache[key];
        } else {
            generation = sRecoverCacheGeneration;
            rebuildGroup = sRecoverRebuildGroup;
            if (!rebuildGroup) {
                rebuildGroup = dispatch_group_create();
                dispatch_group_enter(rebuildGroup);
                sRecoverRebuildGroup = rebuildGroup;
                ownsRebuild = YES;
            }
        }
        os_unfair_lock_unlock(&sRecoverLock);
        if (!needsRebuild) break;

        if (!ownsRebuild) {
            // Security enumeration can be slow. Wait without occupying the
            // unfair-lock critical section, then re-check generation/freshness.
            dispatch_group_wait(rebuildGroup, DISPATCH_TIME_FOREVER);
            continue;
        }

        NSDictionary<NSString *, NSData *> *newCache = nil;
        NSDictionary<NSString *, NSString *> *newGroups = nil;
        NSDictionary<NSString *, NSDictionary *> *newAttrs = nil;
        ApolloBuildRecoverCache(&newCache, &newGroups, &newAttrs);
        CFAbsoluteTime builtAt = CFAbsoluteTimeGetCurrent();

        // Explicitly retain replaced snapshots across the protected stores;
        // balance those ownerships after unlock so collection teardown cannot
        // execute inside the unfair-lock critical section.
        NS_VALID_UNTIL_END_OF_SCOPE NSDictionary *retiredCache = nil;
        NS_VALID_UNTIL_END_OF_SCOPE NSDictionary *retiredGroups = nil;
        NS_VALID_UNTIL_END_OF_SCOPE NSDictionary *retiredAttrs = nil;
        BOOL generationIsCurrent = NO;
        os_unfair_lock_lock(&sRecoverLock);
        generationIsCurrent = generation == sRecoverCacheGeneration;
        if (generationIsCurrent) {
            retiredCache = sRecoverCache;
            retiredGroups = sRecoverGroupCache;
            retiredAttrs = sRecoverAttrCache;
            sRecoverCache = newCache ?: @{};
            sRecoverGroupCache = newGroups ?: @{};
            sRecoverAttrCache = newAttrs ?: @{};
            sRecoverCacheBuiltAt = builtAt;
            data = sRecoverCache[key];
            group = sRecoverGroupCache[key];
            foundAttrs = sRecoverAttrCache[key];
        }
        if (sRecoverRebuildGroup == rebuildGroup) sRecoverRebuildGroup = nil;
        os_unfair_lock_unlock(&sRecoverLock);

        // Wake waiters only after the new snapshots and in-flight marker have
        // been published. A stale builder loops and starts the next generation.
        dispatch_group_leave(rebuildGroup);
        if (!generationIsCurrent) continue;
        break;
    }

    if (outGroup) *outGroup = group;
    if (outAttrs) *outAttrs = foundAttrs;
    if (!data) return errSecItemNotFound;
    return ApolloMirrorServe(query, data, result);
}

// Dev-only fault-injection flags (FLEX-gated; see the "fault injection" section below for the
// full rationale). Declared up here because the destructive-write guard consults the
// disable-recovery toggle to stay bypassable when reproducing the raw wipe.
static BOOL ApolloDebugForceAccountReadMiss(void) {
    return [[NSUserDefaults standardUserDefaults] boolForKey:@"ApolloDebugForceAccountReadMiss"];
}
static BOOL ApolloDebugDisableRecovery(void) {
    return [[NSUserDefaults standardUserDefaults] boolForKey:@"ApolloDebugDisableKeychainRecovery"];
}

// MARK: - Destructive-write guard (last line of defense)
//
// Recovery only fires on errSecItemNotFound. Any OTHER read-failure mode — errSecInteractionNotAllowed,
// a transient -34018, an enumeration miss, a TTL race — still lets AccountManager prune to an
// empty array, and the self-heal would then force that empty blob over the good one, exactly as
// 3.4.1 does. Since the whole bug class is "a failed read turns into a destructive write", refuse
// to overwrite a populated account blob with an empty/tiny one UNLESS that item was successfully
// served (a real scoped read OR recovery) earlier this session. A genuine sign-out always follows
// a session with working reads, so it still persists; a session that never once read the account
// has no business erasing it.
static const NSUInteger kAccountBlobPopulatedThreshold = 512; // empty array ~219B; populated >1KB

// The account-family items whose destruction logs the user out.
static BOOL IsAccountsFamilyQuery(NSDictionary *query) {
    if (!IsValetQuery(query)) return NO;
    NSString *account = query[(__bridge id)kSecAttrAccount];
    return [account isKindOfClass:[NSString class]] &&
           ([account containsString:@"RedditAccounts2"] || [account containsString:@"ApplicationOnlyAccount2"]);
}

// Accounts successfully served (real read or recovery) this session, so their writes are trusted.
static os_unfair_lock sServedLock = OS_UNFAIR_LOCK_INIT;
static NSMutableSet<NSString *> *sServedAccounts;

static void ApolloMarkAccountServed(NSString *account) {
    if (![account isKindOfClass:[NSString class]]) return;
    os_unfair_lock_lock(&sServedLock);
    if (!sServedAccounts) sServedAccounts = [NSMutableSet set];
    [sServedAccounts addObject:account];
    os_unfair_lock_unlock(&sServedLock);
}
static BOOL ApolloWasAccountServed(NSString *account) {
    os_unfair_lock_lock(&sServedLock);
    BOOL served = [sServedAccounts containsObject:account];
    os_unfair_lock_unlock(&sServedLock);
    return served;
}

// Largest existing copy of this account item across all access groups (via enumeration), or -1.
static long ApolloExistingAccountBlobMaxLen(NSString *service, NSString *account) {
    long maxLen = -1;
    for (NSDictionary *item in ApolloCopyAllGenericPasswords(NULL)) {
        if (![item[(__bridge id)kSecAttrService] isEqual:service]) continue;
        if (![item[(__bridge id)kSecAttrAccount] isEqual:account]) continue;
        NSData *data = item[(__bridge id)kSecValueData];
        if ([data isKindOfClass:[NSData class]] && (long)data.length > maxLen) maxLen = (long)data.length;
    }
    return maxLen;
}

// YES if this write would erase a populated account blob after a session with no successful read
// of it — the failed-read→destructive-write signature. Bypassed by the dev "disable recovery"
// toggle so the raw wipe can still be reproduced on demand.
static BOOL ApolloShouldBlockDestructiveAccountWrite(NSDictionary *query, NSData *newValue) {
    if (ApolloDebugDisableRecovery()) return NO;
    if (!IsAccountsFamilyQuery(query)) return NO;
    // Only guard an actual DATA write — an attribute-only update (no kSecValueData) destroys
    // nothing and must pass through.
    if (![newValue isKindOfClass:[NSData class]]) return NO;
    NSString *account = query[(__bridge id)kSecAttrAccount];
    if (ApolloWasAccountServed(account)) return NO; // reads worked this session — trust the write
    if (newValue.length >= kAccountBlobPopulatedThreshold) return NO; // not an empty/tiny write
    long existing = ApolloExistingAccountBlobMaxLen(query[(__bridge id)kSecAttrService], account);
    return existing >= (long)kAccountBlobPopulatedThreshold; // a populated copy exists — protect it
}

// MARK: - Login-persistence fault injection (dev-only self-test)
//
// The affected-device failure signature — a SCOPED account read returning -25300 while an
// enumeration returns the item — is confirmed from real field logs, but no maintainer device
// exhibits it, so there's nothing to test the fix against locally. These dev-only toggles
// replay that exact signature on any device by forcing the account read to miss, so the
// wipe->recover chain can be exercised on real hardware. This tests the RESPONSE, not the
// real-world cause: on a healthy device the enumeration trivially returns the real account, so a
// green result here is a regression check, NOT field confirmation (that still needs an affected
// user's log). Every simulated read is logged [FaultInjection] so it can never be mistaken for a
// genuine keychain failure. Inert unless the (FLEX-gated) toggles are set.
// (ApolloDebugForceAccountReadMiss / ApolloDebugDisableRecovery are defined above the guard.)

// MARK: - Keychain trace (login-persistence diagnostics)
//
// We could not reproduce the "logged out after force-quit / after idling in the background"
// bug on any maintainer device or in the simulator, and two rounds of RE-guided fixes did not
// resolve it in the field. So instrument the account item's full keychain lifecycle: our
// SecItem hooks sit on the exact seam between Valet and securityd and see every raw call and
// its real OSStatus, which is the one vantage point that can answer the decisive question —
// does the signed-in account blob actually persist to the keychain and survive to the next
// read, or is something writing an empty blob over it (an upstream wipe) vs. a write silently
// failing (a persistence failure)? The byte length distinguishes those: Apollo's account blob
// is an archived array of [String:String] dicts — a populated account is multiple KB, an empty
// array is a couple hundred bytes.
//
// This is always-on (not gated behind a debug build): account keychain traffic is
// low-frequency, users already capture ApolloLog via the in-app log viewer, and affected users
// are actively uploading logs. Everything is tagged [KeychainTrace] for grep.

// The account-secrets item AccountManager loads on launch (Valet account key "2RedditAccounts2"),
// whose disappearance == signed out. Its exact byte length over time is the smoking gun.
static BOOL ApolloIsAccountsBlobQuery(NSDictionary *query) {
    if (!IsValetQuery(query)) return NO;
    NSString *account = query[(__bridge id)kSecAttrAccount];
    return [account isKindOfClass:[NSString class]] && [account containsString:@"RedditAccounts2"];
}

// Human-readable synchronizable disposition of a query, for the trace.
static NSString *ApolloSyncDispositionString(NSDictionary *query) {
    id sync = query[(__bridge id)kSecAttrSynchronizable];
    if (!sync) return @"unset";
    if ([sync isEqual:(__bridge id)kSecAttrSynchronizableAny]) return @"any";
    if ([sync isEqual:(__bridge id)kCFBooleanTrue]) return @"yes";
    if ([sync isEqual:(__bridge id)kCFBooleanFalse]) return @"no";
    return [sync description];
}

// Byte length of the value data in a query/attributes dict (-1 if none present).
static long ApolloValueDataLength(NSDictionary *dict) {
    id value = dict[(__bridge id)kSecValueData];
    return [value isKindOfClass:[NSData class]] ? (long)[(NSData *)value length] : -1;
}

// kSecAttrAccessible values are opaque short codes ("ak", "ck", …). Name the ones we know and
// pass anything newer through raw, so a log stays readable without lying about what it saw.
static NSString *ApolloAccessibleName(id v) {
    if (![v isKindOfClass:[NSString class]]) return @"(unset)";
    if ([v isEqual:(__bridge id)kSecAttrAccessibleWhenUnlocked])                   return @"WhenUnlocked";
    if ([v isEqual:(__bridge id)kSecAttrAccessibleAfterFirstUnlock])               return @"AfterFirstUnlock";
    if ([v isEqual:(__bridge id)kSecAttrAccessibleWhenUnlockedThisDeviceOnly])     return @"WhenUnlockedThisDeviceOnly";
    if ([v isEqual:(__bridge id)kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]) return @"AfterFirstUnlockThisDeviceOnly";
    if ([v isEqual:(__bridge id)kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly])  return @"WhenPasscodeSetThisDeviceOnly";
    return (NSString *)v;
}

// Every attribute that can make a scoped read miss an item an unfiltered enumeration can see.
// Printed for the query and for the found item; whichever field differs is why the read missed,
// and therefore what wrote the item wrong in the first place — the one thing about this bug that
// has never been measured, only inferred. Deliberately excludes kSecValueData: the existing
// diagnostics log statuses, lengths, dispositions and group names, never secrets, and this holds
// that line.
static NSString *ApolloKeychainAttrSummary(NSDictionary *d) {
    if (!d) return @"(none)";
    static NSDateFormatter *fmt;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        fmt = [[NSDateFormatter alloc] init];
        fmt.dateFormat = @"yyyy-MM-dd'T'HH:mm:ss'Z'";
        fmt.timeZone = [NSTimeZone timeZoneWithAbbreviation:@"UTC"];
        fmt.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    });
    id group    = d[(__bridge id)kSecAttrAccessGroup];
    id service  = d[(__bridge id)kSecAttrService];
    id created  = d[(__bridge id)kSecAttrCreationDate];
    id modified = d[(__bridge id)kSecAttrModificationDate];
    return [NSString stringWithFormat:@"group=%@ accessible=%@ sync=%@ created=%@ modified=%@ service=%@",
            [group isKindOfClass:[NSString class]] ? group : @"(unset)",
            ApolloAccessibleName(d[(__bridge id)kSecAttrAccessible]),
            ApolloSyncDispositionString(d),
            [created isKindOfClass:[NSDate class]] ? [fmt stringFromDate:created] : @"?",
            [modified isKindOfClass:[NSDate class]] ? [fmt stringFromDate:modified] : @"?",
            [service isKindOfClass:[NSString class]] ? service : @"(unset)"];
}

// Repair a wrong protection class in place, at the one moment we can prove it is wrong: the
// enumeration recovery just found an item that Valet's scoped read could not see.
//
// Why the item can't fix itself: nothing ever deletes 2RedditAccounts2 (sign-out writes an empty
// array over it), so it is created once per device+access group and every later write is an
// update — and the existing writers pass only kSecValueData, so the class it was born with is the
// class it dies with. Two writers created it without one, leaving it kSecAttrAccessibleWhenUnlocked
// while Valet reads AfterFirstUnlock. Fixing those writers protects new installs and does nothing
// for anyone already affected; this is what reaches them.
//
// kSecAttrAccessible *is* updatable, and a search query built from the item's OWN attributes —
// including its wrong class — matches exactly where Valet's cannot. So the repair needs no delete.
// That is deliberate: a failed heal then leaves the status quo (recovery keeps serving the value)
// instead of risking a window with no item and an account that can't be put back.
//
// Once this succeeds, Valet's scoped read finds the item directly and recovery never fires again
// on this device — the enumeration path becomes a one-time repair rather than a permanent tax on
// every read.
static os_unfair_lock sHealLock = OS_UNFAIR_LOCK_INIT;
static NSMutableSet<NSString *> *sHealAttempted;

static void ApolloHealAccessibleMismatch(NSDictionary *sentQuery, NSDictionary *foundAttrs) {
    id wanted = sentQuery[(__bridge id)kSecAttrAccessible];
    id actual = foundAttrs[(__bridge id)kSecAttrAccessible];
    // No class pinned by the reader, or nothing to reconcile.
    if (![wanted isKindOfClass:[NSString class]]) return;
    if (![actual isKindOfClass:[NSString class]] || [actual isEqual:wanted]) return;

    NSString *service = foundAttrs[(__bridge id)kSecAttrService];
    NSString *account = foundAttrs[(__bridge id)kSecAttrAccount];
    if (![service isKindOfClass:[NSString class]] || ![account isKindOfClass:[NSString class]]) return;

    // Once per key per session: a persistent failure must not thrash the web-session read loop.
    NSString *key = [NSString stringWithFormat:@"%@\n%@", service, account];
    os_unfair_lock_lock(&sHealLock);
    if (!sHealAttempted) sHealAttempted = [NSMutableSet set];
    BOOL firstAttempt = ![sHealAttempted containsObject:key];
    if (firstAttempt) [sHealAttempted addObject:key];
    os_unfair_lock_unlock(&sHealLock);
    if (!firstAttempt) return;

    NSMutableDictionary *search = [NSMutableDictionary dictionary];
    search[(__bridge id)kSecClass] = (__bridge id)kSecClassGenericPassword;
    search[(__bridge id)kSecAttrService] = service;
    search[(__bridge id)kSecAttrAccount] = account;
    search[(__bridge id)kSecAttrAccessible] = actual;
    id group = foundAttrs[(__bridge id)kSecAttrAccessGroup];
    if ([group isKindOfClass:[NSString class]]) search[(__bridge id)kSecAttrAccessGroup] = group;
    search[(__bridge id)kSecAttrSynchronizable] = (__bridge id)kSecAttrSynchronizableAny;

    OSStatus st = ApolloRealSecItemUpdate(search, @{(__bridge id)kSecAttrAccessible: wanted});
    ApolloLoginDiag(@"[KeychainHeal] account=%@ %@ -> %@ status=%d — %@",
                    account, ApolloAccessibleName(actual), ApolloAccessibleName(wanted), (int)st,
                    st == errSecSuccess ? @"repaired; scoped reads should succeed from here"
                                        : @"left as-is; recovery still serving the value");
    // The cache holds the pre-heal attributes; drop it so the next read sees the repaired item.
    if (st == errSecSuccess) ApolloInvalidateRecoverCache();
}

// One trace line per Valet keychain operation. `op` is the call name; `extra` is optional
// trailing context (byte lengths, route taken). Now that the root cause is known and fixed,
// tracing is scoped to the account blob only: the all-Valet firehose (every websession cookie,
// canary, and Ultra/Pro read) was for the investigation, and it also put usernames
// (websession:<user>:cookie) into the cross-launch buffer. Set back to YES only when actively
// re-investigating a keychain issue.
static BOOL ApolloTraceAllValet(void) { return NO; }

static void ApolloKeychainTrace(NSString *op, NSDictionary *query, OSStatus status, NSString *extra) {
    BOOL isAccounts = ApolloIsAccountsBlobQuery(query);
    if (!isAccounts && !ApolloTraceAllValet()) return;
    if (!IsValetQuery(query)) return;
    NSString *account = query[(__bridge id)kSecAttrAccount] ?: @"(nil)";
    ApolloLoginDiag(@"[KeychainTrace] %@ account=%@ sync=%@ status=%d%@%@",
                    op, account, ApolloSyncDispositionString(query), (int)status,
                    isAccounts ? @" <ACCOUNTS>" : @"",
                    extra.length ? [@" " stringByAppendingString:extra] : @"");
}

// A point-in-time snapshot of where the signed-in account actually lives, logged at each app
// lifecycle transition. This is what catches the *warm* sign-out ("logged in at home, signed
// out by the time I got to the store") — a wipe while the app is only backgrounded, which no
// cold-launch trace can see. Cross-referenced with the [KeychainTrace] write sizes, it pins the
// moment and the layer (keychain vs defaults mirror vs our container mirror) the account
// vanished from. Reads go through the real keychain (raw truth), not our mirror-serving hook.
static NSString *const kApolloGroupSuite = @"group.com.christianselig.apollo";

// Real-keychain byte length of the accounts item (-1 = absent, -2 = read error/status). Also
// reports the status and the item's protection class (kSecAttrAccessible) out-params. The
// protection class matters for the warm-signout theory: a WhenUnlocked item cannot be read
// while the device is locked in the background, which would present exactly as "signed out
// after idling". Filters the caller's generic-password sweep, so no exact Valet service string
// is needed. -34018 distinguishes an entitlement rejection from a genuine not-found.
static long ApolloRealAccountsBlobLength(NSArray *found, OSStatus st, NSString **outAccessible) {
    if (!found) return (st == errSecItemNotFound) ? -1 : -2;
    long len = -1;
    for (NSDictionary *item in found) {
        NSString *service = item[(__bridge id)kSecAttrService];
        NSString *account = item[(__bridge id)kSecAttrAccount];
        if (![service isKindOfClass:[NSString class]] || ![service containsString:kValetServiceSubstring]) continue;
        if (![account isKindOfClass:[NSString class]] || ![account containsString:@"RedditAccounts2"]) continue;
        NSData *data = item[(__bridge id)kSecValueData];
        len = [data isKindOfClass:[NSData class]] ? (long)data.length : -1;
        if (outAccessible) {
            id acc = item[(__bridge id)kSecAttrAccessible];
            *outAccessible = [acc isKindOfClass:[NSString class]] ? acc : [acc description];
        }
        break;
    }
    return len;
}

// Container-mirror byte length of the accounts item (-1 = not mirrored).
static long ApolloMirrorAccountsBlobLength(void) {
    for (NSDictionary *item in ApolloKeychainMirrorItemsForBackup()) {
        NSString *account = item[@"account"];
        if ([account isKindOfClass:[NSString class]] && [account containsString:@"RedditAccounts2"]) {
            NSData *data = item[@"data"];
            return [data isKindOfClass:[NSData class]] ? (long)data.length : -1;
        }
    }
    return -1;
}

// Device lock state — "protected data available" is NO while the device is locked. A keychain
// read that fails only when this is NO is the accessibility-class signature of the warm signout.
static NSString *ApolloProtectedDataString(void) {
    UIApplication *app = UIApplication.sharedApplication;
    if (!app) return @"?";
    return app.isProtectedDataAvailable ? @"unlocked" : @"LOCKED";
}

// Every physical copy of the account item across access groups, with each copy's group, byte
// length, protection class, and synchronizable flag. This is the direct test of the root-cause
// theory: if the account is split across drawers, this shows >1 copy in different groups (and/or
// a copy whose group differs from what Valet's scoped query targets). Reads the caller's sweep,
// shared with the blob-length helper above.
static NSString *ApolloAccountsBlobGroupBreakdown(NSArray *found, OSStatus st) {
    if (!found) return [NSString stringWithFormat:@"enum-status=%d", (int)st];
    NSMutableArray<NSString *> *copies = [NSMutableArray array];
    for (NSDictionary *item in found) {
        NSString *service = item[(__bridge id)kSecAttrService];
        NSString *account = item[(__bridge id)kSecAttrAccount];
        if (![service isKindOfClass:[NSString class]] || ![service containsString:kValetServiceSubstring]) continue;
        if (![account isKindOfClass:[NSString class]] || ![account containsString:@"RedditAccounts2"]) continue;
        id grp = item[(__bridge id)kSecAttrAccessGroup];
        id acc = item[(__bridge id)kSecAttrAccessible];
        NSData *data = item[(__bridge id)kSecValueData];
        long len = [data isKindOfClass:[NSData class]] ? (long)data.length : -1;
        BOOL sync = [item[(__bridge id)kSecAttrSynchronizable] boolValue];
        [copies addObject:[NSString stringWithFormat:@"{grp=%@ len=%ld prot=%@ sync=%d}",
                           [grp isKindOfClass:[NSString class]] ? grp : @"?", len,
                           [acc isKindOfClass:[NSString class]] ? acc : @"?", sync]];
    }
    return [NSString stringWithFormat:@"copies=%lu %@",
            (unsigned long)copies.count, [copies componentsJoinedByString:@" "]];
}

// Exported for the dev-only debug screen: a human-readable report of where the account item
// lives (each copy's access group / size / protection class), plus the current defaults state.
NSString *ApolloDebugAccountKeychainReport(void) {
    OSStatus enumStatus = errSecSuccess;
    NSString *breakdown = ApolloAccountsBlobGroupBreakdown(ApolloCopyAllGenericPasswords(&enumStatus), enumStatus);
    ApolloLoginDiag(@"[DebugReport] %@", breakdown);
    return breakdown;
}

// Locate Apollo's live 2RedditAccounts2 item with its attributes and data, via the real
// (un-hooked) enumeration. Returns nil if there's no signed-in account to work with.
static NSDictionary *ApolloDebugFindAccountsItem(OSStatus *outStatus) {
    OSStatus st = errSecSuccess;
    NSArray *found = ApolloCopyAllGenericPasswords(&st);
    if (outStatus) *outStatus = st;
    if (!found) return nil;
    for (NSDictionary *item in found) {
        NSString *service = item[(__bridge id)kSecAttrService];
        NSString *account = item[(__bridge id)kSecAttrAccount];
        if ([service isKindOfClass:[NSString class]] && [service containsString:kValetServiceSubstring] &&
            [account isKindOfClass:[NSString class]] && [account containsString:@"RedditAccounts2"] &&
            [item[(__bridge id)kSecValueData] isKindOfClass:[NSData class]]) {
            return item;
        }
    }
    return nil;
}

// Dev-only: reproduce the suspected Mode A origin on a healthy device by rewriting the accounts
// item with the WRONG protection class, preserving its data byte-for-byte.
//
// Why this is the test worth running: Valet reads the accounts item with
// kSecAttrAccessibleAfterFirstUnlock (confirmed on-device by the [KeychainAttrDiff] QUERY line),
// and accessibility is NOT part of a generic password's primary key — service + account + access
// group are. So an item stored WhenUnlocked is invisible to that scoped read (-25300) while still
// colliding on add (-25299): exactly the field signature, from one wrong attribute. If this
// reproduces the wipe, the origin is any write path that omits kSecAttrAccessible — and
// ApolloReplayValetKeychainItems (settings restore) is one.
//
// The blob is preserved exactly, so the live OAuth token stays valid — unlike a sign-out, which
// revokes it server-side. Only the protection class changes: a genuine single-variable test.
// Everything here uses the ApolloReal* wrappers so it bypasses our own hooks (which would strip
// the group and trigger the self-heal, defeating the point).
NSString *ApolloDebugPoisonAccountAccessibility(void) {
    OSStatus enumStatus = errSecSuccess;
    NSDictionary *acctItem = ApolloDebugFindAccountsItem(&enumStatus);
    if (!acctItem) {
        return [NSString stringWithFormat:@"No 2RedditAccounts2 item found (enum status=%d). Sign in first.", (int)enumStatus];
    }

    NSString *service = acctItem[(__bridge id)kSecAttrService];
    NSString *account = acctItem[(__bridge id)kSecAttrAccount];
    NSData *data = acctItem[(__bridge id)kSecValueData];
    NSString *group = [acctItem[(__bridge id)kSecAttrAccessGroup] isKindOfClass:[NSString class]]
                          ? acctItem[(__bridge id)kSecAttrAccessGroup] : nil;
    id current = acctItem[(__bridge id)kSecAttrAccessible];
    NSString *wasAccessible = ApolloAccessibleName(current);

    // Toggle: poison a healthy item, restore a poisoned one. Same action either way, so a run that
    // signs you out is always undoable by running it again.
    BOOL poisoned = [current isEqual:(__bridge id)kSecAttrAccessibleWhenUnlocked];
    id target = poisoned ? (__bridge id)kSecAttrAccessibleAfterFirstUnlock
                         : (__bridge id)kSecAttrAccessibleWhenUnlocked;

    NSMutableString *report = [NSMutableString stringWithFormat:
        @"Found: %lu bytes\ngroup: %@\naccessible: %@\naction: %@\n",
        (unsigned long)data.length, group ?: @"?", wasAccessible,
        poisoned ? @"RESTORE -> AfterFirstUnlock" : @"POISON -> WhenUnlocked"];

    if (data.length < 1000) {
        [report appendString:@"\nBlob looks empty/tiny — sign in before poisoning, or you'll just "
                             @"poison an empty array and learn nothing."];
        return report;
    }

    // Delete the real item. Sign-out never does this (it writes a 219-byte empty array via
    // UPDATE, confirmed in [KeychainTrace]), which is exactly why the restore path could never
    // recreate — and therefore never re-poison — the item.
    NSMutableDictionary *del = [NSMutableDictionary dictionary];
    del[(__bridge id)kSecClass] = (__bridge id)kSecClassGenericPassword;
    del[(__bridge id)kSecAttrService] = service;
    del[(__bridge id)kSecAttrAccount] = account;
    if (group) del[(__bridge id)kSecAttrAccessGroup] = group;
    del[(__bridge id)kSecAttrSynchronizable] = (__bridge id)kSecAttrSynchronizableAny;
    OSStatus ds = ApolloRealSecItemDelete(del);
    [report appendFormat:@"\ndelete -> status=%d", (int)ds];

    if (ds != errSecSuccess) {
        [report appendString:@"\n\nDelete failed — nothing changed, account intact."];
        ApolloLoginDiag(@"[DebugPoison] %@", [report stringByReplacingOccurrencesOfString:@"\n" withString:@" | "]);
        return report;
    }

    // Re-add the identical data under the target protection class.
    NSMutableDictionary *add = [NSMutableDictionary dictionary];
    add[(__bridge id)kSecClass] = (__bridge id)kSecClassGenericPassword;
    add[(__bridge id)kSecAttrService] = service;
    add[(__bridge id)kSecAttrAccount] = account;
    if (group) add[(__bridge id)kSecAttrAccessGroup] = group;
    add[(__bridge id)kSecAttrAccessible] = target;
    add[(__bridge id)kSecValueData] = data;
    OSStatus as = ApolloRealSecItemAdd(add, NULL);
    [report appendFormat:@"\nre-add as %@ -> status=%d", ApolloAccessibleName(target), (int)as];

    if (as != errSecSuccess) {
        // The item is deleted at this point — put it back as it was rather than leaving the user
        // signed out with no way to undo from the UI.
        add[(__bridge id)kSecAttrAccessible] = current ?: (__bridge id)kSecAttrAccessibleAfterFirstUnlock;
        OSStatus rs = ApolloRealSecItemAdd(add, NULL);
        [report appendFormat:@"\nre-add FAILED; rolled back to %@ -> status=%d", wasAccessible, (int)rs];
    } else if (poisoned) {
        [report appendString:@"\n\nRestored. Force-quit and relaunch; the account should load normally."];
    } else {
        [report appendString:@"\n\nPoisoned. Force-quit and relaunch with fault flags OFF.\n"
                             @"A [KeychainRecover] with no [FaultInjection] above it = a REAL miss "
                             @"= confirmed. Run this action again to restore."];
    }

    ApolloInvalidateRecoverCache();
    ApolloLoginDiag(@"[DebugPoison] %@", [report stringByReplacingOccurrencesOfString:@"\n" withString:@" | "]);
    return report;
}
static void ApolloLogAccountSnapshot(NSString *reason) {
    // Defaults mirror (group suite): what Apollo's own loader reads. Length distinguishes a
    // populated archive from an empty/absent one without unarchiving; the account stats separate
    // "blob present but identity/token cleared" (count>0, withUser<count) from "blob gone".
    NSUserDefaults *group = [[NSUserDefaults alloc] initWithSuiteName:kApolloGroupSuite];
    id defaultsBlob = [group objectForKey:@"RedditAccounts2"];
    long defaultsLen = [defaultsBlob isKindOfClass:[NSData class]] ? (long)[(NSData *)defaultsBlob length] : -1;
    NSInteger index = [group objectForKey:@"CurrentRedditAccountIndex"] ? [group integerForKey:@"CurrentRedditAccountIndex"] : -999;
    NSString *active = ApolloActiveAccountUsername();
    NSInteger acctCount = 0, acctWithUser = 0;
    ApolloPersistedAccountStats(&acctCount, &acctWithUser);

    // One sweep feeds both lines below. Two independent enumerations made
    // securityd decrypt every generic password twice per lifecycle transition.
    OSStatus kcStatus = errSecSuccess;
    NSArray *keychainItems = ApolloCopyAllGenericPasswords(&kcStatus);
    NSString *accessible = nil;
    long kcLen = ApolloRealAccountsBlobLength(keychainItems, kcStatus, &accessible);
    long mirrorLen = ApolloMirrorAccountsBlobLength();

    ApolloLoginDiag(@"[AccountSnapshot] %@ | device=%@ | keychain: len=%ld status=%d accessible=%@ | defaults: len=%ld index=%ld accounts=%ld withUser=%ld | mirror: len=%ld | active=%@",
                    reason, ApolloProtectedDataString(), kcLen, (int)kcStatus, accessible ?: @"?",
                    defaultsLen, (long)index, (long)acctCount, (long)acctWithUser, mirrorLen,
                    // A fingerprint, not the name: this file outlives sign-outs and
                    // account removals, so the export scrub can't know every name in it.
                    active.length ? [@"#" stringByAppendingString:ApolloLogFingerprint(active.lowercaseString)] : @"(nil)");
    // The access-group breakdown (root-cause confirmation) — separate line to keep both legible.
    ApolloLoginDiag(@"[AccountBlobGroups] %@ | %@", reason, ApolloAccountsBlobGroupBreakdown(keychainItems, kcStatus));
}

// Account snapshots reconstruct Apollo's archived RDKClient objects and inspect
// the keychain. They are diagnostics, never launch-critical work. Keep them on
// a serial utility queue after lifecycle delivery so they cannot block the main
// thread or contend with CFNetwork/Foundation initialization from the dylib
// constructor (the rootless 0x8BADF00D launch watchdog in #718).
static dispatch_queue_t ApolloAccountSnapshotQueue(void) {
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        // Construct with the target atomically. Retargeting an already-active
        // queue via dispatch_set_target_queue traps on newer libdispatch
        // runtimes (including the Xcode 27 simulator).
        queue = dispatch_queue_create_with_target(
            "com.apolloreborn.account-snapshots",
            DISPATCH_QUEUE_SERIAL_WITH_AUTORELEASE_POOL,
            dispatch_get_global_queue(QOS_CLASS_UTILITY, 0));
    });
    return queue;
}

// Lifecycle notifications are delivered on the main queue (registration below).
// A cold launch may emit willEnterForeground immediately before didBecomeActive;
// skip that redundant first snapshot and take one delayed post-activation
// baseline instead. Warm foreground transitions still retain both diagnostics.
static BOOL sApolloAccountSnapshotCompletedFirstActivation = NO;

static void ApolloScheduleAccountSnapshot(NSString *reason) {
    NSString *capturedReason = [reason copy] ?: @"unknown";
    BOOL didBecomeActive = [capturedReason isEqualToString:@"didBecomeActive"];
    if (!sApolloAccountSnapshotCompletedFirstActivation &&
        [capturedReason isEqualToString:@"willEnterForeground"]) {
        return;
    }
    BOOL firstActivation = didBecomeActive && !sApolloAccountSnapshotCompletedFirstActivation;
    // A snapshot unarchives the whole account blob and sweeps the keychain, and
    // the warm sign-out it was written to catch is fixed. One baseline per
    // launch is enough to place a report in a session; the per-transition trail
    // stays available to anyone actually re-investigating, behind the debug flag.
    if (didBecomeActive) sApolloAccountSnapshotCompletedFirstActivation = YES;
    if (!firstActivation && ![[NSUserDefaults standardUserDefaults] boolForKey:UDKeyEnableFLEX]) return;

    // didBecomeActive is delivered while the process-launch watchdog can still
    // be sensitive on older devices. Give Apollo's first frame and native
    // CFNetwork setup a clear runway before diagnostics reconstruct archived
    // AFHTTPSessionManager objects. Warm lifecycle snapshots are already
    // outside cold launch and can run immediately.
    NSTimeInterval delay = firstActivation ? 5.0 : 0.0;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)),
                   ApolloAccountSnapshotQueue(), ^{
        ApolloLogAccountSnapshot(capturedReason);
    });
}

// Fixes apollo-reborn#567: an iCloud-synced Valet item can miss a plain read
// (errSecItemNotFound) but still collide on add (errSecDuplicateItem), and
// AccountManager wipes the account instead of retrying. Broaden reads to include
// synced items; self-heal a duplicate-add via SecItemUpdate, falling back to
// delete+recreate only if that fails.
static NSDictionary *ApolloQueryByBroadeningSynchronizable(NSDictionary *query) {
    if (query[(__bridge id)kSecAttrSynchronizable]) return query;
    NSMutableDictionary *broadened = [query mutableCopy];
    broadened[(__bridge id)kSecAttrSynchronizable] = (__bridge id)kSecAttrSynchronizableAny;
    return broadened;
}

static OSStatus ApolloCopyExistingKeychainItem(NSDictionary *strippedQuery, CFTypeRef *outResult) {
    NSMutableDictionary *readQuery = [strippedQuery mutableCopy];
    [readQuery removeObjectForKey:(__bridge id)kSecValueData];
    NSDictionary *broadened = ApolloQueryByBroadeningSynchronizable(readQuery);
    return ApolloRealSecItemCopyMatching(broadened, outResult);
}

static BOOL ApolloExistingKeychainItemHasSameValue(NSDictionary *strippedQuery) {
    NSData *newValue = strippedQuery[(__bridge id)kSecValueData];
    if (![newValue isKindOfClass:[NSData class]]) return NO;

    NSMutableDictionary *dataQuery = [strippedQuery mutableCopy];
    dataQuery[(__bridge id)kSecReturnData] = @YES;

    CFTypeRef existing = NULL;
    OSStatus status = ApolloCopyExistingKeychainItem(dataQuery, &existing);
    if (status != errSecSuccess || !existing) {
        if (existing) CFRelease(existing);
        return NO;
    }
    // A query with kSecReturnAttributes/Ref would return a dictionary/ref instead of
    // bare data here -- guard so that shape isn't mistaken for a value mismatch crash.
    id existingValue = (__bridge_transfer id)existing;
    return [existingValue isKindOfClass:[NSData class]] && [existingValue isEqualToData:newValue];
}

static NSMutableDictionary *ApolloSelfHealSearchQuery(NSDictionary *query) {
    NSMutableDictionary *searchQuery = [NSMutableDictionary dictionary];
    searchQuery[(__bridge id)kSecClass] = query[(__bridge id)kSecClass] ?: (__bridge id)kSecClassGenericPassword;
    for (id key in @[(__bridge id)kSecAttrService, (__bridge id)kSecAttrAccount, (__bridge id)kSecAttrAccessGroup]) {
        if (query[key]) searchQuery[key] = query[key];
    }
    return searchQuery;
}

// Updating in place (vs. delete+recreate) keeps a synced item synced instead of
// deleting it from every device on the account.
static BOOL ApolloUpdateStaleKeychainItem(NSDictionary *query) {
    NSData *newValue = query[(__bridge id)kSecValueData];
    if (![newValue isKindOfClass:[NSData class]]) return NO;

    NSMutableDictionary *searchQuery = ApolloSelfHealSearchQuery(query);
    searchQuery[(__bridge id)kSecAttrSynchronizable] = (__bridge id)kSecAttrSynchronizableAny;
    NSDictionary *update = @{(__bridge id)kSecValueData: newValue};
    OSStatus status = ApolloRealSecItemUpdate(searchQuery, update);
    ApolloLoginDiag(@"[KeychainSelfHeal] updated duplicate item in place service=%@ account=%@ status=%d",
                    query[(__bridge id)kSecAttrService], query[(__bridge id)kSecAttrAccount], (int)status);
    return status == errSecSuccess;
}

// Last resort if the update above fails. Deletes the local copy first -- deleting a
// synced item propagates through iCloud Keychain to every device on the account.
static void ApolloDeleteStaleKeychainItem(NSDictionary *query) {
    NSMutableDictionary *deleteQuery = ApolloSelfHealSearchQuery(query);
    deleteQuery[(__bridge id)kSecAttrSynchronizable] = (__bridge id)kCFBooleanFalse;
    OSStatus status = ApolloRealSecItemDelete(deleteQuery);
    if (status == errSecItemNotFound) {
        deleteQuery[(__bridge id)kSecAttrSynchronizable] = (__bridge id)kSecAttrSynchronizableAny;
        status = ApolloRealSecItemDelete(deleteQuery);
    }
    ApolloLoginDiag(@"[KeychainSelfHeal] deleted stale duplicate item service=%@ account=%@ status=%d",
                    query[(__bridge id)kSecAttrService], query[(__bridge id)kSecAttrAccount], (int)status);
}

static OSStatus SecItemAdd_replacement(CFDictionaryRef query, CFTypeRef *result) {
    NSDictionary *strippedQuery = stripGroupAccessAttr(query);
#if APOLLO_SIM_BUILD
    if (IsValetQuery(strippedQuery) || IsMessageDraftQuery(strippedQuery)) {
        id value = strippedQuery[(__bridge id)kSecValueData];
        if ([value isKindOfClass:[NSData class]]) {
            SimKeychainStore()[SimKeychainKey(strippedQuery[(__bridge id)kSecAttrService], strippedQuery[(__bridge id)kSecAttrAccount])] = value;
            SimKeychainPersist();
            if (result) SimKeychainServe(strippedQuery, value, result);
        }
        return errSecSuccess;
    }
#endif
    // Last line of defense, checked BEFORE touching the keychain: never let a failed-read session
    // erase a populated account blob. Because of the access-group split, a stripped empty add can
    // *succeed* into the app's default drawer (no duplicate there) and create a fresh empty copy
    // that recovery's newest-by-date pick would then serve — so this has to run before the real
    // add, not after. Non-Valet / non-accounts / populated / already-served writes pass straight
    // through. Report success so Valet doesn't error; the good blob is untouched.
    if (ApolloShouldBlockDestructiveAccountWrite(strippedQuery, strippedQuery[(__bridge id)kSecValueData])) {
        ApolloLoginDiag(@"[KeychainGuard] BLOCKED empty add over populated account blob (no successful read this session) account=%@ writeLen=%ld",
                        strippedQuery[(__bridge id)kSecAttrAccount], ApolloValueDataLength(strippedQuery));
        return errSecSuccess;
    }

    OSStatus status = ApolloRealSecItemAdd(strippedQuery, result);
    if (!IsValetQuery(strippedQuery)) return status;

    // Any Valet write may change what a later read should return (a new account, a token
    // refresh, or a genuine sign-out's empty blob) — drop the recovery cache so the next read
    // re-enumerates the live keychain rather than serving a stale value.
    ApolloInvalidateRecoverCache();

    NSString *service = strippedQuery[(__bridge id)kSecAttrService];
    NSString *account = strippedQuery[(__bridge id)kSecAttrAccount];
    ApolloKeychainTrace(@"ADD", strippedQuery, status,
                        [NSString stringWithFormat:@"writeLen=%ld", ApolloValueDataLength(strippedQuery)]);

    if (status == errSecDuplicateItem) {
        if (ApolloExistingKeychainItemHasSameValue(strippedQuery) ||
            ApolloUpdateStaleKeychainItem(strippedQuery)) {
            if (result) ApolloCopyExistingKeychainItem(strippedQuery, result);
            ApolloMirrorRemove(service, account);
            return errSecSuccess;
        }
        ApolloDeleteStaleKeychainItem(strippedQuery);
        status = ApolloRealSecItemAdd(strippedQuery, result);
        ApolloKeychainTrace(@"ADD-retry", strippedQuery, status, nil);
    }

    if (status == errSecSuccess) {
        ApolloMirrorRemove(service, account);
        return status;
    }

    // The real keychain could not hold this Valet item after every self-heal attempt
    // (bad keychain entitlement -34018, an undeletable orphan still colliding, etc.).
    // Fall back to the container mirror so the account still persists across launches.
    NSData *value = strippedQuery[(__bridge id)kSecValueData];
    if ([value isKindOfClass:[NSData class]]) {
        if (ApolloMirrorPut(service, account, value, status)) {
            if (result) ApolloMirrorServe(strippedQuery, value, result);
            return errSecSuccess;
        }
    }
    return status;
}

static OSStatus SecItemCopyMatching_replacement(CFDictionaryRef query, CFTypeRef *result) {
    NSDictionary *strippedQuery = stripGroupAccessAttr(query);

    // Intercept Ultra/Pro Valet reads and return override values
    if (IsUltraProOverrideKey(strippedQuery)) {
        NSString *account = strippedQuery[(__bridge id)kSecAttrAccount];
        if (result) {
            NSData *overrideData = OverrideDataForAccount(account);
            if (strippedQuery[(__bridge id)kSecReturnAttributes]) {
                *result = (__bridge_retained CFTypeRef)@{
                    (__bridge id)kSecAttrAccount: account,
                    (__bridge id)kSecValueData: overrideData,
                };
            } else {
                *result = (__bridge_retained CFTypeRef)overrideData;
            }
        }
        return errSecSuccess;
    }

#if APOLLO_SIM_BUILD
    if (IsValetQuery(strippedQuery) || IsMessageDraftQuery(strippedQuery)) {
        NSData *data = SimKeychainStore()[SimKeychainKey(strippedQuery[(__bridge id)kSecAttrService], strippedQuery[(__bridge id)kSecAttrAccount])];
        if (data) return SimKeychainServe(strippedQuery, data, result);
        return errSecItemNotFound;
    }
#endif

    // A key with a mirror entry is one the real keychain failed to persist, so its real-keychain
    // copy (if any) is stale by definition — the mirror is authoritative until a real write for
    // that key succeeds and drops the entry. Only single-item reads can be served this way.
    if (ApolloIsSingleItemValetQuery(strippedQuery)) {
        NSString *service = strippedQuery[(__bridge id)kSecAttrService];
        NSString *account = strippedQuery[(__bridge id)kSecAttrAccount];
        NSData *mirrored = ApolloMirrorGet(service, account);
        if (mirrored) {
            ApolloKeychainTrace(@"COPY", strippedQuery, errSecSuccess,
                                [NSString stringWithFormat:@"route=mirror readLen=%lu", (unsigned long)mirrored.length]);
            if (IsAccountsFamilyQuery(strippedQuery)) ApolloMarkAccountServed(account);
            return ApolloMirrorServe(strippedQuery, mirrored, result);
        }
    }

    // Dev-only fault injection: force the account scoped read to miss so the wipe->recover chain
    // can be exercised on a healthy device (see "fault injection" above). Skips the real reads
    // for the accounts item and drops straight to -25300, exactly as an affected device does.
    OSStatus status;
    if (ApolloIsAccountsBlobQuery(strippedQuery) && ApolloDebugForceAccountReadMiss()) {
        status = errSecItemNotFound;
        ApolloLoginDiag(@"[FaultInjection] forcing account scoped read miss (SIMULATED — not a real keychain failure)");
    } else {
        // For the trace, capture the returned byte length even when the caller passed result=NULL
        // (an existence check) — do our own attributed read on the accounts item so the log always
        // carries the size that distinguishes an empty blob from a populated one.
        status = ApolloRealSecItemCopyMatching(strippedQuery, result);
        if (status == errSecItemNotFound && IsValetQuery(strippedQuery)) {
            // Only fall back to the broadened (synced-included) read on a local miss, so a
            // good local item always wins over a potentially stale synced one.
            NSDictionary *broadened = ApolloQueryByBroadeningSynchronizable(strippedQuery);
            if (broadened != strippedQuery) {
                status = ApolloRealSecItemCopyMatching(broadened, result);
                ApolloKeychainTrace(@"COPY-broadened", strippedQuery, status, nil);
            }
        }
    }

    // Last-resort read recovery (see "Scoped-read recovery via enumeration" above): on the
    // affected devices the scoped read misses an item that an enumeration can see. Serve the
    // enumerated value so Valet's read succeeds and AccountManager never issues the wiping
    // empty write. This is the read-side counterpart of the write-side self-heal.
    // (The dev-only "disable recovery" toggle skips this so the raw wipe can be observed.)
    if (status == errSecItemNotFound && ApolloIsSingleItemValetQuery(strippedQuery) && !ApolloDebugDisableRecovery()) {
        NSString *foundGroup = nil;
        NSDictionary *foundAttrs = nil;
        OSStatus recovered = ApolloValetRecoverRead(strippedQuery, result, &foundGroup, &foundAttrs);
        if (recovered == errSecSuccess) {
            // The group Valet's original (pre-strip) query targeted vs the group the item
            // actually lives in — a mismatch is the direct proof of the access-group split.
            id queriedGroup = ((__bridge NSDictionary *)query)[(__bridge id)kSecAttrAccessGroup];
            ApolloLoginDiag(@"[KeychainRecover] scoped read missed but enumeration found item; served recovered value account=%@ queriedGroup=%@ foundGroup=%@",
                            strippedQuery[(__bridge id)kSecAttrAccount],
                            [queriedGroup isKindOfClass:[NSString class]] ? queriedGroup : @"(stripped/none)",
                            foundGroup ?: @"?");
            // The decisive pair. QUERY is what Valet issued before the strip; SENT is what actually
            // missed; FOUND is what the item really is. The field that differs between SENT and
            // FOUND is the reason for the -25300, and thus the origin of the poisoned item.
            // The access group is only the leading suspect — kSecAttrAccessible and the exact
            // service string are equally capable of this and have never been checked, because a
            // read filters on them while SecItemAdd's duplicate check does not (service + account
            // + access group are the primary key), which is exactly how one item produces both
            // -25300 and -25299.
            ApolloLoginDiag(@"[KeychainAttrDiff] QUERY %@", ApolloKeychainAttrSummary((__bridge NSDictionary *)query));
            ApolloLoginDiag(@"[KeychainAttrDiff] SENT  %@", ApolloKeychainAttrSummary(strippedQuery));
            ApolloLoginDiag(@"[KeychainAttrDiff] FOUND %@", ApolloKeychainAttrSummary(foundAttrs));
            // The value is already served, so this is pure repair: the one moment we can prove the
            // item's protection class is wrong is the moment a read filtered on it missed while an
            // unfiltered enumeration didn't. Fixing it here is what retires this whole path.
            ApolloHealAccessibleMismatch(strippedQuery, foundAttrs);
            if (IsAccountsFamilyQuery(strippedQuery)) ApolloMarkAccountServed(strippedQuery[(__bridge id)kSecAttrAccount]);
            return errSecSuccess;
        }
    }

    // A genuine successful read marks the account as served this session, so the destructive-write
    // guard trusts a later empty write (a real sign-out) rather than blocking it.
    if (status == errSecSuccess && IsAccountsFamilyQuery(strippedQuery)) {
        ApolloMarkAccountServed(strippedQuery[(__bridge id)kSecAttrAccount]);
    }

    if (ApolloIsAccountsBlobQuery(strippedQuery)) {
        long readLen = -1;
        if (status == errSecSuccess) {
            CFTypeRef probe = NULL;
            NSMutableDictionary *probeQ = [strippedQuery mutableCopy];
            [probeQ removeObjectForKey:(__bridge id)kSecReturnAttributes];
            [probeQ removeObjectForKey:(__bridge id)kSecReturnRef];
            probeQ[(__bridge id)kSecReturnData] = @YES;
            probeQ[(__bridge id)kSecMatchLimit] = (__bridge id)kSecMatchLimitOne;
            if (ApolloRealSecItemCopyMatching(probeQ, &probe) == errSecSuccess && probe) {
                if (CFGetTypeID(probe) == CFDataGetTypeID()) readLen = (long)CFDataGetLength((CFDataRef)probe);
                CFRelease(probe);
            }
        }
        ApolloKeychainTrace(@"COPY", strippedQuery, status,
                            [NSString stringWithFormat:@"route=real readLen=%ld", readLen]);
    }
    return status;
}

static OSStatus SecItemUpdate_replacement(CFDictionaryRef query, CFDictionaryRef attributesToUpdate) {
    NSDictionary *strippedQuery = stripGroupAccessAttr(query);
    NSDictionary *attrs = (__bridge NSDictionary *)attributesToUpdate;

    // Block attempts to disable Ultra/Pro
    if (IsUltraProOverrideKey(strippedQuery)) {
        return errSecSuccess;
    }

#if APOLLO_SIM_BUILD
    if (IsValetQuery(strippedQuery) || IsMessageDraftQuery(strippedQuery)) {
        NSString *key = SimKeychainKey(strippedQuery[(__bridge id)kSecAttrService], strippedQuery[(__bridge id)kSecAttrAccount]);
        id value = attrs[(__bridge id)kSecValueData];
        if ([value isKindOfClass:[NSData class]]) {
            SimKeychainStore()[key] = value;
            SimKeychainPersist();
            return errSecSuccess;
        }
        return SimKeychainStore()[key] ? errSecSuccess : errSecItemNotFound;
    }
#endif

    // Last line of defense (see SecItemAdd_replacement): don't let a failed-read session update a
    // populated account blob down to empty. Guard BEFORE the real update so the good blob survives.
    if (ApolloShouldBlockDestructiveAccountWrite(strippedQuery, attrs[(__bridge id)kSecValueData])) {
        ApolloLoginDiag(@"[KeychainGuard] BLOCKED empty update over populated account blob (no successful read this session) account=%@ writeLen=%ld",
                        strippedQuery[(__bridge id)kSecAttrAccount], ApolloValueDataLength(attrs));
        return errSecSuccess;
    }

    OSStatus status = ApolloRealSecItemUpdate(strippedQuery, attrs);
    if (!IsValetQuery(strippedQuery)) return status;

    ApolloInvalidateRecoverCache(); // see SecItemAdd_replacement

    NSString *service = strippedQuery[(__bridge id)kSecAttrService];
    NSString *account = strippedQuery[(__bridge id)kSecAttrAccount];
    // The most decisive trace line: the exact byte length Valet is writing to the account item.
    // A populated account is multiple KB; an empty array is a couple hundred bytes. Seeing a
    // small write land here (status=0) is proof of an upstream wipe rather than our persistence
    // failing — a distinction two rounds of blind fixes could not make.
    ApolloKeychainTrace(@"UPDATE", strippedQuery, status,
                        [NSString stringWithFormat:@"writeLen=%ld", ApolloValueDataLength(attrs)]);

    // The write path's missing half (mirror of the SecItemAdd self-heal): Valet reaches
    // SecItemUpdate because its existence check saw an item, but a plain update only matches
    // non-synced items, so a synced/shadow row makes the update miss (errSecItemNotFound) and
    // Valet's save silently fails — the account is never persisted. Broaden to synced items;
    // if the row is still unreachable, force the write to land as a fresh local item.
    if (status == errSecItemNotFound) {
        NSMutableDictionary *broadened = [strippedQuery mutableCopy];
        broadened[(__bridge id)kSecAttrSynchronizable] = (__bridge id)kSecAttrSynchronizableAny;
        status = ApolloRealSecItemUpdate(broadened, attrs);
        ApolloLoginDiag(@"[KeychainSelfHeal] broadened update service=%@ account=%@ status=%d", service, account, (int)status);

        if (status == errSecItemNotFound) {
            NSData *value = attrs[(__bridge id)kSecValueData];
            if ([value isKindOfClass:[NSData class]]) {
                // Recreate with AfterFirstUnlock, ALWAYS — never preserve the old item's class.
                // An earlier revision copied the existing item's kSecAttrAccessible here, which we
                // now know can faithfully preserve the poisoned WhenUnlocked class that made the
                // item unreadable in the first place (see #681/#682: two writers omitted the
                // attribute and securityd defaulted it). Every Valet service this gate can reach
                // encodes AfterFirstUnlock in its service string, so that IS the item's correct
                // class — and it stays readable during background token refresh.
                ApolloDeleteStaleKeychainItem(strippedQuery);
                NSMutableDictionary *add = ApolloSelfHealSearchQuery(strippedQuery);
                [add removeObjectForKey:(__bridge id)kSecAttrSynchronizable];
                add[(__bridge id)kSecAttrAccessible] = (__bridge id)kSecAttrAccessibleAfterFirstUnlock;
                add[(__bridge id)kSecValueData] = value;
                status = ApolloRealSecItemAdd(add, NULL);
                ApolloLoginDiag(@"[KeychainSelfHeal] update->add recreate service=%@ account=%@ accessible=AfterFirstUnlock status=%d",
                                service, account, (int)status);
            }
        }
    }

    if (status == errSecSuccess) {
        ApolloMirrorRemove(service, account);
        return status;
    }

    // Real keychain still can't hold it — mirror the new value (see SecItemAdd_replacement).
    NSData *value = attrs[(__bridge id)kSecValueData];
    if ([value isKindOfClass:[NSData class]]) {
        if (ApolloMirrorPut(service, account, value, status)) return errSecSuccess;
    }
    return status;
}

static OSStatus SecItemDelete_replacement(CFDictionaryRef query) {
    NSDictionary *strippedQuery = stripGroupAccessAttr(query);
#if APOLLO_SIM_BUILD
    if (IsValetQuery(strippedQuery) || IsMessageDraftQuery(strippedQuery)) {
        NSString *key = SimKeychainKey(strippedQuery[(__bridge id)kSecAttrService], strippedQuery[(__bridge id)kSecAttrAccount]);
        if (SimKeychainStore()[key]) {
            [SimKeychainStore() removeObjectForKey:key];
            SimKeychainPersist();
        }
        return errSecSuccess;
    }
#endif
    OSStatus status = ApolloRealSecItemDelete(strippedQuery);
    if (IsValetQuery(strippedQuery)) {
        ApolloInvalidateRecoverCache(); // a delete must not be masked by a stale recovery cache
        // A delete of the accounts item is a hard sign-out — trace it so an upstream wipe that
        // deletes (rather than empties) the blob is visible with a caller-side timestamp.
        ApolloKeychainTrace(@"DELETE", strippedQuery, status, nil);
        // Valet's own removeObject and Apollo's cleanup delete without kSecAttrSynchronizable,
        // which leaves a synced shadow behind to re-break the next sign-in. Also sweep synced
        // copies, and drop any container mirror entry so sign-out really signs out.
        NSDictionary *broadened = ApolloQueryByBroadeningSynchronizable(strippedQuery);
        if (broadened != strippedQuery) ApolloRealSecItemDelete(broadened);
        BOOL droppedMirror = ApolloMirrorRemove(strippedQuery[(__bridge id)kSecAttrService], strippedQuery[(__bridge id)kSecAttrAccount]);
        // On the -34018 cohort the item lived only in the container mirror, so the real delete
        // returns a failing status even though the delete succeeded from Valet's point of view.
        // Report success when the mirror held the key, so Valet.canAccessKeychain()'s canary (which
        // may exercise delete) isn't left gating the whole account load off on exactly those devices.
        if (droppedMirror && status != errSecSuccess) status = errSecSuccess;
    }
    return status;
}

// --- Device detection (for media chrome, Pixel Pals and Dynamic Island behaviour) ---
// Apollo's model mapper only recognizes devices through iPhone 14 Pro Max.
// Map newer models through ApolloDeviceIdentity.h (14 Pro = island, 14 = notch),
// preserving media chrome and Pixel Pals on regular phones. ApolloPixelPals.xm
// follows the real island's size and position.
static void *uname_orig;
static int uname_replacement(struct utsname *buf) {
    int ret = ((int (*)(struct utsname *))uname_orig)(buf);
    if (ret != 0) return ret;

    NSString *machine = @(buf->machine);
#if APOLLO_SIM_BUILD
    // The simulator's uname reports the host arch ("arm64"), so Apollo's
    // device mapper sees "unknown" and hides Pixel Pals. Substitute the
    // simulated device's identifier so the same classification applies.
    if (![machine hasPrefix:@"iPhone"]) {
        const char *simModel = getenv("SIMULATOR_MODEL_IDENTIFIER");
        if (simModel) machine = @(simModel);
    }
#endif

    // Classification only — uname is called from arbitrary threads before
    // UIKit is up. A live cutout is applied later per window.
    ApolloDeviceIdentityKind kind =
        ApolloDeviceIdentityKindForMachine(machine.UTF8String, false, false);
    const char *remap = ApolloDeviceIdentityModelForKind(kind);
    if (remap) {
        strlcpy(buf->machine, remap, sizeof(buf->machine));
        static dispatch_once_t logOnce;
        dispatch_once(&logOnce, ^{
            ApolloLog(@"[DeviceIdentity] %@ → %s", machine, remap);
        });
    }
#if APOLLO_SIM_BUILD
    else if (![@(buf->machine) isEqualToString:machine]) {
        strlcpy(buf->machine, machine.UTF8String, sizeof(buf->machine));
    }
#endif
    return ret;
}

// MARK: - API / Network

static NSString *const announcementUrl = @"apollogur.download/api/apollonouncement";

static NSArray *const blockedUrls = @[
    @"apollopushserver.xyz",
    @"apollonotifications.com",
    @"beta.apollonotifications.com",
    @"apolloreq.com",
    @"notify.bugsnag.com",
    @"sessions.bugsnag.com",
    @"api.mixpanel.com",
    @"api.statsig.com",
    @"statsigapi.net",
    @"telemetrydeck.com",
    @"apollogur.download/api/easter_sale",
    @"apollogur.download/api/html_codes",
    @"apollogur.download/api/refund_screen_config",
    @"apollogur.download/api/goodbye_wallpaper"
];

@interface ApolloSubredditSourceCacheEntry : NSObject
@property (nonatomic, copy) NSString *content;
@property (nonatomic, copy) NSArray<NSString *> *subreddits;
@end

@implementation ApolloSubredditSourceCacheEntry
@end

// Cache storing subreddit list source URLs -> parsed source data.
static NSCache<NSString *, ApolloSubredditSourceCacheEntry *> *subredditListCache;
// Last successful source bodies survive process restarts so Apollo's one-shot
// SearchViewController load never has to race the launch-time network refresh.
static NSMutableDictionary<NSString *, NSString *> *subredditListPersistentCache;
// Source URLs currently being refreshed. Access is confined to the serial
// source queue; the cache itself is NSCache and is safe to read from Apollo's
// request paths while NSURLSession completions populate it in the background.
static NSMutableSet<NSString *> *subredditListFetchesInFlight;
// Completion waiters for each in-flight source. A manual refresh can overlap
// the constructor prefetch; coalescing them guarantees every caller finishes.
static NSMutableDictionary<NSString *, NSMutableArray *> *subredditListFetchCompletions;
// Whether the active request bypasses URLCache, plus forced waiters that must
// receive a follow-up network request when they overlap a weaker prefetch.
static NSMutableDictionary<NSString *, NSNumber *> *subredditListFetchBypassesCache;
static NSMutableDictionary<NSString *, NSMutableArray *> *subredditListForcedFetchCompletions;

typedef void (^ApolloSubredditSourceRefreshCompletion)(NSString *content, NSError *error);

static const NSUInteger kApolloSubredditSourceMaximumBytes = 1024 * 1024;

static BOOL ApolloSubredditSourceLineIsValid(NSString *subreddit) {
    // Reddit community names are 3-21 ASCII letters, digits, or underscores
    // (a few grandfathered ones like r/de are 2). Source files sometimes
    // include dates, headings, or other prose; routing one of those lines as a
    // subreddit name opens a listing that never loads, so skip them.
    if (![subreddit isKindOfClass:[NSString class]] ||
        subreddit.length < 2 || subreddit.length > 21) return NO;
    static NSCharacterSet *invalidCharacters;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        invalidCharacters = [[NSCharacterSet characterSetWithCharactersInString:
            @"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_"] invertedSet];
    });
    return [subreddit rangeOfCharacterFromSet:invalidCharacters].location == NSNotFound;
}

static NSArray<NSString *> *ApolloSubredditListLines(NSString *content) {
    if (![content isKindOfClass:[NSString class]] || content.length == 0) return @[];
    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    NSCharacterSet *whitespace = [NSCharacterSet whitespaceAndNewlineCharacterSet];
    [content enumerateLinesUsingBlock:^(NSString *line, __unused BOOL *stop) {
        NSString *trimmed = [line stringByTrimmingCharactersInSet:whitespace];
        if (ApolloSubredditSourceLineIsValid(trimmed)) [lines addObject:trimmed];
    }];
    return lines;
}

static NSArray<NSString *> *ApolloConfiguredSubredditSources(void) {
    NSMutableArray<NSString *> *sources = [NSMutableArray arrayWithCapacity:3];
    for (id candidate in @[sRandNsfwSubredditsSource ?: @"",
                           sRandomSubredditsSource ?: @"",
                           sTrendingSubredditsSource ?: @""]) {
        if ([candidate isKindOfClass:[NSString class]] &&
            [candidate length] > 0 && ![sources containsObject:candidate]) {
            [sources addObject:candidate];
        }
    }
    return sources;
}

static NSString *ApolloSubredditSourceCachePath(void) {
    NSString *caches =
        NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES).firstObject;
    if (caches.length == 0) {
        caches = [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Caches"];
    }
    return [caches stringByAppendingPathComponent:@"ApolloRebornSubredditSources.plist"];
}

// Called only on ApolloSubredditSourceQueue().
static void ApolloPersistSubredditSource(NSString *key, NSString *content) {
    if (key.length == 0 || content.length == 0 ||
        ![ApolloConfiguredSubredditSources() containsObject:key]) return;
    subredditListPersistentCache[key] = content;
    if (![subredditListPersistentCache writeToFile:ApolloSubredditSourceCachePath()
                                        atomically:YES]) {
        ApolloLog(@"[RandomSources] Failed to persist %@", key);
    }
}

static dispatch_queue_t ApolloSubredditSourceQueue(void) {
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        queue = dispatch_queue_create_with_target(
            "com.apolloreborn.subreddit-sources",
            DISPATCH_QUEUE_SERIAL_WITH_AUTORELEASE_POOL,
            dispatch_get_global_queue(QOS_CLASS_UTILITY, 0));
    });
    return queue;
}

static NSError *ApolloSubredditSourceError(NSInteger code, NSString *description) {
    return [NSError errorWithDomain:@"com.apolloreborn.subreddit-sources"
                               code:code
                           userInfo:@{NSLocalizedDescriptionKey:
                                          description.length > 0
                                              ? description
                                              : @"The subreddit source could not be loaded."}];
}

// Warm a remote subreddit-list source without ever waiting for it. Callers use
// the last cached value (or their local/native fallback) immediately. The
// in-flight coordinator prevents duplicate downloads and retains completion
// waiters so a pull-to-refresh overlapping launch prefetch cannot hang.
// URL/session/request construction also happens on the utility queue: merely
// creating NSURLSession.sharedSession can initialize CFNetwork.
static void ApolloRefreshSubredditListSourceAsync(
    NSString *source,
    BOOL forceRefresh,
    NSURLRequestCachePolicy cachePolicy,
    ApolloSubredditSourceRefreshCompletion completion
) {
    NSString *capturedSource = [source copy];
    dispatch_async(ApolloSubredditSourceQueue(), ^{
        if (capturedSource.length == 0) {
            if (completion) {
                completion(nil, ApolloSubredditSourceError(
                    NSURLErrorBadURL, @"The subreddit source URL is empty."));
            }
            return;
        }

        NSURL *url = [NSURL URLWithString:capturedSource];
        NSString *key = url.absoluteString;
        NSString *scheme = url.scheme.lowercaseString;
        if (!url || key.length == 0 || url.host.length == 0 ||
            (![scheme isEqualToString:@"http"] && ![scheme isEqualToString:@"https"])) {
            if (completion) {
                completion(nil, ApolloSubredditSourceError(
                    NSURLErrorBadURL, @"The subreddit source URL is invalid."));
            }
            return;
        }

        ApolloSubredditSourceCacheEntry *cached = [subredditListCache objectForKey:key];
        if (!forceRefresh && cached.content.length > 0) {
            if (completion) completion(cached.content, nil);
            return;
        }

        if ([subredditListFetchesInFlight containsObject:key]) {
            if (completion) {
                BOOL activeBypassesCache =
                    [subredditListFetchBypassesCache[key] boolValue];
                if (forceRefresh && !activeBypassesCache) {
                    NSMutableArray *forcedWaiters =
                        subredditListForcedFetchCompletions[key];
                    if (!forcedWaiters) {
                        forcedWaiters = [NSMutableArray array];
                        subredditListForcedFetchCompletions[key] = forcedWaiters;
                    }
                    [forcedWaiters addObject:[completion copy]];
                } else {
                    [subredditListFetchCompletions[key] addObject:[completion copy]];
                }
            }
            return;
        }
        [subredditListFetchesInFlight addObject:key];
        subredditListFetchBypassesCache[key] =
            @(cachePolicy == NSURLRequestReloadIgnoringLocalCacheData);
        NSMutableArray *waiters = [NSMutableArray array];
        if (completion) [waiters addObject:[completion copy]];
        subredditListFetchCompletions[key] = waiters;

        NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url
                                                               cachePolicy:cachePolicy
                                                           timeoutInterval:8.0];
        ApolloStartBoundedDataRequest(
            request,
            kApolloSubredditSourceMaximumBytes,
            nil,
            ApolloSubredditSourceQueue(),
            ^(NSData *data, NSHTTPURLResponse *http, NSError *error) {
            NSString *content = data.length > 0
                ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding]
                : nil;
            NSArray<NSString *> *subreddits = !error
                ? ApolloSubredditListLines(content)
                : @[];
            NSError *resultError = error;
            if (!error && subreddits.count > 0) {
                ApolloSubredditSourceCacheEntry *entry = [ApolloSubredditSourceCacheEntry new];
                entry.content = content;
                entry.subreddits = subreddits;
                [subredditListCache setObject:entry forKey:key];
                ApolloPersistSubredditSource(key, content);
                ApolloLog(@"[RandomSources] Refreshed %@ (%lu valid entries)",
                          key, (unsigned long)subreddits.count);
            } else {
                if (!resultError) {
                    resultError = ApolloSubredditSourceError(
                        NSURLErrorBadServerResponse,
                        @"The source returned no valid subreddit entries.");
                }
                ApolloLogError(@"[RandomSources] Refresh failed for %@: HTTP %ld bytes=%lu error=%@",
                          key, (long)http.statusCode, (unsigned long)data.length,
                          resultError.localizedDescription ?: @"invalid/empty response");
            }

            NSArray *completions = [subredditListFetchCompletions[key] copy] ?: @[];
            NSArray *forcedCompletions =
                [subredditListForcedFetchCompletions[key] copy] ?: @[];
            [subredditListFetchCompletions removeObjectForKey:key];
            [subredditListForcedFetchCompletions removeObjectForKey:key];
            [subredditListFetchBypassesCache removeObjectForKey:key];
            [subredditListFetchesInFlight removeObject:key];
            for (ApolloSubredditSourceRefreshCompletion waiter in completions) {
                waiter(resultError ? nil : content, resultError);
            }

            if (forcedCompletions.count > 0) {
                ApolloRefreshSubredditListSourceAsync(
                    key,
                    YES,
                    NSURLRequestReloadIgnoringLocalCacheData,
                    ^(NSString *forcedContent, NSError *forcedError) {
                        for (ApolloSubredditSourceRefreshCompletion waiter
                                in forcedCompletions) {
                            waiter(forcedContent, forcedError);
                        }
                    });
            }
        });
    });
}

// Disk parsing, cache pruning, and any corrective write
// all stay off the launch thread. Until this utility-queue seed completes, the
// bundle/request hooks consult NSCache only and immediately use their bundled
// or native fallback; they never reach through to the plist synchronously.
static void ApolloSeedSubredditSourceMemoryCacheAsync(void) {
    NSArray<NSString *> *configuredSources = [ApolloConfiguredSubredditSources() copy];
    dispatch_async(ApolloSubredditSourceQueue(), ^{
        NSDictionary *loaded =
            [NSDictionary dictionaryWithContentsOfFile:ApolloSubredditSourceCachePath()];
        NSDictionary *disk = [loaded isKindOfClass:[NSDictionary class]] ? loaded : @{};
        NSMutableDictionary<NSString *, NSString *> *pruned = [NSMutableDictionary dictionary];
        for (NSString *source in configuredSources) {
            NSString *content = [disk[source] isKindOfClass:[NSString class]]
                ? disk[source]
                : nil;
            if ([content lengthOfBytesUsingEncoding:NSUTF8StringEncoding] >
                kApolloSubredditSourceMaximumBytes) continue;
            NSArray<NSString *> *subreddits = ApolloSubredditListLines(content);
            if (subreddits.count == 0) continue;
            pruned[source] = content;
            ApolloSubredditSourceCacheEntry *entry = [ApolloSubredditSourceCacheEntry new];
            entry.content = content;
            entry.subreddits = subreddits;
            [subredditListCache setObject:entry forKey:source];
        }
        subredditListPersistentCache = pruned;
        if (![pruned isEqualToDictionary:disk] &&
            ![pruned writeToFile:ApolloSubredditSourceCachePath() atomically:YES]) {
            ApolloLog(@"[RandomSources] Failed to prune persisted source cache");
        }
        ApolloLog(@"[RandomSources] Loaded %lu persisted source(s) off launch thread",
                  (unsigned long)pruned.count);

        // Queue refreshes after seeding so a request hook that fires during a
        // cold launch can use the newly loaded cache before network work starts.
        for (NSString *source in configuredSources) {
            ApolloRefreshSubredditListSourceAsync(
                source,
                YES,
                NSURLRequestUseProtocolCachePolicy,
                nil);
        }
    });
}

static NSArray<NSString *> *ApolloSampleTrendingSubreddits(
    NSArray<NSString *> *subreddits,
    NSString *limit
) {
    if (subreddits.count == 0) return @[];
    if (limit.length == 0) return [subreddits copy];

    NSInteger requestedCount = MAX(0, limit.integerValue);
    if ((NSUInteger)requestedCount >= subreddits.count) return [subreddits copy];

    NSMutableArray<NSString *> *pool = [subreddits mutableCopy];
    NSMutableArray<NSString *> *result =
        [NSMutableArray arrayWithCapacity:(NSUInteger)requestedCount];
    for (NSInteger i = 0; i < requestedCount; i++) {
        NSUInteger randomIndex = arc4random_uniform((uint32_t)pool.count);
        [result addObject:pool[randomIndex]];
        [pool removeObjectAtIndex:randomIndex];
    }
    return result;
}

static NSArray<NSString *> *ApolloTrendingFallbackSubreddits(
    NSDictionary *fallbackDict,
    NSString *limit
) {
    NSArray *fallbackKeys = fallbackDict.allKeys;
    if (fallbackKeys.count == 0) return @[];

    if (limit.length == 0) {
        NSString *key = fallbackKeys[arc4random_uniform((uint32_t)fallbackKeys.count)];
        NSArray *subreddits = fallbackDict[key];
        return [subreddits isKindOfClass:[NSArray class]] ? subreddits : @[];
    }

    NSMutableOrderedSet<NSString *> *uniqueSubreddits = [NSMutableOrderedSet orderedSet];
    for (id value in fallbackDict.allValues) {
        if (![value isKindOfClass:[NSArray class]]) continue;
        for (id subreddit in (NSArray *)value) {
            if ([subreddit isKindOfClass:[NSString class]] &&
                [(NSString *)subreddit length] > 0) {
                [uniqueSubreddits addObject:subreddit];
            }
        }
    }
    return ApolloSampleTrendingSubreddits(uniqueSubreddits.array, limit);
}

void ApolloRefreshTrendingSubreddits(
    ApolloTrendingSubredditsRefreshCompletion completion
) {
    NSString *source = [sTrendingSubredditsSource copy];
    NSString *limit = [sTrendingSubredditsLimit copy];
    ApolloRefreshSubredditListSourceAsync(
        source,
        YES,
        NSURLRequestReloadIgnoringLocalCacheData,
        ^(NSString *content, NSError *error) {
            NSString *key = [NSURL URLWithString:source].absoluteString;
            ApolloSubredditSourceCacheEntry *entry = key.length > 0
                ? [subredditListCache objectForKey:key]
                : nil;
            NSArray<NSString *> *subreddits = entry.subreddits;
            if (!error && subreddits.count == 0) {
                subreddits = ApolloSubredditListLines(content);
            }
            NSArray<NSString *> *sample = error
                ? nil
                : ApolloSampleTrendingSubreddits(subreddits, limit);
            dispatch_async(dispatch_get_main_queue(), ^{
                if (completion) completion(sample, error);
            });
        });
}

void ApolloPrepareRandomNSFWSubredditSource(
    ApolloSubredditSourcePreparationCompletion completion
) {
    NSString *source = [sRandNsfwSubredditsSource copy];
    ApolloRefreshSubredditListSourceAsync(
        source,
        NO,
        NSURLRequestUseProtocolCachePolicy,
        ^(__unused NSString *content, NSError *error) {
            dispatch_async(dispatch_get_main_queue(), ^{
                if (completion) completion(error);
            });
        });
}
// Replace Reddit API client ID. Resolved per credential (see
// ApolloAccountCredentials.{h,m}): a credential created by an interactive
// sign-in (Add Account) keeps the default key it started with, every other one
// follows the active account's stored override, else the global default —
// instead of unconditionally forcing the single global client id/redirect URI
// onto every account, which broke a second account's login/refresh under a
// different key.
%hook RDKOAuthCredential

// Fall back to %orig (the credential's REAL stored value) when nothing is
// actually configured for this account. Unconditionally forcing
// ApolloEffectiveRedditClientId() here used to silently clobber that real
// value with an empty string whenever sRedditClientId was unset (it has no
// hardcoded fallback constant, unlike the redirect URI below), breaking token
// refresh for exactly that account with a blank, unmatchable client_id.
- (NSString *)clientIdentifier {
    NSString *effective = ApolloRedditClientIdForCredential(self);
    return effective.length > 0 ? effective : %orig;
}

- (NSURL *)redirectURI {
    NSString *effective = ApolloRedirectURIForCredential(self);
    return effective.length > 0 ? [NSURL URLWithString:effective] : %orig;
}

%end

// RDKClient always authenticates Reddit's token endpoint (api/v1/access_token —
// used for both the authorization_code exchange and refresh_token grants) via HTTP
// Basic Auth with an empty password (-[RDKClient setAuthorizationCredential:],
// -[RDKClient refreshAccessTokenWithCompletion:completion:], and
// -[RDKClient retrieveAccessTokenForApplicationOnlyWithCompletion:] all call
// setAuthorizationHeaderFieldWithUsername:password:@"" directly on the request
// serializer). That's correct for Reddit "installed app"/public OAuth clients, but
// "Web app" (confidential) clients require the real client_secret as the password —
// Reddit 401s every token request otherwise. Hooking at this single low-level call
// site (rather than each RDKClient method) catches all of them uniformly and leaves
// the separate "bearer <token>" Authorization header (used for every other Reddit
// API call once signed in) completely untouched, since that's set via
// setValue:forHTTPHeaderField: instead.
//
// The secret is resolved by reverse-lookup on the client_id presented as
// `username` (ApolloSecretForClientId — checks every stored per-account entry,
// then the global default), NOT by "whichever account is active right now".
// This matters because token *refresh* for a backgrounded/non-active account's
// session can still land here, and it must authenticate with THAT account's
// secret, not the foregrounded account's.
%hook AFHTTPRequestSerializer

- (void)setAuthorizationHeaderFieldWithUsername:(NSString *)username password:(NSString *)password {
    if (password.length == 0) {
        NSString *secret = ApolloSecretForClientId(username);
        if (secret.length > 0) {
            %orig(username, secret);
            return;
        }
    }
    %orig;
}

%end

static const char kARScheme     = '\0';
// A session that is not Apollo's Reddit sign-in (Anime Lookup's tracker sign-in).
static const char kARForeignSession = '\0';
static const char kARAuthURL    = '\0';
static const char kARCompletion = '\0';
// On a sign-in session: the completion Apollo passed in, before our wrapper.
// A sign-in reopened from Apollo's "Sign in With Apple or Google" alert is
// started with it, so it gets wrapped like any other.
static const char kAROriginalCompletion = '\0';
// On a sign-in session: @YES when -start showed it in the WKWebView sheet
// rather than the system sheet.
static const char kARUsedWebAuthSheet = '\0';
// On an SFSafariViewController Apollo built for a Reddit authorize page that
// the sheet will stand in for (see the SFSafariViewController hook below):
// the authorize URL it was given, and @YES when the sheet should open by
// offering its other sign-in routes.
static const char kARSafariFallbackURL = '\0';
static const char kARSafariFallbackOffersAlternatives = '\0';
// On that SFSafariViewController once swapped: the sheet shown in its place
// (weak), so alerts Apollo presents from the page reach the screen.
static const char kARSafariFallbackSheet = '\0';

// The last Reddit sign-in session. AccountManager keeps it in
// `authenticationSession` until the next sign-in replaces it, so this stays
// set for as long as Apollo's Safari pages can still follow that sign-in.
static __weak ASWebAuthenticationSession *sLastRedditWebAuthSession = nil;

// A sign-in the tweak started itself from that alert's Try Again (see
// ApolloReopenRedditSignIn). Apollo's AccountManager keeps only the session it
// made, so this keeps the new one alive until the next one replaces it.
static ASWebAuthenticationSession *sReopenedRedditWebAuthSession = nil;

// An authorize page left in Apollo's own SFSafariViewController whose redirect
// Apollo wouldn't act on, and that redirect URI. Apollo's URL handler (the
// one scene:openURLContexts: logs from) only signs in for the host
// "reddit-oauth" and ignores every other URL, so a registered dystopia://response
// or redreader://rr_oauth_redir redirect opened Apollo and then did nothing,
// leaving the Safari page up. The SceneDelegate hook below hands such a
// redirect to the sign-in instead. Cleared by any new sign-in session.
static __weak SFSafariViewController *sRelayedSafariSignInPage = nil;
static NSString *sRelayedSafariSignInRedirectURI = nil;

// Whether a sign-in sheet or alert can be presented from `window`: it needs a
// root view controller to present from, and the window has to be on screen.
static BOOL ApolloWebAuthWindowCanPresent(UIWindow *window) {
    return window != nil && !window.hidden && window.rootViewController != nil;
}

// The window the tweak's own sign-in UI is presented from. Apollo's
// presentationContextProvider is set before start is called and is asked first.
// It answers with a brand-new UIWindow (hidden, no root view controller) when
// the screen that started the sign-in is not on a window, which is what
// ApolloStartAPIKeySignIn produces when the Setup Assistant drives the Profile
// tab. Presenting from that window's nil root is a silent no-op: no sheet, no
// error. So an anchor that cannot present is replaced by the key window, then
// by any window that can.
static UIWindow *ApolloWebAuthPresentationWindow(ASWebAuthenticationSession *session) {
    UIWindow *anchor = [[session presentationContextProvider] presentationAnchorForWebAuthenticationSession:session];
    if (ApolloWebAuthWindowCanPresent(anchor)) return anchor;

    ApolloLog(@"[WebAuth] provider anchor cannot present (hidden=%d root=%@); looking for a visible window",
              anchor ? anchor.hidden : -1, anchor.rootViewController);
    UIWindow *key = ApolloKeyWindow();
    if (ApolloWebAuthWindowCanPresent(key)) return key;
    for (UIWindow *candidate in ApolloAllWindows()) {
        if (ApolloWebAuthWindowCanPresent(candidate)) return candidate;
    }
    ApolloLog(@"[WebAuth] no window can present the sign-in UI");
    return nil;
}

// The redirect URI the WKWebView sheet intercepts. Prefer the full redirect_uri
// from the auth URL (set by our RDKOAuthCredential hook) so the sheet matches
// the *entire* callback URL (scheme, host and path) rather than just the
// scheme. This is required for http/https redirect URIs (Reddit "Web app" API
// clients), where every Reddit page navigation shares the same scheme and
// scheme-only matching would fire on the wrong navigation. Falls back to
// callbackURLScheme (as a bare "scheme://") if redirect_uri is missing.
static NSString *ApolloWebAuthInterceptRedirectURI(NSURL *authURL, NSString *callbackScheme) {
    NSString *redirectURI = callbackScheme.length ? [callbackScheme stringByAppendingString:@"://"] : nil;
    for (NSURLQueryItem *item in [NSURLComponents componentsWithURL:authURL resolvingAgainstBaseURL:NO].queryItems) {
        if ([item.name isEqualToString:@"redirect_uri"]) {
            if (item.value.length) redirectURI = item.value;
            break;
        }
    }
    return redirectURI;
}

// Shows the WKWebView sign-in sheet over whatever `presenter` is showing.
// `offerAlternatives`: the sheet stands in for Apollo's "Issue Signing In"
// Safari page, so it opens by offering its other sign-in routes.
static UIViewController *ApolloPresentWebAuthSheet(UIViewController *presenter, NSURL *authURL, NSString *redirectURI,
                                                   BOOL offerAlternatives, void (^completion)(NSURL *, NSError *)) {
    ApolloLog(@"[WebAuth] using WKWebView, intercepting redirectURI=%@", redirectURI);
    ApolloWebAuthViewController *authVC = [[ApolloWebAuthViewController alloc]
        initWithURL:authURL redirectURI:redirectURI completionHandler:completion];
    authVC.offersSignInAlternatives = offerAlternatives;
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:authVC];
    nav.modalPresentationStyle = UIModalPresentationFormSheet;

    UIViewController *top = presenter;
    while (top.presentedViewController) top = top.presentedViewController;
    [top presentViewController:nav animated:YES completion:nil];
    return nav;
}

// Every interactive Reddit sign-in (the signed-out splash, Add Account, Setup)
// runs through AccountManager's one ASWebAuthenticationSession (FUN_10082edc4),
// right after -authenticateWithClientIdentifier:redirectURI: picked its key.
// Other hosts (an Imgur sign-in) never match.
static BOOL ApolloIsRedditAuthorizeURL(NSURL *url) {
    NSString *host = url.host.lowercaseString;
    if (!([host isEqualToString:@"reddit.com"] || [host hasSuffix:@".reddit.com"])) return NO;
    return [url.path hasPrefix:@"/api/v1/authorize"];
}

// The lowercased scheme of a Reddit authorize URL's redirect_uri, when it's a
// custom scheme the system sign-in session can watch for. nil for http/https
// redirects ("Web app" API keys), which the session could only catch through
// Associated Domains, and for anything that isn't a Reddit authorize URL.
static NSString *ApolloWebAuthCustomRedirectScheme(NSURL *authURL) {
    if (!ApolloIsRedditAuthorizeURL(authURL)) return nil;
    for (NSURLQueryItem *item in [NSURLComponents componentsWithURL:authURL resolvingAgainstBaseURL:NO].queryItems) {
        if (![item.name isEqualToString:@"redirect_uri"]) continue;
        NSString *scheme = [NSURL URLWithString:item.value ?: @""].scheme.lowercaseString;
        if (!scheme.length || [scheme isEqualToString:@"http"] || [scheme isEqualToString:@"https"]) return nil;
        return scheme;
    }
    return nil;
}

// Whether this app's CFBundleURLTypes lists `scheme`, so iOS would open
// Apollo for a redirect that uses it. Only read when Apollo builds a Safari
// sign-in page.
static BOOL ApolloAppRegistersURLScheme(NSString *scheme) {
    if (!scheme.length) return NO;
    for (NSDictionary *urlType in [[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleURLTypes"]) {
        if (![urlType isKindOfClass:[NSDictionary class]]) continue;
        for (NSString *registered in urlType[@"CFBundleURLSchemes"]) {
            if ([registered isKindOfClass:[NSString class]] &&
                [registered caseInsensitiveCompare:scheme] == NSOrderedSame) return YES;
        }
    }
    return NO;
}

// Whether Apollo's own SFSafariViewController can finish this authorize page:
// Safari can't be intercepted, so it needs iOS to open Apollo with the
// redirect, which takes a custom scheme registered in CFBundleURLTypes (the
// release IPAs register apollo, dystopia and redreader). It also needs iOS
// 16: on iOS 15.3.1 and earlier Reddit's login page doesn't load, and on iOS
// 15 Reddit's new consent page doesn't work, which only the WKWebView sheet
// gets around by switching that step to Old Reddit's.
static BOOL ApolloSafariSignInPageCanFinish(NSURL *authURL) {
    if (@available(iOS 16, *)) {
        return ApolloAppRegistersURLScheme(ApolloWebAuthCustomRedirectScheme(authURL));
    }
    return NO;
}

// Whether Apollo's own URL handler signs in with this redirect: it checks
// only for the host "reddit-oauth" (the default apollo://reddit-oauth).
static BOOL ApolloHandlesSignInRedirectItself(NSString *redirectURI) {
    NSString *host = [NSURL URLWithString:redirectURI ?: @""].host;
    return host && [host caseInsensitiveCompare:@"reddit-oauth"] == NSOrderedSame;
}

// Whether `url` is a callback to `redirectURI`: same scheme and host (case
// doesn't matter) and the same path, ignoring a trailing slash. The query
// (code, state) is the callback's own.
static BOOL ApolloURLIsCallbackForRedirectURI(NSURL *url, NSString *redirectURI) {
    NSURL *redirect = redirectURI.length ? [NSURL URLWithString:redirectURI] : nil;
    if (!url.scheme || !redirect.scheme) return NO;
    if ([url.scheme caseInsensitiveCompare:redirect.scheme] != NSOrderedSame) return NO;
    NSString *host = url.host ?: @"", *redirectHost = redirect.host ?: @"";
    if ([host caseInsensitiveCompare:redirectHost] != NSOrderedSame) return NO;
    NSCharacterSet *slash = [NSCharacterSet characterSetWithCharactersInString:@"/"];
    return [[url.path ?: @"" stringByTrimmingCharactersInSet:slash]
               isEqualToString:[redirect.path ?: @"" stringByTrimmingCharactersInSet:slash]];
}

static void ApolloExplainMissingRedditAPIKey(UIWindow *window) {
    UIViewController *top = window.rootViewController;
    while (top.presentedViewController) top = top.presentedViewController;
    if (!top) {
        ApolloLog(@"[WebAuth] No view controller to explain the missing API key from");
        return;
    }
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"Reddit API Key Required"
                                                                   message:@"No Reddit API key is set yet. Add yours in Accounts & API Keys, or sign in without an API key."
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"Not Now" style:UIAlertActionStyleCancel handler:nil]];
    UIAlertAction *addKey = [UIAlertAction actionWithTitle:@"Add API Key"
                                                     style:UIAlertActionStyleDefault
                                                   handler:^(__unused UIAlertAction *action) {
        ApolloLog(@"[WebAuth] Opening Accounts & API Keys to add the missing API key");
        ApolloSettingsRouteOpen(@"accounts-api-keys");
    }];
    [alert addAction:addKey];
    alert.preferredAction = addKey;
    [top presentViewController:alert animated:YES completion:nil];
}

// Reddit sign-ins whose redirect URI is http/https ("Web app" API keys) use a
// WKWebView sheet instead of ASWebAuthenticationSession, which could only
// catch those redirects through Associated Domains. WKNavigationDelegate sees
// every navigation before iOS URL routing, so the sheet can catch the
// callback itself. Custom-scheme redirects stay in the system session, which
// watches for the redirect's own scheme.
%hook ASWebAuthenticationSession

- (instancetype)initWithURL:(NSURL *)URL
        callbackURLScheme:(NSString *)callbackURLScheme
        completionHandler:(void (^)(NSURL *, NSError *))completionHandler {
    // Anime Lookup's AniList / MyAnimeList sign-in is not a Reddit sign-in:
    // nothing below (the Reddit OAuth bookkeeping, the WKWebView sheet, the
    // missing-API-key alert) applies to it. -start sees no associated URL or
    // completion on such a session and goes straight to the system sheet.
    if (ApolloAnimeTrackerOwnsAuthURL(URL)) {
        id session = %orig;
        objc_setAssociatedObject(session ?: self, &kARForeignSession, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return session;
    }
    sRelayedSafariSignInPage = nil;
    sRelayedSafariSignInRedirectURI = nil;

    // Wrap the completion so BOTH sign-in flows (native ASWebAuthenticationSession
    // and our WKWebView replacement, which reads the associated handler) report
    // the outcome of the interactive OAuth sign-in: a callback URL carrying
    // ?code= arms the stale-web-session cleanup consumed by the RDKClient
    // user-install hook (ApolloUserAvatars.xm); a cancel/failure disarms it.
    void (^original)(NSURL *, NSError *) = [completionHandler copy];
    void (^wrapped)(NSURL *, NSError *) = ^(NSURL *callbackURL, NSError *error) {
        BOOL gotAuthCode = NO;
        if (callbackURL && !error) {
            for (NSURLQueryItem *item in [NSURLComponents componentsWithURL:callbackURL resolvingAgainstBaseURL:NO].queryItems) {
                if ([item.name isEqualToString:@"code"] && item.value.length > 0) { gotAuthCode = YES; break; }
            }
        }
        if (error) ApolloLog(@"[WebAuth] Sign-in session ended with %@ %ld", error.domain, (long)error.code);
        if (gotAuthCode) ApolloNoteInteractiveOAuthSignIn();
        else ApolloCancelInteractiveOAuthSignIn();
        if (original) original(callbackURL, error);
    };

    // Apollo always passes "apollo" here (the small string built at 0x10082f304),
    // so the session only catches apollo:// redirects. Any other redirect
    // scheme the person set fell through to normal URL opening: it worked only
    // when that scheme was registered (iOS then opened Apollo), and otherwise
    // the sheet's Safari said the address was invalid. Watching for the
    // redirect URI's own scheme lets the session catch the callback itself,
    // and it does so whether or not the scheme is registered.
    NSString *sessionScheme = callbackURLScheme;
    NSString *redirectScheme = ApolloWebAuthCustomRedirectScheme(URL);
    if (redirectScheme && ![redirectScheme isEqualToString:callbackURLScheme.lowercaseString]) {
        ApolloLog(@"[WebAuth] Session will watch for the redirect URI's scheme \"%@\" instead of \"%@\"",
                  redirectScheme, callbackURLScheme);
        sessionScheme = redirectScheme;
    }

    id result = %orig(URL, sessionScheme, wrapped);
    id target = result ?: self;
    objc_setAssociatedObject(target, &kARScheme,     sessionScheme,     OBJC_ASSOCIATION_COPY);
    objc_setAssociatedObject(target, &kARAuthURL,    URL,               OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(target, &kARCompletion, wrapped,           OBJC_ASSOCIATION_COPY);
    objc_setAssociatedObject(target, &kAROriginalCompletion, original,  OBJC_ASSOCIATION_COPY);
    return result;
}

- (BOOL)start {
    if (objc_getAssociatedObject(self, &kARForeignSession)) return %orig;   // not a Reddit sign-in
    NSURL *authURL = objc_getAssociatedObject(self, &kARAuthURL);
    void (^completion)(NSURL *, NSError *) = objc_getAssociatedObject(self, &kARCompletion);

    // Checked before either sign-in UI. With no API key in Settings and none on
    // the active account (a fresh install, or a keyless account adding an
    // API-key one) the sign-in can't succeed, and Reddit only says so after the
    // person has logged in ("Invalid or missing client_id parameter"). So say
    // what's missing instead of opening Reddit.
    // The completion is deliberately never called. A cancel would make
    // AccountManager (FUN_10082f4d8, code 1 -> FUN_100831ebc) put its "Why did
    // you cancel?" survey up under this alert, and any other error shows its
    // own failure alert. Nothing is left waiting on it: the next sign-in
    // (FUN_10082edc4) reassigns trigger, stage, completion handler,
    // newAccount and this session, and `stage` is otherwise only read by the
    // SFSafariViewController flow. Nothing was armed either:
    // ApolloNoteInteractiveOAuthSignIn arms only on a callback with a code.
    // Async so the alert goes up after Apollo's sign-in call has returned.
    if (completion && ApolloIsRedditAuthorizeURL(authURL) && !ApolloAccountCredentialsNewSignInHasAPIKey()) {
        ApolloLog(@"[WebAuth] Reddit sign-in has no API key; explaining instead of opening Reddit");
        UIWindow *window = ApolloWebAuthPresentationWindow(self);
        dispatch_async(dispatch_get_main_queue(), ^{
            ApolloExplainMissingRedditAPIKey(window);
        });
        return YES;
    }

    NSString *callbackScheme = objc_getAssociatedObject(self, &kARScheme);

    if (!authURL || !completion) {
        ApolloLog(@"[WebAuth] missing authURL or completion — falling back to %%orig");
        return %orig;
    }

    // Remembered so Apollo's Safari pages that follow this sign-in can be
    // shown in the sheet when they can't finish (see the
    // SFSafariViewController hook below).
    if (ApolloIsRedditAuthorizeURL(authURL)) sLastRedditWebAuthSession = self;

    // A custom-scheme redirect is caught by the system session itself now that
    // it watches for that scheme (see -initWithURL:… above), so keep the system
    // sheet: it runs in Safari, where passkeys and the native Sign in with
    // Apple sheet work. The WKWebView sheet can't offer either, so it's kept
    // for http/https redirects, which the system session can't catch.
    // iOS 15 and earlier keep the WKWebView sheet. On iOS 15 Reddit's new
    // consent page doesn't work, and only that sheet switches the consent step
    // to Old Reddit's; on iOS 15.3.1 and earlier Reddit's login page doesn't
    // load in either sheet (both use the system WebKit), and only that sheet
    // goes straight to Manual Sign-In. Passkeys need iOS 16 anyway.
    if (@available(iOS 16, *)) {
        if (ApolloWebAuthCustomRedirectScheme(authURL)) {
            ApolloLog(@"[WebAuth] Custom-scheme redirect; using the system sign-in sheet");
            return %orig;
        }
    }

    // start is already on the main queue.
    UIWindow *window = ApolloWebAuthPresentationWindow(self);
    ApolloLog(@"[WebAuth] presenting from window=%@", window);
    objc_setAssociatedObject(self, &kARUsedWebAuthSheet, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    ApolloPresentWebAuthSheet(window.rootViewController,
                              authURL,
                              ApolloWebAuthInterceptRedirectURI(authURL, callbackScheme),
                              NO,
                              completion);
    return YES;
}

%end

// Apollo's sign-in has a fallback that opens the same authorize URL in an
// SFSafariViewController (built at 0x10082fdec, presented from
// AccountManager's `trigger`). Apollo takes it in two cases: the sign-in
// session finishes with any error other than ASWebAuthenticationSession's
// canceledLogin (the completion handler at 0x10082f4d8), or the person cancels
// and picks "Issue Signing In" in the "Why did you cancel?" sheet. (That
// sheet's Apple/Google route reaches Apollo's other Safari authorize page,
// "Finish Sign In" at 0x100832de0, which the tweak no longer leads to: see the
// UIViewController hook below.) The page can only finish when iOS opens the
// redirect URI in Apollo, which needs a custom scheme registered in
// CFBundleURLTypes. With an unregistered scheme Safari says the address is
// invalid, another app that registers it gets the code, and an http/https
// redirect just loads that website. So the page is left alone when it can
// finish, and otherwise swapped for the WKWebView sheet.
//
// SFSafariViewController loads pages in another process, so its navigations
// can't be intercepted the way the WKWebView sheet's are. Instead, the page is
// tagged when Apollo builds it and swapped for the sheet when Apollo presents
// it. The sheet reports back through the completion the sign-in session was
// created with, so a callback URL lands where Apollo's own Safari flow would
// send it (0x10082f4d8 with a URL and no error → the
// completeAuthenticationProcessWithURL step at 0x1008304f4). The sheet opens
// by offering Manual Sign-In next to a retry only when the person just closed
// that same sheet; after the system sheet it's a different page, so it just
// opens.
//
// The same initializer also keeps Apollo's own browser from crashing on a link
// Safari can't show: see ApolloSafariPageURL below.

// The original link of a Safari page built for a URL Safari can't show.
static char kARSafariUnsupportedURL;

static BOOL ApolloIsWebScheme(NSString *scheme) {
    return [scheme caseInsensitiveCompare:@"http"] == NSOrderedSame ||
           [scheme caseInsensitiveCompare:@"https"] == NSOrderedSame;
}

// SFSafariViewController throws NSInvalidArgumentException for any scheme but
// http(s), and Apollo's link menu hands it a comment's link unchecked (#1979).
// Returns the web address the link stands for: itself when it already is one,
// a completed one for a link written without a scheme ("example.com/page",
// "//example.com", "/r/apolloapp"), or the https page behind an app:// link
// to a website. nil when there is no web page to show
// (mailto:, app links, a bare "#anchor").
static NSURL *ApolloSafariPageURL(NSURL *url) {
    if (![url isKindOfClass:[NSURL class]]) return nil;
    if (url.scheme.length > 0) return ApolloIsWebScheme(url.scheme) ? url : ApolloWebURLFromAppSchemeURL(url);

    NSString *link = url.absoluteString;
    if ([link hasPrefix:@"//"]) return [NSURL URLWithString:[@"https:" stringByAppendingString:link]];
    if ([link hasPrefix:@"/"]) return [NSURL URLWithString:[@"https://www.reddit.com" stringByAppendingString:link]];
    NSRange hostEnd = [link rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"/?#"]];
    NSString *host = hostEnd.location == NSNotFound ? link : [link substringToIndex:hostEnd.location];
    if (![host containsString:@"."]) return nil;
    return [NSURL URLWithString:[@"https://" stringByAppendingString:link]];
}

%hook SFSafariViewController

- (instancetype)initWithURL:(NSURL *)URL configuration:(SFSafariViewControllerConfiguration *)configuration {
    NSURL *pageURL = ApolloSafariPageURL(URL);
    if (!pageURL) {
        // Apollo's Swift code expects a page back, never nil. Build one that is
        // never shown; presentViewController: below hands the link to iOS.
        // Only the scheme is logged: a mailto:/tel: URL is an address or number.
        ApolloLog(@"[Browser] Safari can't show this link (scheme \"%@\")", URL.scheme ?: @"");
        id unshown = %orig([NSURL URLWithString:@"https://www.reddit.com/"], configuration);
        if (unshown) {
            objc_setAssociatedObject(unshown, &kARSafariUnsupportedURL, URL ?: (id)[NSNull null],
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        return unshown;
    }
    if (pageURL != URL) ApolloLog(@"[Browser] Turned the link into a web address for Safari");

    id result = %orig(pageURL, configuration);
    if (!result) return result;
    // The system sign-in session draws its own sheet with
    // SFAuthenticationViewController, an SFSafariViewController subclass, on
    // the same authorize URL. That sheet catches the redirect itself.
    Class authSheetClass = objc_getClass("SFAuthenticationViewController");
    if (authSheetClass && [result isKindOfClass:authSheetClass]) return result;

    if (!ApolloIsRedditAuthorizeURL(URL)) return result;
    NSString *page = @"sign-in fallback";

    ASWebAuthenticationSession *session = sLastRedditWebAuthSession;
    BOOL hasCompletion = session && objc_getAssociatedObject(session, &kARCompletion);
    if (ApolloSafariSignInPageCanFinish(URL)) {
        NSString *redirectURI = ApolloWebAuthInterceptRedirectURI(URL, nil);
        if (hasCompletion && !ApolloHandlesSignInRedirectItself(redirectURI)) {
            sRelayedSafariSignInPage = result;
            sRelayedSafariSignInRedirectURI = [redirectURI copy];
            ApolloLog(@"[WebAuth] Apollo built its Safari %@; its redirect scheme is registered, so leaving it "
                      "and handing its redirect to the sign-in", page);
        } else {
            ApolloLog(@"[WebAuth] Apollo built its Safari %@; its redirect scheme is registered, so leaving it", page);
        }
        return result;
    }
    if (!hasCompletion) {
        ApolloLog(@"[WebAuth] Apollo built its Safari %@ with no sign-in session to report to; leaving it", page);
        return result;
    }
    BOOL offersAlternatives = [objc_getAssociatedObject(session, &kARUsedWebAuthSheet) boolValue];
    // Apollo asks RDK for this URL again rather than reusing the session's, so
    // keep this one: it carries whatever state RDK now expects back.
    objc_setAssociatedObject(result, &kARSafariFallbackURL, URL, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(result, &kARSafariFallbackOffersAlternatives, @(offersAlternatives),
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    ApolloLog(@"[WebAuth] Apollo built its Safari %@; it can't finish there, so it'll show in the sign-in sheet%@",
              page, offersAlternatives ? @" with sign-in alternatives" : @"");
    return result;
}

%end

// Presents a reopened sign-in from the key window when Apollo's own
// presentation context provider has gone away.
@interface ApolloWebAuthKeyWindowAnchor : NSObject <ASWebAuthenticationPresentationContextProviding>
@end

@implementation ApolloWebAuthKeyWindowAnchor
- (ASPresentationAnchor)presentationAnchorForWebAuthenticationSession:(ASWebAuthenticationSession *)session {
    return ApolloKeyWindow() ?: ApolloAllWindows().firstObject;
}
@end

// Holds a view controller weakly as an associated object.
@interface ApolloWebAuthWeakRef : NSObject
@property (nonatomic, weak) UIViewController *object;
@end

@implementation ApolloWebAuthWeakRef
@end

// Starts the sign-in `previous` was for again: the same authorize URL and
// Apollo's own completion, in a new session that goes through the hooks above
// like Apollo's, so it opens in the system sheet or the WKWebView sheet as
// usual and its redirect lands in Apollo's completion handler (0x10082f4d8).
// That handler signs in with AccountManager's `newAccount`, still the client
// this URL came from, since nothing in between replaced it.
static BOOL ApolloReopenRedditSignIn(ASWebAuthenticationSession *previous) {
    NSURL *authURL = previous ? objc_getAssociatedObject(previous, &kARAuthURL) : nil;
    void (^original)(NSURL *, NSError *) = previous ? objc_getAssociatedObject(previous, &kAROriginalCompletion) : nil;
    NSString *scheme = previous ? objc_getAssociatedObject(previous, &kARScheme) : nil;
    if (!authURL || !original) {
        ApolloLog(@"[WebAuth] No sign-in to reopen");
        return NO;
    }
    static ApolloWebAuthKeyWindowAnchor *fallbackAnchor;
    if (!fallbackAnchor) fallbackAnchor = [ApolloWebAuthKeyWindowAnchor new];

    ASWebAuthenticationSession *session = [[ASWebAuthenticationSession alloc] initWithURL:authURL
                                                                        callbackURLScheme:scheme ?: @"apollo"
                                                                        completionHandler:original];
    session.presentationContextProvider = previous.presentationContextProvider ?: fallbackAnchor;
    session.prefersEphemeralWebBrowserSession = YES;
    sReopenedRedditWebAuthSession = session;
    ApolloLog(@"[WebAuth] Reopening the sign-in");
    return [session start];
}

%hook UIViewController

- (void)presentViewController:(UIViewController *)viewControllerToPresent
                     animated:(BOOL)animated
                   completion:(void (^)(void))completion {
    // A Safari page built for a link Safari can't show (see the
    // SFSafariViewController hook above): let iOS open the link instead.
    id unsupportedURL = [viewControllerToPresent isKindOfClass:[SFSafariViewController class]]
        ? objc_getAssociatedObject(viewControllerToPresent, &kARSafariUnsupportedURL) : nil;
    if (unsupportedURL) {
        if ([unsupportedURL isKindOfClass:[NSURL class]] && ((NSURL *)unsupportedURL).scheme.length > 0) {
            [[UIApplication sharedApplication] openURL:unsupportedURL options:@{} completionHandler:^(BOOL opened) {
                ApolloLog(@"[Browser] Handed the link to iOS, opened=%d", opened);
            }];
        } else {
            ApolloLog(@"[Browser] Nothing can open the link; ignoring it");
        }
        if (completion) completion();
        return;
    }

    // The "Why did you cancel?" sheet's " Sign in with Apple/Google/Email"
    // button (handler 0x10083272c) shows this alert, whose "Start Sign In"
    // opens reddit.com/login in Safari (0x10083297c); after Done, "Finish Sign
    // In" (0x100832de0) opens the authorize page in another Safari page that
    // shares the login's cookies. Reddit's sign-in page has had Continue with
    // Apple and Google itself for a long time, and that last page often can't
    // finish (any redirect Apollo doesn't handle), while the sheet it then
    // falls back to doesn't have Safari's cookies, so the person signs in
    // twice. The button stays, for people used to it, but its alert says to
    // use the sign-in page and reopens it. Matched by title: Apollo's binary
    // doesn't change, and a UIAlertController's actions can't be removed.
    if ([viewControllerToPresent isKindOfClass:[UIAlertController class]] &&
        [((UIAlertController *)viewControllerToPresent).title isEqualToString:@"Sign in With Apple or Google"] &&
        objc_getAssociatedObject(sLastRedditWebAuthSession, &kAROriginalCompletion)) {
        ApolloLog(@"[WebAuth] Replacing Apollo's \"Sign in With Apple or Google\" steps with the sign-in page");
        __weak ASWebAuthenticationSession *weakSession = sLastRedditWebAuthSession;
        UIAlertController *alert = [UIAlertController
            alertControllerWithTitle:@"Sign In With Apple or Google"
                             message:@"Reddit's sign-in page has Continue with Apple and Continue with Google, so you can sign in there directly. Tap Try Again to reopen it."
                      preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:^(__unused UIAlertAction *action) {
            ApolloLog(@"[WebAuth] Apple or Google sign-in: cancelled");
        }]];
        UIAlertAction *retry = [UIAlertAction actionWithTitle:@"Try Again" style:UIAlertActionStyleDefault
                                                      handler:^(__unused UIAlertAction *action) {
            ApolloReopenRedditSignIn(weakSession);
        }];
        [alert addAction:retry];
        alert.preferredAction = retry;
        %orig(alert, animated, completion);
        return;
    }

    // Apollo presents its follow-up alerts from the Safari page it just showed:
    // "So You Had an Issue Signing In?" after "Issue Signing In" (0x100832298
    // presents it from the page 0x10082fdec returns). A swapped page never
    // reaches the screen, so that presentation would fail silently; show the
    // alert over the sheet instead. A sheet offering its own sign-in
    // alternatives already says the same thing, so the alert is dropped there.
    if ([self isKindOfClass:[SFSafariViewController class]] &&
        [viewControllerToPresent isKindOfClass:[UIAlertController class]] &&
        objc_getAssociatedObject(self, &kARSafariFallbackURL)) {
        ApolloWebAuthWeakRef *box = objc_getAssociatedObject(self, &kARSafariFallbackSheet);
        UIViewController *sheet = box.object;
        if (!sheet) {
            // Not swapped after all (the sign-in session went away before
            // Apollo presented the page), or the sheet has closed: the page
            // presents its own alert as usual.
            %orig;
            return;
        }
        if ([objc_getAssociatedObject(self, &kARSafariFallbackOffersAlternatives) boolValue]) {
            ApolloLog(@"[WebAuth] Not showing Apollo's alert from its swapped Safari page; the sheet offers alternatives");
            if (completion) completion();
            return;
        }
        ApolloLog(@"[WebAuth] Showing Apollo's alert from its swapped Safari page over the sign-in sheet");
        UIAlertController *alert = (UIAlertController *)viewControllerToPresent;
        __weak UIViewController *weakSheet = sheet;
        void (^show)(void) = ^{
            UIViewController *top = weakSheet;
            while (top.presentedViewController) top = top.presentedViewController;
            if (top && !top.isBeingDismissed) [top presentViewController:alert animated:animated completion:completion];
        };
        // The sheet is usually still animating in when Apollo asks.
        id<UIViewControllerTransitionCoordinator> coordinator = sheet.transitionCoordinator;
        if (coordinator) {
            [coordinator animateAlongsideTransition:nil completion:^(__unused id context) { show(); }];
        } else {
            show();
        }
        return;
    }

    NSURL *fallbackURL = [viewControllerToPresent isKindOfClass:[SFSafariViewController class]]
        ? objc_getAssociatedObject(viewControllerToPresent, &kARSafariFallbackURL) : nil;
    if (!fallbackURL) {
        %orig;
        return;
    }

    // Read again at presentation: a new sign-in in between replaces the session.
    ASWebAuthenticationSession *session = sLastRedditWebAuthSession;
    void (^authCompletion)(NSURL *, NSError *) = session ? objc_getAssociatedObject(session, &kARCompletion) : nil;
    if (!authCompletion) {
        ApolloLog(@"[WebAuth] Sign-in session went away before Apollo showed its Safari page; showing that page");
        %orig;
        return;
    }

    BOOL offersAlternatives = [objc_getAssociatedObject(viewControllerToPresent, &kARSafariFallbackOffersAlternatives) boolValue];
    ApolloLog(@"[WebAuth] Showing Apollo's Safari sign-in page in the sign-in sheet");
    UIViewController *sheet = ApolloPresentWebAuthSheet((UIViewController *)self,
                                                        fallbackURL,
                                                        ApolloWebAuthInterceptRedirectURI(fallbackURL, objc_getAssociatedObject(session, &kARScheme)),
                                                        offersAlternatives,
                                                        authCompletion);
    ApolloWebAuthWeakRef *sheetRef = [ApolloWebAuthWeakRef new];
    sheetRef.object = sheet;
    objc_setAssociatedObject(viewControllerToPresent, &kARSafariFallbackSheet, sheetRef, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    // Standing in for the presentation (Apollo passes nil here).
    if (completion) completion();
}

%end

// Hands a redirect Apollo would ignore to the sign-in (see
// sRelayedSafariSignInPage). The callback goes through the session's
// completion, the same route the WKWebView sheet uses (0x10082f4d8 with a URL
// → completeAuthenticationProcessWithURL at 0x1008304f4), after closing the
// Safari page. Closing it in code doesn't call safariViewControllerDidFinish:,
// so Apollo doesn't take it for a cancel. Every other URL reaches Apollo as
// before.
%hook _TtC6Apollo13SceneDelegate

- (void)scene:(UIScene *)scene openURLContexts:(NSSet *)URLContexts {
    SFSafariViewController *page = sRelayedSafariSignInPage;
    NSString *redirectURI = sRelayedSafariSignInRedirectURI;
    if (!page || !redirectURI.length) {
        %orig;
        return;
    }

    NSURL *callbackURL = nil;
    NSMutableSet *others = [NSMutableSet setWithCapacity:URLContexts.count];
    for (UIOpenURLContext *context in URLContexts) {
        NSURL *url = [context isKindOfClass:[UIOpenURLContext class]] ? context.URL : nil;
        if (!callbackURL && ApolloURLIsCallbackForRedirectURI(url, redirectURI)) callbackURL = url;
        else [others addObject:context];
    }
    if (!callbackURL) {
        %orig;
        return;
    }

    ASWebAuthenticationSession *session = sLastRedditWebAuthSession;
    void (^authCompletion)(NSURL *, NSError *) = session ? objc_getAssociatedObject(session, &kARCompletion) : nil;
    sRelayedSafariSignInPage = nil;
    sRelayedSafariSignInRedirectURI = nil;
    if (!authCompletion) {
        ApolloLog(@"[WebAuth] Sign-in redirect arrived after its session went away; leaving it to Apollo");
        %orig;
        return;
    }

    ApolloLog(@"[WebAuth] Handing the Safari page's sign-in redirect to the sign-in: %@", ApolloLogURL(callbackURL));
    if (others.count) %orig(scene, others);
    UIViewController *presenter = page.presentingViewController;
    if (presenter) {
        [presenter dismissViewControllerAnimated:YES completion:^{ authCompletion(callbackURL, nil); }];
    } else {
        authCompletion(callbackURL, nil);
    }
}

%end

// #1729: a listing page that names the same post more than once shows it more
// than once, until the next page loads.
//
// Reddit's Home listing (/best) sometimes repeats posts inside one page. The
// report's first page had 12 entries but only 6 posts, and every repeated copy
// carried a different (fuzzed) score, so Reddit rendered each copy separately:
// the repeats are in the response itself, not added on our side.
//
// Apollo 1.15.11 shows a first page exactly as delivered:
// handleNewLinks(_:withPagination:error:) sets `links` to the page. Every later
// page goes through appendNewLinks(...), which rebuilds `links` as the unique
// concatenation of old and new posts, keeping each post's first occurrence
// (RDKThing's -isEqual:/-hash compare fullName). That's why the repeats vanished
// once the reporter scrolled far enough to load the next page.
//
// So drop repeats here, where RedditKit turns every listing page into objects
// (on its background parse queue, so this stays pure), by the same rule:
// fullName, first occurrence kept. A first page then reaches Apollo the way its
// own next-page path would have left it, and nothing moves when page 2 lands.
// Objects without a fullName pass through untouched.
static NSArray *ApolloListingObjectsWithoutRepeats(NSArray *objects) {
    if (![objects isKindOfClass:[NSArray class]] || objects.count < 2) return objects;
    NSMutableSet<NSString *> *seen = [NSMutableSet setWithCapacity:objects.count];
    NSMutableArray *kept = [NSMutableArray arrayWithCapacity:objects.count];
    for (id object in objects) {
        id fullName = [object respondsToSelector:@selector(fullName)]
            ? ((id (*)(id, SEL))objc_msgSend)(object, @selector(fullName)) : nil;
        if ([fullName isKindOfClass:[NSString class]] && [(NSString *)fullName length] > 0) {
            if ([seen containsObject:fullName]) continue;
            [seen addObject:fullName];
        }
        [kept addObject:object];
    }
    if (kept.count == objects.count) return objects;
    ApolloLog(@"[ListingResponse] Dropped %lu repeated item(s) from a %lu-item listing page (Reddit sent them more than once)",
              (unsigned long)(objects.count - kept.count), (unsigned long)objects.count);
    return [kept copy];
}

%hook RDKClient

- (NSString *)userAgent {
    NSString *customUA = [sUserAgent length] > 0 ? sUserAgent : defaultUserAgent;
    return customUA;
}

// Every interactive sign-in (Add Account, the signed-out splash) starts here:
// AccountManager's beginAuthenticationOfNewUser(_:completion:) — and its
// SFSafariViewController variant — allocates a fresh RDKClient and calls this
// with Apollo's own client id + redirect URI, then asks the same client for
// -authenticationURLWithScope:. RDK creates a new RDKOAuthCredential here and
// installs it with -setAuthorizationCredential:, which already bakes the Basic
// auth header for the later authorization_code exchange from -clientIdentifier.
// So the credential gets the default key attached (see
// ApolloAccountCredentialsBeginInteractiveSignIn) and is installed again so
// that header is rebuilt from it: the authorize URL, the exchange's Basic auth
// and its redirect_uri then all carry the default, while every other account's
// credential (the active one keeps refreshing meanwhile) is untouched. The
// app-only bootstrap arrives through -authenticateWithClientIdentifier:, which
// passes a nil redirect URI; a client that already has a user is never an
// Add Account sign-in. Both keep the old resolution.
- (void)authenticateWithClientIdentifier:(NSString *)identifier redirectURI:(NSURL *)redirectURI {
    %orig;
    if (!redirectURI || [self currentUser]) return;
    id credential = [self authorizationCredential];
    if (!credential) {
        ApolloLog(@"[AccountCredentials] New sign-in: RDKClient has no credential after authenticate; default key not applied");
        return;
    }
    ApolloAccountCredentialsBeginInteractiveSignIn(credential);
    [self setAuthorizationCredential:credential];
}

// #785: "Go to user" with a trailing space after the username crashes. Apollo
// interpolates the raw search text into "user/<name>/about.json", and the
// malformed request's response reaches +[RDKObjectBuilder objectFromJSON:] as a
// plain NSString, which traps on `json[@"kind"]` (unrecognized selector). Trim
// whitespace/newlines so the request targets the user the person actually typed.
- (id)userWithUsername:(NSString *)username completion:(id)completion {
    if ([username isKindOfClass:[NSString class]]) {
        NSString *trimmed = [username stringByTrimmingCharactersInSet:
                             [NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (trimmed.length > 0 && ![trimmed isEqualToString:username]) {
            ApolloLog(@"[GoToUser] Trimmed username (len %lu -> %lu) before user lookup",
                      (unsigned long)username.length, (unsigned long)trimmed.length);
            return %orig(trimmed, completion);
        }
    }
    return %orig;
}

// Defensive guard: bail out if the response isn't a dictionary. Apollo otherwise
// crashes with "unrecognized selector" when it does `response[@"kind"]` on a string.
// A page that repeats a post loses the repeats (#1729, see above).
- (NSArray *)objectsFromListingResponse:(id)response {
    if (![response isKindOfClass:[NSDictionary class]]) {
        ApolloLog(@"[ListingResponse] Non-dict response of class %@; returning nil to avoid crash", NSStringFromClass([response class]));
        return nil;
    }
    return ApolloListingObjectsWithoutRepeats(%orig);
}

%end

// Same defensive guard for the sibling pagination call. Apollo's listing block calls
// both +[RDKPagination paginationFromListingResponse:] and the above on the same
// response; pagination crashes on `[response valueForKeyPath:@"data.before"]`.
%hook RDKPagination

+ (instancetype)paginationFromListingResponse:(id)response {
    if (![response isKindOfClass:[NSDictionary class]]) {
        ApolloLog(@"[ListingResponse] Non-dict response of class %@; skipping pagination", NSStringFromClass([response class]));
        return nil;
    }
    return %orig;
}

%end

// Apollo force-unwraps BOTH halves of its trending-subreddits load, inside
// SearchViewController.viewDidLoad:
//
//     NSDictionary(contentsOfFile: Bundle.main.path(forResource: "trending-subreddits",
//                                                   ofType: "plist")!)!
//
// and `-[NSBundle pathForResource:ofType:]` is implemented on top of
// `-[NSBundle URLForResource:withExtension:]`, so the URL the hook below returns
// IS the path Apollo force-unwraps. Handing back a URL whose file we never
// verified turns a silent write failure into a hard launch crash: issue #964 was
// an EXC_BREAKPOINT (`brk #1`) on the nil-dictionary arm, on every launch, once
// the temp file stopped being writable. Nothing below may return a URL whose
// file does not read back as a dictionary.

// Today's key, built exactly the way Apollo builds it: Calendar.current's
// year/month/day joined with "-", in ASCII digits (Swift's Int.description).
// A fixed-format NSDateFormatter picks up the same calendar, so the year VALUE
// agrees — but it renders digits in the current locale's numbering system
// (Arabic-Indic, Devanagari) and `yyyy` zero-pads to four, so a Japanese-calendar
// era year 8 comes out "0008" where Apollo writes "8". Either way the key
// silently stops matching the one Apollo looks up.
static NSString *ApolloTrendingTodayKey(void) {
    NSDateComponents *components =
        [[NSCalendar currentCalendar] components:(NSCalendarUnitYear |
                                                  NSCalendarUnitMonth |
                                                  NSCalendarUnitDay)
                                        fromDate:[NSDate date]];
    return [NSString stringWithFormat:@"%ld-%ld-%ld",
                                      (long)components.year,
                                      (long)components.month,
                                      (long)components.day];
}

// Write the rewritten table somewhere Apollo can read it back, or return nil so
// the caller falls through to Apollo's own bundled resource. NSTemporaryDirectory()
// is neither guaranteed to exist nor to be writable — iOS purges it, and under
// LiveContainer the guest's tmp/ is synthesised — so try a tweak-owned Caches
// directory we create ourselves first, and read the result back through the same
// API Apollo uses before handing the path over.
static NSURL *ApolloWriteTrendingPlist(NSDictionary *table) {
    if (table.count == 0) return nil;

    // Serialise binary rather than letting -[NSDictionary writeToFile:] emit XML.
    // Apollo's bundled table is 44KB of binary plist but round-trips to ~100KB of
    // XML, and this is the launch path — the verifying read below would be
    // re-parsing that XML on every single launch.
    NSData *data = [NSPropertyListSerialization dataWithPropertyList:table
                                                              format:NSPropertyListBinaryFormat_v1_0
                                                             options:0
                                                               error:NULL];
    if (data.length == 0) return nil;

    NSFileManager *fileManager = [NSFileManager defaultManager];
    NSMutableArray<NSString *> *directories = [NSMutableArray array];
    NSString *caches = [NSSearchPathForDirectoriesInDomains(
        NSCachesDirectory, NSUserDomainMask, YES) firstObject];
    if (caches.length > 0) {
        [directories addObject:[caches stringByAppendingPathComponent:@"ApolloReborn"]];
    }
    NSString *temporaryDirectory = NSTemporaryDirectory();
    if (temporaryDirectory.length > 0) {
        [directories addObject:temporaryDirectory];
    }

    for (NSString *directory in directories) {
        [fileManager createDirectoryAtPath:directory
               withIntermediateDirectories:YES
                                attributes:nil
                                     error:NULL];
        NSString *path =
            [directory stringByAppendingPathComponent:@"trending-custom.plist"];
        // No pre-delete: NSDataWritingAtomic already writes-then-renames, so
        // unlinking first would only open a window in which a path we verified
        // and returned has vanished. Clear the path solely to recover from a
        // failed write — a stale directory sitting there is that case.
        if (![data writeToFile:path options:NSDataWritingAtomic error:NULL]) {
            [fileManager removeItemAtPath:path error:NULL];
            if (![data writeToFile:path options:NSDataWritingAtomic error:NULL]) {
                ApolloLog(@"[RandomSources] Trending plist write failed at %@", path);
                continue;
            }
        }
        if ([NSDictionary dictionaryWithContentsOfFile:path].count == 0) {
            ApolloLog(@"[RandomSources] Trending plist at %@ did not read back as a "
                      @"dictionary; discarding", path);
            [fileManager removeItemAtPath:path error:NULL];
            continue;
        }
        return [NSURL fileURLWithPath:path isDirectory:NO];
    }

    ApolloLog(@"[RandomSources] No writable location for the trending plist; "
              @"falling back to Apollo's bundled resource");
    return nil;
}

// Randomise the trending subreddits list
%hook NSBundle
-(NSURL *)URLForResource:(NSString *)name withExtension:(NSString *)ext {
    NSURL *url = %orig;
    // Scoped to the main bundle: that is where Apollo looks, and the synthesised
    // table below must never turn another bundle's honest nil into a URL for a
    // file we invented.
    if ([name isEqualToString:@"trending-subreddits"] && [ext isEqualToString:@"plist"] &&
        self == [NSBundle mainBundle]) {
        // ex: 2023-9-28 (28th September 2023)
        NSString *todayKey = ApolloTrendingTodayKey();

        /*
            - Parse plist
            - Select random list of subreddits from the dict
            - Add today's date to the dict, with the list as the value
            - Return plist as a new file
        */
        NSMutableDictionary *fallbackDict = [[NSDictionary dictionaryWithContentsOfURL:url] mutableCopy];
        if (fallbackDict.count == 0) {
            // Apollo's own resource is missing or unreadable and Apollo
            // force-unwraps that read, so give it an empty-but-valid table
            // rather than the URL that would trap. Residual, unavoidable: if no
            // candidate directory is writable either, `url` is still a trap —
            // but returning nil instead would just trip Apollo's OTHER
            // force-unwrap, the one on the path.
            return ApolloWriteTrendingPlist(@{ todayKey: @[] }) ?: url;
        }
        // Build an immediate local fallback. For a configured limit, sample
        // across Apollo's historical lists so the fallback has that many rows
        // instead of silently reverting to one native five-item day.
        NSArray *fallbackArray =
            ApolloTrendingFallbackSubreddits(fallbackDict, sTrendingSubredditsLimit);
        if (fallbackArray.count == 0 && sTrendingSubredditsLimit.integerValue != 0) {
            return url;
        }
        [fallbackDict setObject:fallbackArray forKey:todayKey];

        // `url` is a safe fallback here: we only reach this point after parsing
        // the bundled plist at it, so Apollo's force-unwrapped read of it will
        // succeed.
        NSURL * (^writeDict)(NSMutableDictionary *d) = ^(NSMutableDictionary *d){
            return ApolloWriteTrendingPlist(d) ?: url;
        };

        // Constructor prefetch normally has this ready. On a cold/slow network,
        // return the bundled fallback now and let the async refresh benefit the
        // next lookup instead of freezing the splash screen.
        NSString *cacheKey = [NSURL URLWithString:sTrendingSubredditsSource].absoluteString;
        ApolloSubredditSourceCacheEntry *sourceEntry = cacheKey.length > 0
            ? [subredditListCache objectForKey:cacheKey]
            : nil;
        if (sourceEntry.subreddits.count == 0) {
            ApolloRefreshSubredditListSourceAsync(
                sTrendingSubredditsSource,
                NO,
                NSURLRequestUseProtocolCachePolicy,
                nil);
            ApolloLog(@"[RandomSources] Trending source not ready; using %lu bundled entries",
                      (unsigned long)fallbackArray.count);
            return writeDict(fallbackDict);
        }

        // Sample the source lines parsed by the utility-queue refresh.
        NSArray<NSString *> *subreddits =
            ApolloSampleTrendingSubreddits(
                sourceEntry.subreddits,
                sTrendingSubredditsLimit);
        if (subreddits.count == 0) {
            if (sTrendingSubredditsLimit.integerValue != 0) {
                return writeDict(fallbackDict);
            }
        }

        NSMutableDictionary *dict = [NSMutableDictionary dictionary];
        [dict setObject:subreddits forKey:todayKey];
        return writeDict(dict);
    }
    return url;
}


// Sideloaded builds have no App Store receipt file, so Apollo's receipt check
// fails immediately with "Unable to retrieve receipt information..." before it
// even attempts SKReceiptRefreshRequest. Returning a path to a real (dummy) file
// satisfies the file-exists check and lets Apollo proceed to backend registration.
- (NSURL *)appStoreReceiptURL {
    static NSString *dummyPath;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        // NSTemporaryDirectory() can be nil at launch (#1755), and
        // -fileURLWithPath: below throws on nil. Caches is the fallback.
        NSString *folder = NSTemporaryDirectory();
        if (folder.length == 0) {
            folder = NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES).firstObject;
            ApolloLog(@"[StoreKit] No temporary folder; dummy receipt goes in %@", folder.length > 0 ? @"Caches" : @"nowhere (not spoofing)");
        }
        if (folder.length > 0) dummyPath = [folder stringByAppendingPathComponent:@"apollo_dummy_receipt"];
    });
    if (!dummyPath) return %orig;
    if (![[NSFileManager defaultManager] fileExistsAtPath:dummyPath]) {
        // Minimal ASN.1 SEQUENCE shell — non-empty so basic format checks pass
        uint8_t bytes[] = {0x30, 0x01, 0x00};
        [[NSData dataWithBytes:bytes length:sizeof(bytes)] writeToFile:dummyPath atomically:YES];
    }
    os_log_debug(ApolloFixLog(), "[ApolloFix] [StoreKit] Spoofing appStoreReceiptURL -> %{public}@", dummyPath);
    return [NSURL fileURLWithPath:dummyPath isDirectory:NO];
}
%end

// Does not work on iOS 26+
%hook NSURL

// Rewrite x.com links as twitter.com
- (NSString *)host {
    NSString *originalHost = %orig;
    if ([originalHost isEqualToString:@"x.com"]) {
        return @"twitter.com";
    }
    return originalHost;
}
%end

// Implementation derived from https://github.com/ichitaso/ApolloPatcher/blob/v0.0.5/Tweak.x
// Credits to @ichitaso for the original implementation

@interface NSURLSession (Private)
- (BOOL)isJSONResponse:(NSURLResponse *)response;
@end

// Strip RapidAPI-specific headers when redirecting to direct Imgur API
static void StripRapidAPIHeaders(NSMutableURLRequest *request) {
    [request setValue:nil forHTTPHeaderField:@"X-RapidAPI-Key"];
    [request setValue:nil forHTTPHeaderField:@"X-RapidAPI-Host"];
}

static NSURLRequest *ApolloLocalFastFailRequest(NSString *path) {
    NSString *suffix = path.length > 0 ? path : @"apollo-local";
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:[@"http://127.0.0.1:1/" stringByAppendingString:suffix]]];
    request.HTTPMethod = @"POST";
    request.timeoutInterval = 1.0;
    return request;
}

// --- Imgur keyless access + regional-block fallbacks -------------------------
// Imgur closed public API registration (users can no longer obtain a client
// ID), and its UK exit region-blocks every imgur.com host for properly
// geolocated UK egresses. Three cooperating pieces keep imgur content working:
//   1. GET requests to api.imgur.com fall back to the client ID imgur's own
//      website ships in its public JS for logged-out visitors, so metadata
//      reads need no personal key. Uploads/deletes still require a real key.
//   2. /api/image is answered with a real /3/image fetch first (correct
//      animated/mp4 metadata, so gifs and videos actually play); the old
//      synthetic static response is now only the unreachable-Imgur fallback
//      (DDG-proxied poster frame — the best DDG can serve, since it refuses
//      any non-image content type outright and imgur's .gif URLs for video
//      uploads return a static JPEG frame anyway).
//   3. /api/album has no synthetic equivalent (the image list only exists in
//      the album JSON, and DDG cannot carry JSON), so on failure the same v3
//      URL is refetched through api.allorigins.win, a long-lived text-capable
//      proxy with non-UK egress. Image loads inside the album then ride the
//      existing DDG rewrite in _onqueue_resume.
// Debug: `defaults write com.christianselig.Apollo ImgurProxySimulateBlock 1`
// makes the direct attempts fast-fail so the fallbacks can be exercised on a
// network that imgur does not actually block (e.g. the simulator).
static NSString *const kApolloImgurPublicWebClientId = @"546c25a59c58ad7";

static NSString *ApolloImgurEffectiveClientIdForMethod(NSString *httpMethod) {
    if (sImgurClientId.length > 0) return sImgurClientId;
    if (httpMethod.length == 0 || [httpMethod caseInsensitiveCompare:@"GET"] == NSOrderedSame) {
        return kApolloImgurPublicWebClientId;
    }
    return sImgurClientId;
}

static BOOL ApolloImgurDebugSimulateBlock(void) {
    return [[NSUserDefaults standardUserDefaults] boolForKey:@"ImgurProxySimulateBlock"];
}

// A v3 response is usable when it is HTTP 200 and its JSON says success:true
// (imgur's regional block and rate limiting both fail this).
static BOOL ApolloImgurV3ResponseLooksValid(NSData *data, NSURLResponse *response, NSError *error) {
    if (error || data.length == 0) return NO;
    if ([response isKindOfClass:[NSHTTPURLResponse class]] && ((NSHTTPURLResponse *)response).statusCode != 200) return NO;
    NSDictionary *json = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    return [json isKindOfClass:[NSDictionary class]] && [json[@"success"] boolValue];
}

static NSHTTPURLResponse *ApolloImgurFakeJSONResponseForURL(NSURL *url) {
    return [[NSHTTPURLResponse alloc] initWithURL:url
                                       statusCode:200
                                      HTTPVersion:@"HTTP/1.1"
                                     headerFields:@{@"Content-Type": @"application/json"}];
}

// RFC 3986 unreserved-only encoding, for embedding a full URL (including its
// own query) as a single query-parameter value. URLQueryAllowedCharacterSet is
// not enough: it leaves & and = bare, which would split the inner URL.
static NSString *ApolloPercentEncodeFull(NSString *string) {
    static NSCharacterSet *unreserved;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        unreserved = [NSCharacterSet characterSetWithCharactersInString:
            @"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"];
    });
    return [string stringByAddingPercentEncodingWithAllowedCharacters:unreserved];
}

// The pre-existing synthetic /api/image answer: a static image whose link is
// DDG-proxied. Fallback only — it deliberately lies (animated:NO, empty mp4)
// because DDG can serve nothing better than a poster frame.
static NSData *ApolloImgurSyntheticImageResponseData(NSString *imageID) {
    // .jpg is a neutral default; Imgur serves the stored format for any
    // extension (verified: .gif/.jpg both return the original content type).
    NSString *imgurJPG = [NSString stringWithFormat:@"https://i.imgur.com/%@.jpg", imageID];
    NSString *ddgProxied = [@"https://external-content.duckduckgo.com/iu/?u=" stringByAppendingString:
        [imgurJPG stringByAddingPercentEncodingWithAllowedCharacters:[NSCharacterSet URLQueryAllowedCharacterSet]]];

    // Match the real Imgur API shape so Unbox's required-key decoding succeeds.
    NSDictionary *syntheticResponse = @{
        @"status": @200,
        @"success": @YES,
        @"data": @{
            @"id": imageID,
            @"deletehash": @"",
            @"account_id": [NSNull null],
            @"account_url": [NSNull null],
            @"ad_type": [NSNull null],
            @"ad_url": [NSNull null],
            @"title": [NSNull null],
            @"description": [NSNull null],
            @"name": @"",
            @"type": @"image/jpeg",
            @"width": @1920,
            @"height": @1080,
            @"size": @0,
            @"views": @0,
            @"section": [NSNull null],
            @"vote": [NSNull null],
            @"bandwidth": @0,
            @"animated": @NO,
            @"favorite": @NO,
            @"in_gallery": @NO,
            @"in_most_viral": @NO,
            @"has_sound": @NO,
            @"is_ad": @NO,
            @"nsfw": [NSNull null],
            @"link": ddgProxied,
            @"tags": @[],
            @"datetime": @0,
            @"mp4": @"",
            @"hls": @""
        }
    };
    return [NSJSONSerialization dataWithJSONObject:syntheticResponse options:0 error:nil];
}

// Text-capable proxy chain for album JSON (DDG refuses non-image content).
// Ordered by measured reliability (2026-07: r.jina.ai 5/5 sub-second;
// allorigins intermittently down but a useful backup for jina's keyless
// ~20 req/min/IP rate limit). Each entry builds the proxied URL and extracts
// the upstream body from the proxy's envelope.
//
// r.jina.ai wraps responses as:
//   "Title: ...\n\nURL Source: <url>\n\n[Warning: ...\n\n]Markdown Content:\n<raw body>"
// and answers 200 even when the upstream failed — the extracted body then
// carries imgur's own success:false, which the v3 validator rejects, moving
// the chain along. The target URL is appended to r.jina.ai/ verbatim
// (unencoded): that is the format jina expects.
static NSData *ApolloImgurExtractJinaBody(NSData *data) {
    NSString *body = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    NSRange marker = [body rangeOfString:@"Markdown Content:\n"];
    if (marker.location == NSNotFound) return nil;
    NSString *inner = [[body substringFromIndex:NSMaxRange(marker)]
        stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    return [inner hasPrefix:@"{"] ? [inner dataUsingEncoding:NSUTF8StringEncoding] : nil;
}

typedef NSData *(^ApolloImgurProxyBodyExtractor)(NSData *);

static void ApolloImgurAlbumFallbackAttempt(NSUInteger index,
                                            NSArray<NSString *> *names,
                                            NSArray<NSString *> *urls,
                                            NSArray<ApolloImgurProxyBodyExtractor> *extractors,
                                            NSString *albumID, NSString *v3PublicURL,
                                            void (^completionHandler)(NSData *, NSURLResponse *, NSError *),
                                            NSData *directData, NSURLResponse *directResponse, NSError *directError) {
    if (index >= urls.count) {
        ApolloLog(@"[ImgurProxy] Album %@: all fallbacks failed; surfacing original failure", albumID);
        completionHandler(directData, directResponse, directError);
        return;
    }

    ApolloLog(@"[ImgurProxy] Album %@: trying fallback %@", albumID, names[index]);
    NSMutableURLRequest *proxyRequest = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:urls[index]]];
    proxyRequest.timeoutInterval = 12.0;
    NSURLSessionDataTask *task = [[NSURLSession sharedSession] dataTaskWithRequest:proxyRequest
        completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        NSData *body = (!error && data.length > 0) ? extractors[index](data) : nil;
        if (body && ApolloImgurV3ResponseLooksValid(body, response, error)) {
            ApolloLog(@"[ImgurProxy] Album %@ loaded via %@ (%lu bytes)", albumID, names[index], (unsigned long)body.length);
            completionHandler(body, ApolloImgurFakeJSONResponseForURL([NSURL URLWithString:v3PublicURL]), nil);
        } else {
            ApolloImgurAlbumFallbackAttempt(index + 1, names, urls, extractors, albumID, v3PublicURL,
                                            completionHandler, directData, directResponse, directError);
        }
    }];
    [task resume];
}

static void ApolloImgurRetryAlbumViaTextProxy(NSString *albumID,
                                              void (^completionHandler)(NSData *, NSURLResponse *, NSError *),
                                              NSData *directData, NSURLResponse *directResponse, NSError *directError) {
    // Every retry uses the public web client ID, never the personal key — a
    // dead/rate-limited personal key is one of the failure modes being
    // recovered from, and must not be inherited by the retries. The URL-borne
    // client_id also stops _onqueue_resume from re-stamping the personal key
    // as an Authorization header on these requests.
    NSString *v3PublicURL = [NSString stringWithFormat:@"https://api.imgur.com/3/album/%@?client_id=%@",
        albumID, kApolloImgurPublicWebClientId];

    ApolloImgurProxyBodyExtractor identity = ^NSData *(NSData *data) { return data; };
    NSMutableArray<NSString *> *names = [NSMutableArray array];
    NSMutableArray<NSString *> *urls = [NSMutableArray array];
    NSMutableArray<ApolloImgurProxyBodyExtractor> *extractors = [NSMutableArray array];

    // 1. Direct keyless retry — no third party involved. Only useful when the
    //    first attempt carried a personal key (keyless users already tried the
    //    public ID), and skipped under the simulated block so the debug flag
    //    exercises the text proxies.
    if (sImgurClientId.length > 0 && !ApolloImgurDebugSimulateBlock()) {
        [names addObject:@"direct keyless retry"];
        [urls addObject:v3PublicURL];
        [extractors addObject:identity];
    }
    // 2-4. Public text-capable proxies with non-UK egress, ordered by measured
    //      reliability (2026-07: r.jina.ai 5/5 sub-second; allorigins and
    //      codetabs intermittently down but free to try). These are NOT
    //      DuckDuckGo, so they sit behind an explicit opt-out — the "Album
    //      Fallback Proxies" switch under Media > Network.
    if (sImgurAlbumFallbackProxies) {
        [names addObject:@"r.jina.ai"];
        [urls addObject:[@"https://r.jina.ai/" stringByAppendingString:v3PublicURL]];
        [extractors addObject:^NSData *(NSData *data) { return ApolloImgurExtractJinaBody(data); }];

        [names addObject:@"allorigins"];
        [urls addObject:[@"https://api.allorigins.win/raw?url=" stringByAppendingString:ApolloPercentEncodeFull(v3PublicURL)]];
        [extractors addObject:identity];

        [names addObject:@"codetabs"];
        [urls addObject:[@"https://api.codetabs.com/v1/proxy?quest=" stringByAppendingString:ApolloPercentEncodeFull(v3PublicURL)]];
        [extractors addObject:identity];
    }

    if (urls.count == 0) {
        ApolloLog(@"[ImgurProxy] Album %@ direct fetch failed; no fallbacks enabled", albumID);
        completionHandler(directData, directResponse, directError);
        return;
    }

    ApolloLog(@"[ImgurProxy] Album %@ direct fetch failed; starting fallback chain", albumID);
    ApolloImgurAlbumFallbackAttempt(0, names, urls, extractors, albumID, v3PublicURL,
                                    completionHandler, directData, directResponse, directError);
}

// Random / Random NSFW picks. Reddit no longer serves /r/random or /r/randnsfw,
// so these feeds draw from the configured list instead. A feed's first pages
// pick in ApolloListEmptyState, which knows the feed and leaves out the
// community it shows (each feed separately, so two Random feeds open at once
// don't steer each other). The -dataTaskWithRequest: hook below covers any
// other /r/random request with a plain pick.
//
// Returns nil when no list is configured for the feed or it isn't loaded yet
// (then a background refresh starts and the request goes out unchanged). A list
// holding only `excluded` still returns it. Any thread.
NSString *ApolloRandomPickExcluding(BOOL nsfw, NSString *excluded) {
    NSString *source = nsfw ? sRandNsfwSubredditsSource : sRandomSubredditsSource;
    if (source.length == 0) return nil;
    NSString *key = [NSURL URLWithString:source].absoluteString ?: source;
    NSArray<NSString *> *subreddits = [subredditListCache objectForKey:key].subreddits;
    if (subreddits.count == 0) {
        // The constructor normally prewarms this cache. If it did not finish
        // (offline/slow network), refresh it for the next request.
        ApolloRefreshSubredditListSourceAsync(key, NO, NSURLRequestUseProtocolCachePolicy, nil);
        return nil;
    }
    NSMutableArray<NSString *> *pool = [NSMutableArray arrayWithCapacity:subreddits.count];
    for (NSString *name in subreddits) {
        if (excluded.length == 0 || [name caseInsensitiveCompare:excluded] != NSOrderedSame) [pool addObject:name];
    }
    if (pool.count == 0) [pool addObjectsFromArray:subreddits];
    return pool[arc4random_uniform((uint32_t)pool.count)];
}

%hook NSURLSession

// Async image loaders (PINRemoteImage etc.) send no User-Agent on imgchest
// requests, which its CDN rejects with 403; add one across every
// task-creation entry point.
- (NSURLSessionDownloadTask *)downloadTaskWithRequest:(NSURLRequest *)request {
    NSURLRequest *ua = ApolloImgChestRequestByAddingUserAgentIfNeeded(request);
    if (ua) return %orig(ua);
    return %orig;
}

- (NSURLSessionDownloadTask *)downloadTaskWithRequest:(NSURLRequest *)request completionHandler:(void (^)(NSURL *, NSURLResponse *, NSError *))completionHandler {
    NSURLRequest *ua = ApolloImgChestRequestByAddingUserAgentIfNeeded(request);
    if (ua) return %orig(ua, completionHandler);
    return %orig;
}

- (NSURLSessionDataTask *)dataTaskWithRequest:(NSURLRequest *)request {
    ApolloRedditCaptureBearerTokenFromRequest(request, @"NSURLSession dataTaskWithRequest:");
    ApolloDeletedCommentsHandleRequestObservation(request, @"dataTaskWithRequest:");
    ApolloDeletedCommentsInstallDelegateTransformerIfNeeded((NSURLSession *)self, request);

    NSURLRequest *imgChestUARequest = ApolloImgChestRequestByAddingUserAgentIfNeeded(request);
    if (imgChestUARequest) return %orig(imgChestUARequest);

    NSURLRequest *redditMediaSubmitRequest = ApolloRedditMaybeRewriteSubmitRequest(request);
    if (redditMediaSubmitRequest) {
        ApolloRedditInstallResponseTransformerForDelegate(self.delegate);
        NSURLSessionDataTask *task = %orig(redditMediaSubmitRequest);
        ApolloRedditAssociateSubmitRequestWithTask(task, redditMediaSubmitRequest);
        return task;
    }

    NSURLRequest *redditMediaCommentRequest = ApolloRedditMaybeRewriteCommentRequest(request);
    if (redditMediaCommentRequest) {
        ApolloRedditInstallResponseTransformerForDelegate(self.delegate);
        return %orig(redditMediaCommentRequest);
    }

    NSURL *url = [request URL];

    // Reroute URL-shaped search queries to /api/info?url=<URL>. Reddit's /search.json
    // 302-redirects URL-shaped queries to /submit.json (and on to /login), producing
    // a non-Listing response that crashes Apollo's parser. /api/info returns a proper
    // Listing for both Reddit and external URLs.
    BOOL isPostSearch = [url.host isEqualToString:@"oauth.reddit.com"] &&
        ([url.path isEqualToString:@"/search.json"] ||
         ([url.path hasPrefix:@"/r/"] && [url.path hasSuffix:@"/search.json"]));
    if (isPostSearch) {
        NSURLComponents *components = [NSURLComponents componentsWithURL:url resolvingAgainstBaseURL:NO];
        NSString *q = nil;
        for (NSURLQueryItem *item in components.queryItems) {
            if ([item.name isEqualToString:@"q"]) {
                q = item.value;
                break;
            }
        }
        if (q.length > 0 && ([q hasPrefix:@"http://"] || [q hasPrefix:@"https://"])) {
            NSURLComponents *rewritten = [[NSURLComponents alloc] init];
            rewritten.scheme = @"https";
            rewritten.host = @"oauth.reddit.com";
            rewritten.path = @"/api/info.json";
            rewritten.queryItems = @[
                [NSURLQueryItem queryItemWithName:@"url" value:q],
                [NSURLQueryItem queryItemWithName:@"raw_json" value:@"1"],
            ];
            NSMutableURLRequest *modifiedRequest = [request mutableCopy];
            [modifiedRequest setURL:rewritten.URL];
            ApolloLog(@"[URLSearch] Rerouting URL search to /api/info.json. Original: %@ Rewritten: %@", url.absoluteString, rewritten.URL.absoluteString);
            return %orig(modifiedRequest);
        }
    }

    // A /r/random or /r/randnsfw request that ApolloListEmptyState didn't
    // already point at a community (it rewrites a Random feed's first pages).
    BOOL reddit = [url.host isEqualToString:@"oauth.reddit.com"];
    BOOL isRandom = reddit && [url.path hasPrefix:@"/r/random/"];
    BOOL nsfw = reddit && [url.path hasPrefix:@"/r/randnsfw/"];
    if (!isRandom && !nsfw) return %orig;

    // Pick a random subreddit, then modify the request URL to use that subreddit, simulating a 302 redirect in Reddit's original API behaviour
    NSString *randomSubreddit = ApolloRandomPickExcluding(nsfw, nil);
    if (!randomSubreddit) return %orig;
    ApolloLog(@"[Random] %@ -> r/%@ (request rewrite)", url.path, randomSubreddit);
    NSString *urlString = [url absoluteString];
    NSString *newUrlString = [urlString stringByReplacingOccurrencesOfString:@"/random/" withString:[NSString stringWithFormat:@"/%@/", randomSubreddit]];
    newUrlString = [newUrlString stringByReplacingOccurrencesOfString:@"/randnsfw/" withString:[NSString stringWithFormat:@"/%@/", randomSubreddit]];

    NSMutableURLRequest *modifiedRequest = [request mutableCopy];
    [modifiedRequest setURL:[NSURL URLWithString:newUrlString]];
    return %orig(modifiedRequest);
}

// Imgur Delete and album creation
- (NSURLSessionDataTask*)dataTaskWithRequest:(NSURLRequest*)request completionHandler:(void (^)(NSData*, NSURLResponse*, NSError*))completionHandler {
    ApolloRedditCaptureBearerTokenFromRequest(request, @"NSURLSession dataTaskWithRequest:completionHandler:");
    ApolloDeletedCommentsHandleRequestObservation(request, @"dataTaskWithRequest:completionHandler:");

    NSURLRequest *imgChestUARequest = ApolloImgChestRequestByAddingUserAgentIfNeeded(request);
    if (imgChestUARequest) return %orig(imgChestUARequest, completionHandler);

    NSURLRequest *redditMediaSubmitRequest = ApolloRedditMaybeRewriteSubmitRequest(request);
    if (redditMediaSubmitRequest) {
        void (^wrappedSubmitCompletionHandler)(NSData *, NSURLResponse *, NSError *) = ^(NSData *data, NSURLResponse *response, NSError *error) {
            ApolloRedditTransformSubmitResponseAsync(data, redditMediaSubmitRequest, ^(NSData *transformed) {
                completionHandler(transformed.length > 0 ? transformed : data, response, error);
            });
        };
        return %orig(redditMediaSubmitRequest, wrappedSubmitCompletionHandler);
    }

    NSURLRequest *redditMediaCommentRequest = ApolloRedditMaybeRewriteCommentRequest(request);
    if (redditMediaCommentRequest) {
        void (^wrappedCompletionHandler)(NSData *, NSURLResponse *, NSError *) = ^(NSData *data, NSURLResponse *response, NSError *error) {
            ApolloRedditTransformCommentResponseAsync(data, ^(NSData *transformed) {
                completionHandler(transformed.length > 0 ? transformed : data, response, error);
            });
        };
        return %orig(redditMediaCommentRequest, wrappedCompletionHandler);
    }

    NSURL *url = [request URL];
    NSString *host = [url host];
    NSString *path = [url path];

    // Not gated on the Reddit provider setting: keyless Web JSON uploads are
    // claimed for Reddit regardless of the Media Upload Host (see
    // ApolloShouldUseCookieRedditUpload), so their multi-image albums must be
    // synthesized into Reddit galleries too. The synthesis only succeeds when
    // all of the album's member tokens map to RECORDED Reddit uploads, so a
    // genuine Imgur album (Imgur-hosted member ids) still passes through to
    // Imgur untouched. Claim by member ownership, since Comment Link Host /
    // Auto can override Media Upload Host. ImgChest has its own responder below.
    NSData *redditAlbumResponseData = completionHandler ? ApolloRedditSyntheticImgurAlbumResponseDataForRequest(request) : nil;
    if (redditAlbumResponseData.length > 0) {
        NSHTTPURLResponse *fakeHTTPResponse = [[NSHTTPURLResponse alloc] initWithURL:url
                                                                          statusCode:200
                                                                         HTTPVersion:@"HTTP/1.1"
                                                                        headerFields:@{@"Content-Type": @"application/json"}];
        void (^wrappedHandler)(NSData *, NSURLResponse *, NSError *) = ^(__unused NSData *data, __unused NSURLResponse *response, __unused NSError *error) {
            completionHandler(redditAlbumResponseData, fakeHTTPResponse, nil);
        };
        return %orig(ApolloLocalFastFailRequest(@"apollo-reddit-gallery-album"), wrappedHandler);
    }

    // ImgChest host: combine the member uploads into one multi-image ImgChest
    // post and answer the Imgur album creation with its link.
    ApolloImgChestAlbumResponder imgChestAlbumResponder = nil;
    if (completionHandler) imgChestAlbumResponder = ApolloImgChestAlbumCreationResponderForRequest(request);
    if (completionHandler && imgChestAlbumResponder) {
        __block __weak NSURLSessionDataTask *proxyTask = nil;
        void (^wrappedHandler)(NSData *, NSURLResponse *, NSError *) = ^(NSData *data, NSURLResponse *response, NSError *error) {
            if ([error.domain isEqualToString:NSURLErrorDomain] && error.code == NSURLErrorCancelled) {
                completionHandler(data, response, error);
                return;
            }
            ApolloImgChestUploadOperation *operation = imgChestAlbumResponder(completionHandler);
            ApolloImgChestAssociateOperationWithTask(operation, proxyTask);
        };
        NSURLSessionDataTask *task = %orig(ApolloLocalFastFailRequest(@"apollo-imgchest-album"), wrappedHandler);
        // Apollo resumes the returned data task only after this hook returns,
        // so the wrapper cannot run before its weak cancellation proxy is set.
        proxyTask = task;
        return task;
    }

    // Manage Uploads (issue #414): deletes of uploads this tweak created are
    // routed to their real provider (ImgChest server-side delete; Reddit and
    // merged interim entries acknowledged so they leave Apollo's list).
    if (completionHandler && ApolloUploadRegistryShouldInterceptDelete(request)) {
        void (^wrappedHandler)(NSData *, NSURLResponse *, NSError *) = ^(__unused NSData *data, __unused NSURLResponse *response, __unused NSError *error) {
            ApolloUploadRegistryHandleImgurDelete(request, completionHandler);
        };
        return %orig(ApolloLocalFastFailRequest(@"apollo-upload-registry-delete"), wrappedHandler);
    }

    // RedGIFs gif lookups: RedGIFs leaves "duration" null on some videos, and
    // Apollo's decoder then rejects the whole record and shows its error card,
    // so fill the duration in before Apollo parses the response (see
    // ApolloRedgifsMissingDuration.h). Rebinding the parameter hands the
    // repaired completion to every RedGIFs path below.
    if (completionHandler && [host isEqualToString:@"api.redgifs.com"] && [path hasPrefix:@"/v2/gifs/"]) {
        // Innermost, so it sees the response Apollo finally gets (after the
        // token retry and the duration fill): a failed lookup's card then says
        // why (see ApolloRedgifsErrorCards.xm).
        completionHandler = ApolloRedgifsCompletionRecordingLookupResult(self, request, completionHandler);
        completionHandler = ApolloRedgifsCompletionFillingMissingDuration(self, request, completionHandler,
            ^NSURLSessionDataTask *(NSURLRequest *headerRequest, ApolloRedgifsLookupCompletion headerCompletion) {
                return %orig(headerRequest, headerCompletion);
            });
    }

    if ([host isEqualToString:@"imgur-apiv3.p.rapidapi.com"] && [path hasPrefix:@"/3/album"]) {
        // Album creation needs body format conversion (form-urlencoded → JSON)
        // URL redirect and auth are handled by _onqueue_resume
        NSMutableURLRequest *modifiedRequest = [request mutableCopy];
        [modifiedRequest setURL:[NSURL URLWithString:[@"https://api.imgur.com" stringByAppendingString:path]]];
        StripRapidAPIHeaders(modifiedRequest);
        NSString *bodyString = [[NSString alloc] initWithData:modifiedRequest.HTTPBody encoding:NSUTF8StringEncoding];
        NSArray *components = [bodyString componentsSeparatedByString:@"="];
        if (components.count == 2 && [components[0] isEqualToString:@"deletehashes"]) {
            NSString *deleteHashes = components[1];
            NSArray *hashes = [deleteHashes componentsSeparatedByString:@","];
            NSDictionary *jsonBody = @{@"deletehashes": hashes};
            NSData *jsonData = [NSJSONSerialization dataWithJSONObject:jsonBody options:0 error:nil];
            [modifiedRequest setHTTPBody:jsonData];
            [modifiedRequest setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
        }
        return %orig(modifiedRequest, completionHandler);
    } else if ([host isEqualToString:@"api.redgifs.com"] && [path isEqualToString:@"/v2/oauth/client"]) {
        // Redirect to the new temporary token endpoint
        NSMutableURLRequest *modifiedRequest = [request mutableCopy];
        NSURL *newURL = [NSURL URLWithString:@"https://api.redgifs.com/v2/auth/temporary"];
        [modifiedRequest setURL:newURL];
        [modifiedRequest setHTTPMethod:@"GET"];
        [modifiedRequest setHTTPBody:nil];
        [modifiedRequest setValue:nil forHTTPHeaderField:@"Content-Type"];
        [modifiedRequest setValue:nil forHTTPHeaderField:@"Content-Length"];

        void (^newCompletionHandler)(NSData *data, NSURLResponse *response, NSError *error) = ^(NSData *data, NSURLResponse *response, NSError *error) {
            // When minting fails Apollo fails its queued lookups unsent; their
            // cards say why (see ApolloRedgifsErrorCards.xm).
            ApolloRedgifsRecordTokenMintResult(data, response, error);
            if (!error && data) {
                NSError *jsonError = nil;
                NSDictionary *json = [NSJSONSerialization JSONObjectWithData:data options:0 error:&jsonError];
                if (!jsonError && json[@"token"]) {
                    // Apollo keeps this token for the 23 hours below, but RedGIFs
                    // stops accepting it as soon as the device's IP address
                    // changes; ApolloRedgifsTokenRefresh.m swaps in a fresh one.
                    ApolloRedgifsNoteTokenIssuedToApollo(json[@"token"]);
                    // Transform response to match Apollo's format from '/v2/oauth/client'
                    NSDictionary *oauthResponse = @{
                        @"access_token": json[@"token"],
                        @"token_type": @"Bearer",
                        @"expires_in": @(82800), // 23 hours
                        @"scope": @"read"
                    };
                    NSData *transformedData = [NSJSONSerialization dataWithJSONObject:oauthResponse options:0 error:nil];
                    completionHandler(transformedData, response, error);
                    return;
                }
            }
            completionHandler(data, response, error);
        };
        return %orig(modifiedRequest, newCompletionHandler);
    } else if ([host isEqualToString:@"api.redgifs.com"] && completionHandler) {
        // Apollo's own RedGIFs API calls: re-mint the token and retry once when
        // RedGIFs rejects it with a 401 (see ApolloRedgifsTokenRefresh.h).
        // Returns nil for any request that doesn't carry Apollo's token.
        NSURLSessionDataTask *redgifsTask = ApolloRedgifsDataTaskWithTokenRefresh(request, completionHandler,
            ^NSURLSessionDataTask *(NSURLRequest *redgifsRequest, ApolloRedgifsTaskCompletion redgifsCompletion) {
                return %orig(redgifsRequest, redgifsCompletion);
            });
        if (redgifsTask) return redgifsTask;
    }
    return %orig(request, ApolloDeletedCommentsMaybeWrapCompletion(request, completionHandler));
}

// "Unproxy" Imgur requests
- (NSURLSessionDataTask *)dataTaskWithURL:(NSURL *)url completionHandler:(void (^)(NSData *, NSURLResponse *, NSError *))completionHandler {
    NSURLRequest *observeRequest = url ? [NSURLRequest requestWithURL:url] : nil;
    ApolloDeletedCommentsHandleRequestObservation(observeRequest, @"dataTaskWithURL:completionHandler:");

    if ([url.host isEqualToString:@"apollogur.download"]) {
        NSString *imageID = [url.lastPathComponent stringByDeletingPathExtension];

        NSURL *modifiedURL;

        if ([url.path hasPrefix:@"/api/image"]) {
            // Access the modified URL to get the actual data
            modifiedURL = [NSURL URLWithString:[@"https://api.imgur.com/3/image/" stringByAppendingString:imageID]];

            if (sProxyImgurDDG && completionHandler) {
                // Real metadata first: correct animated/mp4 fields mean gifs and
                // videos actually play. Synthetic static answer (DDG poster) only
                // when Imgur itself is unreachable — see the fallback block comment
                // above %hook NSURLSession.
                NSURL *fetchURL = ApolloImgurDebugSimulateBlock()
                    ? [NSURL URLWithString:@"http://127.0.0.1:1/apollo-imgur-simulated-block"]
                    : modifiedURL;
                void (^imageHandler)(NSData *, NSURLResponse *, NSError *) = ^(NSData *data, NSURLResponse *response, NSError *error) {
                    if (ApolloImgurV3ResponseLooksValid(data, response, error)) {
                        completionHandler(data, response, error);
                        return;
                    }
                    void (^answerSynthetic)(void) = ^{
                        ApolloLog(@"[ImgurProxy] Image %@ metadata fetch failed; answering with synthetic DDG response", imageID);
                        completionHandler(ApolloImgurSyntheticImageResponseData(imageID), ApolloImgurFakeJSONResponseForURL(url), nil);
                    };
                    // A dead/rate-limited personal key is indistinguishable from
                    // a regional block here; one direct keyless retry (imgur-only
                    // traffic, no third party) sorts that out before degrading to
                    // the synthetic static answer. Keyless users already tried the
                    // public ID, and the simulated block skips straight to the
                    // degraded path on purpose.
                    if (sImgurClientId.length > 0 && !ApolloImgurDebugSimulateBlock()) {
                        NSString *publicURL = [NSString stringWithFormat:@"https://api.imgur.com/3/image/%@?client_id=%@",
                            imageID, kApolloImgurPublicWebClientId];
                        NSMutableURLRequest *retryRequest = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:publicURL]];
                        retryRequest.timeoutInterval = 12.0;
                        ApolloLog(@"[ImgurProxy] Image %@ metadata failed with personal key; retrying keyless", imageID);
                        [[[NSURLSession sharedSession] dataTaskWithRequest:retryRequest
                            completionHandler:^(NSData *retryData, NSURLResponse *retryResponse, NSError *retryError) {
                            if (ApolloImgurV3ResponseLooksValid(retryData, retryResponse, retryError)) {
                                ApolloLog(@"[ImgurProxy] Image %@ loaded via direct keyless retry", imageID);
                                completionHandler(retryData, ApolloImgurFakeJSONResponseForURL(url), nil);
                            } else {
                                answerSynthetic();
                            }
                        }] resume];
                        return;
                    }
                    answerSynthetic();
                };
                return %orig(fetchURL, imageHandler);
            }
        } else if ([url.path hasPrefix:@"/api/album"]) {
            // Parse new URL format with title (/album/some-album-title-<albumid>)
            NSRange range = [imageID rangeOfString:@"-" options:NSBackwardsSearch];
            if (range.location != NSNotFound) {
                imageID = [imageID substringFromIndex:range.location + 1];
            }
            modifiedURL = [NSURL URLWithString:[@"https://api.imgur.com/3/album/" stringByAppendingString:imageID]];

            if (sProxyImgurDDG && completionHandler) {
                // Albums have no synthetic equivalent (the image list only exists
                // in this JSON), so a failed direct fetch retries through the
                // text-capable proxy before surfacing the failure.
                NSString *albumID = imageID;
                NSURL *fetchURL = ApolloImgurDebugSimulateBlock()
                    ? [NSURL URLWithString:@"http://127.0.0.1:1/apollo-imgur-simulated-block"]
                    : modifiedURL;
                void (^albumHandler)(NSData *, NSURLResponse *, NSError *) = ^(NSData *data, NSURLResponse *response, NSError *error) {
                    if (ApolloImgurV3ResponseLooksValid(data, response, error)) {
                        completionHandler(data, response, error);
                    } else {
                        ApolloImgurRetryAlbumViaTextProxy(albumID, completionHandler, data, response, error);
                    }
                };
                return %orig(fetchURL, albumHandler);
            }
        }

        if (modifiedURL) {
            return %orig(modifiedURL, completionHandler);
        }
    }
    return %orig(url, ApolloDeletedCommentsMaybeWrapCompletion(observeRequest, completionHandler));
}

%new
- (BOOL)isJSONResponse:(NSURLResponse *)response {
    if ([response isKindOfClass:[NSHTTPURLResponse class]]) {
        NSHTTPURLResponse *httpResponse = (NSHTTPURLResponse *)response;
        NSString *contentType = httpResponse.allHeaderFields[@"Content-Type"];
        if (contentType && [contentType rangeOfString:@"application/json" options:NSCaseInsensitiveSearch].location != NSNotFound) {
            return YES;
        }
    }
    return NO;
}

%end
// Implementation derived from https://github.com/EthanArbuckle/Apollo-CustomApiCredentials/blob/main/Tweak.m
// Credits to @EthanArbuckle for the original implementation

@interface __NSCFLocalSessionTask : NSObject <NSCopying, NSProgressReporting>
@end

// Mixpanel's uploads are blocked (blockedUrls), so skip the one it starts each
// time you leave Apollo. All this method does is open a background task and end
// it once that upload is done. The upload runs on a low-priority queue, so on a
// busy device the task could stay open until iOS's ~30 s limit, where iOS can
// close Apollo.
%hook _TtC8Mixpanel16MixpanelInstance

- (void)applicationDidEnterBackground:(id)notification {
    ApolloLog(@"[BlockedURLs] skipped Mixpanel's upload on leaving");
}

%end

%hook __NSCFLocalSessionTask

- (void)_onqueue_resume {
    // Grab the request url
    NSURLRequest *request =  [self valueForKey:@"_originalRequest"];
    NSURLRequest *currentRequest = [self valueForKey:@"_currentRequest"];
    ApolloRedditCaptureBearerTokenFromRequest(request, @"__NSCFLocalSessionTask _originalRequest");
    ApolloRedditCaptureBearerTokenFromRequest(currentRequest, @"__NSCFLocalSessionTask _currentRequest");

    // Observe comments requests at RESUME time as well as at task creation. Once the
    // app has been running for a while, Apollo can hand us tasks whose creation never
    // passed through the hooked dataTaskWith… selectors (seen with single-comment
    // permalink views: only the resume fired, so the Arctic warm never started and the
    // deleted comment rendered as a bare chip — issue #620 round 2). Observation is
    // cheap (parses reddit-host comments URLs only) and warming is deduped downstream.
    ApolloDeletedCommentsHandleRequestObservation(request ?: currentRequest, @"onqueue_resume");

    NSURLRequest *redditMediaRequest = ApolloRedditMaybeRewriteSubmitRequest(request) ?: ApolloRedditMaybeRewriteSubmitRequest(currentRequest);
    if (!redditMediaRequest) {
        redditMediaRequest = ApolloRedditMaybeRewriteCommentRequest(request) ?: ApolloRedditMaybeRewriteCommentRequest(currentRequest);
    }
    if (redditMediaRequest) {
        [self setValue:redditMediaRequest forKey:@"_originalRequest"];
        [self setValue:redditMediaRequest forKey:@"_currentRequest"];
        request = redditMediaRequest;
    } else if (!request) {
        request = currentRequest;
    }

    // Self-hosted notification backend rewrite. When the user has configured a
    // URL, redirect requests targeting the three legacy Apollo push hosts to
    // their own backend before the blocklist drops them. With no URL set this
    // returns nil and the legacy block-and-drop behavior below applies.
    NSURLRequest *notifBackendRequest = ApolloRewriteRequestForNotificationBackend(request);
    if (notifBackendRequest) {
        [self setValue:notifBackendRequest forKey:@"_originalRequest"];
        [self setValue:notifBackendRequest forKey:@"_currentRequest"];
        %orig;
        return;
    }

    NSURL *requestURL = request.URL;
    NSString *requestString = requestURL.absoluteString;

    // Drop blocked URLs. Nothing is sent, and the task never answers.
    //
    // Mixpanel is the exception: it waits for each upload with no timeout, so
    // its first one, at launch, held up its queue for the rest of the session,
    // and every later upload (one a minute) stayed in memory behind it.
    // Cancelling still sends nothing, but the upload fails at once and Mixpanel
    // spaces out its own retries, up to 10 minutes apart.
    for (NSString *blockedUrl in blockedUrls) {
        if ([requestString containsString:blockedUrl]) {
            if ([blockedUrl isEqualToString:@"api.mixpanel.com"]) {
                ApolloLog(@"[BlockedURLs] cancelled a Mixpanel upload");
                [(NSURLSessionTask *)self cancel];
            }
            return;
        }
    }
    if (sBlockAnnouncements && [requestString containsString:announcementUrl]) {
        return;
    }

    // Reddit Tracking (ApolloRedditTracking.h): a Reddit request that carries an
    // account's token must not also send, or store, the visitor cookies Reddit
    // set on other requests, or the same cookie ends up on two accounts' calls.
    // RedditKit's own requests already have cookie handling off, so this only
    // changes the requests sent around it on a default session (nil = send as
    // is). Upload tasks are left alone: swapping their request drops the body
    // attached to the task (see the Imgur branch below).
    if (![(id)self isKindOfClass:[NSURLSessionUploadTask class]]) {
        NSURLRequest *cookieFreeRequest = ApolloRedditTrackingRequestWithoutSharedCookies(request);
        if (cookieFreeRequest) {
            [self setValue:cookieFreeRequest forKey:@"_originalRequest"];
            [self setValue:cookieFreeRequest forKey:@"_currentRequest"];
            request = cookieFreeRequest;
        }
    }

    // Redirect RapidAPI-proxied Imgur requests to direct Imgur API.
    // This handles upload tasks (where body data is attached to the task, not the request)
    // as well as any other Imgur requests not caught by NSURLSession data task hooks.
    if ([requestURL.host isEqualToString:@"imgur-apiv3.p.rapidapi.com"]) {
        NSMutableURLRequest *mutableRequest = [request mutableCopy];
        NSString *newURLString = [requestString stringByReplacingOccurrencesOfString:@"imgur-apiv3.p.rapidapi.com" withString:@"api.imgur.com"];
        [mutableRequest setURL:[NSURL URLWithString:newURLString]];
        [mutableRequest setValue:[@"Client-ID " stringByAppendingString:ApolloImgurEffectiveClientIdForMethod(request.HTTPMethod)] forHTTPHeaderField:@"Authorization"];
        StripRapidAPIHeaders(mutableRequest);
        if ([requestURL.path isEqualToString:@"/3/image"]) {
            [mutableRequest setValue:@"image/jpeg" forHTTPHeaderField:@"Content-Type"];
        }
        [self setValue:mutableRequest forKey:@"_originalRequest"];
        [self setValue:mutableRequest forKey:@"_currentRequest"];
    } else if ([requestURL.host isEqualToString:@"api.imgur.com"]) {
        // Already redirected — either by the branch above (re-entry) or by NSURLSession
        // data task hooks (album creation, apollogur unproxy).
        // Only modify if auth not already set: redundant mutableCopy+setValue on upload
        // tasks disrupts the internal body data reference, causing empty uploads.
        NSString *existingAuth = [request valueForHTTPHeaderField:@"Authorization"];
        // Requests whose URL already carries ?client_id= are the keyless
        // retries above — the URL-borne ID is authoritative, so don't stamp
        // the (possibly dead) personal key over it.
        BOOL urlCarriesClientId = requestURL.query != nil && [requestURL.query rangeOfString:@"client_id="].location != NSNotFound;
        if (![existingAuth hasPrefix:@"Client-ID "] && !urlCarriesClientId) {
            NSMutableURLRequest *mutableRequest = [request mutableCopy];
            [mutableRequest setValue:[@"Client-ID " stringByAppendingString:ApolloImgurEffectiveClientIdForMethod(request.HTTPMethod)] forHTTPHeaderField:@"Authorization"];
            StripRapidAPIHeaders(mutableRequest);
            if ([requestURL.path isEqualToString:@"/3/image"]) {
                [mutableRequest setValue:@"image/jpeg" forHTTPHeaderField:@"Content-Type"];
            }
            [self setValue:mutableRequest forKey:@"_originalRequest"];
            [self setValue:mutableRequest forKey:@"_currentRequest"];
        }
    } else if ([requestURL.host isEqualToString:@"oauth.reddit.com"] || [requestURL.host isEqualToString:@"www.reddit.com"]) {
        // Probe-tagged requests (fragment marker) are our OWN self-authored
        // traffic — session probes, upload leases, the social-links scrape GETs.
        // They authenticate themselves and pick their User-Agent deliberately
        // (stamping the app UA here made Reddit render device=mobile, which
        // drops the server-side markup the scrapers parse) — leave them alone.
        if (ApolloWebJSONURLIsProbe(requestURL)) {
            %orig;
            return;
        }

        // Houston trial (ApolloHouston.h): an API-Key-Free account's read
        // that Houston has an endpoint for goes out without the rewrite, for
        // ApolloHoustonProtocol, which answers it from the GraphQL API or
        // sends it again through the rewrite below. nil when Houston isn't
        // built in or doesn't take it. (It also notes writes: see the header.)
        NSURLRequest *houstonRequest = ApolloHoustonClaimRequest(request);
        if (houstonRequest) {
            [self setValue:houstonRequest forKey:@"_originalRequest"];
            [self setValue:houstonRequest forKey:@"_currentRequest"];
            %orig;
            return;
        }

        // Web JSON spike: when the flag is on, whitelisted listing reads are
        // re-pointed at cookie-authenticated www.reddit.com/...json instead of
        // the oauth host (see ApolloWebJSON.m). Returns nil when off/not
        // applicable, leaving the existing oauth behavior untouched.
        NSURLRequest *webJSONRequest = ApolloWebJSONRewriteRequest(request);
        if (webJSONRequest) {
            [self setValue:webJSONRequest forKey:@"_originalRequest"];
            [self setValue:webJSONRequest forKey:@"_currentRequest"];
            %orig;
            return;
        }

        NSMutableURLRequest *mutableRequest = [request mutableCopy];
        NSString *customUA = [sUserAgent length] > 0 ? sUserAgent : defaultUserAgent;
        [mutableRequest setValue:customUA forHTTPHeaderField:@"User-Agent"];

        // Reddit now returns 403 for unauthenticated www.reddit.com/api/info.json
        // requests, which Apollo issues natively to populate the Recently Read list
        // (no Authorization header, browser UA). Reroute those to the authenticated
        // oauth.reddit.com host with the captured bearer token so the list loads.
        if ([requestURL.host isEqualToString:@"www.reddit.com"]
            && [requestURL.path containsString:@"/api/info"]
            && sLatestRedditBearerToken.length > 0
            && [[request valueForHTTPHeaderField:@"Authorization"] length] == 0) {
            NSURLComponents *components = [NSURLComponents componentsWithURL:requestURL resolvingAgainstBaseURL:NO];
            components.host = @"oauth.reddit.com";
            NSURL *oauthURL = components.URL;
            if (oauthURL) {
                [mutableRequest setURL:oauthURL];
                [mutableRequest setValue:[@"Bearer " stringByAppendingString:sLatestRedditBearerToken] forHTTPHeaderField:@"Authorization"];
                ApolloLog(@"[RecentlyRead] Rerouted unauthenticated info.json to oauth.reddit.com");
            }
        }
        // API-key accounts: /api/info and /api/morechildren go by their /.json
        // form once oauth.reddit.com refused their usual path this launch
        // (ApolloWebJSONRoutes.h), whoever sends them. RedditKit's are already
        // sent that way (ApolloWebJSONIdentity.xm); this covers the direct
        // lookups too (link previews, Hidden & Deleted, URL search, the Recently
        // Read reroute above). Refusals are noted in _onqueue_didFinishWithError.
        if ([mutableRequest.URL.host isEqualToString:@"oauth.reddit.com"]) {
            NSString *readPath = mutableRequest.URL.path ?: @"";
            NSString *sendPath = ApolloOAuthReadPathToSend(mutableRequest.HTTPMethod ?: @"GET", readPath);
            if (![sendPath isEqualToString:readPath]) {
                NSURLComponents *components = [NSURLComponents componentsWithURL:mutableRequest.URL resolvingAgainstBaseURL:NO];
                components.path = sendPath;
                if (components.URL) [mutableRequest setURL:components.URL];
            }
        }
#if APOLLO_SIM_BUILD
        ApolloWebJSONSimBlockOAuthRead(mutableRequest);
#endif

        // Reddit Tracking again, on the request as it will be sent. The rule
        // near the top of this hook only acts on a request that already
        // carries a token, and the Recently Read reroute above adds one after
        // it has looked. Does nothing when that rule already handled the
        // request, or when Keep Reddit Cookies is on.
        ApolloRedditTrackingWithholdSharedCookies(mutableRequest);

        [self setValue:mutableRequest forKey:@"_originalRequest"];
        [self setValue:mutableRequest forKey:@"_currentRequest"];
    } else if (sProxyImgurDDG
               && ([requestURL.host isEqualToString:@"imgur.com"] || [requestURL.host hasSuffix:@".imgur.com"])
               && ![requestURL.host isEqualToString:@"api.imgur.com"]) {
        // Proxy direct Imgur content URLs through DuckDuckGo. DDG can't serve .mp4/.gifv,
        // so rewrite those to .gif first.
        NSString *imgurURL = requestString;
        if ([imgurURL hasSuffix:@".mp4"] || [imgurURL hasSuffix:@".gifv"]) {
            imgurURL = [[imgurURL stringByDeletingPathExtension] stringByAppendingPathExtension:@"gif"];
        }
        NSString *proxyURLString = [@"https://external-content.duckduckgo.com/iu/?u=" stringByAppendingString:
            [imgurURL stringByAddingPercentEncodingWithAllowedCharacters:[NSCharacterSet URLQueryAllowedCharacterSet]]];
        NSMutableURLRequest *mutableRequest = [request mutableCopy];
        [mutableRequest setURL:[NSURL URLWithString:proxyURLString]];
        [self setValue:mutableRequest forKey:@"_originalRequest"];
        [self setValue:mutableRequest forKey:@"_currentRequest"];
        ApolloLog(@"[ImgurProxy] Proxying %@ via DuckDuckGo", requestString);
    }

    %orig;
}

// Response-side observation for Web JSON session-expiry detection. Every task's
// completion passes through here; ApolloWebJSONNoteResponse only reacts when Web
// JSON mode is on and a cookie-authed www.reddit.com request came back as
// Reddit's 403 HTML block page (signalling the harvested cookie expired). It's a
// cheap predicate when the flag is off, so this is safe on the hot path.
- (void)_onqueue_didFinishWithError:(id)error {
    NSURLSessionTask *task = (NSURLSessionTask *)self;
    // The request as sent (the rewrite above installs it as both). After a
    // redirect, such as Old Reddit's sign-in gate, the current request is
    // the redirect target, whose path isn't the read's.
    NSURLRequest *sent = task.originalRequest ?: task.currentRequest;
    // oauth.reddit.com's block page for an API-key account's /api/info or
    // /api/morechildren: later reads of that endpoint go by its /.json form
    // (ApolloOAuthReadPathToSend). API-Key-Free reads routed to oauth (they
    // carry the rewrite's account marker, ApolloWebJSONRouteFromURL >= 0) are
    // left to their own route table, which already tries the next route.
    if ([sent.URL.host isEqualToString:@"oauth.reddit.com"] && ApolloWebJSONRouteFromURL(sent.URL) < 0
        && [task.response isKindOfClass:[NSHTTPURLResponse class]]) {
        NSString *dotJSONPath = ApolloOAuthReadPathAfterResponse(sent.HTTPMethod ?: @"GET", sent.URL.path ?: @"/",
                                                                 (NSHTTPURLResponse *)task.response, NULL);
        if (dotJSONPath) {
            ApolloLog(@"[OAuthReads] oauth.reddit.com sent Reddit's block page for %@ %@; later reads go by %@",
                      sent.HTTPMethod ?: @"GET", sent.URL.path, dotJSONPath);
        }
    }
    if (sWebJSONEnabled) {
        ApolloWebJSONNoteResponse(sent, task.response);
    }
    %orig;
}

%end

// Sideloaded builds have no App Store receipt, so SKReceiptRefreshRequest always
// fails and Apollo shows "Unable to retrieve receipt information..." when the user
// tries to enable notifications. Intercept start and immediately call the success
// delegate callback so Apollo's Ultra check passes without hitting the App Store.
%hook SKReceiptRefreshRequest
- (void)start {
    ApolloLog(@"[StoreKit] SKReceiptRefreshRequest intercepted — faking success for sideloaded build");
    id<SKRequestDelegate> delegate = self.delegate;
    if ([delegate respondsToSelector:@selector(requestDidFinish:)]) {
        [delegate requestDidFinish:self];
    }
}
%end

// Sideloaded builds signed without a paid Apple Developer team never receive an
// `aps-environment` entitlement, so APNs registration always fails with
// NSCocoaErrorDomain 3000 ("no valid 'aps-environment' entitlement string found
// for application"). Apollo surfaces that raw error as an alarming "Error
// Loading Notifications — contact developer" alert — telling users to contact a
// developer about something no developer can fix at runtime.
//
// APNs genuinely can't deliver without the entitlement, so by default we
// (1) swallow *only* this specific, unfixable error here so the scary alert
// never appears, and (2) replace the Notifications settings screen with a
// clear explanation (see the NotificationsViewController hook below).
// Genuine, transient failures (offline, rate limiting, …) fall through to
// %orig and keep their original error so real problems still surface.
//
// With Bark mode active (see ApolloBarkNotifications.h) the failure instead
// becomes the trigger for the synthetic registration: Apollo attempted a real
// registration (so its token-fetch completions are queued and this callback
// arrives on the main thread), and we answer it with the persistent synthetic
// token. Apollo then runs its ENTIRE native registration/notification-
// settings/watcher flow unmodified — POST /v1/device and friends fire at the
// legacy hosts and are rewritten to the self-hosted backend, where the device
// registers with transport=bark and delivery happens via the Bark app.
%hook _TtC6Apollo11AppDelegate
- (void)application:(UIApplication *)application didFailToRegisterForRemoteNotificationsWithError:(NSError *)error {
    if (ApolloErrorIsMissingPushEntitlement(error)) {
        if (ApolloBarkModeActive()) {
            NSData *token = ApolloBarkSyntheticTokenData();
            if (token) {
                ApolloLog(@"[Bark] No aps-environment entitlement but Bark mode is active — answering the failed registration with the synthetic device token so Apollo's native notification flow proceeds.");
                // _TtC6Apollo11AppDelegate is only forward-declared; the
                // protocol cast gives clang the selector signature.
                [(id<UIApplicationDelegate>)self application:application didRegisterForRemoteNotificationsWithDeviceToken:token];
                return;
            }
        }
        ApolloLog(@"[Push] Missing aps-environment entitlement (free-account sideload) — push can never be delivered on this build. Suppressing the misleading registration error; the Notifications screen explains why instead.");
        return;
    }
    %orig;
}

// If a REAL APNs token ever arrives (the user re-signed with a paid dev
// account), the synthetic Bark device row on the backend becomes a stale
// duplicate: Bark send failures deliberately never delete device rows, so
// without this the user would get every notification twice (Bark + APNs).
// Delete the synthetic registration before letting Apollo register the real
// token.
- (void)application:(UIApplication *)application didRegisterForRemoteNotificationsWithDeviceToken:(NSData *)deviceToken {
    if (deviceToken.length > 0) {
        NSMutableString *hex = [NSMutableString stringWithCapacity:deviceToken.length * 2];
        const uint8_t *bytes = (const uint8_t *)deviceToken.bytes;
        for (NSUInteger i = 0; i < deviceToken.length; i++) {
            [hex appendFormat:@"%02x", bytes[i]];
        }
        // Stash the device's backend identity so the settings UI can flip the
        // row's transport directly (ApolloBarkSyncBackendDeviceTransport) —
        // Apollo itself only re-registers on launch.
        [[NSUserDefaults standardUserDefaults] setObject:hex forKey:UDKeyLastDeviceTokenHex];
        NSString *synthetic = [[NSUserDefaults standardUserDefaults] stringForKey:UDKeyBarkSyntheticDeviceToken];
        if (synthetic.length > 0 && ![hex isEqualToString:synthetic]) {
            ApolloLog(@"[Bark] Real APNs token arrived; retiring the synthetic Bark device registration.");
            ApolloBarkDeleteBackendDevice(synthetic);
            // One-shot: drop the stored token so this doesn't refire every
            // launch. A later free re-sign just generates a fresh one.
            [[NSUserDefaults standardUserDefaults] removeObjectForKey:UDKeyBarkSyntheticDeviceToken];
        }
    }
    %orig;
}
%end

// Bark notifications carry the user's selected Apollo app icon via an
// ?icon= parameter on the push URL (see ApolloBarkEffectivePushURL). The
// selection lives in UIApplication.alternateIconName, which is main-thread
// UI state — mirror it into defaults so the URL builders can read it from
// the URLSession rewrite queue, and re-sync the backend device row the
// moment the user picks a new icon so the very next notification wears it.
%hook UIApplication
- (void)setAlternateIconName:(NSString *)name completionHandler:(void (^)(NSError *error))completionHandler {
    void (^wrapped)(NSError *) = ^(NSError *error) {
        if (!error) {
            ApolloLGConfirmSuccessfulSystemIconChange(name);
            BOOL changed = ApolloBarkNoteSelectedIconName(name);
            if (changed && ApolloBarkModeActive()) {
                ApolloBarkSyncBackendDeviceTransport();
            }
        }
        if (completionHandler) {
            completionHandler(error);
        }
    };
    %orig(name, wrapped);
}
%end

// Launch-time capture of the icon selection: covers the first run after the
// tweak update (nothing mirrored yet) and any change that didn't go through
// the hook above. Runs on the main queue because alternateIconName is UI
// state; a same-launch registration racing ahead of this simply uses the
// previous launch's mirrored value, which the sync below then corrects.
static void ApolloBarkCaptureInitialIconSelection(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        BOOL changed = ApolloBarkNoteSelectedIconName([UIApplication sharedApplication].alternateIconName);
        if (changed && ApolloBarkModeActive()) {
            ApolloBarkSyncBackendDeviceTransport();
        }
    });
}

// Apollo's Notifications settings are a dead end in two cases, and showing the
// working-looking controls would only give folks false hope, so we replace the
// screen's contents with a clear, non-interactive explanation:
//
// - No `aps-environment` entitlement (a free-account sideload): every toggle
//   ends in the suppressed registration error above and nothing can deliver.
// - Push-capable signing (a paid-account or store-signed sideload such as
//   FlareStore) but no self-hosted notification backend: the screen waits on
//   requests to the legacy push hosts, which the blocklist cancels, so it can
//   never load (issue #828 — previously an endless spinner).
//
// Bark mode implies a configured backend and makes the stock screen fully
// functional, so it is always left alone.
//
// `_TtC6Apollo27NotificationsViewController` is only forward-declared here, so
// the install logic lives in a C helper taking a plain UIViewController*.
static void ApolloInstallNotificationsUnavailableOverlay(UIViewController *controller) {
    // 'APNU' — unique enough to find our overlay again without a second add.
    static const NSInteger kApolloNotificationsUnavailableTag = 0x41504E55;
    UIView *root = controller.view;
    if (!root) {
        return;
    }

    BOOL hasReason = NO;
    ApolloNotificationsUnavailableReason reason = ApolloNotificationsUnavailableReasonNoPushEntitlement;
    if (ApolloBarkModeActive()) {
        hasReason = NO;
    } else if (!ApolloPushNotificationsSupported()) {
        hasReason = YES;
        reason = ApolloNotificationsUnavailableReasonNoPushEntitlement;
    } else if (!ApolloIsNotificationBackendConfigured()) {
        hasReason = YES;
        reason = ApolloNotificationsUnavailableReasonNoBackend;
    }

    // The backend/Bark settings can change while this controller stays alive,
    // so re-evaluate on every appearance: drop a stale overlay, and rebuild one
    // whose reason no longer matches.
    UIView *existing = [root viewWithTag:kApolloNotificationsUnavailableTag];
    if (existing) {
        NSNumber *existingReason = objc_getAssociatedObject(existing, &kApolloNotificationsUnavailableTag);
        if (hasReason && existingReason.integerValue == reason) {
            return;
        }
        [existing removeFromSuperview];
    }
    if (!hasReason) {
        return;
    }

    UIView *overlay = ApolloMakeNotificationsUnavailableView(reason);
    if (!overlay) {
        return;
    }
    overlay.tag = kApolloNotificationsUnavailableTag;
    objc_setAssociatedObject(overlay, &kApolloNotificationsUnavailableTag, @(reason), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    overlay.translatesAutoresizingMaskIntoConstraints = NO;
    [root addSubview:overlay];
    [root bringSubviewToFront:overlay];
    [NSLayoutConstraint activateConstraints:@[
        [overlay.topAnchor constraintEqualToAnchor:root.topAnchor],
        [overlay.bottomAnchor constraintEqualToAnchor:root.bottomAnchor],
        [overlay.leadingAnchor constraintEqualToAnchor:root.leadingAnchor],
        [overlay.trailingAnchor constraintEqualToAnchor:root.trailingAnchor],
    ]];
    ApolloLog(@"[Push] Notifications screen can't work on this install (reason=%ld: %@) — showing the 'unavailable' explanation.",
              (long)reason,
              reason == ApolloNotificationsUnavailableReasonNoBackend ? @"no notification backend configured" : @"no aps-environment entitlement");
}

%hook _TtC6Apollo27NotificationsViewController
- (void)viewDidLoad {
    %orig;
    ApolloInstallNotificationsUnavailableOverlay((UIViewController *)self);
}
- (void)viewDidAppear:(BOOL)animated {
    %orig;
    ApolloInstallNotificationsUnavailableOverlay((UIViewController *)self);
}
%end

// Sideloaded builds have no App Store presence, so review prompts serve no purpose
// and fire repeatedly without the App Store's rate limiting. Suppress both APIs.
%hook SKStoreReviewController
+ (void)requestReview {
    os_log_debug(ApolloFixLog(), "[ApolloFix] [StoreKit] Suppressing SKStoreReviewController requestReview");
}
+ (void)requestReviewInScene:(UIWindowScene *)windowScene {
    os_log_debug(ApolloFixLog(), "[ApolloFix] [StoreKit] Suppressing SKStoreReviewController requestReviewInScene:");
}
%end

// ApolloActiveAccountUsername() caches the expensive RedditAccounts2 decode.
// Invalidate it synchronously at the two persisted selection write points so a
// request made immediately after an account switch cannot observe the previous
// identity. These hooks are deliberately key-scoped and otherwise transparent;
// they compose with the theme/auto-hide NSUserDefaults hooks in other modules.
static BOOL ApolloDefaultsKeyChangesActiveAccount(NSString *key) {
    return [key isEqualToString:@"RedditAccounts2"] ||
           [key isEqualToString:@"CurrentRedditAccountIndex"];
}

static BOOL ApolloDefaultsKeyChangesSelectedAccount(NSString *key) {
    return [key isEqualToString:@"CurrentRedditAccountIndex"];
}

static BOOL ApolloDefaultsKeyChangesAccountCollection(NSString *key) {
    return [key isEqualToString:@"RedditAccounts2"];
}

// Apollo's group-suite unlock flags. One table so the launch verification and
// the launch write cannot drift apart — a key present in only one of them would
// either be written and never checked, or checked and never written.
static NSString *const kApolloGroupUnlockFlags[] = {
    // Ultra/Pro flags
    @"UMigrationOccurred",
    @"ProMigrationOccurred",
    @"SPMigrationOccurred",
    @"CommMigrationOccurred",
    // Secret icon flags
    @"HasUnlockedBeanVault",  // Beans (Black Friday 2022)
    @"SlothkunUnlocked",      // Slothkun
    @"iJustineUnlocked",      // iJustine (sekrit: wrappingpaper)
    @"UnitedStatesUnlocked",  // America! (sekrit: america)
    @"UnitedStates2Unlocked", // Super America (sekrit: superamerica)
    @"UnitedKingdomUnlocked", // UK (sekrit: hughlaurie)
    @"TLDTodayUnlocked",      // Yo. Jonathan Here. (sekrit: tld/jellyfish/crispy)
    @"ApolloBookProUnlocked", // ApolloBook Pro (sekrit: apollobookpro)
    @"UnlockedWallpapers",    // Wallpapers
    @"ATPUnlocked",           // ATP (sekrit: atp)
    @"PhilUnlocked",          // Phil Schiller (sekrit: phil/throatpunch)
    @"CanadaUnlocked",        // Canada D'Eh (sekrit: canadadeh)
    @"UkraineUnlocked",       // Ukraine (sekrit: ukraine)
    @"ErnestUnlocked",        // Ernest (sekrit: ernest)
    @"SusUnlocked",           // Sus/Among Us (sekrit: sus)
    @"Dave2DUnlocked",        // Dave2D (sekrit: dave2d)
    @"MKBHDUnlocked",         // MKBHD (sekrit: keith)
    @"PeachyUnlocked",        // Peachy (sekrit: neonpeach)
    @"LinusUnlocked",         // Linus Tech Tips (sekrit: livelaughliao)
    @"AndruUnlocked",         // Andru Edwards (sekrit: andru/prowrestler)
    @"EAPUnlocked",           // Icons Drop Test (sekrit: everythingapplepro)
    @"ReneUnlocked",          // Rene Ritchie (sekrit: rene/montrealbagels)
    @"SnazzyUnlocked",        // Snazzy Labs (sekrit: margaret)
};
static const size_t kApolloGroupUnlockFlagCount =
    sizeof(kApolloGroupUnlockFlags) / sizeof(kApolloGroupUnlockFlags[0]);

// The version stamp alone is not enough to skip the writes: anything that clears
// one flag without clearing the stamp would leave that unlock off until the next
// tweak version. Reads of an already-loaded preferences domain are cheap, so
// verify every flag and let a cleared one heal itself on the next launch.
static BOOL ApolloGroupUnlockFlagsAllSet(NSUserDefaults *suite) {
    for (size_t i = 0; i < kApolloGroupUnlockFlagCount; i++) {
        if (![suite boolForKey:kApolloGroupUnlockFlags[i]]) return NO;
    }
    return YES;
}

static BOOL ApolloDefaultsKeyChangesNativeFavorites(NSString *key) {
    return [key isEqualToString:UDKeyApolloFavoriteSubreddits];
}

%hook NSUserDefaults

- (void)setObject:(id)value forKey:(NSString *)key {
    // Apollo's subreddit icon tracker saves only this launch's icons over the
    // stored ones; keep the rest (see ApolloNativeSubredditIcons.h).
    id saveValue = ApolloNativeSubredditIconValueForSave(self, value, key);
    if (saveValue != value) {
        ApolloLog(@"[SubredditIcons] tracker saved %lu icons; kept the saved ones it dropped (%lu in all)",
                  (unsigned long)ApolloNativeSubredditIconNames(value).count,
                  (unsigned long)ApolloNativeSubredditIconNames(saveValue).count);
    }
    %orig(saveValue, key);
    if (ApolloDefaultsKeyChangesActiveAccount(key)) {
        ApolloInvalidateActiveAccountUsernameCache();
    }
    // Do not project on a RedditAccounts2-only write: account reordering can
    // persist the reordered array before its matching index, making the old
    // numeric index briefly point at the wrong username. The selection write
    // below, or Apollo's eventual account notification, sees the coherent pair.
    if (ApolloDefaultsKeyChangesSelectedAccount(key)) {
        ApolloPerAccountFavoritesAccountStateDidChange();
    }
    if (ApolloDefaultsKeyChangesAccountCollection(key)) {
        ApolloPerAccountFavoritesAccountsCollectionDidChange();
    }
    if (ApolloDefaultsKeyChangesNativeFavorites(key)) {
        ApolloPerAccountFavoritesNativeFavoritesDidChange();
        ApolloFavoritesSortingSchedule();
    }
}

- (void)setInteger:(NSInteger)value forKey:(NSString *)key {
    %orig;
    if (ApolloDefaultsKeyChangesActiveAccount(key)) {
        ApolloInvalidateActiveAccountUsernameCache();
    }
    if (ApolloDefaultsKeyChangesSelectedAccount(key)) {
        ApolloPerAccountFavoritesAccountStateDidChange();
    }
}

- (void)removeObjectForKey:(NSString *)key {
    %orig;
    if (ApolloDefaultsKeyChangesActiveAccount(key)) {
        ApolloInvalidateActiveAccountUsernameCache();
    }
    if (ApolloDefaultsKeyChangesSelectedAccount(key)) {
        ApolloPerAccountFavoritesAccountStateDidChange();
    }
    if (ApolloDefaultsKeyChangesAccountCollection(key)) {
        ApolloPerAccountFavoritesAccountsCollectionDidChange();
    }
    if (ApolloDefaultsKeyChangesNativeFavorites(key)) {
        ApolloPerAccountFavoritesNativeFavoritesDidChange();
        ApolloFavoritesSortingSchedule();
    }
}

%end

// AccountManager updates its live Swift selection, posts this notification,
// and only then persists CurrentRedditAccountIndex asynchronously. Project the
// live account's favorites before any notification observer sees the old list;
// the module's observer remains as an idempotent fallback.
%hook NSNotificationCenter

- (void)postNotificationName:(NSNotificationName)name object:(id)object {
    if ([name isEqualToString:@"com.christianselig.RedditCurrentAccountChanged"] ||
        [name isEqualToString:@"com.christianselig.RedditAccountChanged"]) {
        ApolloPerAccountFavoritesLiveAccountStateDidChange();
    }
    %orig;
}

%end

// Reddit API can returns "error" as a dict (e.g. {"reason":"UNAUTHORIZED",...})
// instead of a numeric code. Multiple Apollo code paths call [dict[@"error"] integerValue]
// on the response, including unhookable block invokes. Adding integerValue to NSDictionary
// prevents the unrecognized selector crash everywhere; returning 0 means no error code
// matches, so normal error handling proceeds.
%hook NSDictionary
%new
- (NSInteger)integerValue {
    return 0;
}
%end

// Reddit refusing the active API-Key-Free session (#1163, #1225): say so, rather
// than leave a feed that won't load spinning with no explanation. Shown when the
// limit starts (ApolloWebJSONSessionRateLimitedNotification) and once more on
// coming back to the app after a while away while it still holds (see %ctor).
// At most once every 30s. Main thread.
static void ApolloShowRedditRateLimitToast(NSTimeInterval seconds) {
    static NSTimeInterval sLastShownAt = 0;
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    if (now - sLastShownAt < 30.0) return;
    sLastShownAt = now;
    NSString *detail = seconds < 60.0
        ? @"Try again in under a minute"
        : [NSString stringWithFormat:@"Try again in about %lu min", (unsigned long)ceil(seconds / 60.0)];
    ApolloShowToastWithStyle(@"Reddit Rate Limit Reached", detail, ApolloToastStyleError, @"exclamationmark.triangle");
}

// MARK: - Constructor
%ctor {
    // Local crash recording installs before anything else in the tweak (and
    // long before Apollo's app code, whose Bugsnag start is separately
    // no-op'd in ApolloCrashBugsnagNeutralize.xm). KSCrash handlers can only
    // be configured once per process, so this must not move later.
    @autoreleasepool {
        [[ApolloCrashManager sharedManager] installCrashRecorderIfEnabled];
        // Update saved icons before Apollo's native tracker loads them.
        ApolloSubredditPrepareNativeIcons();
        [ApolloCrashContext start];
        [[ApolloCrashPromptCoordinator sharedCoordinator] start];
    }

    subredditListCache = [NSCache new];
    subredditListCache.countLimit = 16;
    subredditListPersistentCache = [NSMutableDictionary dictionary];
    subredditListFetchesInFlight = [NSMutableSet set];
    subredditListFetchCompletions = [NSMutableDictionary dictionary];
    subredditListFetchBypassesCache = [NSMutableDictionary dictionary];
    subredditListForcedFetchCompletions = [NSMutableDictionary dictionary];

    NSDictionary *defaultValues = @{UDKeyBlockAnnouncements: @YES,
                                    UDKeyEnableFLEX: @NO,
                                    UDKeyAutomaticBackupsEnabled: @NO,
                                    UDKeyHolidaySnowfallEnabled: @NO,
                                    UDKeyHolidaySnowCapEnabled: @NO,
                                    UDKeyHolidayTabIconsEnabled: @NO,
                                    UDKeyHolidayFeedIconsEnabled: @NO,
                                    UDKeyHolidaySnowfallAmount: @0.5,
                                    UDKeyHolidayButtonsEnabled: @NO,
                                    UDKeyHolidayCrystalLoaderEnabled: @NO,
                                    UDKeyHolidayCandyCaneThreadsEnabled: @NO,
                                    UDKeyHolidayPeppermintJumpEnabled: @NO,
                                    UDKeyHolidayHollyFlairsEnabled: @NO,
                                    UDKeyHolidayLightsEnabled: @NO,
                                    UDKeyAutomaticBackupIntervalDays: @3,
                                    UDKeyAutomaticBackupDestination: @0,
                                    UDKeyCrashCaptureEnabled: @YES,
                                    UDKeySendRedditDeviceID: @NO,
                                    UDKeyKeepRedditCookies: @NO,
                                    UDKeyTrendingSubredditsLimit: @"5",
                                    UDKeyRecentlyVisitedSubredditsLimit: @"5",
                                    UDKeySearchTabSectionOrder: @[@"trending", @"random", @"recent"],
                                    UDKeyShowRandNsfw: @NO,
                                    UDKeyRandomSubredditsSource: defaultRandomSubredditsSource,
                                    UDKeyRandNsfwSubredditsSource: @"",
                                    UDKeyTrendingSubredditsSource: defaultTrendingSubredditsSource,
                                    UDKeyReadPostMaxCount: @0,
                                    UDKeySubredditListEnhancements: @YES,
                                    UDKeySubredditFeedIconStyle: @(ApolloSubredditFeedIconStyleClassic),
                                    UDKeySubredditFeedLayout: @(ApolloSubredditFeedLayoutRows),
                                    UDKeyPerAccountFavoritesEnabled: @NO,
                                    UDKeySortFavoritesAlphabetically: @NO,
                                    UDKeyModernSubredditDividers: @YES,
                                    UDKeyTapToRevealDeletedComments: @NO,
                                    UDKeyPassiveDeletedComments: @NO,
                                    UDKeyEnableFlairColors: @NO,
                                    UDKeyBoldPostTitles: @NO,
                                    UDKeyFeedTextPostThumbnails: @YES,
                                    UDKeyRestoreReadingSession: @NO,
                                    UDKeyFeedGalleryCarousel: @YES,
                                    UDKeyFeedGalleryEdgeSwipeNav: @NO,
                                    UDKeyGalleryAutoplayVideos: @YES,
                                    UDKeyGalleryAutoplayGIFs: @YES,
                                    UDKeyForwardSwipeForgetAfterScrolling: @NO,
                                    UDKeySwipeUpForComments: @NO,
                                    UDKeySportsClipsInlineVideo: @YES,
                                    UDKeyDevvitInteractivePosts: @NO,
                                    UDKeyDevvitFeedWidgets: @YES,
                                    UDKeyFloatingPostTabs: @NO,
                                    UDKeyAnimeLookupEnabled: @NO,
                                    UDKeyAnimeTrackerLinks: @YES,
                                    UDKeyFloatingPostTabsMagnet: @YES,
                                    UDKeyFloatingPostTabsPreview: @YES,
                                    UDKeyFloatingPostTabsOutside: @NO,
                                    UDKeyPreferredGIFFallbackFormat: @1,
                                    UDKeyUnmuteCommentsVideos: @0,
                                    UDKeyUnmuteFeedVideos: @0,
                                    UDKeyFeedVideosUnmutedMemory: @NO,
                                    UDKeyFeedVideoScrubber: @NO,
                                    UDKeyFeedVideoScrollSmoothing: @YES,
                                    UDKeyVideoHoldSpeedEnabled: @YES,
                                    UDKeyVideoHoldSpeed: @2.0,
                                    UDKeyProxyImgurDDG: @NO,
                                    UDKeyImageChestAPIToken: @"",
                                    UDKeyGiphyAPIKey: @"",
                                    UDKeyEnableInlineImages: @YES,
                                    UDKeyEnableChatMedia: @YES,
                                    UDKeyInlineImageAlignment: @(ApolloInlineImageAlignmentCenter),
                                    UDKeyAutoplayInlineGIFs: @(ApolloAutoplayInlineGIFModeDefault),
                                    UDKeyInlineMediaSizePercent: @100,
                                    UDKeyInlineMediaPreviewPinned: @YES,
                                    UDKeyLinkPreviewBodyMode: @(ApolloLinkPreviewModeFull),
                                    UDKeyLinkPreviewCommentsMode: @(ApolloLinkPreviewModeFull),
                                    UDKeyLinkPreviewPreviewPinned: @YES,
                                    UDKeyEditorToolbarPreviewPinned: @YES,
                                    UDKeyLinkPreviewCardColor: @(ApolloLinkPreviewCardColorNeutral),
                                    UDKeyImageUploadProvider: @(ImageUploadProviderImgur),
                                    UDKeyCommentLinkHost: @(CommentLinkHostOff),
                                    UDKeyCommentLinkPreferNative: @NO,
                                    UDKeyShareLinkHost: @(ShareLinkHostDefault),
                                    UDKeyShowUserAvatars: @NO,
                                    UDKeyUseProfileAvatarTabIcon: @NO,
                                    UDKeyHideTabBarTitles: @NO,
                                    UDKeyUnreadBadgeCompactTabBar: @NO,
                                    UDKeyUnreadBadgeCompactInbox: @NO,
                                    UDKeyUnreadBadgeThemeColor: @NO,
                                    UDKeyTintInactiveTabIcons: @NO,
                                    UDKeyAccentNavigationButtons: @NO,
                                    UDKeyShowDetailedProfiles: @YES,
                                    UDKeyBadgeBookEnabled: @YES,
                                    UDKeyProfileHeaderImmersive: @YES,
                                    UDKeyProfileShowBanner: @YES,
                                    UDKeyProfileShowStatCards: @YES,
                                    UDKeyProfileShowSocialLinks: @YES,
                                    UDKeyProfileShowActions: @YES,
                                    UDKeyProfileAvatarStyle: @1, // Circle; registered defaults preserve saved choices.
                                    UDKeyProfileLayoutPreviewPinned: @NO,
                                    UDKeyShowSubredditHeaders: @NO,
                                    UDKeySubredditHeaderImmersive: @YES,
                                    UDKeySubredditShowBanner: @YES,
                                    UDKeySubredditShowIcon: @YES,
                                    UDKeySubredditShowJoinButton: @YES,
                                    UDKeySubredditShowUserFlairButton: @NO,
                                    UDKeySubredditShowSidebarButton: @NO,
                                    UDKeySubredditShowDisplayName: @YES,
                                    UDKeySubredditShowSubtitle: @YES,
                                    UDKeySubredditShowDescription: @YES,
                                    UDKeySubredditLayoutPreviewPinned: @YES,
                                    UDKeyCommunityHighlights: @NO,
                                    UDKeyCommunityHighlightsWeb: @NO,
                                    UDKeyClassicTabBarScrollBehavior: @NO,
                                    UDKeyHideTopBarOnScroll: @NO,
                                    UDKeyTabBarCollapseSide: @0,
                                    UDKeyKeepSearchBarInPlace: @NO,
                                    UDKeySearchBarMode: @(ApolloSearchBarModeOn),
                                    UDKeyIPadTabBarBottom: @NO,
                                    UDKeySettingsIconAppearance: @(ApolloSettingsIconAppearanceLight),
                                    UDKeyTabBarSwipeNavigation: @NO,
                                    UDKeyDuoUnfoldedFeedLayout: @0,
                                    UDKeyDuoSubredditPanelGlassEnabled: @NO,
                                    UDKeyDuoFeedSidebarEnabled: @NO,
                                    UDKeyDuoFeedSidebarStyle: @(ApolloDuoFeedSidebarStyleStandard),
                                    UDKeyDuoFeedSidebarContent: @(ApolloDuoFeedSidebarContentFavorites),
                                    UDKeyDuoLandscapeLayout: @0,
                                    UDKeyDuoPostLinksLoadAutomatically: @YES,
                                    UDKeySubredditSwitcherSheetEnabled: @(ApolloDeviceIsDuo()),
                                    UDKeyIPadPaneLayout: @NO,
                                    UDKeyLiquidGlassEnabled: @YES,
                                    UDKeyIconRowMagnifier: @YES,
                                    UDKeyInfoRowTapUpvote: @YES,
                                    UDKeyInfoRowTapComments: @YES,
                                    UDKeyInfoRowPopupMode: @YES,
                                    UDKeyInfoRowOverlayMode: @NO,
                                    UDKeyCollapseNavigationActions: @NO,
                                    UDKeyScrollReturnButton: @YES,
                                    UDKeyCenterTitleBetweenButtons: @NO,
                                    UDKeyInfoRowTapTranslation: @YES,
                                    UDKeyThreeStateVoting: @NO,
                                    UDKeyLiveCommentsFollow: @YES,
                                    UDKeyCommentNavigationMode: @0,
                                    UDKeyPerPostCommentSort: @NO,
                                    UDKeyMarkStickiedPostsReadOnScroll: @NO,
                                    UDKeyEnableBulkTranslation: @NO,
                                    UDKeyAutoTranslateOnAppear: @YES,
                                    UDKeyTapToTranslate: @NO,
                                    UDKeyShowTranslationDetails: @YES,
                                    UDKeyShowTranslationTitleDetails: @YES,
                                    UDKeyTranslationMarkerUseThemeColor: @NO,
                                    UDKeyTranslatePostTitles: @NO,
                                    UDKeyTranslationTargetLanguage: @"",
                                    UDKeyTranslationProviderUserSelected: @NO,
                                    UDKeyLibreTranslateURL: @"https://libretranslate.com/translate",
                                    UDKeyLibreTranslateAPIKey: @"",
                                    UDKeyMicrosoftTranslateAPIKey: @"",
                                    UDKeyMicrosoftTranslateRegion: @"",
                                    UDKeyTranslationSkipLanguages: @[],
                                    UDKeyAppleTranslateSheet: @NO,
                                    UDKeyComposerTranslateButton: @YES,
                                    UDKeyComposerTranslateEngine: @"auto",
                                    UDKeyEnableAISummaries: @NO,
                                    UDKeyEnableAIPostSummaries: @YES,
                                    UDKeyEnableAICommentSummaries: @YES,
                                    UDKeyAIPostWordThreshold: @150,
                                    UDKeyAIPostSummaryDetail: @(ApolloAISummaryDetailBalanced),
                                    UDKeyAICommentSummaryDetail: @(ApolloAISummaryDetailBalanced),
                                    UDKeyAISummaryLanguage: @"",
                                    UDKeyEnableTapToSummarize: @NO,
                                    UDKeyEnableAIAutoExpandSummaries: @NO,
                                    UDKeyAISummaryProvider: @"apple",
                                    UDKeyPictureInPictureEnabled: @NO,
                                    UDKeyPictureInPictureActivation: @(ApolloPiPActivationModeUnmutedOnly),
                                    UDKeyPictureInPictureStartPosition: @(ApolloPiPStartPositionTopRight),
                                    UDKeyPictureInPictureNative: @NO,
                                    UDKeyPictureInPictureLoop: @YES,
                                    UDKeyPictureInPictureStartHidden: @NO,
                                    UDKeyPictureInPictureSkipButtons: @NO,
                                    UDKeyPictureInPictureSkipSeconds: @10,
                                    UDKeyPictureInPictureProgressBar: @NO,
                                    UDKeyPictureInPictureSoundConflict: @(ApolloPiPSoundConflictClosePiP),
                                    UDKeyPictureInPictureUnmuteOnOpen: @(ApolloPiPUnmuteOnOpenNever),
                                    UDKeyPictureInPictureReturnToPost: @YES,
                                    UDKeyTagFilterEnabled: @NO,
                                    UDKeyNSFWBlurOverride: @0,
                                    UDKeyTagFilterMode: @"blur",
                                    UDKeyTagFilterNSFW: @YES,
                                    UDKeyTagFilterSpoiler: @YES,
                                    UDKeyTagFilterSubredditOverrides: @{},
                                    UDKeyPostFilterSubreddits: @{},
                                    UDKeyPostFilterNameSubstrings: @[],
                                    UDKeyFilterListsSortAlphabetically: @YES,
                                    UDKeyImgurAlbumFallbackProxies: @YES,
                                    UDKeyAutomaticUpdateChecks: @YES,
                                    UDKeyWebJSONEnabled: @NO,
                                    UDKeySuspensionBannerEnabled: @YES,
                                    UDKeyReduceRateLimiting: @NO,
                                    UDKeyKeylessRouteUpdates: @YES,
                                    UDKeyHoustonEnabled: @NO,
                                    UDKeyReduceRateLimitingOffered: @NO,
                                    UDKeyAllPlusNSFWEnabled: @NO,
                                    UDKeyAllPlusNSFWBoost: @0.0,
                                    UDKeyUseModernRedditChat: @NO,
                                    UDKeyUseModernRedditModmail: @NO,
                                    UDKeyNotificationBackendURL: @"",
                                    UDKeyNotificationBackendRegistrationToken: @"",
                                    UDKeyRedditClientSecret: @""};
    NSUserDefaults *standardDefaults = [NSUserDefaults standardUserDefaults];
    [standardDefaults registerDefaults:defaultValues];
    sAutomaticBackupsEnabled = [standardDefaults boolForKey:UDKeyAutomaticBackupsEnabled];
    sHolidaySnowfallEnabled = [standardDefaults boolForKey:UDKeyHolidaySnowfallEnabled];
    sHolidaySnowCapEnabled = [standardDefaults boolForKey:UDKeyHolidaySnowCapEnabled];
    sHolidayTabIconsEnabled = [standardDefaults boolForKey:UDKeyHolidayTabIconsEnabled];
    sHolidayFeedIconsEnabled = [standardDefaults boolForKey:UDKeyHolidayFeedIconsEnabled];
    sHolidaySnowfallAmount = [standardDefaults doubleForKey:UDKeyHolidaySnowfallAmount];
    // 0 is never stored (the slider's 0 switches Snowfall off), so anything
    // outside the range is a damaged value: back to the shipped amount.
    if (!(sHolidaySnowfallAmount > 0.0 && sHolidaySnowfallAmount <= 1.0)) sHolidaySnowfallAmount = 0.5;
    sHolidayButtonsEnabled = [standardDefaults boolForKey:UDKeyHolidayButtonsEnabled];
    sHolidayCrystalLoaderEnabled = [standardDefaults boolForKey:UDKeyHolidayCrystalLoaderEnabled];
    sHolidayCandyCaneThreadsEnabled = [standardDefaults boolForKey:UDKeyHolidayCandyCaneThreadsEnabled];
    sHolidayPeppermintJumpEnabled = [standardDefaults boolForKey:UDKeyHolidayPeppermintJumpEnabled];
    sHolidayHollyFlairsEnabled = [standardDefaults boolForKey:UDKeyHolidayHollyFlairsEnabled];
    sHolidayLightsEnabled = [standardDefaults boolForKey:UDKeyHolidayLightsEnabled];
    sAutomaticBackupIntervalDays = [standardDefaults integerForKey:UDKeyAutomaticBackupIntervalDays];
    if (![@[@1, @3, @7] containsObject:@(sAutomaticBackupIntervalDays)]) {
        sAutomaticBackupIntervalDays = 3;
        [standardDefaults setInteger:3 forKey:UDKeyAutomaticBackupIntervalDays];
    }
    sAutomaticBackupDestination = [standardDefaults integerForKey:UDKeyAutomaticBackupDestination] == 1 ? 1 : 0;
    NSString *bundleID = [[NSBundle mainBundle] bundleIdentifier];
    NSDictionary *persistentDomain = bundleID.length > 0 ? [standardDefaults persistentDomainForName:bundleID] : nil;

    sRedditClientId = (NSString *)[[[NSUserDefaults standardUserDefaults] objectForKey:UDKeyRedditClientId] ?: @"" copy];
    sRedditClientSecret = (NSString *)[[[NSUserDefaults standardUserDefaults] objectForKey:UDKeyRedditClientSecret] ?: @"" copy];
    sImgurClientId = (NSString *)[[[NSUserDefaults standardUserDefaults] objectForKey:UDKeyImgurClientId] ?: @"" copy];
    sImageChestAPIToken = (NSString *)[[[NSUserDefaults standardUserDefaults] objectForKey:UDKeyImageChestAPIToken] ?: @"" copy];
    sRedirectURI = (NSString *)[[[NSUserDefaults standardUserDefaults] objectForKey:UDKeyRedirectURI] ?: @"" copy];
    sUserAgent = (NSString *)[[[NSUserDefaults standardUserDefaults] objectForKey:UDKeyUserAgent] ?: @"" copy];
    // A Safari user agent picked under Reddit Tracking names the iOS version;
    // this rewrites it when that has changed since (one defaults read when
    // Safari isn't the choice).
    ApolloRedditTrackingRefreshSafariUserAgent();
    sSendRedditDeviceID = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeySendRedditDeviceID];
    sKeepRedditCookies = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeyKeepRedditCookies];
    // Drops the Reddit cookies an earlier launch left in the app-wide jar,
    // unless the setting keeps them or an account has a web sign-in stored.
    // Off the main thread; see the header.
    ApolloRedditTrackingForgetStoredCookies();
    sBlockAnnouncements = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeyBlockAnnouncements];
    sTapToRevealDeletedComments = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeyTapToRevealDeletedComments];
    // "Always Show" is gone: it asked the archive about every post opened.
    // Whoever had it on keeps the feature, now turned on per post. Checked at
    // every launch because a restored backup can bring the old value back.
    if ([[NSUserDefaults standardUserDefaults] boolForKey:UDKeyShowDeletedComments]) {
        [[NSUserDefaults standardUserDefaults] removeObjectForKey:UDKeyShowDeletedComments];
        [[NSUserDefaults standardUserDefaults] setBool:YES forKey:UDKeyPassiveDeletedComments];
        ApolloLog(@"[DeletedComments] Moved Always Show to the per-post setting");
    }
    sPassiveDeletedComments = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeyPassiveDeletedComments];
    sFeedTextPostThumbnails = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeyFeedTextPostThumbnails];
    sRestoreReadingSession = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeyRestoreReadingSession];
    sFeedGalleryCarousel = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeyFeedGalleryCarousel];
    sFeedGalleryEdgeSwipeNav = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeyFeedGalleryEdgeSwipeNav];
    sGalleryAutoplayVideos = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeyGalleryAutoplayVideos];
    sGalleryAutoplayGIFs = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeyGalleryAutoplayGIFs];
    sForwardSwipeForgetAfterScrolling = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeyForwardSwipeForgetAfterScrolling];
    sSwipeUpForComments = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeySwipeUpForComments];
    sDevvitInteractivePosts = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeyDevvitInteractivePosts];
    sDevvitFeedWidgets = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeyDevvitFeedWidgets];
    sFloatingPostTabs = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeyFloatingPostTabs];
    sAnimeLookup = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeyAnimeLookupEnabled];
    sAnimeTrackerLinks = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeyAnimeTrackerLinks];
    sFloatingPostTabsMagnet = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeyFloatingPostTabsMagnet];
    sFloatingPostTabsPreview = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeyFloatingPostTabsPreview];
    sFloatingPostTabsOutside = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeyFloatingPostTabsOutside];
    sPreferredGIFFallbackFormat = ([[NSUserDefaults standardUserDefaults] integerForKey:UDKeyPreferredGIFFallbackFormat] == 0) ? 0 : 1;
    sReadPostMaxCount = [[NSUserDefaults standardUserDefaults] integerForKey:UDKeyReadPostMaxCount];
    sUnmuteCommentsVideos = [[NSUserDefaults standardUserDefaults] integerForKey:UDKeyUnmuteCommentsVideos];
    sUnmuteFeedVideos = [[NSUserDefaults standardUserDefaults] integerForKey:UDKeyUnmuteFeedVideos];
    sFeedVideoScrubber = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeyFeedVideoScrubber];
    sFeedVideoScrollSmoothing = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeyFeedVideoScrollSmoothing];
    sVideoHoldSpeedEnabled = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeyVideoHoldSpeedEnabled];
    sVideoHoldSpeed = ApolloSanitizedHoldSpeed([[NSUserDefaults standardUserDefaults] floatForKey:UDKeyVideoHoldSpeed]);
    sProxyImgurDDG = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeyProxyImgurDDG];
    sImgurAlbumFallbackProxies = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeyImgurAlbumFallbackProxies];
    sEnableInlineImages = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeyEnableInlineImages];
    sEnableChatMedia = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeyEnableChatMedia];
    sAllPlusNSFWEnabled = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeyAllPlusNSFWEnabled];
    double apBoost = [[NSUserDefaults standardUserDefaults] doubleForKey:UDKeyAllPlusNSFWBoost];
    sAllPlusNSFWBoost = fmax(0.0, fmin(2.0, apBoost));   // clamp to the slider range
    sEnableAISummaries = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeyEnableAISummaries];
    sEnableAIPostSummaries = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeyEnableAIPostSummaries];
    sEnableAICommentSummaries = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeyEnableAICommentSummaries];
    sAIPostWordThreshold = [standardDefaults integerForKey:UDKeyAIPostWordThreshold];
    if (sAIPostWordThreshold < 50 || sAIPostWordThreshold > 300 || sAIPostWordThreshold % 50 != 0) {
        sAIPostWordThreshold = 150;
        [standardDefaults setInteger:sAIPostWordThreshold forKey:UDKeyAIPostWordThreshold];
    }
    sAIPostSummaryDetail = (ApolloAISummaryDetail)[standardDefaults integerForKey:UDKeyAIPostSummaryDetail];
    if (sAIPostSummaryDetail < ApolloAISummaryDetailBrief ||
        sAIPostSummaryDetail > ApolloAISummaryDetailInDepth) {
        sAIPostSummaryDetail = ApolloAISummaryDetailBalanced;
        [standardDefaults setInteger:sAIPostSummaryDetail forKey:UDKeyAIPostSummaryDetail];
    }
    sAICommentSummaryDetail = (ApolloAISummaryDetail)[standardDefaults integerForKey:UDKeyAICommentSummaryDetail];
    if (sAICommentSummaryDetail < ApolloAISummaryDetailBrief ||
        sAICommentSummaryDetail > ApolloAISummaryDetailInDepth) {
        sAICommentSummaryDetail = ApolloAISummaryDetailBalanced;
        [standardDefaults setInteger:sAICommentSummaryDetail forKey:UDKeyAICommentSummaryDetail];
    }
    NSString *aiSummaryLanguage = (NSString *)[standardDefaults objectForKey:UDKeyAISummaryLanguage];
    sAISummaryLanguage = ([aiSummaryLanguage isKindOfClass:[NSString class]] && aiSummaryLanguage.length > 0)
        ? [aiSummaryLanguage copy] : nil;
    sEnableTapToSummarize = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeyEnableTapToSummarize];
    sEnableAIAutoExpandSummaries = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeyEnableAIAutoExpandSummaries];
    // "Tap to Summarize" and "Open Summaries Automatically" are mutually exclusive in
    // settings, but an interim build let both be enabled independently. Reconcile a
    // leftover both-on state once at launch (tap wins, matching the runtime gate),
    // so the settings rows can't end up both greyed and unrecoverable.
    if (sEnableTapToSummarize && sEnableAIAutoExpandSummaries) {
        sEnableAIAutoExpandSummaries = NO;
        [[NSUserDefaults standardUserDefaults] setBool:NO forKey:UDKeyEnableAIAutoExpandSummaries];
    }
    // AI summary backend: sanitize to a known provider (unrecognized/unset → apple,
    // the on-device default), mirroring the translation-provider handling below.
    {
        NSString *aiProvider = (NSString *)[[NSUserDefaults standardUserDefaults] objectForKey:UDKeyAISummaryProvider];
        if ([aiProvider isEqualToString:@"openrouter"] || [aiProvider isEqualToString:@"gemini"] ||
            [aiProvider isEqualToString:@"custom"] || [aiProvider isEqualToString:@"apple"]) {
            sAISummaryProvider = [aiProvider copy];
        } else {
            sAISummaryProvider = @"apple";
        }
        NSString *(^loadKey)(NSString *) = ^NSString *(NSString *udKey) {
            NSString *v = (NSString *)[[NSUserDefaults standardUserDefaults] objectForKey:udKey];
            if (![v isKindOfClass:[NSString class]]) return nil;
            v = [v stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
            return v.length > 0 ? [v copy] : nil;
        };
        sOpenRouterAPIKey = loadKey(UDKeyOpenRouterAPIKey);
        sOpenRouterAIModel = loadKey(UDKeyOpenRouterAIModel);
        sGeminiAPIKey = loadKey(UDKeyGeminiAPIKey);
        sGeminiAIModel = loadKey(UDKeyGeminiAIModel);
        // 3.5.0 exposed these defaults as editable placeholders, so some users
        // saved them explicitly. Both providers have since retired those exact
        // IDs. Clear only the known former defaults so the bridge adopts its
        // maintained replacement without touching a deliberate custom choice.
        if ([sOpenRouterAIModel isEqualToString:@"meta-llama/llama-3.3-70b-instruct:free"]) {
            sOpenRouterAIModel = nil;
            [standardDefaults removeObjectForKey:UDKeyOpenRouterAIModel];
            ApolloLog(@"[AICloud] Migrated retired OpenRouter default to current free router");
        }
        NSString *normalizedGeminiModel = [sGeminiAIModel lowercaseString];
        if ([normalizedGeminiModel isEqualToString:@"gemini-2.5-flash"] ||
            [normalizedGeminiModel isEqualToString:@"models/gemini-2.5-flash"]) {
            sGeminiAIModel = nil;
            [standardDefaults removeObjectForKey:UDKeyGeminiAIModel];
            ApolloLog(@"[AICloud] Migrated retired Gemini default to current stable Flash model");
        }
        sCustomAIAPIKey = loadKey(UDKeyCustomAIAPIKey);
        sCustomAIModel = loadKey(UDKeyCustomAIModel);
        sCustomAIBaseURL = loadKey(UDKeyCustomAIBaseURL);
        // Custom-provider headers: invalid entries (hand-edited or restored
        // defaults) are dropped from the in-memory list only; the next save from
        // Apollo AI settings rewrites the stored list.
        id storedAIHeaders = [standardDefaults objectForKey:UDKeyCustomAIHeaders];
        sCustomAIHeaders = ApolloAICloudSanitizedCustomHeaders(storedAIHeaders);
        NSUInteger storedAIHeaderCount = [storedAIHeaders isKindOfClass:[NSArray class]]
            ? [(NSArray *)storedAIHeaders count] : (storedAIHeaders ? 1 : 0);
        if (storedAIHeaderCount != sCustomAIHeaders.count) {
            ApolloLog(@"[AICloud] Ignoring %lu invalid custom header entries from settings",
                      (unsigned long)(storedAIHeaderCount - sCustomAIHeaders.count));
        }
    }
    sInlineImageAlignment = [[NSUserDefaults standardUserDefaults] integerForKey:UDKeyInlineImageAlignment];
    if (sInlineImageAlignment < ApolloInlineImageAlignmentCenter || sInlineImageAlignment > ApolloInlineImageAlignmentRight) {
        sInlineImageAlignment = ApolloInlineImageAlignmentCenter;
        [standardDefaults setInteger:sInlineImageAlignment forKey:UDKeyInlineImageAlignment];
    }
    sAutoplayInlineGIFMode = [[NSUserDefaults standardUserDefaults] integerForKey:UDKeyAutoplayInlineGIFs];
    if (sAutoplayInlineGIFMode < ApolloAutoplayInlineGIFModeNever || sAutoplayInlineGIFMode > ApolloAutoplayInlineGIFModeTapToPlay) {
        // Legacy "Default (Follow Apollo)" (0) / invalid values: resolve
        // Apollo's native Autoplay GIFs/Videos setting once so behavior is
        // unchanged, then own the setting explicitly from here on.
        sAutoplayInlineGIFMode = ApolloResolveLegacyDefaultAutoplayGIFMode();
        [standardDefaults setInteger:sAutoplayInlineGIFMode forKey:UDKeyAutoplayInlineGIFs];
    }
    sInlineMediaSizePercent = [[NSUserDefaults standardUserDefaults] integerForKey:UDKeyInlineMediaSizePercent];
    if (sInlineMediaSizePercent != 50 && sInlineMediaSizePercent != 75 && sInlineMediaSizePercent != 100) {
        sInlineMediaSizePercent = 100;
        [standardDefaults setInteger:sInlineMediaSizePercent forKey:UDKeyInlineMediaSizePercent];
    }
    sLinkPreviewBodyMode = [[NSUserDefaults standardUserDefaults] integerForKey:UDKeyLinkPreviewBodyMode];
    if (sLinkPreviewBodyMode < ApolloLinkPreviewModeOff || sLinkPreviewBodyMode > ApolloLinkPreviewModeFull) {
        sLinkPreviewBodyMode = ApolloLinkPreviewModeFull;
        [standardDefaults setInteger:sLinkPreviewBodyMode forKey:UDKeyLinkPreviewBodyMode];
    }
    sLinkPreviewCommentsMode = [[NSUserDefaults standardUserDefaults] integerForKey:UDKeyLinkPreviewCommentsMode];
    if (sLinkPreviewCommentsMode < ApolloLinkPreviewModeOff || sLinkPreviewCommentsMode > ApolloLinkPreviewModeFull) {
        sLinkPreviewCommentsMode = ApolloLinkPreviewModeFull;
        [standardDefaults setInteger:sLinkPreviewCommentsMode forKey:UDKeyLinkPreviewCommentsMode];
    }
    sLinkPreviewCardColor = [[NSUserDefaults standardUserDefaults] integerForKey:UDKeyLinkPreviewCardColor];
    if (sLinkPreviewCardColor < ApolloLinkPreviewCardColorNeutral || sLinkPreviewCardColor > ApolloLinkPreviewCardColorSlate) {
        sLinkPreviewCardColor = ApolloLinkPreviewCardColorNeutral;
        [standardDefaults setInteger:sLinkPreviewCardColor forKey:UDKeyLinkPreviewCardColor];
    }
    // Free-form hex card color. Default is "" — the neutral card — so a bright
    // full-fill is fully opt-in via the picker. The legacy preset enum is
    // deliberately NOT promoted into a color: those presets only ever rendered as
    // a faint 8-14% tint, so turning them into a bold full-card fill on update
    // would be jarring. Existing pickers re-choose a color if they want one.
    NSString *cardColorHex = [standardDefaults stringForKey:UDKeyLinkPreviewCardColorHex];
    if (![standardDefaults objectForKey:UDKeyLinkPreviewCardColorHex]) {
        cardColorHex = @"";
        [standardDefaults setObject:@"" forKey:UDKeyLinkPreviewCardColorHex];
    }
    ApolloSetLinkPreviewCardColorHex(cardColorHex);
    ApolloLog(@"[LinkPreviews] settings loaded bodyMode=%ld commentsMode=%ld cardColor=%ld cardColorHex=%@", (long)sLinkPreviewBodyMode, (long)sLinkPreviewCommentsMode, (long)sLinkPreviewCardColor, sLinkPreviewCardColorHex ?: @"(default)");
    sImageUploadProvider = [[NSUserDefaults standardUserDefaults] integerForKey:UDKeyImageUploadProvider];
    sCommentLinkHost = [[NSUserDefaults standardUserDefaults] integerForKey:UDKeyCommentLinkHost];
    if (sCommentLinkHost < CommentLinkHostOff || sCommentLinkHost > CommentLinkHostImgChest) sCommentLinkHost = CommentLinkHostOff;
    sCommentLinkPreferNative = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeyCommentLinkPreferNative];
    sShareLinkHost = [[NSUserDefaults standardUserDefaults] integerForKey:UDKeyShareLinkHost];
    if (sShareLinkHost < ShareLinkHostDefault || sShareLinkHost > ShareLinkHostFXReddit) sShareLinkHost = ShareLinkHostDefault;
    sShowUserAvatars = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeyShowUserAvatars];
    sUseProfileAvatarTabIcon = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeyUseProfileAvatarTabIcon];
    sHideTabBarTitles = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeyHideTabBarTitles];
    sUnreadBadgeCompactTabBar = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeyUnreadBadgeCompactTabBar];
    sUnreadBadgeCompactInbox = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeyUnreadBadgeCompactInbox];
    sUnreadBadgeThemeColor = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeyUnreadBadgeThemeColor];
    sTintInactiveTabIcons = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeyTintInactiveTabIcons];
    sAccentNavigationButtons = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeyAccentNavigationButtons];
    ApolloNormalizeNativeHideUsernameForIconOnlyTabBar();
    // Profile Layout exposes this master again as its Native density. The
    // registered default remains ON for new installs; an explicit OFF now
    // persists and restores Apollo's original profile page across launches.
    sShowDetailedProfiles = [standardDefaults boolForKey:UDKeyShowDetailedProfiles];
    sBadgeBookEnabled = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeyBadgeBookEnabled];
    // No launch-time icon prewarm: sessions that never open a profile shouldn't
    // pay for decoded badge bitmaps. The strip (on first preview data) and the
    // book (viewDidLoad) both call ApolloBadgeBookPrewarmImages() themselves, and
    // every render path tolerates a cold cache (async off-main decode).
    sProfileHeaderImmersive = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeyProfileHeaderImmersive];
    sProfileShowBanner = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeyProfileShowBanner];
    sProfileShowStatCards = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeyProfileShowStatCards];
    sProfileShowSocialLinks = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeyProfileShowSocialLinks];
    sProfileShowActions = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeyProfileShowActions];
    // Start the shared avatar-shape feature on Circle for every installation,
    // including users with an older Profile Layout choice. Run once so later
    // explicit shape selections remain intact across launches.
    NSString *sharedAvatarShapeDefaultMigration = @"SharedAvatarShapeCircleDefaultApplied";
    if (![standardDefaults boolForKey:sharedAvatarShapeDefaultMigration]) {
        [standardDefaults setInteger:1 forKey:UDKeyProfileAvatarStyle];
        [standardDefaults setBool:YES forKey:sharedAvatarShapeDefaultMigration];
    }
    sProfileAvatarStyle = [[NSUserDefaults standardUserDefaults] integerForKey:UDKeyProfileAvatarStyle];
    if (sProfileAvatarStyle < 0 || sProfileAvatarStyle > 2) {
        sProfileAvatarStyle = 1;
        [standardDefaults setInteger:1 forKey:UDKeyProfileAvatarStyle];
    }
    sShowSubredditHeaders = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeyShowSubredditHeaders];
    sSubredditHeaderImmersive = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeySubredditHeaderImmersive];
    sSubredditShowBanner = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeySubredditShowBanner];
    sSubredditShowIcon = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeySubredditShowIcon];
    sSubredditShowJoinButton = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeySubredditShowJoinButton];
    sSubredditShowUserFlairButton = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeySubredditShowUserFlairButton];
    sSubredditShowSidebarButton = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeySubredditShowSidebarButton];
    sSubredditShowDisplayName = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeySubredditShowDisplayName];
    sSubredditShowSubtitle = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeySubredditShowSubtitle];
    sSubredditShowDescription = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeySubredditShowDescription];
    sCommunityHighlights = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeyCommunityHighlights];
    sCommunityHighlightsWeb = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeyCommunityHighlightsWeb];
    sClassicTabBarScrollBehavior = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeyClassicTabBarScrollBehavior];
    sHideTopBarOnScroll = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeyHideTopBarOnScroll];
    NSInteger storedTabBarHideStyle =
        [[NSUserDefaults standardUserDefaults] integerForKey:UDKeyTabBarCollapseSide];
    if (storedTabBarHideStyle < ApolloTabBarHideStyleLeft ||
        storedTabBarHideStyle > ApolloTabBarHideStyleMinimize) {
        storedTabBarHideStyle = ApolloTabBarHideStyleLeft;
    }
    // Liquid Glass iPad has no Left or Right (see ApolloTabBarHideStyle.xm); a
    // backup from an iPhone can still carry one, so it minimizes there instead.
    // Standard keeps its stored style, since it offers no Hide Style.
    if (UIDevice.currentDevice.userInterfaceIdiom == UIUserInterfaceIdiomPad && IsLiquidGlass() &&
        storedTabBarHideStyle < ApolloTabBarHideStyleFade) {
        storedTabBarHideStyle = ApolloTabBarHideStyleMinimize;
    }
    sTabBarHideStyle = (ApolloTabBarHideStyle)storedTabBarHideStyle;
    sKeepSearchBarInPlace = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeyKeepSearchBarInPlace];
    NSInteger searchBarMode = [standardDefaults integerForKey:UDKeySearchBarMode];
    sSearchBarMode = searchBarMode >= ApolloSearchBarModeOn && searchBarMode <= ApolloSearchBarModeOff
        ? searchBarMode : ApolloSearchBarModeOn;
    sIPadTabBarBottom = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeyIPadTabBarBottom];
    NSInteger settingsIconAppearance = [standardDefaults integerForKey:UDKeySettingsIconAppearance];
    sSettingsIconAppearance = settingsIconAppearance >= ApolloSettingsIconAppearanceSystem && settingsIconAppearance <= ApolloSettingsIconAppearanceDark
        ? (ApolloSettingsIconAppearance)settingsIconAppearance : ApolloSettingsIconAppearanceLight;
    // sLiquidGlassEnabled was already latched in ApolloCommon +load. Do not
    // reload it here: UIKit and early hook constructors use that launch choice.
    sTabBarSwipeNavigation = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeyTabBarSwipeNavigation];
    sDuoUnfoldedFeedLayout = [standardDefaults integerForKey:UDKeyDuoUnfoldedFeedLayout];
    sDuoSubredditPanelGlassEnabled = [standardDefaults boolForKey:UDKeyDuoSubredditPanelGlassEnabled];
    sDuoFeedSidebarEnabled = [standardDefaults boolForKey:UDKeyDuoFeedSidebarEnabled];
    sDuoFeedSidebarStyle = [standardDefaults integerForKey:UDKeyDuoFeedSidebarStyle];
    sDuoFeedSidebarContent = [standardDefaults integerForKey:UDKeyDuoFeedSidebarContent];
    sDuoLandscapeLayout = [standardDefaults integerForKey:UDKeyDuoLandscapeLayout] == 1 ? 1 : 0;
    sDuoPostLinksLoadAutomatically = [standardDefaults boolForKey:UDKeyDuoPostLinksLoadAutomatically];
    sSubredditSwitcherSheetEnabled = [standardDefaults boolForKey:UDKeySubredditSwitcherSheetEnabled];
    // Value 1 belonged to the removed side-by-side experiment. Keep Focused
    // feed at 2 so existing selections survive this menu cleanup.
    if (sDuoUnfoldedFeedLayout != 0 && sDuoUnfoldedFeedLayout != 2) {
        sDuoUnfoldedFeedLayout = 0;
        [standardDefaults setInteger:0 forKey:UDKeyDuoUnfoldedFeedLayout];
    }
    // Read once here: ApolloPaneInstall.xm builds the split controllers during
    // scene connect, which happens after %ctor and never again for the process.
    sIPadPaneLayout = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeyIPadPaneLayout];
    sIconRowMagnifier = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeyIconRowMagnifier];
    sInfoRowTapUpvote = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeyInfoRowTapUpvote];
    sInfoRowTapComments = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeyInfoRowTapComments];
    sInfoRowPopupMode = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeyInfoRowPopupMode];
    sInfoRowOverlayMode = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeyInfoRowOverlayMode];
    // Popup and Overlay are mutually exclusive. The settings UI enforces this, but
    // normalize on load too so a corrupt/migrated both-on state can't soft-lock
    // those rows (both would render disabled). Overlay wins — the runtime prefers
    // it (ApolloInfoTapFired / SRTActivateTarget check it first).
    if (sInfoRowPopupMode && sInfoRowOverlayMode) sInfoRowPopupMode = NO;
    sInfoRowTapTranslation = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeyInfoRowTapTranslation];
    sThreeStateVoting = [standardDefaults boolForKey:UDKeyThreeStateVoting];
    sLiveCommentsFollow = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeyLiveCommentsFollow];
    sCommentNavigationMode = [[NSUserDefaults standardUserDefaults] integerForKey:UDKeyCommentNavigationMode] == 1 ? 1 : 0;
    sPerPostCommentSort = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeyPerPostCommentSort];
    sMarkStickiedPostsReadOnScroll = [standardDefaults boolForKey:UDKeyMarkStickiedPostsReadOnScroll];
    // Both sort memories on = stale state from an older build or a restored backup;
    // they are mutually exclusive (see ApolloPerPostCommentSort.xm) and per-post wins.
    if (sPerPostCommentSort &&
        [[NSUserDefaults standardUserDefaults] boolForKey:UDKeyApolloRememberSubredditCommentsSort]) {
        [[NSUserDefaults standardUserDefaults] setBool:NO forKey:UDKeyApolloRememberSubredditCommentsSort];
        ApolloLog(@"[PerPostSort] exclusivity: normalized stale both-on at launch (native Remember Subreddit Sort -> OFF)");
    }
    sCollapseNavigationActions = [standardDefaults boolForKey:UDKeyCollapseNavigationActions];
    sScrollReturnButton = [standardDefaults boolForKey:UDKeyScrollReturnButton];
    sCenterTitleBetweenButtons = [standardDefaults boolForKey:UDKeyCenterTitleBetweenButtons];
    sScrollEdgeEffectStyle = [[NSUserDefaults standardUserDefaults] integerForKey:UDKeyScrollEdgeEffectStyle];
    NSInteger systemHeaderStyle = [NSProcessInfo processInfo].operatingSystemVersion.majorVersion >= 27
        ? ApolloScrollEdgeEffectStyleHard
        : ApolloScrollEdgeEffectStyleSoft;
    if (sScrollEdgeEffectStyle == ApolloScrollEdgeEffectStyleAutomatic) {
        // System Default was removed from the picker because it made the same
        // option look different across OS versions. Preserve its old visual
        // result once, then store the explicit Soft/Hard choice users now see.
        sScrollEdgeEffectStyle = systemHeaderStyle;
        [standardDefaults setInteger:sScrollEdgeEffectStyle forKey:UDKeyScrollEdgeEffectStyle];
    } else if (sScrollEdgeEffectStyle != ApolloScrollEdgeEffectStyleSoft &&
               sScrollEdgeEffectStyle != ApolloScrollEdgeEffectStyleHard &&
               sScrollEdgeEffectStyle != ApolloScrollEdgeEffectStyleHidden &&
               sScrollEdgeEffectStyle != ApolloScrollEdgeEffectStyleBlur) {
        sScrollEdgeEffectStyle = systemHeaderStyle;
        [standardDefaults setInteger:sScrollEdgeEffectStyle forKey:UDKeyScrollEdgeEffectStyle];
    }
    sModernSubredditDividers = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeyModernSubredditDividers];
    sSubredditListEnhancements = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeySubredditListEnhancements];
    sSubredditFeedIconStyle = [standardDefaults integerForKey:UDKeySubredditFeedIconStyle];
    sSubredditFeedLayout = [standardDefaults integerForKey:UDKeySubredditFeedLayout];
    if (sSubredditFeedIconStyle == ApolloSubredditFeedIconStyleHoliday) {
        // Holiday used to be picked as an Icon Style. It is the Holiday theme's
        // Subreddit List Icons switch now, so carry the choice over once.
        sHolidayFeedIconsEnabled = YES;
        [standardDefaults setBool:YES forKey:UDKeyHolidayFeedIconsEnabled];
        sSubredditFeedIconStyle = ApolloSubredditFeedIconStyleClassic;
        [standardDefaults setInteger:sSubredditFeedIconStyle forKey:UDKeySubredditFeedIconStyle];
    }
    if (sSubredditFeedIconStyle < ApolloSubredditFeedIconStyleClassic ||
        sSubredditFeedIconStyle > ApolloSubredditFeedIconStyleMonochrome) {
        sSubredditFeedIconStyle = ApolloSubredditFeedIconStyleClassic;
        [standardDefaults setInteger:sSubredditFeedIconStyle forKey:UDKeySubredditFeedIconStyle];
    }
    if (sSubredditFeedLayout < ApolloSubredditFeedLayoutRows ||
        sSubredditFeedLayout > ApolloSubredditFeedLayoutIconDock) {
        sSubredditFeedLayout = ApolloSubredditFeedLayoutRows;
        [standardDefaults setInteger:sSubredditFeedLayout forKey:UDKeySubredditFeedLayout];
    }
    sPerAccountFavoritesEnabled = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeyPerAccountFavoritesEnabled];
    sSortFavoritesAlphabetically = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeySortFavoritesAlphabetically];
    sConfirmFavoriteToggle = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeyConfirmFavoriteToggle];
    ApolloShowHiddenSetShowsInSubreddits([[NSUserDefaults standardUserDefaults] boolForKey:UDKeyShowHiddenPostsInSubreddits]);
    ApolloShowHiddenSetRemembersChoices([[NSUserDefaults standardUserDefaults] boolForKey:UDKeyShowHiddenPostsRememberPerSubreddit],
                                        [NSUserDefaults standardUserDefaults]);
    sHideSubredditListDescriptions = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeyHideSubredditListDescriptions];
    sHideMultiredditDescriptions = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeyHideMultiredditDescriptions];
    sEnableFlairColors = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeyEnableFlairColors];
    sBoldPostTitles = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeyBoldPostTitles];
    sEnableBulkTranslation = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeyEnableBulkTranslation];
    sAutoTranslateOnAppear = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeyAutoTranslateOnAppear];
    sTapToTranslate = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeyTapToTranslate];
    sShowTranslationDetails = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeyShowTranslationDetails];
    sShowTranslationTitleDetails = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeyShowTranslationTitleDetails];
    sTranslationMarkerUseThemeColor = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeyTranslationMarkerUseThemeColor];
    sTranslatePostTitles = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeyTranslatePostTitles];

    NSString *targetLanguage = (NSString *)[[NSUserDefaults standardUserDefaults] objectForKey:UDKeyTranslationTargetLanguage];
    sTranslationTargetLanguage = [targetLanguage length] > 0 ? [targetLanguage copy] : nil;

    // Provider: "google", "libre", or "apple" (on-device, iOS 18+). "apple" on an
    // older system can't run, so migrate it to Google for those users.
    id providerValue = [persistentDomain objectForKey:UDKeyTranslationProvider];
    NSString *provider = [providerValue isKindOfClass:[NSString class]] ? (NSString *)providerValue : nil;

    if ([provider isEqualToString:@"libre"]) {
        sTranslationProvider = @"libre";
    } else if ([provider isEqualToString:@"google"]) {
        sTranslationProvider = @"google";
    } else if ([provider isEqualToString:@"microsoft"]) {
        sTranslationProvider = @"microsoft";
    } else if ([provider isEqualToString:@"apple"] && IsAppleTranslationSupported()) {
        sTranslationProvider = @"apple";
    } else {
        // Unset, unrecognized, or "apple" on an unsupported OS — default to Google.
        sTranslationProvider = @"google";
        [standardDefaults setObject:sTranslationProvider forKey:UDKeyTranslationProvider];
        [standardDefaults setBool:NO forKey:UDKeyTranslationProviderUserSelected];
    }

    // Normalizes empty AND migrates the dead libretranslate.de public-instance
    // default many users have persisted (issue #995) to the current default.
    NSString *libreURL = (NSString *)[[NSUserDefaults standardUserDefaults] objectForKey:UDKeyLibreTranslateURL];
    sLibreTranslateURL = [ApolloNormalizedLibreTranslateURLSetting(libreURL) copy];
    if (libreURL.length > 0 && ![sLibreTranslateURL isEqualToString:libreURL]) {
        // Persist the migration so the settings screen shows the working URL.
        [standardDefaults setObject:sLibreTranslateURL forKey:UDKeyLibreTranslateURL];
    }

    NSString *libreAPIKey = (NSString *)[[NSUserDefaults standardUserDefaults] objectForKey:UDKeyLibreTranslateAPIKey];
    sLibreTranslateAPIKey = [libreAPIKey length] > 0 ? [libreAPIKey copy] : nil;

    NSString *msKey = (NSString *)[[NSUserDefaults standardUserDefaults] objectForKey:UDKeyMicrosoftTranslateAPIKey];
    sMicrosoftTranslateAPIKey = [msKey length] > 0 ? [msKey copy] : nil;
    NSString *msRegion = (NSString *)[[NSUserDefaults standardUserDefaults] objectForKey:UDKeyMicrosoftTranslateRegion];
    sMicrosoftTranslateRegion = [msRegion length] > 0 ? [msRegion copy] : nil;

    {
        id raw = [[NSUserDefaults standardUserDefaults] objectForKey:UDKeyTranslationSkipLanguages];
        NSMutableArray<NSString *> *clean = [NSMutableArray array];
        if ([raw isKindOfClass:[NSArray class]]) {
            for (id v in (NSArray *)raw) {
                if (![v isKindOfClass:[NSString class]]) continue;
                NSString *s = [(NSString *)v stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]].lowercaseString;
                if (s.length == 0) continue;
                NSRange dash = [s rangeOfString:@"-"];
                NSRange under = [s rangeOfString:@"_"];
                NSUInteger split = NSNotFound;
                if (dash.location != NSNotFound) split = dash.location;
                if (under.location != NSNotFound) split = (split == NSNotFound) ? under.location : MIN(split, under.location);
                if (split != NSNotFound && split > 0) s = [s substringToIndex:split];
                if (s.length > 0 && ![clean containsObject:s]) [clean addObject:s];
            }
        }
        sTranslationSkipLanguages = [clean copy];
    }

    sAppleTranslateSheet = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeyAppleTranslateSheet];
    sComposerTranslateButton = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeyComposerTranslateButton];
    sComposerTranslateEngine = [[NSUserDefaults standardUserDefaults] stringForKey:UDKeyComposerTranslateEngine] ?: @"auto";

    // Web JSON: read the flag here, but defer the keychain-backed
    // cookie/modhash/username hydration until AFTER the SecItem fishhooks are
    // installed below — in the simulator the keychain is virtualized by those
    // hooks, so reading before they're in place returns nothing.
    sWebJSONEnabled = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeyWebJSONEnabled];
    sSuspensionBannerEnabled = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeySuspensionBannerEnabled];
    sReduceRateLimiting = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeyReduceRateLimiting];
    sKeylessRouteUpdates = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeyKeylessRouteUpdates];
    sHoustonEnabled = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeyHoustonEnabled];
    sPollsFeatureEnabled = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeyPollsEnabled];
    sPollOptionAlignment = [[NSUserDefaults standardUserDefaults] integerForKey:UDKeyPollOptionAlignment];
    if (sPollOptionAlignment != ApolloPollOptionAlignmentCenter && sPollOptionAlignment != ApolloPollOptionAlignmentLeft) {
        sPollOptionAlignment = ApolloPollOptionAlignmentCenter;
        [standardDefaults setInteger:sPollOptionAlignment forKey:UDKeyPollOptionAlignment];
    }
    // Surface a revoked/expired cookie (detected response-side in
    // ApolloWebJSONNoteResponse) as a re-login prompt wherever the user is.
    [[NSNotificationCenter defaultCenter] addObserverForName:ApolloWebJSONSessionExpiredNotification
                                                      object:nil
                                                       queue:[NSOperationQueue mainQueue]
                                                  usingBlock:^(NSNotification *note) {
        NSString *username = note.userInfo[@"username"];
        [ApolloWebSessionLoginViewController presentExpiredSessionPromptForUsername:username];
    }];
    // ...and a rate-limited one (HTTP 429 on every request until Reddit's
    // window resets) as a notice: once when it starts, and once more on coming
    // back to the app after a minute or more in the background while it still
    // lasts. Only web-session accounts ever record a limit, so API-key
    // accounts never see this.
    [[NSNotificationCenter defaultCenter] addObserverForName:ApolloWebJSONSessionRateLimitedNotification
                                                      object:nil
                                                       queue:[NSOperationQueue mainQueue]
                                                  usingBlock:^(NSNotification *note) {
        NSTimeInterval seconds = [note.userInfo[@"seconds"] doubleValue];
        // A suspended account is limited because it's suspended (Reddit gives
        // it a fraction of the usual budget), so its banner says that instead,
        // ahead of the offer below, which is about a setting that can't help.
        if (ApolloSuspensionBannerShowForRateLimit(NO)) return;
        // An account that signed in before the Reduce Rate Limiting offer
        // existed gets it here, once, in place of the toast.
        if (ApolloReduceRateLimitingOfferAtRateLimit(seconds)) return;
        ApolloShowRedditRateLimitToast(seconds);
    }];
    // The reminder is for someone who left and came back, not for every time
    // the app becomes active again: Control Center, the notification shade,
    // the app switcher and a system prompt all do that without the app ever
    // leaving the screen, and each one brought the same notice down again.
    static NSTimeInterval sRateLimitNoticeBackgroundedAt = 0;
    [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidEnterBackgroundNotification
                                                      object:nil
                                                       queue:[NSOperationQueue mainQueue]
                                                  usingBlock:^(__unused NSNotification *note) {
        sRateLimitNoticeBackgroundedAt = [[NSDate date] timeIntervalSince1970];
    }];
    [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidBecomeActiveNotification
                                                      object:nil
                                                       queue:[NSOperationQueue mainQueue]
                                                  usingBlock:^(__unused NSNotification *note) {
        NSTimeInterval backgroundedAt = sRateLimitNoticeBackgroundedAt;
        sRateLimitNoticeBackgroundedAt = 0;
        // Wall-clock time: the app doesn't run while it's in the background.
        if (backgroundedAt <= 0 || [[NSDate date] timeIntervalSince1970] - backgroundedAt < 60.0) return;
        NSTimeInterval wait = ApolloWebJSONOptionalReadBackoff(ApolloActiveWebSessionUsername());
        if (wait > 0 && !ApolloSuspensionBannerShowForRateLimit(YES)) ApolloShowRedditRateLimitToast(wait);
    }];
    // Reddit's own red bar for a suspended account, which Apollo never showed.
    ApolloSuspensionBannerInstall();
    // Picture-in-Picture hydration.
    sPiPEnabled = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeyPictureInPictureEnabled];
    sPiPActivationMode = [[NSUserDefaults standardUserDefaults] integerForKey:UDKeyPictureInPictureActivation];
    if (sPiPActivationMode < ApolloPiPActivationModeAllVideos || sPiPActivationMode > ApolloPiPActivationModeAllVideosAndGifs) {
        sPiPActivationMode = ApolloPiPActivationModeUnmutedOnly; // matches the registered default
        [standardDefaults setInteger:sPiPActivationMode forKey:UDKeyPictureInPictureActivation];
    }
    sPiPStartPosition = [[NSUserDefaults standardUserDefaults] integerForKey:UDKeyPictureInPictureStartPosition];
    if (sPiPStartPosition < ApolloPiPStartPositionTopLeft || sPiPStartPosition > ApolloPiPStartPositionLastPosition) {
        sPiPStartPosition = ApolloPiPStartPositionTopRight;
        [standardDefaults setInteger:sPiPStartPosition forKey:UDKeyPictureInPictureStartPosition];
    }
    sPiPNativeEnabled = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeyPictureInPictureNative];
    sPiPLoop = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeyPictureInPictureLoop];
    sPiPStartHidden = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeyPictureInPictureStartHidden];
    sPiPSkipButtons = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeyPictureInPictureSkipButtons];
    sPiPSkipSeconds = [[NSUserDefaults standardUserDefaults] integerForKey:UDKeyPictureInPictureSkipSeconds];
    if (sPiPSkipSeconds != 5 && sPiPSkipSeconds != 10 && sPiPSkipSeconds != 15 && sPiPSkipSeconds != 30) {
        sPiPSkipSeconds = 10;
        [standardDefaults setInteger:sPiPSkipSeconds forKey:UDKeyPictureInPictureSkipSeconds];
    }
    sPiPProgressBar = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeyPictureInPictureProgressBar];
    // Sound settings: clamp through the policy's mappers (out-of-range -> the
    // registered default) and write the clamped value back when it changed.
    NSInteger storedSoundConflict = [[NSUserDefaults standardUserDefaults] integerForKey:UDKeyPictureInPictureSoundConflict];
    sPiPSoundConflict = ApolloPiPSoundConflictFromStored(storedSoundConflict);
    if (sPiPSoundConflict != storedSoundConflict) {
        [standardDefaults setInteger:sPiPSoundConflict forKey:UDKeyPictureInPictureSoundConflict];
    }
    NSInteger storedUnmuteOnOpen = [[NSUserDefaults standardUserDefaults] integerForKey:UDKeyPictureInPictureUnmuteOnOpen];
    sPiPUnmuteOnOpen = ApolloPiPUnmuteOnOpenFromStored(storedUnmuteOnOpen);
    if (sPiPUnmuteOnOpen != storedUnmuteOnOpen) {
        [standardDefaults setInteger:sPiPUnmuteOnOpen forKey:UDKeyPictureInPictureUnmuteOnOpen];
    }
    // PiP return-to-post toggle (registered default YES).
    sPiPReturnToPost = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeyPictureInPictureReturnToPost];

    // Tag filter feature hydration.
    sNSFWBlurOverride = [[NSUserDefaults standardUserDefaults] integerForKey:UDKeyNSFWBlurOverride];
    if (sNSFWBlurOverride < 0 || sNSFWBlurOverride > 2) sNSFWBlurOverride = 0;
    sTagFilterEnabled = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeyTagFilterEnabled];
    sTagFilterNSFW = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeyTagFilterNSFW];
    sTagFilterSpoiler = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeyTagFilterSpoiler];
    {
        NSString *mode = (NSString *)[[NSUserDefaults standardUserDefaults] objectForKey:UDKeyTagFilterMode];
        if ([mode isKindOfClass:[NSString class]] && ([mode isEqualToString:@"hide"] || [mode isEqualToString:@"blur"])) {
            sTagFilterMode = [mode copy];
        } else {
            sTagFilterMode = @"blur";
        }
    }
    {
        id raw = [[NSUserDefaults standardUserDefaults] objectForKey:UDKeyTagFilterSubredditOverrides];
        NSMutableDictionary<NSString *, NSDictionary *> *clean = [NSMutableDictionary dictionary];
        if ([raw isKindOfClass:[NSDictionary class]]) {
            for (id key in (NSDictionary *)raw) {
                if (![key isKindOfClass:[NSString class]]) continue;
                NSString *sub = [(NSString *)key stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]].lowercaseString;
                if (sub.length == 0) continue;
                id v = ((NSDictionary *)raw)[key];
                if (![v isKindOfClass:[NSDictionary class]]) continue;
                clean[sub] = (NSDictionary *)v;
            }
        }
        sTagFilterSubredditOverrides = [clean copy];
    }

    // Post filters (Reborn): the store cleans what NSUserDefaults holds (it can
    // carry hand-edited or restored values) and builds both the form the settings
    // screens show and the lowercased one the feed matches against.
    [ApolloPostFilterStore loadFromDefaults];
    sFilterListsSortAlphabetically = [[NSUserDefaults standardUserDefaults] boolForKey:UDKeyFilterListsSortAlphabetically];

    // Trim ReadPostIDs if over configured max
    if (sReadPostMaxCount > 0) {
        NSArray *postIDs = [[NSUserDefaults standardUserDefaults] stringArrayForKey:@"ReadPostIDs"];
        if (postIDs && (NSInteger)postIDs.count > sReadPostMaxCount) {
            NSArray *trimmed = [postIDs subarrayWithRange:NSMakeRange(postIDs.count - (NSUInteger)sReadPostMaxCount, (NSUInteger)sReadPostMaxCount)];
            [[NSUserDefaults standardUserDefaults] setObject:trimmed forKey:@"ReadPostIDs"];
            ApolloLog(@"[RecentlyRead] Trimmed ReadPostIDs from %lu to %ld entries", (unsigned long)postIDs.count, (long)sReadPostMaxCount);
        }
    }

    sRandomSubredditsSource = (NSString *)[[NSUserDefaults standardUserDefaults] objectForKey:UDKeyRandomSubredditsSource];
    sRandNsfwSubredditsSource = (NSString *)[[NSUserDefaults standardUserDefaults] objectForKey:UDKeyRandNsfwSubredditsSource];
    sTrendingSubredditsSource = (NSString *)[[NSUserDefaults standardUserDefaults] objectForKey:UDKeyTrendingSubredditsSource];
    sTrendingSubredditsLimit = (NSString *)[[NSUserDefaults standardUserDefaults] objectForKey:UDKeyTrendingSubredditsLimit];
    sRecentlyVisitedSubredditsLimit = [[NSUserDefaults standardUserDefaults] stringForKey:UDKeyRecentlyVisitedSubredditsLimit] ?: @"5";

    // Launch hooks are cache-only and fail open until this off-main seed lands.
    // The seed also queues refreshes after loading the last-known-good values.
    ApolloSeedSubredditSourceMemoryCacheAsync();

    %init;

    ApolloMarkdownGifInstall();

    // Apollo's sideload-unlock flags only ever go absent -> YES, so re-writing
    // every one of them on each launch just dirties two cfprefsd domains and
    // makes it rewrite both plists. A stamp per domain re-runs the writes
    // whenever the tweak version changes and whenever that domain is reset,
    // which is the only way the flags can go missing again.
    NSString *sideloadStamp = @TWEAK_VERSION;
    NSUserDefaults *appDefaults = [NSUserDefaults standardUserDefaults];
    if (![[appDefaults stringForKey:UDKeySideloadFlagsStamp] isEqualToString:sideloadStamp] ||
        ![@"ya" isEqual:[appDefaults objectForKey:@"awesome_notifications"]] ||
        ![appDefaults boolForKey:@"airprint-active"]) {
        // Ultra pre-migration
        [appDefaults setObject:@"ya" forKey:@"awesome_notifications"];
        // Unlock Chumbus theme (normally requires 1000 boop button taps in Theme Settings)
        [appDefaults setBool:YES forKey:@"airprint-active"];
        [appDefaults setObject:sideloadStamp forKey:UDKeySideloadFlagsStamp];
    }

    NSUserDefaults *sharedSuite = [[NSUserDefaults alloc] initWithSuiteName:@"group.com.christianselig.apollo"];
    if (sharedSuite && (![[sharedSuite stringForKey:UDKeyGroupUnlockFlagsStamp] isEqualToString:sideloadStamp] ||
                        !ApolloGroupUnlockFlagsAllSet(sharedSuite))) {
        for (size_t i = 0; i < kApolloGroupUnlockFlagCount; i++) {
            [sharedSuite setBool:YES forKey:kApolloGroupUnlockFlags[i]];
        }
        [sharedSuite setObject:sideloadStamp forKey:UDKeyGroupUnlockFlagsStamp];
    }

    // Suppress wallpaper prompt. Apollo only compares this date against now, so
    // one far-future value keeps the prompt away for months; writing a fresh
    // NSDate every launch made the main preferences plist dirty every launch
    // even when nothing else had changed.
    id wallpaperPromptDate = [appDefaults objectForKey:@"WallpaperPromptMostRecent2"];
    if (![wallpaperPromptDate isKindOfClass:[NSDate class]] ||
        [(NSDate *)wallpaperPromptDate timeIntervalSinceNow] < 60*60*24*30) {
        [appDefaults setObject:[NSDate dateWithTimeIntervalSinceNow:60*60*24*90]
                        forKey:@"WallpaperPromptMostRecent2"];
    }

    // Sideload fixes. SecItemDelete is hooked on device too now (not just the simulator): the
    // keychain self-heal and container mirror need it to sweep synced shadow items on sign-out,
    // so a subsequent sign-in isn't re-broken by a stale synced copy.
    //
    // Every module's fishhook bindings go through this ONE call: rebind_symbols
    // walks all ~2k loaded images per call, and four separate calls paid that
    // walk four times. The Security bindings have to be installed here, before
    // the Web JSON keychain hydration below, so this is the call the others join.
    // (ApolloSwiftSingletonCapture, ApolloRedgifsQueuedFetchesLock and
    // ApolloImageUploadHost rebind only Apollo's own image with
    // rebind_symbols_image, which skips that walk.)
    struct rebinding rebindings[5 + 2 * ApolloRebornMaxAppendedRebindings] = {
        {"SecItemAdd", (void *)SecItemAdd_replacement, (void **)&SecItemAdd_orig},
        {"SecItemCopyMatching", (void *)SecItemCopyMatching_replacement, (void **)&SecItemCopyMatching_orig},
        {"SecItemUpdate", (void *)SecItemUpdate_replacement, (void **)&SecItemUpdate_orig},
        {"SecItemDelete", (void *)SecItemDelete_replacement, (void **)&SecItemDelete_orig},
        {"uname", (void *)uname_replacement, (void **)&uname_orig},
    };
    size_t rebindingCount = 5;
    rebindingCount += ApolloPhotoComposerAppendRebindings(&rebindings[rebindingCount]);
    rebind_symbols(rebindings, rebindingCount);
    ApolloImageUploadHostInstallRebindings();

    if ([[NSUserDefaults standardUserDefaults] boolForKey:UDKeyEnableFLEX]) {
        if (!%c(FLEXManager)) {
            // try to load from our ApolloReborn.bundle/libFLEX.dylib
            NSString *flexFromBundle = ApolloBundledResourcePath(@"libflex", @"dylib");
            if (flexFromBundle) dlopen(flexFromBundle.UTF8String, RTLD_LAZY);
        }
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [[%c(FLEXManager) performSelector:@selector(sharedManager)] performSelector:@selector(showExplorer)];
        });
    }

    // Web JSON keychain hydration — must run after the SecItem fishhooks above so
    // the simulator's virtualized keychain is in place (see the deferral note
    // where sWebJSONEnabled is read). Migrates any legacy NSUserDefaults cookie,
    // then any legacy single-global session, into the per-account store.
    ApolloWebJSONLoadPersistedCredentials();
    // Per-account coherence: a stored web session IS that account's sign-in —
    // it only works while the Web JSON transport is enabled. The mode is
    // chosen per account now (sign-in choosers no longer gate on this flag,
    // and turning an account's mode off REMOVES its session), so "sessions
    // exist but the flag is off" is a stale kill-switch state from an older
    // build; without this the accounts would badge as keyless in the switcher
    // while every one of their requests hangs.
    if (!sWebJSONEnabled && ApolloWebSessionUsernames().count > 0) {
        sWebJSONEnabled = YES;
        [[NSUserDefaults standardUserDefaults] setBool:YES forKey:UDKeyWebJSONEnabled];
        ApolloLog(@"[WebJSON] Enabled Web JSON transport at launch — %lu web-session account(s) exist",
                  (unsigned long)ApolloWebSessionUsernames().count);
    }
    if (sWebJSONEnabled) {
        NSArray<NSString *> *webSessionUsers = ApolloWebSessionUsernames().allObjects;
        ApolloLog(@"[WebJSON] enabled at launch, %lu web-session account(s): %@",
                  (unsigned long)webSessionUsers.count, webSessionUsers);
        // Poison repair + bearer attribution, both before AccountManager loads
        // the account blobs. Repair MUST run first: on a poisoned blob the
        // victim index still carries the web-session username, so seeding
        // first would register the victim's REAL token under that username —
        // and the chokepoint would then cookie-rewrite the victim's post-
        // repair identity refresh as the wrong user, re-poisoning the account
        // the moment it's selected. Repair clears the victim's currentUser, so
        // the seed skips it and its requests stay on the oauth path.
        @try { ApolloWebJSONRepairPoisonedAccountBlobs(); }
        @catch (NSException *e) { ApolloLog(@"[WebJSON][repair] launch repair threw: %@", e); }
        ApolloWebJSONSeedBearerRegistryFromDisk();
    }

    // Cold-start identity: synthesize a signed-in account for every stored
    // per-account web session that doesn't have one yet. Deliberately NOT gated
    // on ApolloWebJSONHasUsableSession() — that now resolves by the ACTIVE
    // account, which at this point in %ctor is necessarily none (AccountManager
    // hasn't loaded anything yet this launch), so it would be circular for the
    // very call that's supposed to create the first account. Gating on the
    // master flag + iterating every stored web-session username instead handles
    // both the truly-keyless cold start AND a second/third web-session account
    // harvested in a previous run that hasn't materialized into RedditAccounts2
    // yet. ApolloWebJSONSynthesizeSignedInAccount is idempotent per-username.
    if (sWebJSONEnabled) {
        for (NSString *username in ApolloWebSessionUsernames()) {
            @try { ApolloWebJSONSynthesizeSignedInAccount(username); }
            @catch (NSException *e) { ApolloLog(@"[WebJSON][identity] launch synthesis failed for u/%@: %@", username, e); }
        }
    }
    // This launch loads accounts fresh, so any "restart to activate" state left
    // over from a mid-session web login is now resolved — clear the indicator.
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:UDKeyWebJSONPendingRestart];
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:UDKeyWebJSONPendingRestartUsername];

    // Start only after every setting is loaded and any launch-time account
    // synthesis has finished, so the first projection sees the final persisted
    // account array. The feature is dormant when its opt-in flag is off.
    ApolloPerAccountFavoritesStart();
    [[ApolloAutomaticBackup sharedManager] start];

    // Mirror the selected app icon for Bark notification icon passthrough.
    ApolloBarkCaptureInitialIconSelection();

    ApolloSetupAssistantStart();

    // Redirect user to Custom API settings if no API credentials are set — but not
    // when at least one web-session account is configured (no API key is expected
    // for those). Checked by configured-account count, not the active account, so
    // this doesn't depend on which account happens to be current right now.
    if ([standardDefaults integerForKey:UDKeySetupAssistantState] == ApolloSetupStateExistingInstall &&
        !ApolloSetupAssistantBlocksLaunchPrompts() &&
        [sRedditClientId length] == 0 && !(sWebJSONEnabled && ApolloWebSessionUsernames().count > 0)) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            if (ApolloSetupAssistantBlocksLaunchPrompts()) return;
            UIWindow *mainWindow = ((UIWindowScene *)UIApplication.sharedApplication.connectedScenes.anyObject).windows.firstObject;
            UITabBarController *tabBarController = (UITabBarController *)mainWindow.rootViewController;
            // Navigate to Settings tab
            tabBarController.selectedViewController = [tabBarController.viewControllers lastObject];
            // The selected child is the navigation controller in the stock
            // layout, but a UISplitViewController under the iPad pane layout —
            // unwrap rather than casting, or this push hits the split
            // controller and throws.
            UINavigationController *settingsNavController =
                ApolloNavigationControllerForTabChild(tabBarController.selectedViewController);
            if (!settingsNavController) {
                ApolloLog(@"[Tweak] no navigation controller for the settings tab; skipping Custom API redirect");
                return;
            }

            // Push Custom API directly
            CustomAPIViewController *vc = [[CustomAPIViewController alloc] initWithStyle:UITableViewStyleInsetGrouped];
            [settingsNavController pushViewController:vc animated:YES];
        });
    }

    // Anonymous MAU heartbeat: fire on every foreground; the once-a-day throttle
    // and opt-out flag inside ApolloSendUsageHeartbeatIfNeeded handle the rest.
    // Registering the observer here avoids hunting for an app-lifecycle hook.
    [[NSNotificationCenter defaultCenter]
        addObserverForName:UIApplicationDidBecomeActiveNotification
                    object:nil
                     queue:[NSOperationQueue mainQueue]
                usingBlock:^(NSNotification *note) {
        // Silent, so the Setup Assistant doesn't hold it back.
        ApolloWebJSONRouteUpdatesCheckIfNeeded();
        if (ApolloSetupAssistantBlocksLaunchPrompts()) return;
        ApolloSendUsageHeartbeatIfNeeded();
        ApolloUpdateCheckIfNeeded();
    }];

    // Login-persistence diagnostics: snapshot where the account lives at each lifecycle
    // transition so a warm sign-out (wiped while only backgrounded — the "signed out by the
    // time I got to the store" reports) is pinned to an event and a storage layer. Snapshot
    // work is scheduled off-main because it decodes archived clients and reads the keychain.
    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    NSDictionary<NSNotificationName, NSString *> *snapshotEvents = @{
        UIApplicationDidBecomeActiveNotification:   @"didBecomeActive",
        UIApplicationWillResignActiveNotification:  @"willResignActive",
        UIApplicationDidEnterBackgroundNotification: @"didEnterBackground",
        UIApplicationWillEnterForegroundNotification: @"willEnterForeground",
    };
    for (NSNotificationName name in snapshotEvents) {
        NSString *reason = snapshotEvents[name];
        [nc addObserverForName:name object:nil queue:[NSOperationQueue mainQueue]
                    usingBlock:^(NSNotification *note) { ApolloScheduleAccountSnapshot(reason); }];
    }
    // A session boundary is safe in the constructor because it does no account
    // decoding. The first full snapshot arrives from didBecomeActive, after
    // Apollo/CFNetwork have finished launch initialization.
    NSString *appVersion = [[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleShortVersionString"] ?: @"?";
    ApolloLoginDiag(@"===== launch (Apollo %@, tweak %@) =====", appVersion, @TWEAK_VERSION);
}
