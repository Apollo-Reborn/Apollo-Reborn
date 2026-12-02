#import "ApolloAccountSuspension.h"
#import "UserDefaultConstants.h" // UDKeyAccountSuspensions, UDKeyAccountSuspensionReminders

NSString *const ApolloAccountSuspensionDidChangeNotification = @"ApolloAccountSuspensionDidChangeNotification";

// Stored under UDKeyAccountSuspensions (standard defaults): lowercased username
// -> epoch seconds the suspension ends, 0 when Reddit gave no end date. Kept
// across launches so the reason is known before the first answer arrives, and
// when every request is refused (a rate-limited launch can't ask Reddit
// anything). Not a setting: nothing reads it but this file.

static NSTimeInterval sApolloAccountSuspensionTestNow = 0;

static NSObject *ApolloAccountSuspensionLock(void) {
    static NSObject *lock;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ lock = [NSObject new]; });
    return lock;
}

// Guarded by ApolloAccountSuspensionLock. nil until first use.
static NSMutableDictionary<NSString *, NSNumber *> *sApolloAccountSuspensions;

// Stored under UDKeyAccountSuspensionReminders (standard defaults): lowercased
// username -> what is remembered about that account's banner for the
// suspension it has now (ApolloAccountSuspension.h):
//   shown        epoch seconds its banner last went up
//   quietUntil   epoch seconds a "Remind Me in a Week" holds it back until
//   silenced     YES after "Don't Remind Me Again"
// An account's entry goes whenever its suspension entry above changes or goes.
// Guarded by ApolloAccountSuspensionLock. nil until first use.
static NSMutableDictionary<NSString *, NSDictionary<NSString *, NSNumber *> *> *sApolloAccountSuspensionReminders;
static NSString *const kApolloSuspensionReminderShown = @"shown";
static NSString *const kApolloSuspensionReminderQuietUntil = @"quietUntil";
static NSString *const kApolloSuspensionReminderSilenced = @"silenced";

static NSTimeInterval ApolloAccountSuspensionNow(void) {
    return sApolloAccountSuspensionTestNow > 0 ? sApolloAccountSuspensionTestNow : [[NSDate date] timeIntervalSince1970];
}

static NSString *ApolloAccountSuspensionKey(NSString *username) {
    if (![username isKindOfClass:[NSString class]]) return nil;
    NSString *key = [[username stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] lowercaseString];
    return key.length > 0 ? key : nil;
}

// Call with the lock held.
static NSMutableDictionary<NSString *, NSNumber *> *ApolloAccountSuspensionsLocked(void) {
    if (sApolloAccountSuspensions) return sApolloAccountSuspensions;
    sApolloAccountSuspensions = [NSMutableDictionary dictionary];
    NSDictionary *stored = [[NSUserDefaults standardUserDefaults] dictionaryForKey:UDKeyAccountSuspensions];
    for (id name in stored) {
        id until = stored[name];
        NSString *key = ApolloAccountSuspensionKey(name);
        if (key && [until isKindOfClass:[NSNumber class]]) sApolloAccountSuspensions[key] = until;
    }
    return sApolloAccountSuspensions;
}

// Call with the lock held.
static void ApolloAccountSuspensionsPersistLocked(void) {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    if (sApolloAccountSuspensions.count > 0) {
        [defaults setObject:[sApolloAccountSuspensions copy] forKey:UDKeyAccountSuspensions];
    } else {
        [defaults removeObjectForKey:UDKeyAccountSuspensions];
    }
}

// Call with the lock held.
static NSMutableDictionary<NSString *, NSDictionary<NSString *, NSNumber *> *> *ApolloAccountSuspensionRemindersLocked(void) {
    if (sApolloAccountSuspensionReminders) return sApolloAccountSuspensionReminders;
    sApolloAccountSuspensionReminders = [NSMutableDictionary dictionary];
    NSDictionary *stored = [[NSUserDefaults standardUserDefaults] dictionaryForKey:UDKeyAccountSuspensionReminders];
    for (id name in stored) {
        NSString *key = ApolloAccountSuspensionKey(name);
        NSDictionary *entry = stored[name];
        if (!key || ![entry isKindOfClass:[NSDictionary class]]) continue;
        // Numbers only: anything else in there isn't ours.
        NSMutableDictionary<NSString *, NSNumber *> *clean = [NSMutableDictionary dictionary];
        for (NSString *field in @[ kApolloSuspensionReminderShown, kApolloSuspensionReminderQuietUntil, kApolloSuspensionReminderSilenced ]) {
            id value = entry[field];
            if ([value isKindOfClass:[NSNumber class]]) clean[field] = value;
        }
        if (clean.count > 0) sApolloAccountSuspensionReminders[key] = clean;
    }
    return sApolloAccountSuspensionReminders;
}

// Call with the lock held.
static void ApolloAccountSuspensionRemindersPersistLocked(void) {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    if (sApolloAccountSuspensionReminders.count > 0) {
        [defaults setObject:[sApolloAccountSuspensionReminders copy] forKey:UDKeyAccountSuspensionReminders];
    } else {
        [defaults removeObjectForKey:UDKeyAccountSuspensionReminders];
    }
}

// Call with the lock held. The account's suspension changed or is over, so
// what was remembered about its banner was about another suspension.
static void ApolloAccountSuspensionRemindersDropLocked(NSString *key) {
    NSMutableDictionary *reminders = ApolloAccountSuspensionRemindersLocked();
    if (!reminders[key]) return;
    [reminders removeObjectForKey:key];
    ApolloAccountSuspensionRemindersPersistLocked();
}

static void ApolloAccountSuspensionPostChange(NSString *key) {
    dispatch_async(dispatch_get_main_queue(), ^{
        [[NSNotificationCenter defaultCenter] postNotificationName:ApolloAccountSuspensionDidChangeNotification
                                                            object:nil
                                                          userInfo:@{ @"username": key }];
    });
}

BOOL ApolloAccountSuspensionNoteUserData(NSString *username, NSDictionary *userData) {
    NSString *key = ApolloAccountSuspensionKey(username);
    if (!key || ![userData isKindOfClass:[NSDictionary class]]) return NO;
    // JSON true/false only. Anything else (missing, null, a string) is no
    // answer, and no answer must not read as "not suspended".
    id flag = userData[@"is_suspended"];
    if (![flag isKindOfClass:[NSNumber class]]) return NO;
    BOOL suspended = [flag boolValue];
    id expiration = userData[@"suspension_expiration_utc"];
    NSTimeInterval until = [expiration isKindOfClass:[NSNumber class]] ? [expiration doubleValue] : 0;
    if (until < 0) until = 0;

    BOOL changed = NO;
    @synchronized (ApolloAccountSuspensionLock()) {
        NSMutableDictionary<NSString *, NSNumber *> *all = ApolloAccountSuspensionsLocked();
        NSNumber *stored = all[key];
        if (suspended) {
            if (!stored || stored.doubleValue != until) {
                all[key] = @(until);
                changed = YES;
            }
        } else if (stored) {
            [all removeObjectForKey:key];
            changed = YES;
        }
        if (changed) {
            ApolloAccountSuspensionsPersistLocked();
            ApolloAccountSuspensionRemindersDropLocked(key);
        }
    }
    if (changed) ApolloAccountSuspensionPostChange(key);
    return changed;
}

// "api/v1/me", "/api/me.json", "user/Name/about.json" -> lowercased, no leading
// slash, no ".json", no trailing slash.
static NSString *ApolloAccountSuspensionNormalizedPath(NSString *path) {
    if (![path isKindOfClass:[NSString class]]) return nil;
    NSString *p = [[path componentsSeparatedByString:@"?"].firstObject lowercaseString];
    while ([p hasPrefix:@"/"]) p = [p substringFromIndex:1];
    while ([p hasSuffix:@"/"]) p = [p substringToIndex:p.length - 1];
    if ([p hasSuffix:@".json"]) p = [p substringToIndex:p.length - 5];
    while ([p hasSuffix:@"/"]) p = [p substringToIndex:p.length - 1];
    return p;
}

BOOL ApolloAccountSuspensionNoteResponse(NSString *clientUsername, NSString *method, NSString *path, id responseObject) {
    if (method.length > 0 && [method caseInsensitiveCompare:@"GET"] != NSOrderedSame) return NO;
    // This runs for every Reddit answer, so listings, comments and the rest
    // leave here on three substring tests with nothing allocated. The exact
    // match is made on the normalized path below.
    if (![path isKindOfClass:[NSString class]] ||
        ([path rangeOfString:@"api/v1/me" options:NSCaseInsensitiveSearch].location == NSNotFound &&
         [path rangeOfString:@"api/me" options:NSCaseInsensitiveSearch].location == NSNotFound &&
         [path rangeOfString:@"/about" options:NSCaseInsensitiveSearch].location == NSNotFound)) return NO;
    if (![responseObject isKindOfClass:[NSDictionary class]]) return NO;
    NSString *p = ApolloAccountSuspensionNormalizedPath(path);
    if (p.length == 0) return NO;
    NSString *client = ApolloAccountSuspensionKey(clientUsername);

    NSDictionary *user = nil;
    BOOL meRead = NO;
    if ([p isEqualToString:@"api/v1/me"]) {
        user = responseObject;
        meRead = YES;
    } else if ([p isEqualToString:@"api/me"]) {
        user = responseObject[@"data"];
        meRead = YES;
    } else {
        // user/<name>/about. Whose it is gets settled by the object's own
        // name below.
        NSArray<NSString *> *parts = [p componentsSeparatedByString:@"/"];
        if (parts.count != 3 || ![parts[0] isEqualToString:@"user"] || ![parts[2] isEqualToString:@"about"]) return NO;
        user = responseObject[@"data"];
    }
    if (![user isKindOfClass:[NSDictionary class]]) return NO;
    NSString *name = ApolloAccountSuspensionKey(user[@"name"]);
    if (!name) return NO;
    // The object has to describe the account that asked: another user's
    // about.json carries is_suspended too. A "me" read sent before the client
    // knows its user is that account by definition; an about.json then isn't
    // known to be anyone's.
    if (client ? ![name isEqualToString:client] : !meRead) return NO;
    return ApolloAccountSuspensionNoteUserData(name, user);
}

// Call with the lock held. NO, and the entry removed, once its end date passed.
static BOOL ApolloAccountSuspensionActiveLocked(NSString *key, NSTimeInterval *outUntil) {
    NSMutableDictionary<NSString *, NSNumber *> *all = ApolloAccountSuspensionsLocked();
    NSNumber *stored = all[key];
    if (!stored) return NO;
    NSTimeInterval until = stored.doubleValue;
    if (until > 0 && until <= ApolloAccountSuspensionNow()) {
        [all removeObjectForKey:key];
        ApolloAccountSuspensionsPersistLocked();
        ApolloAccountSuspensionRemindersDropLocked(key);
        return NO;
    }
    if (outUntil) *outUntil = until;
    return YES;
}

BOOL ApolloAccountIsSuspended(NSString *username) {
    NSString *key = ApolloAccountSuspensionKey(username);
    if (!key) return NO;
    @synchronized (ApolloAccountSuspensionLock()) {
        return ApolloAccountSuspensionActiveLocked(key, NULL);
    }
}

NSDate *ApolloAccountSuspensionEnd(NSString *username) {
    NSString *key = ApolloAccountSuspensionKey(username);
    if (!key) return nil;
    NSTimeInterval until = 0;
    @synchronized (ApolloAccountSuspensionLock()) {
        if (!ApolloAccountSuspensionActiveLocked(key, &until)) return nil;
    }
    return until > 0 ? [NSDate dateWithTimeIntervalSince1970:until] : nil;
}

BOOL ApolloAccountSuspensionIsPermanent(NSString *username) {
    NSString *key = ApolloAccountSuspensionKey(username);
    if (!key) return NO;
    NSTimeInterval until = 0;
    @synchronized (ApolloAccountSuspensionLock()) {
        if (!ApolloAccountSuspensionActiveLocked(key, &until)) return NO;
    }
    return until <= 0;
}

NSString *ApolloAccountSuspensionTimeLeftText(NSString *username) {
    NSDate *end = ApolloAccountSuspensionEnd(username);
    if (!end) return nil;
    NSTimeInterval left = end.timeIntervalSince1970 - ApolloAccountSuspensionNow();
    if (left <= 0) return nil;
    if (left < 3600.0) return @"Less than an hour left";
    if (left < 86400.0) {
        long hours = (long)ceil(left / 3600.0);
        return hours >= 24 ? @"1 day left" : [NSString stringWithFormat:@"%ld hour%@ left", hours, hours == 1 ? @"" : @"s"];
    }
    long days = (long)ceil(left / 86400.0);
    return [NSString stringWithFormat:@"%ld day%@ left", days, days == 1 ? @"" : @"s"];
}

void ApolloAccountSuspensionKeepOnly(NSSet<NSString *> *usernames) {
    if (![usernames isKindOfClass:[NSSet class]]) return;
    NSMutableSet<NSString *> *keep = [NSMutableSet setWithCapacity:usernames.count];
    for (id name in usernames) {
        NSString *key = ApolloAccountSuspensionKey(name);
        if (key) [keep addObject:key];
    }
    @synchronized (ApolloAccountSuspensionLock()) {
        NSMutableDictionary<NSString *, NSNumber *> *all = ApolloAccountSuspensionsLocked();
        NSMutableArray<NSString *> *gone = [NSMutableArray array];
        for (NSString *key in all) {
            if (![keep containsObject:key]) [gone addObject:key];
        }
        if (gone.count > 0) {
            [all removeObjectsForKeys:gone];
            ApolloAccountSuspensionsPersistLocked();
        }
        // And what was remembered about their banners. Checked on its own: an
        // entry here always has a suspension entry beside it, but nothing
        // should depend on that to leave nothing behind.
        NSMutableDictionary *reminders = ApolloAccountSuspensionRemindersLocked();
        NSMutableArray<NSString *> *goneReminders = [NSMutableArray array];
        for (NSString *key in reminders) {
            if (![keep containsObject:key] || !all[key]) [goneReminders addObject:key];
        }
        if (goneReminders.count > 0) {
            [reminders removeObjectsForKeys:goneReminders];
            ApolloAccountSuspensionRemindersPersistLocked();
        }
    }
}

const NSTimeInterval ApolloSuspensionBannerQuietPeriodTemporary = 24.0 * 60.0 * 60.0;
const NSTimeInterval ApolloSuspensionBannerQuietPeriodPermanent = 7.0 * 24.0 * 60.0 * 60.0;
const NSTimeInterval ApolloSuspensionBannerReminderGap = 60.0;
const NSTimeInterval ApolloSuspensionBannerSnoozeLength = 7.0 * 24.0 * 60.0 * 60.0;

BOOL ApolloSuspensionBannerIsDue(ApolloSuspensionBannerOccasion occasion, NSTimeInterval now, NSTimeInterval lastShownAt,
                                 NSTimeInterval quietPeriod, NSTimeInterval limitEndsAt, NSTimeInterval announcedLimitEndsAt) {
    BOOL limited = limitEndsAt > now;
    // A showing dated after now is a clock that was set back; waiting for the
    // clock to catch up with it could take any length of time.
    BOOL reminderDue = lastShownAt <= 0 || lastShownAt > now || now - lastShownAt >= quietPeriod;
    switch (occasion) {
        case ApolloSuspensionBannerOccasionUnprompted:
            return reminderDue;
        case ApolloSuspensionBannerOccasionLimitStarted:
            // The limit a banner already named is still running: this is the
            // same one (a later refusal only moves its end), not news.
            if (announcedLimitEndsAt > now) return NO;
            // A suspended API-Key-Free account runs into a limit in most
            // sessions, so a banner per limit is a banner per launch. The
            // banner speaks for a limit when a reminder is due anyway, or when
            // it went up moments ago without naming one (a launch: the
            // reminder, then Reddit's first refusal a second later), so the
            // limit is added to that banner instead of a second notice
            // landing on top of it. Any other limit gets the ordinary
            // rate-limit notice.
            return reminderDue || now - lastShownAt < ApolloSuspensionBannerReminderGap;
        case ApolloSuspensionBannerOccasionBackDuringLimit:
            return limited && reminderDue;
    }
    return NO;
}

// Call with the lock held. The account's reminder entry, or nil when it isn't
// suspended (which also drops an entry whose suspension has just run out).
static NSDictionary<NSString *, NSNumber *> *ApolloAccountSuspensionReminderLocked(NSString *key, BOOL *outSuspended) {
    BOOL suspended = ApolloAccountSuspensionActiveLocked(key, NULL);
    if (outSuspended) *outSuspended = suspended;
    return suspended ? ApolloAccountSuspensionRemindersLocked()[key] : nil;
}

// Call with the lock held, for a suspended account.
static void ApolloAccountSuspensionReminderSetLocked(NSString *key, NSString *field, NSNumber *value) {
    NSMutableDictionary *reminders = ApolloAccountSuspensionRemindersLocked();
    NSMutableDictionary<NSString *, NSNumber *> *entry = [reminders[key] mutableCopy] ?: [NSMutableDictionary dictionary];
    entry[field] = value;
    reminders[key] = [entry copy];
    ApolloAccountSuspensionRemindersPersistLocked();
}

NSTimeInterval ApolloAccountSuspensionBannerLastShown(NSString *username) {
    NSString *key = ApolloAccountSuspensionKey(username);
    if (!key) return 0;
    @synchronized (ApolloAccountSuspensionLock()) {
        NSTimeInterval shown = ApolloAccountSuspensionReminderLocked(key, NULL)[kApolloSuspensionReminderShown].doubleValue;
        return shown > 0 ? shown : 0;
    }
}

void ApolloAccountSuspensionBannerNoteShown(NSString *username) {
    NSString *key = ApolloAccountSuspensionKey(username);
    if (!key) return;
    @synchronized (ApolloAccountSuspensionLock()) {
        BOOL suspended = NO;
        ApolloAccountSuspensionReminderLocked(key, &suspended);
        if (suspended) ApolloAccountSuspensionReminderSetLocked(key, kApolloSuspensionReminderShown, @(ApolloAccountSuspensionNow()));
    }
}

NSTimeInterval ApolloAccountSuspensionBannerQuietPeriod(NSString *username) {
    return ApolloAccountSuspensionIsPermanent(username) ? ApolloSuspensionBannerQuietPeriodPermanent
                                                        : ApolloSuspensionBannerQuietPeriodTemporary;
}

void ApolloAccountSuspensionBannerSnooze(NSString *username) {
    NSString *key = ApolloAccountSuspensionKey(username);
    if (!key) return;
    @synchronized (ApolloAccountSuspensionLock()) {
        BOOL suspended = NO;
        ApolloAccountSuspensionReminderLocked(key, &suspended);
        if (suspended) {
            ApolloAccountSuspensionReminderSetLocked(key, kApolloSuspensionReminderQuietUntil,
                                                     @(ApolloAccountSuspensionNow() + ApolloSuspensionBannerSnoozeLength));
        }
    }
}

void ApolloAccountSuspensionBannerSilence(NSString *username) {
    NSString *key = ApolloAccountSuspensionKey(username);
    if (!key) return;
    @synchronized (ApolloAccountSuspensionLock()) {
        BOOL suspended = NO;
        ApolloAccountSuspensionReminderLocked(key, &suspended);
        if (suspended) ApolloAccountSuspensionReminderSetLocked(key, kApolloSuspensionReminderSilenced, @YES);
    }
}

BOOL ApolloAccountSuspensionBannerIsSilenced(NSString *username) {
    NSString *key = ApolloAccountSuspensionKey(username);
    if (!key) return NO;
    @synchronized (ApolloAccountSuspensionLock()) {
        NSDictionary<NSString *, NSNumber *> *entry = ApolloAccountSuspensionReminderLocked(key, NULL);
        if (entry[kApolloSuspensionReminderSilenced].boolValue) return YES;
        NSTimeInterval quietUntil = entry[kApolloSuspensionReminderQuietUntil].doubleValue;
        NSTimeInterval now = ApolloAccountSuspensionNow();
        // Held back until then, but never for longer than a snooze lasts: with
        // the clock set back months it would otherwise stay away that long.
        return quietUntil > now && quietUntil - now <= ApolloSuspensionBannerSnoozeLength;
    }
}

void ApolloAccountSuspensionBannerForgetChoices(void) {
    @synchronized (ApolloAccountSuspensionLock()) {
        NSMutableDictionary *reminders = ApolloAccountSuspensionRemindersLocked();
        BOOL changed = NO;
        for (NSString *key in reminders.allKeys) {
            NSDictionary<NSString *, NSNumber *> *entry = reminders[key];
            if (!entry[kApolloSuspensionReminderQuietUntil] && !entry[kApolloSuspensionReminderSilenced]) continue;
            NSNumber *shown = entry[kApolloSuspensionReminderShown];
            if (shown) reminders[key] = @{ kApolloSuspensionReminderShown: shown };
            else [reminders removeObjectForKey:key];
            changed = YES;
        }
        if (changed) ApolloAccountSuspensionRemindersPersistLocked();
    }
}

void ApolloAccountSuspensionSetNowForTesting(NSTimeInterval now) {
    sApolloAccountSuspensionTestNow = now;
}

void ApolloAccountSuspensionReloadForTesting(void) {
    @synchronized (ApolloAccountSuspensionLock()) {
        sApolloAccountSuspensions = nil;
        sApolloAccountSuspensionReminders = nil;
    }
}
