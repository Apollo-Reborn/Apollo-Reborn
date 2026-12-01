#import "ApolloShowHiddenPosts.h"
#import "UserDefaultConstants.h"

NSString *ApolloShowHiddenSubredditForListingPath(NSString *path) {
    NSString *trimmed = [path stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"/"]];
    NSMutableArray<NSString *> *parts = [[trimmed componentsSeparatedByString:@"/"] mutableCopy];
    if (parts.count < 2 || parts.count > 3 || ![parts[0] isEqualToString:@"r"] || [parts containsObject:@""]) return nil;

    // The extension sits on the last component: "r/name.json" or "r/name/hot.json".
    NSString *last = parts.lastObject;
    if (last.pathExtension.length > 0) {
        if (![last.pathExtension isEqualToString:@"json"]) return nil;
        parts[parts.count - 1] = last.stringByDeletingPathExtension;
    }

    if (parts.count == 3) {
        static NSString *const sorts[] = { @"hot", @"new", @"rising", @"top", @"controversial", @"best", @"gilded" };
        NSString *sort = parts[2].lowercaseString;
        BOOL known = NO;
        for (size_t i = 0; i < sizeof(sorts) / sizeof(sorts[0]) && !known; i++) known = [sort isEqualToString:sorts[i]];
        if (!known) return nil;
    }

    NSString *name = parts[1].lowercaseString;
    if (name.length == 0 || [name containsString:@"+"]) return nil;
    // Feeds that span many communities; "all-a-b" is r/all with subreddits
    // filtered out. A Random feed moves to a new community on every refresh.
    if ([name isEqualToString:@"all"] || [name hasPrefix:@"all-"] || [name isEqualToString:@"popular"] ||
        [name isEqualToString:@"mod"] || [name isEqualToString:@"friends"] ||
        [name isEqualToString:@"random"] || [name isEqualToString:@"randnsfw"]) {
        return nil;
    }
    return name;
}

NSDictionary *ApolloShowHiddenListingParameters(NSDictionary *parameters) {
    NSMutableDictionary *result = [parameters isKindOfClass:[NSDictionary class]] ? [parameters mutableCopy] : [NSMutableDictionary dictionary];
    result[@"show"] = @"all";
    return result;
}

// The two settings and this launch's choices. Later pages are requested on
// Texture's batch-fetch queue while Settings and the ••• menu write on main, so
// all of it, and every change to the saved choices, goes through one lock.
static BOOL sShowInSubreddits;
static BOOL sRememberChoices;

static id ApolloShowHiddenLock(void) {
    static NSObject *lock;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ lock = [NSObject new]; });
    return lock;
}

static NSMutableDictionary<NSString *, NSNumber *> *ApolloShowHiddenSessionChoices(void) {
    static NSMutableDictionary *choices;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ choices = [NSMutableDictionary dictionary]; });
    return choices;
}

static NSDictionary<NSString *, NSNumber *> *ApolloShowHiddenSavedChoices(NSUserDefaults *defaults) {
    return [defaults dictionaryForKey:UDKeyShowHiddenPostsSubredditChoices] ?: @{};
}

// Caller holds the lock.
static void ApolloShowHiddenSaveChoices(NSDictionary<NSString *, NSNumber *> *choices, NSUserDefaults *defaults) {
    NSMutableDictionary *saved = [ApolloShowHiddenSavedChoices(defaults) mutableCopy];
    [saved addEntriesFromDictionary:choices];
    [defaults setObject:saved forKey:UDKeyShowHiddenPostsSubredditChoices];
}

// Caller holds the lock.
static NSNumber *ApolloShowHiddenLockedChoice(NSString *key, NSUserDefaults *defaults) {
    NSNumber *choice = ApolloShowHiddenSessionChoices()[key];
    if (choice || !sRememberChoices) return choice;
    id saved = ApolloShowHiddenSavedChoices(defaults)[key];
    return [saved isKindOfClass:[NSNumber class]] ? saved : nil;
}

BOOL ApolloShowHiddenShowsInSubreddits(void) {
    @synchronized (ApolloShowHiddenLock()) {
        return sShowInSubreddits;
    }
}

void ApolloShowHiddenSetShowsInSubreddits(BOOL show) {
    @synchronized (ApolloShowHiddenLock()) {
        sShowInSubreddits = show;
    }
}

BOOL ApolloShowHiddenRemembersChoices(void) {
    @synchronized (ApolloShowHiddenLock()) {
        return sRememberChoices;
    }
}

void ApolloShowHiddenSetRemembersChoices(BOOL remember, NSUserDefaults *defaults) {
    NSMutableDictionary *session = ApolloShowHiddenSessionChoices();
    @synchronized (ApolloShowHiddenLock()) {
        sRememberChoices = remember;
        if (remember && session.count > 0) ApolloShowHiddenSaveChoices(session, defaults);
    }
}

BOOL ApolloShowHiddenEnabledForSubreddit(NSString *subreddit, NSUserDefaults *defaults) {
    if (subreddit.length == 0) return NO;
    @synchronized (ApolloShowHiddenLock()) {
        NSNumber *choice = ApolloShowHiddenLockedChoice(subreddit.lowercaseString, defaults);
        return choice ? choice.boolValue : sShowInSubreddits;
    }
}

NSNumber *ApolloShowHiddenChoiceForSubreddit(NSString *subreddit, NSUserDefaults *defaults) {
    if (subreddit.length == 0) return nil;
    @synchronized (ApolloShowHiddenLock()) {
        return ApolloShowHiddenLockedChoice(subreddit.lowercaseString, defaults);
    }
}

void ApolloShowHiddenSetChoiceForSubreddit(NSString *subreddit, BOOL show, NSUserDefaults *defaults) {
    if (subreddit.length == 0) return;
    NSString *key = subreddit.lowercaseString;
    NSMutableDictionary *session = ApolloShowHiddenSessionChoices();
    @synchronized (ApolloShowHiddenLock()) {
        session[key] = @(show);
        // Without remember, a saved choice is left as it is: it doesn't apply
        // while remembering is off, and comes back if it's turned on again.
        if (sRememberChoices) ApolloShowHiddenSaveChoices(@{ key: @(show) }, defaults);
    }
}

BOOL ApolloShowHiddenHasChoices(NSUserDefaults *defaults) {
    NSMutableDictionary *session = ApolloShowHiddenSessionChoices();
    @synchronized (ApolloShowHiddenLock()) {
        return session.count > 0 || ApolloShowHiddenSavedChoices(defaults).count > 0;
    }
}

void ApolloShowHiddenClearChoices(NSUserDefaults *defaults) {
    NSMutableDictionary *session = ApolloShowHiddenSessionChoices();
    @synchronized (ApolloShowHiddenLock()) {
        [session removeAllObjects];
        [defaults removeObjectForKey:UDKeyShowHiddenPostsSubredditChoices];
    }
}
