#import <Foundation/Foundation.h>
#import <objc/runtime.h>

// Exercises the shipping rate-limit decisions from ApolloListEmptyState.xm (issues #1664, #1649):
// which lists wait on Reddit's hold, what a retry pass does with each one, and when the next pass
// is scheduled, with ApolloWebJSON's per-account hold, the wall clock and dispatch stubbed.

static NSMutableDictionary<NSString *, NSNumber *> *sHolds;
static NSTimeInterval ApolloWebJSONOptionalReadBackoff(NSString *username) {
    return username.length > 0 ? sHolds[username.lowercaseString].doubleValue : 0;
}

#include "ListRateLimit.inc"

// The block's clock, dispatch and pass, recorded instead of run.
static NSTimeInterval sNow;
static NSMutableArray<NSArray *> *sDispatched; // @[ fire time, block ]
static int sPasses;
static NSTimeInterval ApolloListWallClockNow(void) { return sNow; }
static void ApolloListAfterWallClock(NSTimeInterval delay, dispatch_block_t block) {
    [sDispatched addObject:@[ @(sNow + delay), [block copy] ]];
}
static void ApolloListRetryRateLimitedLists(void) { sPasses++; }

// Runs the pending dispatch due at `at` (advancing the clock to it).
static BOOL Fire(NSTimeInterval at) {
    for (NSArray *entry in [sDispatched copy]) {
        if ([entry[0] doubleValue] != at) continue;
        [sDispatched removeObject:entry];
        sNow = at;
        ((dispatch_block_t)entry[1])();
        return YES;
    }
    return NO;
}

static int failures = 0;
#define CHECK(cond, msg) do { if (!(cond)) { failures++; NSLog(@"FAIL: %s", msg); } } while (0)

static ApolloListLoadState *State(NSString *account) {
    ApolloListLoadState *state = [ApolloListLoadState new];
    state.kind = ApolloListKindPosts;
    state.account = account;
    return state;
}

static ApolloListLoadState *Waiting(NSString *account) {
    ApolloListLoadState *state = State(account);
    state.outcome = ApolloListOutcomeFailed;
    state.waitingForRateLimit = YES;
    return state;
}

int main(void) {
    @autoreleasepool {
        sHolds = [NSMutableDictionary dictionary];

        // Which first pages wait.
        sHolds[@"a"] = @60;
        ApolloListLoadState *s = State(@"a");
        ApolloListRecordOutcome(s, ApolloListOutcomeFailed, YES);
        CHECK(s.waitingForRateLimit, "a failed first page on an empty list waits while its account is held");
        s = State(@"a");
        ApolloListRecordOutcome(s, ApolloListOutcomeFailed, NO);
        CHECK(!s.waitingForRateLimit, "a list that still shows posts never waits (nothing reloads under the reader)");
        s = State(@"a");
        ApolloListRecordOutcome(s, ApolloListOutcomeEmpty, YES);
        CHECK(!s.waitingForRateLimit, "an empty page isn't a rate limit");
        s = State(nil);
        ApolloListRecordOutcome(s, ApolloListOutcomeFailed, YES);
        CHECK(!s.waitingForRateLimit, "an API-key account's list never waits, even while a keyless account is held");
        s = State(@"b");
        ApolloListRecordOutcome(s, ApolloListOutcomeFailed, YES);
        CHECK(!s.waitingForRateLimit, "another account's hold doesn't make this account's list wait");
        ApolloListRecordOutcome(nil, ApolloListOutcomeFailed, YES); // a list with no state: no crash

        // Whose hold a list's next page waits on: the account the request goes out as.
        // Mid-switch from A to B the saved selection still says A; a list must never be judged by it
        // while the live selection or its own first page names the account.
        ApolloListLoadState *listB = State(@"b");
        ApolloListLoadState *listA = State(@"a");
        CHECK([ApolloListNextPageAccountFor(listB, @"b", @"a") isEqualToString:@"b"],
              "mid-switch, the incoming account's list is judged by the incoming account, not the saved outgoing one");
        CHECK([ApolloListNextPageAccountFor(listA, @"b", @"a") isEqualToString:@"b"],
              "a list still showing the outgoing account's page goes out as the account selected now");
        CHECK([ApolloListNextPageAccountFor(nil, @"b", @"a") isEqualToString:@"b"],
              "a list with no first page tracked follows the live selection");
        CHECK([ApolloListNextPageAccountFor(listB, nil, @"a") isEqualToString:@"b"],
              "with the live selection unreadable, the list's own first-page account stands in before the saved one");
        CHECK(ApolloListNextPageAccountFor(State(nil), nil, @"a") == nil,
              "an API-key account's list isn't handed to the saved selection's account");
        CHECK([ApolloListNextPageAccountFor(nil, nil, @"a") isEqualToString:@"a"],
              "only a list with neither falls back to the saved selection");
        CHECK(ApolloListNextPageAccountFor(nil, nil, nil) == nil, "nobody signed in: no account, no wait");
        CHECK(ApolloListNextPageAccountFor(listB, @"", @"a") == listB.account, "an empty live name counts as unreadable");

        // Overlapping first pages: Apollo shows the one that arrives last, and the wait follows it.
        s = State(@"a");
        ApolloListRecordOutcome(s, ApolloListOutcomeFailed, YES);
        ApolloListRecordOutcome(s, ApolloListOutcomeNone, NO);
        CHECK(s.outcome == ApolloListOutcomeNone && !s.waitingForRateLimit,
              "a late page that brought posts clears the wait (the list shows them)");
        ApolloListRecordOutcome(s, ApolloListOutcomeFailed, NO);
        CHECK(s.outcome == ApolloListOutcomeFailed && !s.waitingForRateLimit,
              "a late failure while the list still shows posts doesn't start a wait");
        ApolloListRecordOutcome(s, ApolloListOutcomeFailed, YES);
        CHECK(s.waitingForRateLimit, "a late failure on an empty list waits like any other");

        // A pass, judged by each list's own account and hold.
        ApolloListLoadState *a = Waiting(@"a");
        sHolds[@"a"] = @60;
        CHECK(ApolloListRetryActionFor(a, @"a", YES) == ApolloListRetryActionWait, "waits while its account is held");
        sHolds[@"a"] = @0;
        CHECK(ApolloListRetryActionFor(a, @"a", YES) == ApolloListRetryActionReload, "reloads once its account's hold ends");
        CHECK(ApolloListRetryActionFor(a, @"a", NO) == ApolloListRetryActionLater, "waits for the app to be active");

        // Switching accounts while a list waits.
        sHolds[@"b"] = @0;
        CHECK(ApolloListRetryActionFor(a, @"b", YES) == ApolloListRetryActionDiscard,
              "after a switch to another keyless account with no hold, A's list doesn't reload as B");
        sHolds[@"a"] = @300;
        CHECK(ApolloListRetryActionFor(a, @"b", YES) == ApolloListRetryActionDiscard,
              "nor before A's own hold ends");
        CHECK(ApolloListRetryActionFor(a, nil, YES) == ApolloListRetryActionDiscard,
              "after a switch to an API-key account it stops waiting too");
        CHECK(ApolloListRetryActionFor(a, @"a", YES) == ApolloListRetryActionWait,
              "switching back to A before its hold ends keeps the wait");

        // Another account's longer hold neither holds nor postpones this one.
        sHolds[@"a"] = @0;
        sHolds[@"b"] = @500;
        CHECK(ApolloListRetryActionFor(a, @"a", YES) == ApolloListRetryActionReload,
              "B's longer hold doesn't keep A's list waiting");
        NSMutableArray *reload = [NSMutableArray array], *discard = [NSMutableArray array];
        ApolloListLoadState *b = Waiting(@"b");
        NSTimeInterval next = ApolloListPlanRetry(@[ a, b ], @"a", YES, reload, discard);
        CHECK(next < 0, "nothing still waits on a hold, so no further pass is due");
        CHECK(reload.count == 1 && reload[0] == a, "A's list reloads");
        CHECK(discard.count == 1 && discard[0] == b, "B's list, from an account no longer active, stops waiting");

        // The next pass is due at the earliest hold among the lists that wait.
        sHolds[@"a"] = @60;
        ApolloListLoadState *a2 = Waiting(@"a");
        ApolloListLoadState *notWaiting = State(@"a");
        notWaiting.outcome = ApolloListOutcomeFailed;
        [reload removeAllObjects];
        [discard removeAllObjects];
        next = ApolloListPlanRetry(@[ a, a2, notWaiting ], @"a", YES, reload, discard);
        CHECK(next == 60 + kApolloListRateLimitRetryMargin, "the next pass comes the margin after the hold ends");
        CHECK(reload.count == 0 && discard.count == 0, "lists still held neither reload nor stop waiting");

        ApolloListLoadState *emptyOutcome = Waiting(@"a");
        emptyOutcome.outcome = ApolloListOutcomeEmpty;
        CHECK(ApolloListRetryActionFor(emptyOutcome, @"a", YES) == ApolloListRetryActionNone,
              "only a failed first page waits");
        CHECK(ApolloListRetryActionFor(notWaiting, @"a", YES) == ApolloListRetryActionNone,
              "a failure that isn't waiting is left to pull to refresh");

        // Scheduling (review case): A held for 600 s schedules its pass at 605; after a switch to B,
        // B's 30 s hold must move the next pass to 35, not wait behind A's.
        sDispatched = [NSMutableArray array];
        sNow = 0;
        sPasses = 0;
        sListRateLimitRetryAt = 0;
        ApolloListScheduleRateLimitRetry(600 + kApolloListRateLimitRetryMargin);
        CHECK(sDispatched.count == 1 && [sDispatched[0][0] doubleValue] == 605, "A's pass is due at 605");
        ApolloListScheduleRateLimitRetry(30 + kApolloListRateLimitRetryMargin);
        CHECK(sDispatched.count == 2 && [sDispatched[1][0] doubleValue] == 35, "B's shorter hold schedules a pass at 35");
        CHECK(sListRateLimitRetryAt == 35, "the earliest pending pass is B's");
        ApolloListScheduleRateLimitRetry(300);
        CHECK(sDispatched.count == 2, "a later deadline doesn't add a pass while an earlier one is pending");
        ApolloListScheduleRateLimitRetry(35.5);
        CHECK(sDispatched.count == 2, "nor one within a second of it");
        CHECK(Fire(35) && sPasses == 1 && sListRateLimitRetryAt == 0, "B's pass runs at 35 and clears the pending time");
        // At 35 B's own hold has ended: its list reloads, judged by B's hold, while A's longer one still runs.
        sHolds[@"a"] = @570;
        sHolds[@"b"] = @0;
        ApolloListLoadState *bWaiting = Waiting(@"b");
        [reload removeAllObjects];
        [discard removeAllObjects];
        CHECK(ApolloListPlanRetry(@[ bWaiting ], @"b", YES, reload, discard) < 0 && reload.count == 1,
              "B's list reloads on B's own hold, not A's");
        ApolloListScheduleRateLimitRetry(570 + kApolloListRateLimitRetryMargin);
        CHECK(sDispatched.count == 2 && [sDispatched[1][0] doubleValue] == 610, "a new deadline after the pass schedules again");
        CHECK(Fire(605) && sPasses == 2 && sListRateLimitRetryAt == 610,
              "the stale 605 pass still runs (finding nothing new) and leaves the 610 one pending");
        CHECK(Fire(610) && sPasses == 3 && sListRateLimitRetryAt == 0, "the 610 pass runs");

        // A subreddit behind Reddit's content warning (a "gated" one).
        sHolds[@"a"] = @60;
        ApolloListLoadState *gated = State(@"a");
        ApolloListRecordOutcome(gated, ApolloListOutcomeFailed, YES);
        CHECK(gated.waitingForRateLimit, "a failed first page during a hold waits, until it turns out to be gated");
        ApolloListRecordGate(gated, @"Content Advisory", @"Drugs", nil);
        CHECK([gated.gateWarning isEqualToString:@"Content Advisory"] && [gated.gateSubreddit isEqualToString:@"Drugs"] &&
              !gated.gateStillShown && !gated.waitingForRateLimit, "a gated first page shows the warning and doesn't wait on the rate limit");
        CHECK([ApolloListGateText(gated) isEqualToString:@"Reddit has flagged this subreddit with a content warning."], "the gated line");
        gated.requestUsername = @"a";
        CHECK([ApolloListGateShownKey(gated) isEqualToString:@"a/drugs"], "the warning's key is the account and subreddit");
        CHECK(ApolloListGateOpensOnItsOwn(gated, nil), "a gated first page opens its warning on its own");
        CHECK(!ApolloListGateOpensOnItsOwn(gated, @"a/drugs"), "but only once per screen (Not Now, then a pull to refresh)");
        CHECK(ApolloListGateOpensOnItsOwn(gated, @"b/drugs"), "another account's first page on the same screen opens it again");
        CHECK(ApolloListGateOpensOnItsOwn(gated, @"a/morbidreality"), "and so does another subreddit's");
        gated.gateAccepting = YES;
        CHECK(!ApolloListGateOpensOnItsOwn(gated, nil), "not while the warning is being accepted");
        gated.gateFailure = @"Couldn't reach Reddit.";
        ApolloListRecordGate(gated, @"Content Advisory", @"Drugs", @"drugs");
        CHECK(gated.gateStillShown && !gated.gateAccepting && gated.gateFailure == nil,
              "the same warning right after accepting it says Reddit still shows it, and a new page clears the last attempt");
        CHECK([ApolloListGateText(gated) isEqualToString:@"Reddit still shows this subreddit's content warning."], "the line after that");
        CHECK(!ApolloListGateOpensOnItsOwn(gated, nil), "the same warning right after Continue doesn't open again on its own");
        ApolloListRecordGate(gated, @"Content Advisory", @"Drugs", @"apple");
        CHECK(!gated.gateStillShown, "accepting another subreddit's warning says nothing about this one");
        gated.gateFailure = @"Couldn't reach Reddit.";
        CHECK([ApolloListGateText(gated) isEqualToString:@"Couldn't reach Reddit."], "a failed attempt is what the line says");
        CHECK(!ApolloListGateOpensOnItsOwn(gated, nil), "nor after a failed attempt to send it");
        ApolloListRecordGate(gated, nil, nil, nil);
        CHECK(gated.gateWarning == nil && gated.gateSubreddit == nil, "any other failure isn't gated");

        // What follows "Continue".
        CHECK(ApolloListGateStepAfterAccept(ApolloListGateAcceptSent, NO) == ApolloListGateStepReload &&
              ApolloListGateStepAfterAccept(ApolloListGateAcceptSent, YES) == ApolloListGateStepReload, "a form Reddit took reloads the list");
        CHECK(ApolloListGateStepAfterAccept(ApolloListGateAcceptFailed, NO) == ApolloListGateStepSayFailed &&
              ApolloListGateStepAfterAccept(ApolloListGateAcceptFailed, YES) == ApolloListGateStepSayFailed, "one that didn't get through says so");
        CHECK(ApolloListGateStepAfterAccept(ApolloListGateAcceptSignIn, NO) == ApolloListGateStepRefreshSession,
              "a web session Reddit asks to sign in is replaced, not reloaded with");
        CHECK(ApolloListGateStepAfterAccept(ApolloListGateAcceptSignIn, YES) == ApolloListGateStepPointAtReddit,
              "a new session Reddit asks to sign in all the same isn't asked to sign in again");
        ApolloListRecordGate(gated, @"Content Advisory", nil, nil);
        CHECK(gated.gateWarning == nil, "a warning with no one subreddit to accept it for isn't shown as one");
        ApolloListRecordOutcome(gated, ApolloListOutcomeNone, NO);
        ApolloListRecordGate(gated, @"Content Advisory", @"Drugs", nil);
        CHECK(gated.gateWarning == nil, "only a failed first page is gated");
        ApolloListLoadState *comments = State(@"a");
        comments.kind = ApolloListKindUserComments;
        ApolloListRecordOutcome(comments, ApolloListOutcomeFailed, YES);
        ApolloListRecordGate(comments, @"Content Advisory", @"Drugs", nil);
        CHECK(comments.gateWarning == nil && comments.waitingForRateLimit, "only a list of posts is gated; the others keep their rate-limit wait");
        ApolloListRecordGate(nil, @"Content Advisory", @"Drugs", nil);
    }

    // A profile's empty Posts (issue #1829): which listing paths are a profile's posts, and what
    // the list says in place of Apollo's "No submitted posts".
    {
        CHECK([ApolloListSubmittedUsername(@"user/TheIType/submitted.json") isEqualToString:@"TheIType"], "a profile's posts path names the profile");
        CHECK([ApolloListSubmittedUsername(@"/user/TheIType/submitted/.json") isEqualToString:@"TheIType"], "slashes around the path don't matter");
        CHECK([ApolloListSubmittedUsername(@"user/TheIType/submitted") isEqualToString:@"TheIType"], "nor does the extension");
        CHECK(ApolloListSubmittedUsername(@"user/TheIType/upvoted.json") == nil, "a profile's upvoted posts aren't its posts");
        CHECK(ApolloListSubmittedUsername(@"user/TheIType/comments.json") == nil, "nor its comments");
        CHECK(ApolloListSubmittedUsername(@"r/submitted/hot.json") == nil, "a subreddit named submitted isn't a profile");
        CHECK(ApolloListSubmittedUsername(@"user/submitted") == nil, "a path too short for a list isn't one");
        CHECK(ApolloListSubmittedUsername(nil) == nil, "no path, no profile");

        ApolloListLoadState *posts = State(nil);
        posts.kind = ApolloListKindPosts;
        posts.username = @"TheIType";
        posts.requestUsername = @"someoneelse";
        CHECK(ApolloListHiddenPostsText(posts) == nil, "a list still loading keeps Apollo's state");
        posts.outcome = ApolloListOutcomeEmpty;
        CHECK([ApolloListHiddenPostsText(posts) isEqualToString:@"No posts to show.\nu/⁠TheIType may keep their posts hidden."],
              "someone else's empty posts may be hidden");
        posts.requestUsername = nil;
        CHECK(ApolloListHiddenPostsText(posts) != nil, "signed out (the API key's app-only token) is someone else too");
        posts.requestUsername = @"theitype";
        CHECK(ApolloListHiddenPostsText(posts) == nil, "the account's own empty posts are no posts, as Apollo says");
        posts.requestUsername = @"someoneelse";
        posts.timeFiltered = YES;
        CHECK([ApolloListHiddenPostsText(posts) isEqualToString:@"No posts in this time range"], "a time range says so, like Comments");
        posts.timeFiltered = NO;
        posts.outcome = ApolloListOutcomeFailed;
        CHECK(ApolloListHiddenPostsText(posts) == nil, "a failed page isn't an empty one");
        posts.outcome = ApolloListOutcomeEmpty;
        posts.username = nil;
        CHECK(ApolloListHiddenPostsText(posts) == nil, "Home, a subreddit or a profile's upvoted keep Apollo's text");
        posts.username = @"TheIType";
        posts.kind = ApolloListKindUserComments;
        CHECK(ApolloListHiddenPostsText(posts) == nil, "only a Posts list");
    }

    // An All Time page that comes back after Top > Week has gone out on the same list (#1864 review).
    // A new first page replaces the list's state, and a page's completion records on whichever state
    // is current, so each page brings what it asked for, taken when it went out.
    {
        ApolloListLoadState *(^firstPage)(BOOL) = ^(BOOL timeFiltered) {
            ApolloListLoadState *state = State(nil);
            state.username = @"TheIType";
            state.requestUsername = @"someoneelse";
            state.timeFiltered = timeFiltered;
            return state;
        };
        NSString *const hidden = @"No posts to show.\nu/⁠TheIType may keep their posts hidden.";
        NSString *const range = @"No posts in this time range";

        // All Time goes out, then Top > Week; All Time comes back first, then Week.
        ApolloListLoadState *allTime = firstPage(NO);
        NSString *allTimeUsername = allTime.username;
        BOOL allTimeFiltered = allTime.timeFiltered;
        ApolloListLoadState *week = firstPage(YES); // now the list's state
        NSString *weekUsername = week.username;
        BOOL weekFiltered = week.timeFiltered;
        ApolloListRecordFirstPage(week, ApolloListOutcomeEmpty, YES, allTimeUsername, allTimeFiltered);
        CHECK([ApolloListHiddenPostsText(week) isEqualToString:hidden],
              "an empty All Time page arriving after Week went out says the posts may be hidden, not a time range");
        ApolloListRecordFirstPage(week, ApolloListOutcomeEmpty, YES, weekUsername, weekFiltered);
        CHECK([ApolloListHiddenPostsText(week) isEqualToString:range], "the Week page that follows it says a time range");

        // Week comes back first and All Time last: Apollo shows All Time's page, so its text stays.
        week = firstPage(YES);
        ApolloListRecordFirstPage(week, ApolloListOutcomeEmpty, YES, weekUsername, weekFiltered);
        CHECK([ApolloListHiddenPostsText(week) isEqualToString:range], "Week's own empty page says a time range");
        ApolloListRecordFirstPage(week, ApolloListOutcomeEmpty, YES, allTimeUsername, allTimeFiltered);
        CHECK([ApolloListHiddenPostsText(week) isEqualToString:hidden], "a late All Time page after it is described as All Time");

        // A late All Time page that brought posts: no message, and Week's empty page after it still says a time range.
        week = firstPage(YES);
        ApolloListRecordFirstPage(week, ApolloListOutcomeNone, NO, allTimeUsername, allTimeFiltered);
        CHECK(ApolloListHiddenPostsText(week) == nil, "a late page with posts in it shows them, no message");
        ApolloListRecordFirstPage(week, ApolloListOutcomeEmpty, NO, weekUsername, weekFiltered);
        CHECK([ApolloListHiddenPostsText(week) isEqualToString:range], "Week's empty page after it says a time range");

        ApolloListRecordFirstPage(nil, ApolloListOutcomeEmpty, YES, @"TheIType", NO); // a list with no state: no crash
    }
    if (failures) {
        NSLog(@"%d list rate-limit check(s) failed", failures);
        return 1;
    }
    NSLog(@"list rate-limit tests passed");
    return 0;
}
