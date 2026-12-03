#import <Foundation/Foundation.h>
#import "ApolloFilterText.h"
#import "ApolloPostFilterStore.h"
#import "ApolloState.h"
#import "ApolloTagFilterStore.h"
#import "UserDefaultConstants.h"

// Exercises src/ApolloFilterText.m, src/ApolloPostFilterStore.m and src/ApolloTagFilterStore.m as
// shipped: what a filter list keeps of what the user typed, what the feed is handed to match
// against, which entries count as the same filter, and the order lists come back in.

// The ApolloState globals the two stores publish to (ApolloState.m itself is not linked).
NSDictionary<NSString *, NSDictionary *> *sPostFilterSubreddits = nil;
NSArray<NSString *> *sPostFilterNameSubstrings = nil;
BOOL sTagFilterEnabled = NO;
BOOL sTagFilterNSFW = YES;
BOOL sTagFilterSpoiler = YES;
NSDictionary<NSString *, NSDictionary *> *sTagFilterSubredditOverrides = nil;

static int failures = 0;
#define CHECK(cond, msg) do { if (!(cond)) { failures++; NSLog(@"FAIL: %s", msg); } } while (0)
#define CHECK_EQ(actual, expected, msg) do { \
    id a_ = (actual); id e_ = (expected); \
    if (!(a_ == e_ || [a_ isEqual:e_])) { failures++; NSLog(@"FAIL: %s\n  got      %@\n  expected %@", msg, a_, e_); } \
} while (0)

static NSUserDefaults *Defaults(void) { return [NSUserDefaults standardUserDefaults]; }

static void Reset(id subreddits, id names) {
    [Defaults() removeObjectForKey:UDKeyPostFilterSubreddits];
    [Defaults() removeObjectForKey:UDKeyPostFilterNameSubstrings];
    [Defaults() removeObjectForKey:UDKeyTagFilterSubredditOverrides];
    if (subreddits) [Defaults() setObject:subreddits forKey:UDKeyPostFilterSubreddits];
    if (names) [Defaults() setObject:names forKey:UDKeyPostFilterNameSubstrings];
    sTagFilterSubredditOverrides = nil;
    [ApolloPostFilterStore loadFromDefaults];
}

static void TestText(void) {
    CHECK_EQ(ApolloFilterTypedSubreddit(@"  r/AskReddit \n"), @"AskReddit", "typed subreddit keeps its capitals, loses r/ and spaces");
    CHECK_EQ(ApolloFilterTypedSubreddit(@"/R/x"), @"R/x", "only one leading slash or r/ is dropped");
    CHECK_EQ(ApolloFilterTypedSubreddit(@"R/nba"), @"nba", "R/ counts as the prefix");
    CHECK_EQ(ApolloFilterTypedSubreddit(@42), @"", "not a string");
    CHECK_EQ(ApolloFilterTypedSubreddit(nil), @"", "nil");

    NSArray *mixed = @[@"zebra", @"Apple", @"user10", @"apple", @"User2", @"Élan", @"banana"];
    CHECK_EQ(ApolloFilterListSorted(mixed), (@[@"apple", @"Apple", @"banana", @"Élan", @"User2", @"user10", @"zebra"]),
             "A-Z ignores capitals and accents, counts numbers, and settles ties the same way every time");
    CHECK(ApolloFilterListCompare(@"apple", @"Apple") != NSOrderedSame, "two different strings never compare as equal");
    CHECK(ApolloFilterListCompare(@"same", @"same") == NSOrderedSame, "a string equals itself");

    NSArray *titles = @[@"delta", @"Alpha", @"charlie", @"alpha", @"Bravo", @"Alpha"];
    NSArray *order = ApolloFilterListSortedOrder(titles);
    CHECK_EQ(order, (@[@3, @1, @5, @4, @2, @0]), "order lists where each shown item sits in the original list; equal titles keep their order");
    CHECK_EQ([NSSet setWithArray:order], [NSSet setWithArray:(@[@0, @1, @2, @3, @4, @5])], "the order uses every row exactly once");
    CHECK_EQ(ApolloFilterListSortedOrder(@[]), @[], "an empty list has an empty order");
    CHECK_EQ(ApolloFilterListSortedOrder(@[@"only"]), @[@0], "one item");
}

static void TestLoad(void) {
    // What a restored or hand-edited plist can carry.
    Reset(@{
        @"r/Soccer": @{ @"keywords": @[@"  Transfer ", @"transfer", @"VAR", @"", @7], @"flairs": @[@":n_media:  Media", @"media", @"Match   Thread"] },
        @"nba": @{ @"name": @"NBA", @"keywords": @"not a list" },
        @"gaming": @{ @"name": @"something else" },
        @"": @{ @"keywords": @[@"x"] },
        @"movies": @"not a dictionary",
    }, @[@"CircleJerk", @" circlejerk", @"Memes", @5, @""]);

    CHECK_EQ(ApolloPostFilterStore.allSubreddits, (@[@"gaming", @"nba", @"soccer"]), "keys are lowercased, bad entries dropped, A-Z");
    CHECK_EQ([ApolloPostFilterStore displayNameForSubreddit:@"soccer"], @"Soccer", "a key written with capitals is the subreddit's spelling");
    CHECK_EQ([ApolloPostFilterStore displayNameForSubreddit:@"NBA"], @"NBA", "a stored name is used, asked for in any spelling");
    CHECK_EQ([ApolloPostFilterStore displayNameForSubreddit:@"gaming"], @"gaming", "a name that is not this subreddit is ignored");
    CHECK_EQ([ApolloPostFilterStore displayNameForSubreddit:@"r/Unknown"], @"unknown", "an unlisted subreddit shows as its key");
    CHECK_EQ([ApolloPostFilterStore keywordsForSubreddit:@"soccer"], (@[@"Transfer", @"VAR"]), "keywords as typed, trimmed, one per filter, A-Z");
    CHECK_EQ([ApolloPostFilterStore flairsForSubreddit:@"Soccer"], (@[@"Match Thread", @"Media"]), "flairs lose emoji tokens and doubled spaces, keep capitals");
    CHECK([ApolloPostFilterStore ruleCountForSubreddit:@"soccer"] == 4, "rule count");
    CHECK([ApolloPostFilterStore ruleCountForSubreddit:@"nba"] == 0, "a non-list field counts for nothing");
    CHECK_EQ(ApolloPostFilterStore.nameSubstrings, (@[@"CircleJerk", @"Memes"]), "name words as typed, first spelling kept, A-Z");

    // What the feed matches against.
    CHECK_EQ(sPostFilterSubreddits, (@{
        @"soccer": @{ @"keywords": @[@"transfer", @"var"], @"flairs": @[@"media", @"match thread"] },
        @"nba": @{},
        @"gaming": @{},
    }), "the feed's copy is lowercased and carries only the rules");
    CHECK_EQ(sPostFilterNameSubstrings, (@[@"circlejerk", @"memes"]), "the feed's name words are lowercased");
    CHECK_EQ([Defaults() objectForKey:UDKeyPostFilterNameSubstrings], (@[@"CircleJerk", @" circlejerk", @"Memes", @5, @""]),
             "loading never writes back");

    CHECK_EQ([ApolloPostFilterStore normalizeTerm:@"  Elon Musk "], @"elon musk", "match form of a keyword");
    CHECK_EQ([ApolloPostFilterStore normalizeFlair:@":n_media:  Media "], @"media", "match form of a flair");
    CHECK_EQ([ApolloPostFilterStore normalizeSubreddit:@" r/AskReddit"], @"askreddit", "a subreddit's key");
    CHECK_EQ([ApolloPostFilterStore normalizeTerm:nil], @"", "nil keyword");
}

static void TestKeywordsAndFlairs(void) {
    Reset(nil, nil);
    __block NSInteger posted = 0;
    id observer = [[NSNotificationCenter defaultCenter] addObserverForName:ApolloPostFiltersChangedNotification object:nil queue:nil
                                                                usingBlock:^(__unused NSNotification *note) { posted++; }];

    [ApolloPostFilterStore addKeyword:@" Elon Musk " forSubreddit:@"r/Technology"];
    CHECK(posted == 1, "adding posts once");
    CHECK_EQ(ApolloPostFilterStore.allSubreddits, @[@"technology"], "adding a keyword lists the subreddit");
    CHECK_EQ([ApolloPostFilterStore displayNameForSubreddit:@"technology"], @"Technology", "under the spelling it was passed in");
    CHECK_EQ([ApolloPostFilterStore keywordsForSubreddit:@"technology"], @[@"Elon Musk"], "the keyword keeps its capitals");
    CHECK_EQ(sPostFilterSubreddits[@"technology"][@"keywords"], @[@"elon musk"], "the feed gets it lowercased");
    CHECK_EQ([Defaults() objectForKey:UDKeyPostFilterSubreddits], (@{ @"technology": @{ @"name": @"Technology", @"keywords": @[@"Elon Musk"] } }),
             "saved as typed under the lowercased key");

    [ApolloPostFilterStore addKeyword:@"Elon Musk" forSubreddit:@"technology"];
    CHECK(posted == 1, "the same keyword again changes nothing");
    [ApolloPostFilterStore addKeyword:@"zebra" forSubreddit:@"technology"];
    [ApolloPostFilterStore addKeyword:@"apple" forSubreddit:@"technology"];
    [ApolloPostFilterStore addKeyword:@"ELON MUSK" forSubreddit:@"technology"];
    CHECK(posted == 4, "another spelling of a keyword is a change");
    CHECK_EQ([ApolloPostFilterStore keywordsForSubreddit:@"technology"], (@[@"apple", @"ELON MUSK", @"zebra"]), "it replaces the old spelling, the list stays A-Z");
    CHECK_EQ(sPostFilterSubreddits[@"technology"][@"keywords"], (@[@"elon musk", @"zebra", @"apple"]), "and the feed still has one entry for it");
    CHECK_EQ([Defaults() objectForKey:UDKeyPostFilterSubreddits][@"technology"][@"keywords"], (@[@"ELON MUSK", @"zebra", @"apple"]),
             "storage keeps the order things were added in");
    CHECK_EQ([ApolloPostFilterStore displayNameForSubreddit:@"technology"], @"Technology", "the subreddit's name survives changes to its rules");

    [ApolloPostFilterStore addKeyword:@"   " forSubreddit:@"technology"];
    [ApolloPostFilterStore addKeyword:@"x" forSubreddit:@"  "];
    [ApolloPostFilterStore removeKeyword:@"missing" forSubreddit:@"technology"];
    [ApolloPostFilterStore removeKeyword:@"apple" forSubreddit:@"nowhere"];
    CHECK(posted == 4, "blank keywords, blank subreddits and missing entries change nothing");
    CHECK_EQ(ApolloPostFilterStore.allSubreddits, @[@"technology"], "removing from an unlisted subreddit does not list it");

    [ApolloPostFilterStore removeKeyword:@"elon musk" forSubreddit:@"Technology"];
    CHECK(posted == 5, "removing posts once");
    CHECK_EQ([ApolloPostFilterStore keywordsForSubreddit:@"technology"], (@[@"apple", @"zebra"]), "a keyword is removed in any spelling");

    [ApolloPostFilterStore addFlair:@":soccer_ball:  Match   Thread" forSubreddit:@"technology"];
    CHECK_EQ([ApolloPostFilterStore flairsForSubreddit:@"technology"], @[@"Match Thread"], "flair as it reads, capitals kept");
    CHECK_EQ(sPostFilterSubreddits[@"technology"][@"flairs"], @[@"match thread"], "flair lowercased for the feed");
    CHECK_EQ([sPostFilterSubreddits[@"technology"][@"flairs"] firstObject], [ApolloPostFilterStore normalizeFlair:@":x: MATCH thread"],
             "which is what a post's flair normalizes to");
    [ApolloPostFilterStore addFlair:@"match thread" forSubreddit:@"technology"];
    CHECK_EQ([ApolloPostFilterStore flairsForSubreddit:@"technology"], @[@"match thread"], "another spelling of a flair replaces it");
    [ApolloPostFilterStore removeFlair:@"MATCH THREAD" forSubreddit:@"technology"];
    CHECK_EQ([ApolloPostFilterStore flairsForSubreddit:@"technology"], @[], "a flair is removed in any spelling");
    CHECK(sPostFilterSubreddits[@"technology"][@"flairs"] == nil, "an emptied list leaves no field behind");

    [[NSNotificationCenter defaultCenter] removeObserver:observer];
}

static void TestSubredditsAndNames(void) {
    Reset(nil, nil);
    [ApolloPostFilterStore ensureSubreddit:@" r/AskReddit "];
    [ApolloPostFilterStore ensureSubreddit:@"nba"];
    [ApolloPostFilterStore ensureSubreddit:@"Zelda"];
    CHECK_EQ(ApolloPostFilterStore.allSubreddits, (@[@"askreddit", @"nba", @"zelda"]), "subreddits by key, A-Z");
    CHECK_EQ([ApolloPostFilterStore displayNameForSubreddit:@"askreddit"], @"AskReddit", "shown as typed");
    CHECK_EQ([Defaults() objectForKey:UDKeyPostFilterSubreddits], (@{ @"askreddit": @{ @"name": @"AskReddit" }, @"nba": @{}, @"zelda": @{ @"name": @"Zelda" } }),
             "a name is saved only when it has capitals the key does not");
    CHECK_EQ(sPostFilterSubreddits, (@{ @"askreddit": @{}, @"nba": @{}, @"zelda": @{} }), "the feed sees listed subreddits with no rules");

    [ApolloPostFilterStore addKeyword:@"Serious" forSubreddit:@"askreddit"];
    __block NSInteger posted = 0;
    id observer = [[NSNotificationCenter defaultCenter] addObserverForName:ApolloPostFiltersChangedNotification object:nil queue:nil
                                                                usingBlock:^(__unused NSNotification *note) { posted++; }];
    [ApolloPostFilterStore ensureSubreddit:@"AskReddit"];
    CHECK(posted == 0, "a listed subreddit under the same spelling is left alone");
    [ApolloPostFilterStore ensureSubreddit:@"askREDDIT"];
    CHECK(posted == 1, "another spelling is a change");
    CHECK_EQ([ApolloPostFilterStore displayNameForSubreddit:@"askreddit"], @"askREDDIT", "the spelling typed last is the name");
    CHECK_EQ([ApolloPostFilterStore keywordsForSubreddit:@"askreddit"], @[@"Serious"], "and its rules stay");
    [ApolloPostFilterStore ensureSubreddit:@"askreddit"];
    CHECK_EQ([Defaults() objectForKey:UDKeyPostFilterSubreddits][@"askreddit"], (@{ @"keywords": @[@"Serious"] }), "typed all lowercase, no name is kept");

    [ApolloPostFilterStore removeSubreddit:@"r/NBA"];
    [ApolloPostFilterStore removeSubreddit:@"missing"];
    CHECK_EQ(ApolloPostFilterStore.allSubreddits, (@[@"askreddit", @"zelda"]), "a subreddit is removed in any spelling");
    CHECK(posted == 3, "removing a missing subreddit changes nothing");
    [[NSNotificationCenter defaultCenter] removeObserver:observer];

    [ApolloPostFilterStore addNameSubstring:@"Memes"];
    [ApolloPostFilterStore addNameSubstring:@" circleJerk"];
    [ApolloPostFilterStore addNameSubstring:@"memes"];
    [ApolloPostFilterStore addNameSubstring:@""];
    CHECK_EQ(ApolloPostFilterStore.nameSubstrings, (@[@"circleJerk", @"memes"]), "name words as typed, last spelling wins, A-Z");
    CHECK_EQ(sPostFilterNameSubstrings, (@[@"memes", @"circlejerk"]), "the feed's copy is lowercased, one entry per word");
    CHECK_EQ([Defaults() objectForKey:UDKeyPostFilterNameSubstrings], (@[@"memes", @"circleJerk"]), "saved as typed, in the order added");
    [ApolloPostFilterStore removeNameSubstring:@"CIRCLEJERK"];
    CHECK_EQ(ApolloPostFilterStore.nameSubstrings, @[@"memes"], "a word is removed in any spelling");

    // A relaunch reads back what was saved.
    [ApolloPostFilterStore loadFromDefaults];
    CHECK_EQ(ApolloPostFilterStore.nameSubstrings, @[@"memes"], "name words survive a reload");
    CHECK_EQ([ApolloPostFilterStore displayNameForSubreddit:@"zelda"], @"Zelda", "names survive a reload");
    CHECK_EQ([ApolloPostFilterStore keywordsForSubreddit:@"askreddit"], @[@"Serious"], "rules survive a reload");
}

static void TestTagOverrides(void) {
    Reset(nil, nil);
    [ApolloTagFilterStore ensureOverrideForSubreddit:@" r/AskReddit"];
    [ApolloTagFilterStore ensureOverrideForSubreddit:@"zelda"];
    [ApolloTagFilterStore ensureOverrideForSubreddit:@"Bravo"];
    CHECK_EQ(ApolloTagFilterStore.overrideSubreddits, (@[@"askreddit", @"bravo", @"zelda"]), "override subreddits by key, A-Z");
    CHECK_EQ([ApolloTagFilterStore displayNameForSubreddit:@"askreddit"], @"AskReddit", "shown as typed");
    CHECK_EQ([ApolloTagFilterStore displayNameForSubreddit:@"zelda"], @"zelda", "typed lowercase, shown lowercase");
    CHECK_EQ([ApolloTagFilterStore displayNameForSubreddit:@"unknown"], @"unknown", "unlisted shows as its key");
    CHECK(![ApolloTagFilterStore hasOverrideValuesForSubreddit:@"askreddit"], "a name is not a value to reset");
    CHECK_EQ([ApolloTagFilterStore summaryForSubreddit:@"askreddit"], @"Same as global", "nothing set yet");
    CHECK([ApolloTagFilterStore effectiveValueForKey:ApolloTagFilterOverrideNSFWKey inSubreddit:@"askreddit"] == sTagFilterNSFW, "follows the global switch");

    [ApolloTagFilterStore setOverrideValue:NO forKey:ApolloTagFilterOverrideNSFWKey inSubreddit:@"AskReddit"];
    CHECK([ApolloTagFilterStore hasOverrideValuesForSubreddit:@"askreddit"], "a value is set");
    CHECK(![ApolloTagFilterStore effectiveValueForKey:ApolloTagFilterOverrideNSFWKey inSubreddit:@"askreddit"], "the override wins");
    CHECK_EQ(sTagFilterSubredditOverrides[@"askreddit"], (@{ @"name": @"AskReddit", @"nsfw": @NO }), "the feed's entry keeps its value keys next to the name");
    CHECK_EQ([ApolloTagFilterStore summaryForSubreddit:@"askreddit"], @"NSFW off", "summary");

    [ApolloTagFilterStore ensureOverrideForSubreddit:@"ASKREDDIT"];
    CHECK_EQ([ApolloTagFilterStore displayNameForSubreddit:@"askreddit"], @"ASKREDDIT", "added again, the new spelling is the name");
    CHECK(![ApolloTagFilterStore effectiveValueForKey:ApolloTagFilterOverrideNSFWKey inSubreddit:@"askreddit"], "and its values stay");

    [ApolloTagFilterStore resetOverrideForSubreddit:@"askreddit"];
    CHECK(![ApolloTagFilterStore hasOverrideValuesForSubreddit:@"askreddit"], "reset drops the values");
    CHECK_EQ([ApolloTagFilterStore displayNameForSubreddit:@"askreddit"], @"ASKREDDIT", "and keeps the name");
    CHECK_EQ(ApolloTagFilterStore.overrideSubreddits, (@[@"askreddit", @"bravo", @"zelda"]), "and the subreddit stays listed");

    [ApolloTagFilterStore removeOverrideForSubreddit:@"r/Bravo"];
    CHECK_EQ(ApolloTagFilterStore.overrideSubreddits, (@[@"askreddit", @"zelda"]), "removed in any spelling");

    // A name that is not this subreddit (a hand-edited plist) is not shown.
    sTagFilterSubredditOverrides = @{ @"nba": @{ @"name": @"soccer", @"spoiler": @YES } };
    CHECK_EQ([ApolloTagFilterStore displayNameForSubreddit:@"nba"], @"nba", "a foreign name is ignored");
    CHECK([ApolloTagFilterStore hasOverrideValuesForSubreddit:@"nba"], "its values still count");
}

int main(void) {
    @autoreleasepool {
        TestText();
        TestLoad();
        TestKeywordsAndFlairs();
        TestSubredditsAndNames();
        TestTagOverrides();
        Reset(nil, nil);
        if (failures == 0) NSLog(@"filter store tests: all passed");
    }
    return failures == 0 ? 0 : 1;
}
