// Web JSON — identity integration (deferred item 3; see
// docs/web-json-spike-findings.md).
//
// Problem this solves (the "Reddit killed our keys" case): Apollo's request
// pipeline is gated on holding a valid OAuth credential. On launch it tries to
// mint/refresh a bearer token via www.reddit.com/api/v1/access_token, which
// needs a configured API client id. With the keys revoked (or never set), the
// mint fails, Apollo never issues the listing request, and the cookie transport
// has nothing at the chokepoint to rewrite — the harvested cookie is valid but
// inert.
//
// The fix here makes Apollo *believe it is authenticated* when a usable Web JSON
// session exists, so it proceeds to issue the reads/writes that
// ApolloWebJSONRewriteRequest then re-points at cookie-authed www.reddit.com:
//
//   1. -isAuthenticated / -isAuthenticatedWithOAuth report YES.
//   2. A synthetic RDKOAuthCredential (dummy bearer, far-future duration) is
//      installed on the shared RDKClient whenever it lacks a live credential, so
//      outgoing requests carry an Authorization header (which the chokepoint
//      strips and replaces with the cookie anyway).
//   3. The token mint/refresh entry points
//      (-retrieveAccessTokenForApplicationOnlyWithCompletion:,
//      -retrieveAccessTokenWithCompletion:, -refreshAccessTokenWithCompletion:)
//      are short-circuited: instead of POSTing api/v1/access_token (which 403s
//      without keys and fires the completion with an error — the thing that
//      actually stalls cold start), they install the synthetic credential and
//      report success. The completion type was confirmed in Hopper to be
//      void(^)(id, NSError *) (the app-only mint invokes it as `(nil, error)`
//      and refresh forwards the same block), so reporting (nil, nil) = success is
//      safe. A failed real mint does NOT clear the credential (verified in the
//      trace), so the substitution only has to suppress the error callback.
//
//   4. For an account with a stored web session but no on-disk account yet, a
//      signed-in account is synthesized from that session
//      (ApolloWebJSONSynthesizeSignedInAccount(username), below) so AccountManager
//      loads it on launch — the account tab shows the user and write actions
//      (vote/comment) unblock, since those gate on AccountManager.currentAccountIndex
//      != nil, NOT on RDKClient auth state. Rather than construct Swift account
//      objects (AccountManager's collection has no ObjC accessor), we write the
//      on-disk blobs Apollo's own loader reads (NSUserDefaults `RedditAccounts2`
//      = [RDKClient], Valet keychain `2RedditAccounts2` = [[String:String]],
//      `CurrentRedditAccountIndex`), reusing a real archived RDKClient as the
//      template. Synthesis APPENDS to both arrays (never replaces), so existing
//      accounts — OAuth or other web-session users — coexist. Triggered both at
//      login harvest (with a restart prompt) and in %ctor, once per stored
//      web-session username (before AccountManager loads, so it takes effect
//      same-launch).
//
// Per-CLIENT resolution (ApolloWebJSONShouldActForClient, below) is what lets a
// web-session account and a real OAuth account coexist: every hook here acts
// only on the client whose own currentUser.username has a stored web session
// (plus the anonymous app-only bootstrap client, which stays on the global
// active-account gate). A named OAuth account's request/auth path is untouched
// in every foreground/background combination — the earlier active-account-only
// gate suppressed background OAuth clients' real token refreshes and let the
// transport hijack their requests, which is how switch-back poisoning happened.
// A real (even stale) credential is never clobbered, so a working OAuth
// credential is never bypassed and disabling Web JSON Mode restores it.
//
// Verified end-to-end in the iOS 26 simulator with a harvested u/<user> cookie:
// account tab shows the user, personalized reads (subscriptions/profile/inbox/
// vote-state) load, and upvote/downvote POSTs route to www.reddit.com/api/vote
// with cookie + modhash (no "Sign In to Upvote" gate). Device validation of the
// real-keychain/Valet write is the only remaining check.

#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <objc/message.h>

#import "ApolloWebJSON.h"
#import "ApolloWebJSONRoutes.h"
#import "ApolloWebJSONFriends.h"
#import "ApolloToast.h"
#import "ApolloWebJSONRouteUpdates.h"
#import "ApolloState.h"
#import "ApolloCommon.h"
#import "ApolloRedditTracking.h"
#import "ApolloUserProfileCache.h"
#import "ApolloWebSessionStore.h"
#import "ApolloAccountSuspension.h"
#import "ApolloReduceRateLimiting.h"
#import "ApolloAllPlusNSFW.h"
#import "ApolloSubscriptionRefreshGuard.h"

// Minimal surface of Apollo's RedditKit classes used here. Real definitions live
// in Headers/ObjC/{RDKClient,RDKOAuthCredential,RDKAccessToken}.h (not on the
// build include path); these declarations keep clang happy for the hook.
@interface RDKClient : NSObject
+ (instancetype)sharedClient;
- (id)authorizationCredential;
- (void)setAuthorizationCredential:(id)credential;
- (void)forceSetExistingAuthorizationCredentialOnRequestSerializer;
- (BOOL)isAuthenticated;
- (BOOL)isAuthenticatedWithOAuth;
- (id)currentUser;
- (void)setCurrentUser:(id)user;
+ (unsigned long long)allScopes;
// Token mint/refresh entry points. Their completion is `void(^)(id, NSError *)`
// (verified in Hopper: -[RDKClient retrieveAccessTokenForApplicationOnlyWithCompletion:]
// invokes it as `(nil, error)`, and -refreshAccessTokenWithCompletion: forwards
// the same block) — error==nil signals success and the caller reads
// self.authorizationCredential, not the first arg.
- (id)retrieveAccessTokenForApplicationOnlyWithCompletion:(id)completion;
- (id)retrieveAccessTokenWithCompletion:(id)completion;
- (id)refreshAccessTokenWithCompletion:(id)completion;
// The request chokepoint every get/post/put/deletePath: call funnels into.
- (id)taskWithMethod:(NSString *)method path:(NSString *)path parameters:(id)parameters
          completion:(void (^)(NSHTTPURLResponse *, id, NSError *))completion;
@end

// Headers/ObjC/RDKUser.h — the properties the subscription-walk guard below
// reads and hooks.
@interface RDKUser : NSObject
@property (nonatomic, copy) NSString *username;
@property (nonatomic, copy) NSArray *subscribedSubreddits;
@property (nonatomic, copy) NSArray *moderatedSubreddits;
@end

// ~100 years, so Apollo never considers the token expired and never tries to
// refresh it.
static const unsigned long long kApolloWebJSONSyntheticDuration = 100ULL * 365 * 24 * 60 * 60;

// Returns the credential's access-token string (credential.accessToken.accessToken)
// or nil. Tolerant of nil/odd objects via respondsToSelector.
static NSString *ApolloWebJSONCredentialTokenString(id credential) {
    if (!credential || ![credential respondsToSelector:@selector(accessToken)]) return nil;
    id accessToken = ((id (*)(id, SEL))objc_msgSend)(credential, @selector(accessToken));
    if (!accessToken || ![accessToken respondsToSelector:@selector(accessToken)]) return nil;
    id tokenString = ((id (*)(id, SEL))objc_msgSend)(accessToken, @selector(accessToken));
    return [tokenString isKindOfClass:[NSString class]] ? (NSString *)tokenString : nil;
}

// Builds an RDKOAuthCredential wrapping a synthetic RDKAccessToken via KVC, so
// no link-time dependency on the private classes is needed. The token embeds
// `username` (per-account variant) so the transport chokepoint can tell WHICH
// web-session account's cookie a request needs; an empty username mints the
// bare sentinel, which the chokepoint resolves as "the active account".
static id ApolloWebJSONMakeSyntheticCredential(NSString *username) {
    Class accessTokenClass = objc_getClass("RDKAccessToken");
    Class credentialClass = objc_getClass("RDKOAuthCredential");
    if (!accessTokenClass || !credentialClass) {
        ApolloLog(@"[WebJSON][identity] RedditKit credential classes unavailable; cannot synthesize");
        return nil;
    }

    NSString *token = ApolloWebJSONSyntheticBearerTokenForUsername(username);
    id accessToken = [[accessTokenClass alloc] init];
    @try {
        [accessToken setValue:token forKey:@"accessToken"];
        [accessToken setValue:@"bearer" forKey:@"tokenType"];
        [accessToken setValue:@(kApolloWebJSONSyntheticDuration) forKey:@"duration"];
        // A non-nil refresh token keeps any "can this be refreshed?" branch happy.
        [accessToken setValue:token forKey:@"refreshToken"];
    } @catch (NSException *e) {
        ApolloLog(@"[WebJSON][identity] Failed to populate synthetic access token: %@", e);
        return nil;
    }

    id credential = [[credentialClass alloc] init];
    @try {
        [credential setValue:accessToken forKey:@"accessToken"];
    } @catch (NSException *e) {
        ApolloLog(@"[WebJSON][identity] Failed to populate synthetic credential: %@", e);
        return nil;
    }
    return credential;
}

// The client's own identity (currentUser.username), lowercased — nil/empty for
// an anonymous client (app-only bootstrap, or an account whose identity never
// resolved). KVC + @try so an unexpected object shape degrades to anonymous.
static NSString *ApolloWebJSONClientUsername(RDKClient *client) {
    if (!client) return nil;
    id user = nil;
    @try { user = [(id)client valueForKey:@"currentUser"]; }
    @catch (__unused NSException *e) { return nil; }
    if (!user) return nil;
    NSString *username = nil;
    @try { username = [user valueForKey:@"username"]; }
    @catch (__unused NSException *e) { return nil; }
    return [username isKindOfClass:[NSString class]] && username.length > 0 ? username.lowercaseString : nil;
}

static BOOL ApolloWebJSONClientIsAppOnly(RDKClient *client) {
    if (!client) return NO;
    @try { return [[(id)client valueForKey:@"usesApplicationOnlyOAuth"] boolValue]; }
    @catch (__unused NSException *e) { return NO; }
}

// Backfills a missing username onto a live currentUser (defined below).
static void ApolloWebJSONBackfillUsernameOnUser(id user);

// YES when the identity layer should act on THIS client — fake its auth state,
// short-circuit its token mints/refreshes, install a synthetic credential.
//
// The old gate was purely global ("a usable cookie session exists"), but the
// RDKClient hooks fire on EVERY client instance, including other signed-in
// accounts' clients running background polls. Acting on those suppressed a
// real OAuth account's token refreshes whenever a web-session account was
// merely foreground — one half of the "switched back to my API-key account but
// it's still keyless" report. The gate is now per-client:
//   • named client (currentUser.username resolved): act iff THAT username has
//     a stored web session — a named OAuth account is never touched, in any
//     foreground/background combination. This also keeps the primary "Reddit
//     killed our keys" restored account working: its username has a session,
//     so its doomed stale-token refresh is still short-circuited.
//   • anonymous app-only client: old global gate. This is the logged-out
//     bootstrap client; substituting its mint is what lets a keyless cold
//     start proceed to the cookie-authed reads.
//   • anonymous NON-app-only client: never act. It's some account whose
//     identity hasn't resolved — if it were a web-session account it would
//     have been synthesized/backfilled with a username; assuming it's ours and
//     suppressing its refresh is exactly the cross-account damage we're fixing.
// When the flag is off this is NO everywhere and the real OAuth path is
// byte-for-byte untouched.
static BOOL ApolloWebJSONShouldActForClient(RDKClient *client) {
    if (!client || !sWebJSONEnabled) return NO;
    NSString *username = ApolloWebJSONClientUsername(client);
    if (username.length > 0) return ApolloWebSessionFor(username) != nil;
    if (ApolloWebJSONClientIsAppOnly(client)) return ApolloWebJSONHasUsableSession();
    return NO;
}

// Feeds the bearer-ownership registry (ApolloWebJSON.m) so the transport
// chokepoint can attribute requests to accounts. A named client's REAL token
// registers under its own username; an app-only client's real token registers
// under the ACTIVE web-session username, preserving the old behavior where
// app-only reads ride the active account's cookie in the dead-keys case (the
// app-only account lives outside RedditAccounts2, so this cannot poison an
// account blob). Anonymous user-account clients are never registered — guessing
// their owner is how cross-account contamination started.
static void ApolloWebJSONRegisterClientBearer(RDKClient *client) {
    if (!client || !sWebJSONEnabled) return;
    id credential = [client respondsToSelector:@selector(authorizationCredential)] ? [client authorizationCredential] : nil;
    NSString *token = ApolloWebJSONCredentialTokenString(credential);
    if (token.length == 0 || ApolloWebJSONBearerIsSynthetic(token)) return;
    NSString *username = ApolloWebJSONClientUsername(client);
    if (username.length == 0 && ApolloWebJSONClientIsAppOnly(client)) {
        username = ApolloWebSessionFor(ApolloActiveWebSessionUsername()) != nil ? ApolloActiveWebSessionUsername() : nil;
    }
    if (username.length > 0) ApolloWebJSONRegisterAccountBearer(username, token);
}

// Installs a synthetic credential on `client` when the identity layer is
// acting for it and the client has no REAL credential. Idempotent and cheap;
// safe to call from several entry points. A real (even stale) credential is
// never clobbered — it's what lets the restored dead-keys account go back to
// OAuth if Web JSON Mode is turned off — but an older synthetic credential IS
// upgraded in place when the desired per-account variant differs (bare legacy
// sentinel -> per-account token once the username is known).
static void ApolloWebJSONInstallSyntheticCredentialIfNeeded(RDKClient *client) {
    if (!client || !ApolloWebJSONShouldActForClient(client)) return;

    // Named web-session client mints its own per-account token; the anonymous
    // app-only bootstrap client mints the bare sentinel, which the chokepoint
    // resolves as "the active account" (correct across account switches).
    NSString *clientUsername = ApolloWebJSONClientUsername(client);
    NSString *desiredToken = ApolloWebJSONSyntheticBearerTokenForUsername(clientUsername);

    id existing = [client respondsToSelector:@selector(authorizationCredential)] ? [client authorizationCredential] : nil;
    NSString *existingToken = ApolloWebJSONCredentialTokenString(existing);
    if (existingToken.length > 0) {
        if (!ApolloWebJSONBearerIsSynthetic(existingToken)) {
            // Real (possibly stale) credential — leave it, but make sure the
            // chokepoint knows whose it is so its requests get THIS account's
            // cookie instead of falling through to oauth with a dead token.
            ApolloWebJSONRegisterClientBearer(client);
            return;
        }
        if ([existingToken isEqualToString:desiredToken]) return; // already correct
    }

    id synthetic = ApolloWebJSONMakeSyntheticCredential(clientUsername);
    if (!synthetic) return;

    if ([client respondsToSelector:@selector(setAuthorizationCredential:)]) {
        [client setAuthorizationCredential:synthetic];
    }
    if ([client respondsToSelector:@selector(forceSetExistingAuthorizationCredentialOnRequestSerializer)]) {
        [client forceSetExistingAuthorizationCredentialOnRequestSerializer];
    }
    // Belt-and-suspenders: if the loaded currentUser came in without a username,
    // backfill it here too (isAuthenticated is called frequently, including before
    // authed reads), so the profile listing + comment-edit ownership work even if
    // the -setCurrentUser: timing is missed.
    if ([client respondsToSelector:@selector(currentUser)]) {
        ApolloWebJSONBackfillUsernameOnUser([client currentUser]);
    }
    ApolloLog(@"[WebJSON][identity] Installed synthetic credential (%@) for cookie session",
              clientUsername.length > 0 ? [@"u/" stringByAppendingString:clientUsername] : @"app-only/bootstrap");
}

// Invokes a token-method completion as success. Signature verified in Hopper:
// void(^)(id, NSError *) — the caller keys off error==nil and reads
// self.authorizationCredential, so (nil, nil) is "succeeded". Dispatched to the
// main queue to mirror the original's async network-completion timing (callers
// don't expect a synchronous callback on their own stack).
static void ApolloWebJSONFulfillTokenCompletion(id completion) {
    if (!completion) return;
    void (^block)(id, NSError *) = [completion copy];
    dispatch_async(dispatch_get_main_queue(), ^{ block(nil, nil); });
}

// Same signature, failure side: error != nil is what every caller checks before
// touching self.authorizationCredential.
static void ApolloWebJSONFailTokenCompletion(id completion, NSString *reason) {
    if (!completion) return;
    NSError *error = [NSError errorWithDomain:@"ApolloReborn.WebJSON.Identity"
                                         code:881
                                     userInfo:@{ NSLocalizedDescriptionKey: reason ?: @"Token refresh unavailable." }];
    void (^block)(id, NSError *) = [completion copy];
    dispatch_async(dispatch_get_main_queue(), ^{ block(nil, error); });
}

// -[RDKClient refreshAccessTokenWithCompletion:] reads
// authorizationCredential.accessToken.refreshToken and hands it straight to
// -refreshAccessTokenWithCompletion:completion:, which stuffs it into
// +[NSDictionary dictionaryWithObjects:forKeys:count:] with no nil check. A
// credential whose refresh token is missing therefore raises
// NSInvalidArgumentException from inside RedditKit — issue #881, seen mid-scroll
// when a token refresh fires on a credential we (or a restore) installed without
// one. Detect the nil BEFORE %orig; there is nothing to refresh with, so failing
// the completion is strictly better than the throw.
static BOOL ApolloWebJSONCredentialHasRefreshToken(RDKClient *client) {
    if (![client respondsToSelector:@selector(authorizationCredential)]) return YES;
    id credential = [client authorizationCredential];
    if (!credential || ![credential respondsToSelector:@selector(accessToken)]) return NO;
    id accessToken = ((id (*)(id, SEL))objc_msgSend)(credential, @selector(accessToken));
    if (!accessToken || ![accessToken respondsToSelector:@selector(refreshToken)]) return NO;
    id refreshToken = ((id (*)(id, SEL))objc_msgSend)(accessToken, @selector(refreshToken));
    return [refreshToken isKindOfClass:[NSString class]] && ((NSString *)refreshToken).length > 0;
}

#pragma mark - Signed-in account synthesis (cold-start identity)

// Apollo's account model is two parallel blobs merged by index (verified in
// Hopper, -[AccountManager init] = sub_100825acc):
//   • NSUserDefaults suite "group.com.christianselig.apollo" key "RedditAccounts2"
//     = NSKeyedArchiver([RDKClient])           — non-sensitive client objects
//   • Valet keychain key "2RedditAccounts2"
//     = NSKeyedArchiver([ [String:String] ])   — per-account OAuth secrets
//   • suite key "CurrentRedditAccountIndex" (Int) selects the active account;
//     the loader forces currentAccountIndex non-nil on the success path, which is
//     the exact gate the vote/comment UI checks ("Sign In to Upvote").
// The Valet service string and the per-account keychain key were read from a live
// install; the loader keeps an account as long as it decodes as an RDKClient and
// has a matching sensitive dict at the same index — it does NOT require a valid
// token (the cookie carries auth at the chokepoint). RDKClient.encodeWithCoder
// persists currentUser, so the username shows immediately.
static NSString *const kApolloGroupSuite = @"group.com.christianselig.apollo";
static CFStringRef const kApolloAccountsKeychainKey = CFSTR("2RedditAccounts2");
// Valet's generic-password service for the shared-group store (read from a live
// keychain). Contains the Apollo base id so the simulator's virtualized Valet
// (Tweak.xm, IsValetQuery) intercepts it too.
static CFStringRef const kApolloValetAccountsService =
    CFSTR("VAL_VALValet_initWithSharedAccessGroupIdentifier:accessibility:_com.christianselig.Apollo_AccessibleAfterFirstUnlock");

// Writes a Valet-shaped generic-password item (mirrors ApolloReplayValetKeychainItems:
// the SecItem* shims strip the access group on device and virtualize it in the sim).
static void ApolloWebJSONWriteValetItem(CFStringRef account, NSData *data) {
    // MANDATORY. Valet encodes its accessibility into the service name above
    // (…_AccessibleAfterFirstUnlock) AND passes kSecAttrAccessible on every read. Omit it here
    // and SecItemAdd defaults the item to kSecAttrAccessibleWhenUnlocked, which a read filters on
    // but SecItemAdd's duplicate check does NOT (service + account + access group are the primary
    // key). The item then misses Valet's read (-25300) while still colliding on add (-25299), and
    // AccountManager, finding no accounts, writes an empty array over the good one.
    //
    // This is unrecoverable without an explicit heal: nothing ever deletes 2RedditAccounts2 (sign
    // out writes an empty array over it), so the item is created exactly once per device and every
    // later write is an update — and an update never changes the protection class. Whichever
    // writer creates it first decides its fate permanently.
    OSStatus st = ApolloUpsertGenericPasswordData(kApolloValetAccountsService,
                                                   account,
                                                   data,
                                                   kSecAttrAccessibleAfterFirstUnlock);
    if (st != errSecSuccess) {
        ApolloLog(@"[WebJSON][identity] Valet write for %@ failed (OSStatus %d)",
                  (__bridge NSString *)account, (int)st);
    }
}

// Non-secure top-level unarchive for Apollo's account blobs (which contain an
// arbitrary RDKClient/AFNetworking object graph, so secure coding with a fixed
// class list isn't practical). Uses the instance API since the convenience
// +unarchiveTopLevelObjectWithData: is deprecated under -Werror.
static id ApolloWebJSONUnarchive(NSData *data) {
    if (![data isKindOfClass:[NSData class]]) return nil;
    NSError *e = nil;
    NSKeyedUnarchiver *u = [[NSKeyedUnarchiver alloc] initForReadingFromData:data error:&e];
    if (!u) return nil;
    u.requiresSecureCoding = NO;
    id obj = nil;
    @try { obj = [u decodeTopLevelObjectForKey:NSKeyedArchiveRootObjectKey error:&e]; }
    @catch (__unused NSException *ex) { obj = nil; }
    [u finishDecoding];
    return obj;
}

// Backfills the logged-in username onto a live RDKMe/RDKUser when it has none.
//
// Why this is needed: when the current account's currentUser is archived WITHOUT
// a username (NSKeyedArchiver omits nil values, so an RDKMe whose identity never
// resolved is stored with no username key at all — and a fullName of "t2_(null)"),
// two things break in Web JSON mode even though the account "exists":
//   • the profile tab spins forever — Apollo builds the listing fetch as
//     /user/<currentUser.username>/overview, and a nil username never fires it
//     (the header still renders from cached karma/avatar fields, which is why
//     testers saw the header but an empty posts/comments list);
//   • comment editing is hidden — Apollo gates the Edit affordance on
//     comment.author == currentUser.username, which a nil username never matches.
//
// The on-disk blob can't be repaired (RDKMe's MTLModel encoding drops a re-set
// username on re-archive — verified: the value sets without throwing but never
// persists), so we patch the LIVE object instead, at -setCurrentUser: (where the
// loaded account installs it) and again whenever we touch the client for the
// cookie session. Idempotent; only ever writes an absent/empty username, so a
// real OAuth account's name is never touched. Gated on a usable web session.
static void ApolloWebJSONBackfillUsernameOnUser(id user) {
    // NOTE: deliberately NOT gated on ApolloWebJSONHasUsableSession() here. This
    // runs from -setCurrentUser: BEFORE %orig installs `user` as the live
    // currentUser, so ApolloActiveAccountUsername() would still report the OLD
    // active account at this point — checking "is the active account a web
    // session" would target the wrong account (or wrongly say no on the very
    // first install). ApolloActiveWebSessionUsername()'s on-disk fallback
    // resolves by CurrentRedditAccountIndex, which synthesis/AccountManager's
    // load keep aligned with the account actually being installed here.
    if (!user || !sWebJSONEnabled) return;
    NSString *username = ApolloActiveWebSessionUsername();
    if (username.length == 0 || !ApolloWebSessionFor(username)) return;

    NSString *existing = nil;
    @try { existing = [user valueForKey:@"username"]; }
    @catch (__unused NSException *e) { return; } // no such key — not our object shape
    if ([existing isKindOfClass:[NSString class]] && existing.length > 0) return;

    @try {
        [user setValue:username forKey:@"username"];
        ApolloLog(@"[WebJSON][identity] Backfilled live currentUser.username -> u/%@", username);
    } @catch (NSException *e) {
        ApolloLog(@"[WebJSON][identity] live username backfill failed: %@", e);
    }
}

// Reads the Valet `2RedditAccounts2` array ([[String:String]]) — the per-index
// sensitive dicts paired with the `RedditAccounts2` ([RDKClient]) array. Used so
// append can read-modify-write rather than clobber existing accounts' secrets.
static NSArray<NSDictionary *> *ApolloWebJSONReadValetAccountsArray(BOOL *outReadFailed) {
    if (outReadFailed) *outReadFailed = NO;
    CFDictionaryRef query =
        ApolloCreateGenericPasswordDataQuery(kApolloValetAccountsService,
                                             kApolloAccountsKeychainKey);
    CFTypeRef result = NULL;
    OSStatus st = SecItemCopyMatching(query, &result);
    CFRelease(query);
    if (st == errSecItemNotFound) {
        if (result) CFRelease(result);
        return @[];
    }
    if (st != errSecSuccess || !result) {
        if (result) CFRelease(result);
        if (outReadFailed) *outReadFailed = YES;
        return nil;
    }
    if (CFGetTypeID(result) != CFDataGetTypeID()) {
        CFRelease(result);
        if (outReadFailed) *outReadFailed = YES;
        ApolloLog(@"[WebJSON][identity] Valet read returned a non-data value");
        return nil;
    }
    NSData *data = (__bridge_transfer NSData *)result;
    id obj = ApolloWebJSONUnarchive(data);
    return [obj isKindOfClass:[NSArray class]] ? obj : @[];
}

// Returns the lowercased username for the account at `index` in RedditAccounts2,
// or nil if absent/unreadable. Used to detect "this username already has an
// account" so re-synthesis for the same user is a no-op rather than a duplicate.
static NSString *ApolloWebJSONUsernameAtIndex(NSArray *accounts, NSUInteger index) {
    if (index >= accounts.count) return nil;
    id client = accounts[index];
    id user = nil;
    @try { user = [client valueForKey:@"currentUser"]; }
    @catch (__unused NSException *e) { return nil; }
    NSString *username = nil;
    @try { username = [user valueForKey:@"username"]; }
    @catch (__unused NSException *e) { return nil; }
    return [username isKindOfClass:[NSString class]] ? username.lowercaseString : nil;
}

BOOL ApolloWebJSONSynthesizeSignedInAccount(NSString *username) {
    if (username.length == 0) return NO;
    ApolloWebSessionEntry *session = ApolloWebSessionFor(username);
    if (session.cookieHeader.length == 0) return NO;
    Class clientClass = objc_getClass("RDKClient");
    if (!clientClass) return NO;

    NSUserDefaults *group = [[NSUserDefaults alloc] initWithSuiteName:kApolloGroupSuite];
    NSString *lowerUsername = username.lowercaseString;

    id existingAccountsObj = ApolloWebJSONUnarchive([group objectForKey:@"RedditAccounts2"]);
    NSArray *existingAccounts = [existingAccountsObj isKindOfClass:[NSArray class]] ? existingAccountsObj : @[];

    // Never clobber an already-loaded account for THIS username. A present
    // account whose currentUser lacks a username is fixed at runtime by
    // ApolloWebJSONBackfillUsernameOnUser (-setCurrentUser: hook below), not
    // here. A DIFFERENT account (OAuth or another web-session user) already
    // present is exactly the case this append path exists to support.
    for (NSUInteger i = 0; i < existingAccounts.count; i++) {
        if ([ApolloWebJSONUsernameAtIndex(existingAccounts, i) isEqualToString:lowerUsername]) {
            ApolloLog(@"[WebJSON][identity] Account for u/%@ already present — skipping synthesis", username);
            return NO;
        }
    }

    // Template: reuse the app-only RDKClient archive (a known-good object graph
    // Apollo itself produced), falling back to a fresh instance.
    id client = ApolloWebJSONUnarchive([group objectForKey:@"RedditApplicationOnlyAccount2"]);
    if (![client isMemberOfClass:clientClass]) client = [[clientClass alloc] init];
    if (!client) return NO;

    @try {
        // Promote from app-only to a real user account.
        [client setValue:@NO forKey:@"usesApplicationOnlyOAuth"];
        if (session.modhash.length > 0) [client setValue:session.modhash forKey:@"modhash"];
        if ([clientClass respondsToSelector:@selector(allScopes)]) {
            unsigned long long all = [clientClass allScopes];
            [client setValue:@(all) forKey:@"authorizationScope"];
        }
        Class userClass = objc_getClass("RDKUser");
        if (userClass) {
            id user = [[userClass alloc] init];
            [user setValue:username forKey:@"username"];
            [client setValue:user forKey:@"currentUser"];
        }
        id cred = ApolloWebJSONMakeSyntheticCredential(username);
        if (cred) [client setValue:cred forKey:@"authorizationCredential"];
    } @catch (NSException *ex) {
        ApolloLogError(@"[WebJSON][identity] account configuration failed: %@", ex);
        return NO;
    }

    // Append (not replace) to RedditAccounts2 — the new account's index is the
    // current count, kept aligned with the Valet array appended below.
    NSMutableArray *newAccounts = [existingAccounts mutableCopy];
    [newAccounts addObject:client];
    NSUInteger newIndex = newAccounts.count - 1;

    NSError *err = nil;
    NSData *accountsData = [NSKeyedArchiver archivedDataWithRootObject:newAccounts requiringSecureCoding:NO error:&err];
    if (![accountsData isKindOfClass:[NSData class]]) {
        ApolloLogFault(@"[WebJSON][identity] failed to archive accounts array: %@", err);
        return NO;
    }

    // Sensitive dict mirrors the app-only format ({accessToken, clientIdentifier});
    // a dummy token is fine — the cookie authenticates at the chokepoint. The
    // per-account synthetic variant marks WHICH username this synthesized
    // account belongs to, which the poisoned-blob repair uses to tell the true
    // web-session account apart from a poisoned OAuth duplicate.
    NSDictionary *sensitive = @{
        @"accessToken":      ApolloWebJSONSyntheticBearerTokenForUsername(username),
        @"refreshToken":     @"",
        @"clientIdentifier": @"",
        @"authorizationCode": @"",
    };
    // Read-modify-append the Valet array too, at the SAME new index, so existing
    // accounts' sensitive dicts (including other OAuth accounts' real secrets)
    // are preserved rather than clobbered by a fresh one-element array.
    BOOL valetReadFailed = NO;
    NSArray<NSDictionary *> *existingValet = ApolloWebJSONReadValetAccountsArray(&valetReadFailed);
    if (valetReadFailed) {
        ApolloLog(@"[WebJSON][identity] Valet read error — bailing to avoid clobbering existing accounts");
        return NO;
    }
    NSMutableArray *newValet = [existingValet mutableCopy] ?: [NSMutableArray array];
    while (newValet.count < newIndex) [newValet addObject:@{}]; // keep index-aligned even if a prior entry was short
    [newValet addObject:sensitive];
    NSData *sensitiveData = [NSKeyedArchiver archivedDataWithRootObject:newValet requiringSecureCoding:NO error:&err];
    if (![sensitiveData isKindOfClass:[NSData class]]) {
        ApolloLogFault(@"[WebJSON][identity] failed to archive sensitive blob: %@", err);
        return NO;
    }

    // Only commit once both blobs archived successfully, so a failure never
    // leaves the two index-aligned arrays out of sync.
    [group setObject:accountsData forKey:@"RedditAccounts2"];
    ApolloWebJSONWriteValetItem(kApolloAccountsKeychainKey, sensitiveData);
    [group setInteger:(NSInteger)newIndex forKey:@"CurrentRedditAccountIndex"];
    [group synchronize];
    ApolloLog(@"[WebJSON][identity] Synthesized signed-in account for u/%@ at index %lu (restart to load)",
              username, (unsigned long)newIndex);
    return YES;
}

#pragma mark - Bearer-registry disk seed + poisoned-blob repair (launch)

// Seeds the transport's bearer-ownership registry from the persisted account
// blobs: each RedditAccounts2 index's username paired with the Valet sensitive
// dict's real accessToken at the same index. This is what guarantees the
// chokepoint can attribute every persisted account's requests from the very
// first one — before any RDKClient hook has observed a live credential. The
// restored "Reddit killed our keys" account depends on this: its stale-but-real
// token never rotates (its refresh is short-circuited), so the disk value IS
// its live bearer.
void ApolloWebJSONSeedBearerRegistryFromDisk(void) {
    if (!sWebJSONEnabled) return;
    NSUserDefaults *group = [[NSUserDefaults alloc] initWithSuiteName:kApolloGroupSuite];
    id accountsObj = ApolloWebJSONUnarchive([group objectForKey:@"RedditAccounts2"]);
    NSArray *accounts = [accountsObj isKindOfClass:[NSArray class]] ? accountsObj : @[];
    if (accounts.count == 0) return;
    NSArray<NSDictionary *> *valet = ApolloWebJSONReadValetAccountsArray(NULL) ?: @[];

    NSUInteger seeded = 0;
    for (NSUInteger i = 0; i < accounts.count && i < valet.count; i++) {
        NSString *username = ApolloWebJSONUsernameAtIndex(accounts, i);
        NSDictionary *sensitive = [valet[i] isKindOfClass:[NSDictionary class]] ? valet[i] : nil;
        NSString *token = [sensitive[@"accessToken"] isKindOfClass:[NSString class]] ? sensitive[@"accessToken"] : nil;
        if (username.length == 0 || token.length == 0 || ApolloWebJSONBearerIsSynthetic(token)) continue;
        ApolloWebJSONRegisterAccountBearer(username, token);
        seeded++;
    }
    if (seeded > 0) ApolloLog(@"[WebJSON][identity] Seeded bearer registry from disk (%lu account(s))", (unsigned long)seeded);
}

// The Valet sensitive dicts persisted for `username` (case-insensitive), one per
// matching RedditAccounts2 entry — normally one, more if the blobs hold duplicates.
static NSArray<NSDictionary *> *ApolloWebJSONDiskSensitiveEntriesForUsername(NSString *username) {
    if (username.length == 0) return @[];
    NSString *lowerUsername = username.lowercaseString;
    NSUserDefaults *group = [[NSUserDefaults alloc] initWithSuiteName:kApolloGroupSuite];
    id accountsObj = ApolloWebJSONUnarchive([group objectForKey:@"RedditAccounts2"]);
    NSArray *accounts = [accountsObj isKindOfClass:[NSArray class]] ? accountsObj : @[];
    if (accounts.count == 0) return @[];
    NSArray<NSDictionary *> *valet = ApolloWebJSONReadValetAccountsArray(NULL) ?: @[];

    NSMutableArray<NSDictionary *> *entries = [NSMutableArray array];
    for (NSUInteger i = 0; i < accounts.count && i < valet.count; i++) {
        if (![ApolloWebJSONUsernameAtIndex(accounts, i) isEqualToString:lowerUsername]) continue;
        if ([valet[i] isKindOfClass:[NSDictionary class]]) [entries addObject:valet[i]];
    }
    return entries;
}

BOOL ApolloWebJSONDiskAccountHasRealCredential(NSString *username) {
    for (NSDictionary *sensitive in ApolloWebJSONDiskSensitiveEntriesForUsername(username)) {
        NSString *accessToken  = [sensitive[@"accessToken"]  isKindOfClass:[NSString class]] ? sensitive[@"accessToken"]  : nil;
        NSString *refreshToken = [sensitive[@"refreshToken"] isKindOfClass:[NSString class]] ? sensitive[@"refreshToken"] : nil;
        if (refreshToken.length > 0) return YES;
        if (accessToken.length > 0 && !ApolloWebJSONBearerIsSynthetic(accessToken)) return YES;
    }
    return NO;
}

NSString *ApolloWebJSONDiskAccountRefreshToken(NSString *username) {
    for (NSDictionary *sensitive in ApolloWebJSONDiskSensitiveEntriesForUsername(username)) {
        NSString *refreshToken = [sensitive[@"refreshToken"] isKindOfClass:[NSString class]] ? sensitive[@"refreshToken"] : nil;
        if (refreshToken.length > 0) return refreshToken;
    }
    return nil;
}

// One-shot launch repair for installs poisoned by the pre-fix cross-account
// identity leak (see ApolloWebJSONRewriteRequest's bearer-attribution comment):
// a cookie-rewritten /api/v1/me answered an OAuth account's identity refresh
// with the WEB-SESSION user's identity, Apollo installed it as that account's
// currentUser, and persistInformationToDisk archived it — so two (or more)
// RedditAccounts2 indexes now claim the same web-session username, and the
// OAuth account resolves as keyless forever (ApolloActiveAccountUsername ->
// ApolloWebSessionFor match at ITS index).
//
// Poison signature: one lowercased username with a stored web session
// appearing at MORE THAN ONE index. Legitimate blobs never duplicate a
// username (ApolloWebJSONSynthesizeSignedInAccount skips existing usernames).
// The true web-session account is the index whose Valet accessToken is our
// synthetic sentinel (per-account variant or legacy bare); every OTHER
// duplicate is a poisoned victim whose currentUser we clear. A cleared
// currentUser makes ApolloActiveAccountUsername() return nil at that index, so
// keyless mode disengages and Apollo's own post-selection /api/v1/me — now
// carrying the account's real bearer thanks to the per-request transport
// attribution — restores the real identity and persists the healed blob.
//
// If NO duplicate carries a synthetic token (a restored real-token web-session
// account was itself duplicated) the victim can't be told apart safely; log
// loudly and leave the blob alone rather than risk damaging the restored
// account. currentUser is only ever CLEARED, never rewritten — RDKMe's MTLModel
// re-archive drops a re-set username (verified; see the backfill notes above),
// but nil-ing survives archiving fine.
void ApolloWebJSONRepairPoisonedAccountBlobs(void) {
    if (!sWebJSONEnabled) return;
    NSUserDefaults *group = [[NSUserDefaults alloc] initWithSuiteName:kApolloGroupSuite];
    id accountsObj = ApolloWebJSONUnarchive([group objectForKey:@"RedditAccounts2"]);
    NSArray *accounts = [accountsObj isKindOfClass:[NSArray class]] ? accountsObj : @[];
    if (accounts.count < 2) return;

    // Group indexes by username; only web-session usernames can be poison.
    NSMutableDictionary<NSString *, NSMutableArray<NSNumber *> *> *indexesByUsername = [NSMutableDictionary dictionary];
    for (NSUInteger i = 0; i < accounts.count; i++) {
        NSString *username = ApolloWebJSONUsernameAtIndex(accounts, i);
        if (username.length == 0) continue;
        NSMutableArray *list = indexesByUsername[username] ?: (indexesByUsername[username] = [NSMutableArray array]);
        [list addObject:@(i)];
    }

    BOOL valetReadFailed = NO;
    NSArray<NSDictionary *> *valet = nil; // read lazily — only needed when a duplicate exists
    NSMutableIndexSet *victims = [NSMutableIndexSet indexSet];
    for (NSString *username in indexesByUsername) {
        NSArray<NSNumber *> *indexes = indexesByUsername[username];
        if (indexes.count < 2) continue;
        if (ApolloWebSessionFor(username) == nil) continue; // duplicate but not keyless-related; not ours to touch

        if (!valet && !valetReadFailed) valet = ApolloWebJSONReadValetAccountsArray(&valetReadFailed);
        if (valetReadFailed) {
            ApolloLog(@"[WebJSON][repair] Valet read failed — skipping poisoned-blob repair this launch");
            return;
        }

        NSMutableArray<NSNumber *> *syntheticIndexes = [NSMutableArray array];
        for (NSNumber *idx in indexes) {
            NSUInteger i = idx.unsignedIntegerValue;
            NSDictionary *sensitive = (i < valet.count && [valet[i] isKindOfClass:[NSDictionary class]]) ? valet[i] : nil;
            NSString *token = [sensitive[@"accessToken"] isKindOfClass:[NSString class]] ? sensitive[@"accessToken"] : nil;
            if (ApolloWebJSONBearerIsSynthetic(token)) [syntheticIndexes addObject:idx];
        }
        if (syntheticIndexes.count == 0) {
            ApolloLog(@"[WebJSON][repair] u/%@ appears at %lu account indexes but none is our synthesized account — "
                      @"cannot identify the poisoned one safely; leaving as-is (removing and re-adding the API-key "
                      @"account clears this)", username, (unsigned long)indexes.count);
            continue;
        }
        // Keep the first synthetic index (the real synthesized web-session
        // account); every other duplicate — real-token victim or stray extra
        // synthetic — gets its currentUser cleared.
        NSNumber *keeper = syntheticIndexes.firstObject;
        for (NSNumber *idx in indexes) {
            if ([idx isEqualToNumber:keeper]) continue;
            [victims addIndex:idx.unsignedIntegerValue];
        }
        ApolloLog(@"[WebJSON][repair] u/%@ duplicated at indexes %@ — keeping synthesized index %@, clearing the other(s)",
                  username, [indexes componentsJoinedByString:@","], keeper);
    }
    if (victims.count == 0) return;

    NSUInteger repaired = 0;
    [victims enumerateIndexesUsingBlock:^(NSUInteger i, BOOL *stop __unused) {
        @try { [accounts[i] setValue:nil forKey:@"currentUser"]; }
        @catch (NSException *e) { ApolloLog(@"[WebJSON][repair] clearing currentUser at index %lu failed: %@", (unsigned long)i, e); }
    }];
    for (NSUInteger i = 0; i < accounts.count; i++) repaired += [victims containsIndex:i] ? 1 : 0;

    NSError *err = nil;
    NSData *accountsData = [NSKeyedArchiver archivedDataWithRootObject:accounts requiringSecureCoding:NO error:&err];
    if (![accountsData isKindOfClass:[NSData class]]) {
        ApolloLogFault(@"[WebJSON][repair] failed to re-archive repaired accounts array: %@ — leaving blob unchanged", err);
        return;
    }
    [group setObject:accountsData forKey:@"RedditAccounts2"];
    [group synchronize];
    ApolloLog(@"[WebJSON][repair] Cleared poisoned currentUser on %lu account(s); their real identity reloads on next selection",
              (unsigned long)repaired);
}

// The typed submit entry points tail-call submitComment:onThingWithFullName:
// on the same thread; this flag keeps that inner call from clobbering the
// richer write-context capture (same pattern as ApolloOwnCommentFlair's
// typed-submit scope).
static NSString *const kApolloWebJSONTypedWriteScopeKey = @"ApolloWebJSONTypedWriteScope";

// String-typed property read tolerant of foreign/odd objects.
static id ApolloWebJSONThingProperty(id thing, SEL selector) {
    if (![thing respondsToSelector:selector]) return nil;
    id value = nil;
    @try { value = ((id (*)(id, SEL))objc_msgSend)(thing, selector); }
    @catch (__unused NSException *e) { return nil; }
    return [value isKindOfClass:[NSString class]] ? value : nil;
}

%hook RDKClient

// When the loaded account installs its currentUser (RDKMe) without a username,
// backfill it from the harvested web-session identity before anything reads it.
// Fixes the spinning profile tab (listing fetch needs the username) and the
// missing comment-Edit affordance (ownership check compares author to it).
// %orig passes the same (now-mutated-in-place) object, so no reassignment needed.
- (void)setCurrentUser:(id)user {
    ApolloWebJSONBackfillUsernameOnUser(user);
    %orig;
}

// Make the rest of the app treat a cookie-only session as authenticated —
// but only for the client that actually IS a web-session account (or the
// app-only bootstrap); an OAuth account's client answers with its real state.
// The %orig path doubles as the bearer-registry capture point: it observes
// every OAuth client's current token so the transport chokepoint can
// attribute that client's requests and leave them on the oauth path.
- (BOOL)isAuthenticated {
    if (ApolloWebJSONShouldActForClient(self)) {
        ApolloWebJSONInstallSyntheticCredentialIfNeeded(self);
        return YES;
    }
    ApolloWebJSONRegisterClientBearer(self);
    return %orig;
}

- (BOOL)isAuthenticatedWithOAuth {
    if (ApolloWebJSONShouldActForClient(self)) {
        ApolloWebJSONInstallSyntheticCredentialIfNeeded(self);
        return YES;
    }
    ApolloWebJSONRegisterClientBearer(self);
    return %orig;
}

// Token mint/refresh short-circuit. Without API keys these hit
// www.reddit.com/api/v1/access_token, fail, and fire completion with an error —
// which is what actually stalls cold start (the failed mint leaves the
// credential intact, per the Hopper trace, but the error callback stops the feed
// from loading). When a usable cookie session exists we install the synthetic
// credential instead and report success, so Apollo proceeds to issue the reads
// the chokepoint then cookie-authenticates. Only active when the user has opted
// into Web JSON Mode AND harvested a cookie; with the flag off / no cookie this
// is inert and the real OAuth token path runs untouched. (We never clobber an
// existing credential, so disabling Web JSON Mode restores normal OAuth.)
- (id)retrieveAccessTokenForApplicationOnlyWithCompletion:(id)completion {
    if (ApolloWebJSONShouldActForClient(self)) {
        ApolloWebJSONInstallSyntheticCredentialIfNeeded(self);
        os_log_debug(ApolloFixLog(), "[ApolloFix] [WebJSON][identity] Short-circuited app-only token mint (cookie session)");
        ApolloWebJSONFulfillTokenCompletion(completion);
        return nil;
    }
    return %orig;
}

- (id)retrieveAccessTokenWithCompletion:(id)completion {
    if (ApolloWebJSONShouldActForClient(self)) {
        ApolloWebJSONInstallSyntheticCredentialIfNeeded(self);
        os_log_debug(ApolloFixLog(), "[ApolloFix] [WebJSON][identity] Short-circuited token retrieval (cookie session) for u/%{public}@",
                       ApolloWebJSONClientUsername(self) ?: @"(anonymous)");
        ApolloWebJSONFulfillTokenCompletion(completion);
        return nil;
    }
    return %orig;
}

- (id)refreshAccessTokenWithCompletion:(id)completion {
    if (ApolloWebJSONShouldActForClient(self)) {
        ApolloWebJSONInstallSyntheticCredentialIfNeeded(self);
        os_log_debug(ApolloFixLog(), "[ApolloFix] [WebJSON][identity] Short-circuited token refresh (cookie session) for u/%{public}@",
                       ApolloWebJSONClientUsername(self) ?: @"(anonymous)");
        ApolloWebJSONFulfillTokenCompletion(completion);
        return nil;
    }
    // Runs in EVERY auth mode, not just Web JSON: RedditKit throws on a nil
    // refresh token regardless of how the credential got there (#881).
    if (!ApolloWebJSONCredentialHasRefreshToken((RDKClient *)self)) {
        ApolloLog(@"[WebJSON][identity] Refusing token refresh for u/%@ — credential has no refresh token (would raise in RedditKit)",
                  ApolloWebJSONClientUsername(self) ?: @"(anonymous)");
        ApolloWebJSONFailTokenCompletion(completion, @"This account has no refresh token. Sign out and back in to restore it.");
        return nil;
    }
    return %orig;
}

// The write-response repair (ApolloWebJSONFixupWriteResponseObject) may need to
// know WHO a degraded /api/comment / /api/editusertext response belongs to and
// WHERE it landed (the wild degraded payload strips subreddit/link_id too,
// which blanks the own-flair pill and the moderator shield on the fresh cell).
// The active account is the wrong answer when the composer posted as a
// different account (temporaryPostingAccount), so capture the identity at
// submit time from the client itself — each account owns its own RDKClient,
// making self.currentUser the true posting identity — and the location from
// the typed target (link / parent comment).

- (id)submitComment:(id)text onLink:(id)link completion:(id)completion {
    ApolloWebJSONNoteCommentWriteContext(self, text,
                                         ApolloWebJSONThingProperty(link, @selector(subreddit)),
                                         ApolloWebJSONThingProperty(link, @selector(subredditFullName)),
                                         ApolloWebJSONThingProperty(link, @selector(fullName)),
                                         nil);
    [NSThread currentThread].threadDictionary[kApolloWebJSONTypedWriteScopeKey] = @YES;
    id result = %orig;
    [[NSThread currentThread].threadDictionary removeObjectForKey:kApolloWebJSONTypedWriteScopeKey];
    return result;
}

- (id)submitComment:(id)text asReplyToComment:(id)parent completion:(id)completion {
    ApolloWebJSONNoteCommentWriteContext(self, text,
                                         ApolloWebJSONThingProperty(parent, @selector(subreddit)),
                                         ApolloWebJSONThingProperty(parent, @selector(subredditID)),
                                         ApolloWebJSONThingProperty(parent, @selector(linkID)),
                                         ApolloWebJSONThingProperty(parent, @selector(fullName)));
    [NSThread currentThread].threadDictionary[kApolloWebJSONTypedWriteScopeKey] = @YES;
    id result = %orig;
    [[NSThread currentThread].threadDictionary removeObjectForKey:kApolloWebJSONTypedWriteScopeKey];
    return result;
}

- (id)submitComment:(id)text onThingWithFullName:(id)fullName completion:(id)completion {
    // Only when reached directly: the typed entry points above already captured
    // a richer context and tail-call through here on the same thread.
    if (![[NSThread currentThread].threadDictionary[kApolloWebJSONTypedWriteScopeKey] boolValue]) {
        NSString *target = [fullName isKindOfClass:[NSString class]] ? fullName : nil;
        BOOL targetIsLink = [target hasPrefix:@"t3_"];
        ApolloWebJSONNoteCommentWriteContext(self, text, nil, nil,
                                             targetIsLink ? target : nil,
                                             targetIsLink ? nil : target);
    }
    return %orig;
}

- (id)editComment:(id)comment newText:(id)text completion:(id)completion {
    ApolloWebJSONNoteCommentEditContext(self, [text isKindOfClass:[NSString class]] ? text : nil, comment);
    return %orig;
}

// Self-text edits arrive as the raw form fields (thing_id + text); the t3
// gate inside the capture keeps a comment edit routed through here from
// starting a prefetch it doesn't need.
- (id)editSelfTextWithParameters:(id)parameters completion:(id)completion {
    NSDictionary *params = [parameters isKindOfClass:[NSDictionary class]] ? parameters : nil;
    NSString *thingID = [params[@"thing_id"] isKindOfClass:[NSString class]] ? params[@"thing_id"] : nil;
    NSString *text = [params[@"text"] isKindOfClass:[NSString class]] ? params[@"text"] : nil;
    ApolloWebJSONNoteSelfTextEditContext(self, text, thingID);
    return %orig;
}

%end

// The web-session account ApolloWebJSONRewriteRequest will attribute a request
// from `client` to, before its request exists or it has installed a credential.
// Resolve its own identity first, then the bearer's owner for anonymous clients.
// nil for an OAuth account.
static NSString *ApolloWebJSONWebSessionUsernameForClient(RDKClient *client) {
    if (!client || !sWebJSONEnabled) return nil;
    // A newly restored client may not have installed its synthetic credential
    // yet. Its first moderator request still needs a bearer before the
    // transport runs.
    // Resolve named clients from their own identity, never the active account.
    NSString *username = ApolloWebJSONClientUsername(client);
    if (username.length > 0) return ApolloWebSessionFor(username) ? username : nil;
    id credential = [client respondsToSelector:@selector(authorizationCredential)] ? [client authorizationCredential] : nil;
    return ApolloWebJSONWebSessionUsernameForBearer(ApolloWebJSONCredentialTokenString(credential));
}

#pragma mark - Add / Remove Friend (API-Key-Free, issue #1787)

// Apollo's profile menu calls -addFriendWithUsername:completion: (0x100041330)
// and -removeFriendWithUsername:completion: (0x1000418d0), which RedditKit
// sends as PUT / DELETE /api/v1/me/friends/<name>. For a cookie account the
// transport sends those to www.reddit.com, which answers its 403 block page;
// RedditKit passes that on with no error and Apollo's check is only
// `error == nil` (0x1001098e8), so the profile said "Added friend!", the menu
// turned to Remove Friend, and the friend was gone after a relaunch. Sends the
// web's own POST /api/friend or /api/unfriend instead (ApolloWebJSONFriends.h)
// through -postPath:, which the cookie transport routes like any other /api/
// write. Apollo's block is RedditKit's (response, object, error), the same one
// -postPath: and -getPath: take, so it's passed on wrapped, not adapted.
// An API-key account keeps RedditKit's own request (its PUT and DELETE work on
// oauth.reddit.com). Main thread (Apollo's menu action); RedditKit calls the
// completions on the main queue.

typedef void (^ApolloWebJSONFriendCompletion)(NSHTTPURLResponse *, id, NSError *);

// RedditKit's GET and POST. Both hand their block straight to
// -taskWithMethod:... (0x100008fcc, 0x100008fe4), like -putPath: and
// -deletePath: do.
@interface RDKClient (ApolloWebJSONFriendWrites)
- (id)getPath:(NSString *)path parameters:(id)parameters completion:(ApolloWebJSONFriendCompletion)completion;
- (id)postPath:(NSString *)path parameters:(id)parameters completion:(ApolloWebJSONFriendCompletion)completion;
@end

// Lowercased web-session username -> that account's t2_ fullname, learned from
// /api/me.json the first time the account adds or removes a friend in a launch
// (its currentUser reads "t2_(null)": www's /api/v1/me has no id). An
// account's id never changes, so an entry never goes stale; one per account.
static NSMutableDictionary<NSString *, NSString *> *ApolloWebJSONFriendContainers(void) {
    static NSMutableDictionary<NSString *, NSString *> *containers;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ containers = [NSMutableDictionary dictionary]; });
    return containers;
}

static NSError *ApolloWebJSONFriendError(NSInteger status, NSString *message) {
    return [NSError errorWithDomain:@"ApolloWebJSONFriends"
                               code:(status >= 400 ? status : 1)
                           userInfo:@{NSLocalizedDescriptionKey: message}];
}

static id ApolloWebJSONPostFriendWrite(RDKClient *client, NSString *sessionUsername, NSString *name,
                                       NSString *container, BOOL add, ApolloWebJSONFriendCompletion original) {
    NSString *verb = add ? @"Add" : @"Remove";
    NSString *path = add ? ApolloWebJSONFriendAddPath : ApolloWebJSONFriendRemovePath;
    NSDictionary *parameters = ApolloWebJSONFriendWriteParameters(name, container);
    ApolloWebJSONFriendCompletion wrapped = ^(NSHTTPURLResponse *response, id object, NSError *error) {
        NSInteger status = [response isKindOfClass:[NSHTTPURLResponse class]] ? response.statusCode : 0;
        NSString *failure = error ? nil : ApolloWebJSONFriendWriteFailureMessage(status, object);
        ApolloLog(@"[WebJSON] %@ Friend for u/%@ via POST /%@: HTTP %ld, %@", verb, sessionUsername, path,
                  (long)status, error ? [NSString stringWithFormat:@"error %ld", (long)error.code]
                                      : (failure ?: @"applied"));
        // A refusal must not reach Apollo as success (it would say "Added
        // friend!" again); with an error Apollo shows its own error banner.
        if (original) original(response, object, failure ? ApolloWebJSONFriendError(status, failure) : error);
    };
    ApolloLog(@"[WebJSON] %@ Friend for u/%@: sending POST /%@ (www refuses /api/v1/me/friends for the cookie)",
              verb, sessionUsername, path);
    return [client postPath:path parameters:parameters completion:wrapped];
}

// YES when the write was taken over (*outTask is what Apollo gets back: the
// /api/me.json lookup's task when the id isn't known yet. Both Apollo callers,
// 0x1007b4b04 and 0x1007b4e34, discard it). NO leaves RedditKit's own request
// in place: an API-key account, or no username to send.
static BOOL ApolloWebJSONSendFriendWrite(RDKClient *client, id username, BOOL add, id completion, id *outTask) {
    NSString *sessionUsername = ApolloWebJSONWebSessionUsernameForClient(client);
    if (sessionUsername.length == 0) return NO;
    NSString *name = [username isKindOfClass:[NSString class]] ? username : nil;
    if (name.length == 0) return NO;
    NSString *accountKey = sessionUsername.lowercaseString;
    ApolloWebJSONFriendCompletion original = completion;

    // The client's own account, never the active one: Apollo hands the call to
    // the client of the account whose menu was used.
    NSString *container = ApolloWebJSONThingProperty([client currentUser], @selector(fullName));
    if (!ApolloWebJSONFriendWriteParameters(name, container)) {
        @synchronized (ApolloWebJSONFriendContainers()) { container = ApolloWebJSONFriendContainers()[accountKey]; }
    }
    if (container) {
        id task = ApolloWebJSONPostFriendWrite(client, sessionUsername, name, container, add, original);
        if (outTask) *outTask = task;
        return YES;
    }

    NSString *verb = add ? @"Add" : @"Remove";
    ApolloLog(@"[WebJSON] %@ Friend for u/%@: looking up the account id first (/api/me.json)", verb, sessionUsername);
    id task = [client getPath:@"api/me.json" parameters:nil
                   completion:^(NSHTTPURLResponse *response, id object, NSError *error) {
        NSString *fullName = error ? nil : ApolloWebJSONFriendAccountFullNameFromMe(object, sessionUsername);
        if (fullName) {
            @synchronized (ApolloWebJSONFriendContainers()) { ApolloWebJSONFriendContainers()[accountKey] = fullName; }
            ApolloWebJSONPostFriendWrite(client, sessionUsername, name, fullName, add, original);
            return;
        }
        NSInteger status = [response isKindOfClass:[NSHTTPURLResponse class]] ? response.statusCode : 0;
        ApolloLog(@"[WebJSON] %@ Friend for u/%@: no account id from /api/me.json (HTTP %ld%@), not sent",
                  verb, sessionUsername, (long)status,
                  error ? [NSString stringWithFormat:@", error %ld", (long)error.code] : @"");
        // Without the id Reddit would accept the form and friend nobody, so
        // nothing is sent and Apollo hears it failed.
        if (original) original(response, object, error ?: ApolloWebJSONFriendError(status, @"Couldn't read your account id"));
    }];
    if (outTask) *outTask = task;
    return YES;
}

// Set on the main thread while a request is re-sent after its web-bearer mint,
// so that pass never defers again: one mint attempt per request, whatever it
// returns.
static __thread BOOL sApolloWebJSONResendingAfterWebBearerMint = NO;

// Route fallback for API-Key-Free reads www.reddit.com refuses at their usual
// path (ApolloWebJSONRoutes.m). When a route answers with Reddit's block page,
// the RDKClient hook below sends the same call again, marked with the routes
// already tried so the rewrite picks another. The resend sets
// sApolloWebJSONRoutesTriedForSend around its synchronous
// -taskWithMethod:path:parameters:completion: call; the hook reads it on entry
// and holds it in sApolloWebJSONRoutesTriedToStamp while RedditKit builds the
// request, which it does on the same thread before returning (-[RDKClient
// taskWithMethod:path:parameters:completion:] at 0x10000902c serializes the
// request and calls -dataTaskWithRequest:completionHandler: on itself), so
// -dataTaskWithRequest:completionHandler: can mark it for the rewrite.
static __thread NSUInteger sApolloWebJSONRoutesTriedForSend = 0;
static __thread NSUInteger sApolloWebJSONRoutesTriedToStamp = 0;

// When every route for a read is blocked or on cooldown, the screen behind it
// fails without saying why (the Inbox without its reply parents, "more replies"
// doing nothing). Says so once per launch, with the one thing that avoids it.
static void ApolloWebJSONShowRoutesBlockedToastOnce(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        dispatch_async(dispatch_get_main_queue(), ^{
            ApolloShowToastWithStyle(@"Reddit Blocked This Request",
                                     @"Adding your own API key in Settings avoids it",
                                     ApolloToastStyleError, @"exclamationmark.triangle");
        });
    });
}

// Once per launch per method, path and outcome, so a report's log shows a
// route falling back without a line for every lookup. Any thread.
static void ApolloWebJSONLogRouteOutcomeOnce(NSString *method, NSString *path, NSString *message) {
    static NSMutableSet<NSString *> *logged;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ logged = [NSMutableSet set]; });
    NSString *key = [NSString stringWithFormat:@"%@ %@ %@", method, path.lowercaseString, message];
    @synchronized (logged) {
        if ([logged containsObject:key]) return;
        [logged addObject:key];
    }
    ApolloLog(@"[WebJSON] %@ %@: %@", method, path, message);
}

#pragma mark - Subscription walk (API-Key-Free)

// The path with any query and leading slashes dropped, lowercased.
static NSString *ApolloWebJSONBarePath(NSString *path) {
    if (![path isKindOfClass:[NSString class]]) return @"";
    NSString *p = [path.lowercaseString componentsSeparatedByString:@"?"].firstObject ?: @"";
    while ([p hasPrefix:@"/"]) p = [p substringFromIndex:1];
    return p;
}

// AccountManager loads an account's subscriptions page by page: the first
// GET subreddits/mine/subscriber.json asks for limit=100, but every later
// page is built from the listing's own `after` by +[RDKPagination
// paginationFromListingResponse:], whose -init leaves limit at 25, so Reddit
// serves 25 per page. On an OAuth account's 1,000-request budget that goes unnoticed;
// a web session gets roughly 100 requests per ten minutes, and the reporter
// of issue #1409 (1,900+ subscriptions) spent ~80 of them on the launch walk
// alone and was refused 43 seconds in. Ask for Reddit's maximum on every page
// of the account listings instead: the walk follows `after`, so the page size
// changes nothing else. Returns `parameters` unchanged for anything that isn't
// a web-session account's GET of subreddits/mine/<where>.
static id ApolloWebJSONParametersForAccountRead(NSString *username, NSString *method, NSString *path, id parameters) {
    if (username.length == 0 || ![method.uppercaseString isEqualToString:@"GET"]) return parameters;
    if (![ApolloWebJSONBarePath(path) hasPrefix:@"subreddits/mine/"]) return parameters;
    if (parameters && ![parameters isKindOfClass:[NSDictionary class]]) return parameters;
    id limit = ((NSDictionary *)parameters)[@"limit"];
    BOOL limitIsNumeric = [limit isKindOfClass:[NSString class]] || [limit isKindOfClass:[NSNumber class]];
    if (limitIsNumeric && [limit integerValue] >= 100) return parameters;
    NSMutableDictionary *raised = parameters ? [parameters mutableCopy] : [NSMutableDictionary dictionary];
    raised[@"limit"] = @"100";
    ApolloLog(@"[WebJSON] Asking for 100 per page on GET %@ for u/%@ (was %@)",
              path, username, limitIsNumeric ? limit : @"Reddit's default of 25");
    return [raised copy];
}

// Which of the account's lists a request loads: its subscriptions, the
// subreddits it moderates, or neither.
static ApolloSubscriptionListKind ApolloSubscriptionWalkKind(NSString *method, NSString *path) {
    if (![method.uppercaseString isEqualToString:@"GET"]) return ApolloSubscriptionListKindNone;
    NSString *barePath = ApolloWebJSONBarePath(path);
    if ([barePath hasPrefix:@"subreddits/mine/subscriber"]) return ApolloSubscriptionListKindSubscribed;
    if ([barePath hasPrefix:@"subreddits/mine/moderator"]) return ApolloSubscriptionListKindModerated;
    return ApolloSubscriptionListKindNone;
}

static NSString *ApolloSubscriptionWalkListName(ApolloSubscriptionListKind kind) {
    return kind == ApolloSubscriptionListKindModerated ? @"moderated subreddits" : @"subscriptions";
}

// A refresh that fails still reaches AccountManager's completion, which stores
// whatever pages it had. Subscriptions, on its timer: nothing when the first page
// fails (#1635: the subreddit list loses every subscription until a pull to
// refresh), part of the list when a later one does (#1409: 1,935 became 947).
// Moderated subreddits, at each sign-in and launch: no MODERATOR section and no
// moderator tools (#1802). Every account, API key or not. Mechanism and binary
// addresses: ApolloSubscriptionRefreshGuard.h.
//
// The account a walk belongs to: the web session's user for an API-Key-Free
// account, else the client's signed-in user. nil for anything else.
static NSString *ApolloSubscriptionWalkUsername(RDKClient *client, NSString *webSessionUsername,
                                                ApolloSubscriptionListKind kind) {
    if (kind == ApolloSubscriptionListKindNone) return nil;
    if (webSessionUsername.length > 0) return webSessionUsername;
    RDKUser *user = [client currentUser];
    return [user isKindOfClass:objc_getClass("RDKUser")] && user.username.length > 0 ? user.username : nil;
}

// At most one "page failed" line a minute per account and list: while offline,
// Apollo's subreddit list retries its own walks every 5 seconds (FUN_10063b574).
static BOOL ApolloSubscriptionWalkShouldLogFailure(NSString *username, ApolloSubscriptionListKind kind) {
    static NSMutableDictionary<NSString *, NSDate *> *lastLogged;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ lastLogged = [NSMutableDictionary dictionary]; });
    NSString *key = [NSString stringWithFormat:@"%ld|%@", (long)kind, username.lowercaseString];
    NSDate *now = [NSDate date];
    @synchronized (lastLogged) {
        NSDate *last = lastLogged[key];
        if (last && [now timeIntervalSinceDate:last] < 60) return NO;
        lastLogged[key] = now;
    }
    return YES;
}

// Hands a page of one of those walks to its completion. A failed page (an error,
// or an HTTP error status RedditKit let through) is delivered inside the guard's
// scope, so the list it cuts short can be refused by the setters below.
static void ApolloSubscriptionWalkDeliver(NSString *walkUsername, ApolloSubscriptionListKind kind,
                                          NSHTTPURLResponse *response, NSError *error,
                                          void (NS_NOESCAPE ^deliver)(void)) {
    NSInteger status = [response isKindOfClass:[NSHTTPURLResponse class]] ? response.statusCode : 0;
    if (walkUsername.length == 0 || (!error && status < 400)) {
        deliver();
        return;
    }
    if (ApolloSubscriptionWalkShouldLogFailure(walkUsername, kind)) {
        ApolloLog(@"[SubscriptionRefresh] A page of u/%@'s %@ failed (HTTP %ld%@); keeping the list the account had if the refresh stops here",
                  walkUsername, ApolloSubscriptionWalkListName(kind), (long)status,
                  error ? [NSString stringWithFormat:@", %@ %ld", error.domain, (long)error.code] : @"");
    }
    ApolloSubscriptionRefreshDeliverFailedPage(walkUsername, kind, deliver);
}

// Whether an RDKUser setter should store `list` over `current`: NO only for the
// list a failed refresh cut short.
static BOOL ApolloSubscriptionWalkShouldStoreList(RDKUser *user, ApolloSubscriptionListKind kind,
                                                  NSArray *current, NSArray *list) {
    NSUInteger currentCount = [current isKindOfClass:[NSArray class]] ? current.count : 0;
    NSUInteger newCount = [list isKindOfClass:[NSArray class]] ? list.count : 0;
    NSString *listName = ApolloSubscriptionWalkListName(kind);
    switch (ApolloSubscriptionRefreshDecideList(user.username, kind, current, list)) {
        case ApolloSubscriptionListDecisionKeep:
            ApolloLog(@"[SubscriptionRefresh] Kept u/%@'s %lu %@: the refresh stopped at %lu because a page failed",
                      user.username, (unsigned long)currentCount, listName, (unsigned long)newCount);
            return NO;
        case ApolloSubscriptionListDecisionApplyNothingToKeep:
            ApolloLog(@"[SubscriptionRefresh] u/%@'s refresh failed but there are no %@ to keep; storing its %lu",
                      user.username, listName, (unsigned long)newCount);
            return YES;
        case ApolloSubscriptionListDecisionApplyNotShorter:
            ApolloLog(@"[SubscriptionRefresh] u/%@'s refresh failed but its %@ aren't fewer (%lu -> %lu); storing them",
                      user.username, listName, (unsigned long)currentCount, (unsigned long)newCount);
            return YES;
        case ApolloSubscriptionListDecisionApply:
            return YES;
    }
    return YES;
}

%hook RDKUser
- (void)setSubscribedSubreddits:(NSArray *)list {
    if (!ApolloSubscriptionWalkShouldStoreList(self, ApolloSubscriptionListKindSubscribed, self.subscribedSubreddits, list)) return;
    %orig;
}

// ApolloHideModSubreddits.xm hooks the getter to leave out hidden subreddits, but
// only while the subreddit list's own table methods run. A page's completion is its
// own main-queue block, never inside one of those, so this reads the whole list.
- (void)setModeratedSubreddits:(NSArray *)list {
    if (!ApolloSubscriptionWalkShouldStoreList(self, ApolloSubscriptionListKindModerated, self.moderatedSubreddits, list)) return;
    %orig;
}
%end

// Validate at the request completion boundary, where the original endpoint
// survives redirects and every serializer/cache path has already finished.
%hook RDKClient
- (id)taskWithMethod:(NSString *)method path:(NSString *)path parameters:(id)parameters
    completion:(void (^)(NSHTTPURLResponse *, id, NSError *))completion {
    NSUInteger routesTried = sApolloWebJSONRoutesTriedForSend;
    sApolloWebJSONRoutesTriedForSend = 0;
    // Reddit Tracking: the logged-out token request (the one caller that sends a
    // device_id, -retrieveAccessTokenForApplicationOnlyWithCompletion:, reaches
    // this through -postPath:parameters:completion:) leaves this phone's vendor
    // ID out unless Send Device ID is on. Every other request's parameters come
    // back untouched (ApolloRedditTracking.h).
    parameters = ApolloRedditTrackingTokenParameters(parameters);
    if (!completion) return %orig(method, path, parameters, completion);
    // OAuth-only moderator endpoints (removal reasons, modactions) go to
    // oauth.reddit.com with the account's web bearer (ApolloWebJSONRewriteRequest),
    // but the transport can only use a bearer that's already on hand. The first
    // such request after launch, or after the last bearer aged out, mints one
    // here off the main thread and is then sent through this method again.
    // Every caller of these endpoints discards the returned task (all 30 call
    // sites in Apollo 1.15.11: the six removal-reason methods and
    // bulkRemoveComments:, the contributors/banned/muted list and single-user
    // lookups, the moderators and invited-moderators lists, and the ban,
    // invite, accept- and decline-invite writes), so the deferred send returns
    // nil. Anything else passes straight through.
    if (sWebJSONEnabled && !sApolloWebJSONResendingAfterWebBearerMint && ApolloWebJSONPathNeedsWebBearer(path)) {
        NSString *sessionUsername = ApolloWebJSONWebSessionUsernameForClient(self).lowercaseString;
        if (ApolloWebJSONWebBearerNeedsMint(sessionUsername)) {
            RDKClient *client = self;
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                BOOL minted = ApolloWebJSONKeylessOAuthBearer(sessionUsername).length > 0;
                dispatch_async(dispatch_get_main_queue(), ^{
                    ApolloLog(@"[WebJSON] %@ a web bearer for u/%@ before %@ %@",
                              minted ? @"Minted" : @"Could not mint", sessionUsername, method, path);
                    sApolloWebJSONResendingAfterWebBearerMint = YES;
                    @try {
                        [client taskWithMethod:method path:path parameters:parameters completion:completion];
                    } @finally {
                        sApolloWebJSONResendingAfterWebBearerMint = NO;
                    }
                });
            });
            return nil;
        }
    }
    NSString *requestMethod = [method copy];
    NSString *requestPath = [path copy];
    // Whether the API-Key-Free layer reads for this client. Not the same as
    // having a username: the anonymous app-only client reads as the active web
    // session without one (ApolloWebJSONShouldActForClient).
    BOOL keylessClient = ApolloWebJSONShouldActForClient(self);
    NSString *username = keylessClient ? ApolloWebJSONClientUsername(self) : nil;
    // API-key accounts: /api/info and /api/morechildren go by their /.json form
    // once oauth.reddit.com refused their usual path this launch (below).
    if (!keylessClient) requestPath = ApolloOAuthReadPathToSend(requestMethod, requestPath);
    ApolloWebJSONCheckAccountSession(username);
    // API-Key-Free account listings: 100 per page (ApolloWebJSONParametersForAccountRead).
    parameters = ApolloWebJSONParametersForAccountRead(username, requestMethod, requestPath, parameters);
    RDKClient *client = self;
    id sentParameters = parameters;
    // The account this client reads for, API-key or API-Key-Free, for the
    // suspension check on its own account object below.
    NSString *ownUsername = username ?: ApolloWebJSONClientUsername(self);
    // Every account's subscriptions (#1635) and moderated subreddits (#1802),
    // not only API-Key-Free ones.
    ApolloSubscriptionListKind walkKind = ApolloSubscriptionWalkKind(requestMethod, requestPath);
    NSString *walkUsername = ApolloSubscriptionWalkUsername(self, username, walkKind);
    void (^wrapped)(NSHTTPURLResponse *, id, NSError *) = ^(NSHTTPURLResponse *response, id object, NSError *error) {
        // API-key accounts (#1608, #1615): oauth.reddit.com answers some keys'
        // /api/info and /api/morechildren with Reddit's block page, which
        // RedditKit reads as no answer and no error, so "more replies" puts its
        // label back and loads nothing. The same read in its /.json form is
        // still answered (ApolloWebJSONRoutes.h): send it once more that way,
        // and only that answer reaches the caller. API-Key-Free clients keep
        // their route table below, the anonymous app-only one included.
        if (!keylessClient) {
            BOOL refused = NO;
            NSString *retryPath = ApolloOAuthReadPathAfterResponse(requestMethod, requestPath, response, &refused);
            if (retryPath) {
                ApolloWebJSONLogRouteOutcomeOnce(requestMethod, requestPath, [NSString stringWithFormat:
                    @"oauth.reddit.com sent this API key Reddit's block page; sending it as %@ from now on", retryPath]);
                [client taskWithMethod:requestMethod path:retryPath parameters:sentParameters completion:completion];
                return;
            }
            if (refused) {
                ApolloWebJSONLogRouteOutcomeOnce(requestMethod, requestPath,
                    @"oauth.reddit.com sent this API key Reddit's block page for the /.json form too");
            }
        }
        // A read that has another route gets sent again on it, at most once per
        // route, and only the last answer reaches the caller. Writes never get
        // here (ApolloWebJSONRouteRequestMayRetry). A bearer route's 401 is a
        // refusal of its minted bearer, which ApolloWebJSONNoteResponse has
        // dropped, so it moves on too.
        NSInteger usedRoute = response ? ApolloWebJSONRouteFromURL(response.URL) : -1;
        BOOL bearerRefused = usedRoute >= 0 && response.statusCode == 401
            && ApolloWebJSONRouteGetAuth((ApolloWebJSONRoute)usedRoute) == ApolloWebJSONRouteAuthBearer;
        // A refusal is the block page or, on old.reddit.com, Old Reddit's
        // sign-in gate (a 200 HTML page RedditKit can't read).
        if (username && sWebJSONEnabled && (ApolloWebJSONRouteResponseIsRefusal(response) || bearerRefused)
            && ApolloWebJSONRouteRequestMayRetry(requestMethod, requestPath)) {
            NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
            // The response URL carries the route the rewrite stamped; without it,
            // the route the rewrite would have picked.
            if (usedRoute < 0) usedRoute = ApolloWebJSONRouteChoose(username, requestMethod, requestPath, routesTried, now);
            NSUInteger tried = routesTried | (usedRoute >= 0 ? (1u << usedRoute) : 0);
            NSInteger next = ApolloWebJSONRouteChoose(username, requestMethod, requestPath, tried, now);
            NSString *blockedName = usedRoute >= 0 ? ApolloWebJSONRouteName((ApolloWebJSONRoute)usedRoute) : @"?";
            NSString *refusal = bearerRefused ? @"had its bearer refused" : @"refused the read";
            if (next >= 0) {
                ApolloWebJSONLogRouteOutcomeOnce(requestMethod, requestPath, [NSString stringWithFormat:
                    @"route %@ %@, trying %@", blockedName, refusal, ApolloWebJSONRouteName((ApolloWebJSONRoute)next)]);
                sApolloWebJSONRoutesTriedForSend = tried;
                @try {
                    [client taskWithMethod:requestMethod path:requestPath parameters:sentParameters completion:completion];
                } @finally {
                    sApolloWebJSONRoutesTriedForSend = 0;
                }
                return;
            }
            ApolloWebJSONLogRouteOutcomeOnce(requestMethod, requestPath, [NSString stringWithFormat:
                @"route %@ %@, and every other route is blocked or cooling down", blockedName, refusal]);
            ApolloWebJSONShowRoutesBlockedToastOnce();
            ApolloLog(@"[WebJSON] %@", ApolloWebJSONRouteStatusSummary());
        } else if (routesTried != 0 && usedRoute >= 0 && response.statusCode >= 200 && response.statusCode < 300) {
            ApolloWebJSONLogRouteOutcomeOnce(requestMethod, requestPath, [NSString stringWithFormat:@"answered by route %@",
                ApolloWebJSONRouteName((ApolloWebJSONRoute)usedRoute)]);
        }
        NSError *sessionError = ApolloWebJSONAccountSessionError(username);
        if (sessionError) {
            ApolloSubscriptionWalkDeliver(walkUsername, walkKind, response, sessionError, ^{
                completion(response, nil, sessionError);
            });
            return;
        }
        // Reddit's description of the account itself (api/v1/me, its own
        // about.json) says whether it's suspended (ApolloAccountSuspension.h).
        // Any other read is turned away on its path, before its body is looked at.
        if (!error && response.statusCode == 200) ApolloAccountSuspensionNoteResponse(ownUsername, requestMethod, requestPath, object);
        id guarded = ApolloWebJSONGuardListingTaskResponse(requestMethod, requestPath, response, object, &error);
        // Only a malformed (non-dictionary) body is a reason to check the
        // session; a refused one (a 429's error JSON) is just a failed load.
        if (object && !guarded && ![object isKindOfClass:[NSDictionary class]]) {
            ApolloWebJSONNoteMalformedAccountResponse(username, requestPath);
        }
        // After the guard, so a refusal RedditKit doesn't report (an HTML page,
        // an empty 429) counts as the failed page it is.
        NSError *deliveredError = error;
        ApolloSubscriptionWalkDeliver(walkUsername, walkKind, response, deliveredError, ^{
            completion(response, guarded, deliveredError);
        });
    };

    // API-Key-Free duplicate account reads: an identical one in flight or just
    // answered is shared instead of sent again (ApolloWebJSONShareAccountRead).
    ApolloWebJSONTaskCompletion send = ApolloWebJSONShareAccountRead(username, requestMethod, requestPath, parameters, wrapped);
    if (!send) return ApolloWebJSONSharedReadPlaceholderTask();
    if (routesTried == 0) return %orig(method, requestPath, parameters, send);
    sApolloWebJSONRoutesTriedToStamp = routesTried;
    @try {
        return %orig(method, requestPath, parameters, send);
    } @finally {
        sApolloWebJSONRoutesTriedToStamp = 0;
    }
}

// Marks a route-fallback resend's request (see sApolloWebJSONRoutesTriedForSend).
- (NSURLSessionDataTask *)dataTaskWithRequest:(NSURLRequest *)request completionHandler:(id)completionHandler {
    NSUInteger tried = sApolloWebJSONRoutesTriedToStamp;
    if (tried == 0) return %orig;
    sApolloWebJSONRoutesTriedToStamp = 0;
    return %orig(ApolloWebJSONRequestMarkingTriedRoutes(request, tried), completionHandler);
}

// Add / Remove Friend for an API-Key-Free account: see ApolloWebJSONSendFriendWrite.
// Apollo calls these two directly (-addFriend:/-removeFriend:completion: only
// forward to them), so hooking them covers every entry point.
- (id)addFriendWithUsername:(id)username completion:(id)completion {
    id task = nil;
    if (ApolloWebJSONSendFriendWrite(self, username, YES, completion, &task)) return task;
    return %orig;
}

- (id)removeFriendWithUsername:(id)username completion:(id)completion {
    id task = nil;
    if (ApolloWebJSONSendFriendWrite(self, username, NO, completion, &task)) return task;
    return %orig;
}
%end

// Comment writes (/api/editusertext, /api/comment) can come back in the legacy
// old-reddit {parent, content:"<html>"} shape — always from www.reddit.com
// (Web JSON mode), and intermittently from oauth.reddit.com for API-key
// accounts too — which Apollo renders as a blank comment (no author/score/
// timestamp). Rewrite the serializer's output into the modern shape Apollo
// expects. No-op for the modern shape — see ApolloWebJSONFixupWriteResponseObject.
%hook RDKResponseSerializer
- (id)responseObjectForResponse:(id)response data:(id)data error:(id *)error {
    // All+ r/all: rewrite the raw listing JSON BEFORE the media fixup, so the
    // blended posts flow through that fixup too and reach full parity with
    // native ones. Running it afterwards would leave them un-fixed.
    // nil = leave untouched.
    id serializerData = data;
    @try {
        NSData *rewritten = ApolloAllPlusRewriteData(response, serializerData);
        if (rewritten) serializerData = rewritten;
    } @catch (NSException *e) { ApolloLog(@"[AllPlus] data rewrite failed: %@", e); }
    if (sWebJSONEnabled) {
        @try { serializerData = ApolloWebJSONFixupListingMediaResponseData(response, serializerData); }
        @catch (NSException *e) { ApolloLog(@"[WebJSON] listing-media fixup failed: %@", e); }
    }
    id obj = %orig(response, serializerData, error);
    // The write fixup runs in EVERY auth mode, not just Web JSON: since 2026-08
    // oauth.reddit.com has intermittently returned the legacy old-reddit
    // write-response shape to API-key (OAuth) clients too (also hit Narwhal),
    // which renders the just-posted comment with no author/score/timestamp.
    // The repair is a strict no-op for the modern shape.
    @try { obj = ApolloWebJSONFixupWriteResponseObject(response, obj); }
    @catch (NSException *e) { ApolloLog(@"[WebJSON] write-response fixup failed: %@", e); }
    // Apollo fetches user_data_by_account_ids for a thread's comment authors on
    // its own (every auth mode). Hand the result to the avatar cache so inline
    // avatars don't look each of those authors up again; for an API-Key-Free
    // account that was one about.json per author, on the same Reddit budget as
    // the thread itself (issue #1163).
    if (sShowUserAvatars && [obj isKindOfClass:[NSDictionary class]] && [response isKindOfClass:[NSHTTPURLResponse class]]) {
        NSString *path = ((NSHTTPURLResponse *)response).URL.path;
        if ([path isEqualToString:@"/api/user_data_by_account_ids.json"] || [path isEqualToString:@"/api/user_data_by_account_ids"]) {
            @try { [[ApolloUserProfileCache sharedCache] ingestUserDataByAccountIDsResponse:obj]; }
            @catch (NSException *e) { ApolloLog(@"[UserAvatars] user_data_by_account_ids ingest failed: %@", e); }
        }
    }
    // Reduce Rate Limiting sends feed avatars through that same batch, which
    // takes t2_ fullnames, and Apollo's post model doesn't keep the author's:
    // note them from the listing as it goes by.
    if (sShowUserAvatars && [obj isKindOfClass:[NSDictionary class]] &&
        [((NSDictionary *)obj)[@"kind"] isEqual:@"Listing"] && ApolloReduceRateLimitingActive()) {
        @try { [[ApolloUserProfileCache sharedCache] noteAuthorFullNamesFromListing:obj]; }
        @catch (NSException *e) { ApolloLog(@"[UserAvatars] listing author ingest failed: %@", e); }
    }
    if (sWebJSONEnabled) {
        @try { obj = ApolloWebJSONFixupModeratorsResponseObject(response, obj); }
        @catch (NSException *e) { ApolloLog(@"[WebJSON] moderators-response fixup failed: %@", e); }
        // No legacy equivalent exists for this endpoint at all (see
        // ApolloWebJSONShouldStubInvitedModerators) — when no web bearer
        // answered it, override the refusal, including clearing its
        // validation error, so the Mods screen just shows no pending
        // invitations instead of an error.
        @try {
            if (ApolloWebJSONShouldStubInvitedModerators(response)) {
                obj = @[];
                if (error) *error = nil;
                ApolloLog(@"[WebJSON] Stubbed empty invited-moderators list (no cookie-compatible endpoint)");
            }
        } @catch (NSException *e) { ApolloLog(@"[WebJSON] invited-moderators stub failed: %@", e); }
        // Flair-template lists reject cookie auth on www (404) — but the
        // session's own token_v2 cookie is a valid OAuth bearer for them, so
        // recover the real list from oauth.reddit.com before falling back to
        // an empty one (no flair options, but the Submit drawer still loads
        // instead of hanging). Either way the 404's validation error is
        // cleared, which is also what keeps RDK's 401/404 retry machinery out
        // of the picture. The rescue's synchronous fetches are tightly
        // bounded, bail straight to the stub on the main thread (same guard
        // as the media hydration above), and remember a failed mint briefly
        // so a dead session doesn't repay the timeout on every open. See
        // ApolloWebJSONRescueFlairList.
        @try {
            if (ApolloWebJSONShouldStubFlairList(response) && ![obj isKindOfClass:[NSArray class]]) {
                NSArray *rescued = nil;
                @try { rescued = ApolloWebJSONRescueFlairList((NSHTTPURLResponse *)response); }
                @catch (NSException *e) { ApolloLog(@"[WebJSON] flair rescue failed: %@", e); }
                obj = rescued ?: @[];
                if (error) *error = nil;
                if (rescued) {
                    ApolloLog(@"[WebJSON] Recovered %lu flair template(s) for %@ via web-session bearer",
                              (unsigned long)rescued.count, ((NSHTTPURLResponse *)response).URL.path);
                } else {
                    ApolloLog(@"[WebJSON] Stubbed empty flair list for %@ (no usable web bearer)", ((NSHTTPURLResponse *)response).URL.path);
                }
            }
        } @catch (NSException *e) { ApolloLog(@"[WebJSON] flair-list stub failed: %@", e); }
    }
    return obj;
}
%end

// NOTE: -authorizationCredential is intentionally NOT hooked. The install helper
// reads it through the (unhooked) getter, so hooking it would recurse. Apollo
// checks isAuthenticated/isAuthenticatedWithOAuth before building authed
// requests, and both install the synthetic credential first, so the credential
// is in place by the time the request serializer reads it.
