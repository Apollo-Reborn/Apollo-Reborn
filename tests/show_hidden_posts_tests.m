#import <Foundation/Foundation.h>
#import "ApolloShowHiddenPosts.h"

static int sFailures = 0;

#define CHECK(cond, ...) do { \
    if (!(cond)) { sFailures++; fprintf(stderr, "FAIL %s:%d: %s\n", __FILE__, __LINE__, [NSString stringWithFormat:__VA_ARGS__].UTF8String); } \
} while (0)

static void ExpectName(NSString *path, NSString *expected) {
    NSString *name = ApolloShowHiddenSubredditForListingPath(path);
    CHECK((name == nil && expected == nil) || [name isEqualToString:expected],
          @"%@ -> %@, expected %@", path, name ?: @"nil", expected ?: @"nil");
}

static void TestSubredditListings(void) {
    ExpectName(@"r/apple", @"apple");
    ExpectName(@"r/apple.json", @"apple");
    ExpectName(@"/r/apple/hot.json", @"apple");
    ExpectName(@"r/Apple/Top.json", @"apple");
    for (NSString *sort in @[ @"hot", @"new", @"rising", @"top", @"controversial", @"best", @"gilded" ]) {
        ExpectName([NSString stringWithFormat:@"r/apple/%@.json", sort], @"apple");
    }
    ExpectName(@"r/allergies/hot.json", @"allergies");
    ExpectName(@"r/randomthoughts/new.json", @"randomthoughts");
    ExpectName(@"r/popularopinion/new.json", @"popularopinion");
}

static void TestOtherFeeds(void) {
    ExpectName(nil, nil);
    ExpectName(@"", nil);
    ExpectName(@"hot.json", nil);
    ExpectName(@"best.json", nil);
    ExpectName(@"r/all/best.json", nil);
    ExpectName(@"r/All/hot.json", nil);
    ExpectName(@"r/all-funny-pics/hot.json", nil);
    ExpectName(@"r/popular/hot.json", nil);
    ExpectName(@"r/mod/new.json", nil);
    ExpectName(@"r/friends/new.json", nil);
    ExpectName(@"r/random/hot.json", nil);
    ExpectName(@"r/RandNSFW/hot.json", nil);
    ExpectName(@"r/apple+android/hot.json", nil);
    ExpectName(@"user/someone/m/tech/hot.json", nil);
    ExpectName(@"r/apple/search.json", nil);
    ExpectName(@"r/apple/comments/abc123.json", nil);
    ExpectName(@"r/apple/about/modqueue.json", nil);
    ExpectName(@"r/apple/hot.xml", nil);
    ExpectName(@"r//hot.json", nil);
}

static void TestParameters(void) {
    NSDictionary *merged = ApolloShowHiddenListingParameters(@{ @"limit": @"25", @"show": @"x" });
    CHECK([merged[@"show"] isEqualToString:@"all"], @"show is all");
    CHECK([merged[@"limit"] isEqualToString:@"25"], @"other parameters kept");
    CHECK([ApolloShowHiddenListingParameters(nil) isEqualToDictionary:@{ @"show": @"all" }], @"nil parameters");
    CHECK([ApolloShowHiddenListingParameters((NSDictionary *)@"bad") isEqualToDictionary:@{ @"show": @"all" }], @"non-dictionary parameters");
}

static void TestChoices(void) {
    NSString *suite = @"apollo.show-hidden-posts-tests";
    NSUserDefaults *defaults = [[NSUserDefaults alloc] initWithSuiteName:suite];
    [defaults removePersistentDomainForName:suite];
    ApolloShowHiddenClearChoices(defaults);
    ApolloShowHiddenSetShowsInSubreddits(NO);
    ApolloShowHiddenSetRemembersChoices(NO, defaults);

    NSString *key = @"ShowHiddenPostsSubredditChoices";
    CHECK(ApolloShowHiddenChoiceForSubreddit(@"apple", defaults) == nil, @"no choice at first");
    CHECK(!ApolloShowHiddenHasChoices(defaults), @"no choices at first");

    // The setting applies where there is no choice.
    CHECK(!ApolloShowHiddenEnabledForSubreddit(@"apple", defaults), @"setting off");
    ApolloShowHiddenSetShowsInSubreddits(YES);
    CHECK(ApolloShowHiddenEnabledForSubreddit(@"apple", defaults), @"setting on");
    CHECK(!ApolloShowHiddenEnabledForSubreddit(nil, defaults), @"no subreddit");

    // Not remembered: this launch only, nothing saved. It wins over the
    // setting, also after the setting changes, and Reset is offered for it.
    ApolloShowHiddenSetChoiceForSubreddit(@"Apple", NO, defaults);
    CHECK([ApolloShowHiddenChoiceForSubreddit(@"apple", defaults) isEqual:@NO], @"session choice, any case");
    CHECK(!ApolloShowHiddenEnabledForSubreddit(@"apple", defaults), @"session choice wins over the setting");
    ApolloShowHiddenSetShowsInSubreddits(NO);
    ApolloShowHiddenSetChoiceForSubreddit(@"apple", YES, defaults);
    CHECK(ApolloShowHiddenEnabledForSubreddit(@"apple", defaults), @"session choice wins after the setting changes");
    CHECK([defaults dictionaryForKey:key] == nil, @"session choice is not saved");
    CHECK(ApolloShowHiddenHasChoices(defaults), @"a session choice counts for Reset");
    ApolloShowHiddenClearChoices(defaults);
    CHECK(!ApolloShowHiddenHasChoices(defaults), @"reset clears session choices");
    CHECK(!ApolloShowHiddenEnabledForSubreddit(@"apple", defaults), @"after reset the setting applies");

    // Remembered: saved, and a later choice replaces it.
    ApolloShowHiddenSetRemembersChoices(YES, defaults);
    ApolloShowHiddenSetChoiceForSubreddit(@"swift", YES, defaults);
    CHECK([[defaults dictionaryForKey:key][@"swift"] isEqual:@YES], @"remembered choice is saved");
    ApolloShowHiddenSetChoiceForSubreddit(@"swift", NO, defaults);
    CHECK([[defaults dictionaryForKey:key][@"swift"] isEqual:@NO], @"a later choice replaces the saved one");

    // After a restart (no session choices), a saved choice applies only while remembering is on.
    ApolloShowHiddenClearChoices(defaults);
    [defaults setObject:@{ @"swift": @YES } forKey:key];
    CHECK([ApolloShowHiddenChoiceForSubreddit(@"swift", defaults) isEqual:@YES], @"saved choice applies after a restart");
    CHECK(ApolloShowHiddenHasChoices(defaults), @"a saved choice counts for Reset");
    ApolloShowHiddenSetRemembersChoices(NO, defaults);
    CHECK(ApolloShowHiddenChoiceForSubreddit(@"swift", defaults) == nil, @"saved choice ignored while remembering is off");
    CHECK(!ApolloShowHiddenEnabledForSubreddit(@"swift", defaults), @"setting applies while remembering is off");

    // Show, then hide again while not remembering: the last choice wins over the
    // older saved one even after remembering is turned on, and is then saved.
    ApolloShowHiddenSetChoiceForSubreddit(@"apple", YES, defaults);
    ApolloShowHiddenSetChoiceForSubreddit(@"swift", YES, defaults);
    ApolloShowHiddenSetChoiceForSubreddit(@"swift", NO, defaults);
    CHECK([[defaults dictionaryForKey:key][@"swift"] isEqual:@YES], @"saved choice untouched while not remembering");
    ApolloShowHiddenSetRemembersChoices(YES, defaults);
    CHECK([ApolloShowHiddenChoiceForSubreddit(@"swift", defaults) isEqual:@NO], @"last choice wins over the saved one");
    CHECK([[defaults dictionaryForKey:key][@"swift"] isEqual:@NO], @"turning remember on saves the last choice");
    CHECK([[defaults dictionaryForKey:key][@"apple"] isEqual:@YES], @"turning remember on saves earlier choices");

    ApolloShowHiddenClearChoices(defaults);
    CHECK([defaults dictionaryForKey:key] == nil, @"reset clears saved choices");
    CHECK(ApolloShowHiddenChoiceForSubreddit(@"apple", defaults) == nil, @"reset clears every choice");
    ApolloShowHiddenSetRemembersChoices(NO, defaults);
    [defaults removePersistentDomainForName:suite];
}

// Later pages ask from Texture's batch-fetch queue while Settings and the •••
// menu write on main. The runner builds with ThreadSanitizer, which fails the
// run on a data race here.
static void TestConcurrentAccess(void) {
    NSString *suite = @"apollo.show-hidden-posts-tests.concurrent";
    NSUserDefaults *defaults = [[NSUserDefaults alloc] initWithSuiteName:suite];
    [defaults removePersistentDomainForName:suite];
    ApolloShowHiddenClearChoices(defaults);

    dispatch_group_t group = dispatch_group_create();
    dispatch_queue_t queue = dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0);
    dispatch_group_async(group, queue, ^{
        for (int i = 0; i < 2000; i++) {
            ApolloShowHiddenSetShowsInSubreddits(i % 2);
            ApolloShowHiddenSetRemembersChoices(i % 3 == 0, defaults);
            ApolloShowHiddenSetChoiceForSubreddit(@"apple", i % 2, defaults);
            if (i % 100 == 0) ApolloShowHiddenClearChoices(defaults);
        }
    });
    for (int reader = 0; reader < 4; reader++) {
        dispatch_group_async(group, queue, ^{
            for (int i = 0; i < 2000; i++) {
                (void)ApolloShowHiddenEnabledForSubreddit(@"apple", defaults);
                (void)ApolloShowHiddenHasChoices(defaults);
            }
        });
    }
    dispatch_group_wait(group, DISPATCH_TIME_FOREVER);

    ApolloShowHiddenClearChoices(defaults);
    ApolloShowHiddenSetShowsInSubreddits(NO);
    ApolloShowHiddenSetRemembersChoices(NO, defaults);
    [defaults removePersistentDomainForName:suite];
}

int main(void) {
    @autoreleasepool {
        TestSubredditListings();
        TestOtherFeeds();
        TestParameters();
        TestChoices();
        TestConcurrentAccess();
    }
    if (sFailures > 0) {
        fprintf(stderr, "%d failure(s)\n", sFailures);
        return 1;
    }
    printf("show hidden posts tests passed\n");
    return 0;
}
