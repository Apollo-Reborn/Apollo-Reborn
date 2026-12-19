#import <Foundation/Foundation.h>

// Keeps an account's subscription list (#1635, #1409) and moderated-subreddit list
// (#1802) when a refresh of it fails.
//
// Subscriptions
// -------------
// Apollo re-fetches every signed-in account's subscriptions on a 55-minute timer
// (-[AccountManager refreshSubscriptionTimerTickedWithTimer:] 0x10082ba24, 3300 s,
// rescheduled on every tick, walks each account in FUN_10083d094). Its completion
// (FUN_10083d2ec) never looks at the error: RedditKit's page walker (FUN_1001ed81c)
// answers a failed page with (the pages it already had, error), and the closure
// stores those pages in RDKUser.subscribedSubreddits and posts
// SubscribedSubredditsUpdatedForAccount anyway. So a first page that fails (no
// network yet, a timeout, a 5xx, a refusal) leaves the account with no
// subscriptions, and the subreddit list (which reloads from that property on the
// notification) shows only Home, Popular and All until a pull to refresh. The
// emptied list is also what gets saved with the account, so the next launch
// starts without it too. A timer that came due while the app was suspended fires
// as soon as it resumes, often before the network is back, which is when people
// find the list blank. A page that fails later in the walk cuts the list short
// the same way (#1409: 1,935 subscriptions became 947).
//
// The RDKClient -taskWithMethod: hook (ApolloWebJSONIdentity.xm) hands a failed
// page of either walk to its completion inside
// ApolloSubscriptionRefreshDeliverFailedPage, and the RDKUser setter hooks
// (-setSubscribedSubreddits:, -setModeratedSubreddits:) ask
// ApolloSubscriptionRefreshDecideList. RedditKit's listing block, the page walker
// and AccountManager's closure all run synchronously from that completion, on the
// thread that delivers it, so the scope is that thread's for exactly that long. It
// covers the list the failed walk produces and never another write: not a later one
// (an unsubscribe right after), and not one made on another thread while the
// delivery runs, even for the same account. The other two subscription walks (the
// subreddit list's own and AccountManager's launch walk, FUN_10063b94c and
// FUN_100839a70) already skip the store on an error; for them the scope never sees a
// setter call.
//
// Moderated subreddits
// --------------------
// RDKUser.moderatedSubreddits is what puts the MODERATOR section and Moderator
// Posts in the subreddit list, and what every moderator tool checks first. Each
// sign-in and each launch asks for it twice at about the same time: the subreddit
// list (FUN_10063a6b4) and AccountManager's account setup (FUN_1008336b4). The
// subreddit list's completion (FUN_10063c4e4) skips the store on an error and tries
// again in 5 seconds. AccountManager's (FUN_10083b8fc) never looks at the error: the
// page walker (FUN_1001edab8) answers a failed page with (the pages it already had,
// error), like the subscriptions one, and they're stored as the account's list. So
// when only that second request fails (a 429, a 5xx, no network yet), the list the
// first one just stored is emptied and the account stops being a moderator until the
// next pull to refresh or launch. The same scope covers it: the walker and that
// closure run synchronously from the page's completion too. The list's other two
// writers aren't affected: the new modmail inbox (FUN_1001f8698) skips the store on an
// error itself, and the copy onto a refreshed account object (FUN_1007b0384) runs from
// that object's own request, not from this walk.
//
// The two lists are marked apart, so a failed subscriptions page never holds back a
// moderated list, or the other way round.
//
// Foundation-only, so it compiles straight into the host-side test
// (tests/run_subscription_refresh_guard_tests.sh).

NS_ASSUME_NONNULL_BEGIN

#ifdef __cplusplus
extern "C" {
#endif

// Which of the account's lists a refresh is for.
typedef NS_ENUM(NSInteger, ApolloSubscriptionListKind) {
    ApolloSubscriptionListKindNone = 0,
    ApolloSubscriptionListKindSubscribed, // RDKUser.subscribedSubreddits
    ApolloSubscriptionListKindModerated,  // RDKUser.moderatedSubreddits
};

typedef NS_ENUM(NSInteger, ApolloSubscriptionListDecision) {
    // No failed refresh page is being delivered for this account's list: store it.
    ApolloSubscriptionListDecisionApply = 0,
    // The failed refresh's list is shorter than the one the account has: keep the old one.
    ApolloSubscriptionListDecisionKeep,
    // A failed refresh, but the account has no list yet, so there's nothing to keep.
    ApolloSubscriptionListDecisionApplyNothingToKeep,
    // A failed refresh, but its list isn't shorter than the current one.
    ApolloSubscriptionListDecisionApplyNotShorter,
};

// Runs `deliver` (the failed page's completion) with `username`'s refresh of the
// `kind` list marked as failing on the calling thread only. Usernames compare
// case-insensitively. An empty username or no kind runs `deliver` unmarked. Safe to
// nest; the mark is removed even if `deliver` throws.
void ApolloSubscriptionRefreshDeliverFailedPage(NSString *_Nullable username, ApolloSubscriptionListKind kind,
                                                void (NS_NOESCAPE ^deliver)(void));

// What the RDKUser setter of the `kind` list should do with `incoming` for the
// account `username`, whose list is `current`. Only a failed delivery of that list
// running on the calling thread counts. Safe from any thread.
ApolloSubscriptionListDecision ApolloSubscriptionRefreshDecideList(NSString *_Nullable username,
                                                                   ApolloSubscriptionListKind kind,
                                                                   NSArray *_Nullable current,
                                                                   NSArray *_Nullable incoming);

#ifdef __cplusplus
}
#endif

NS_ASSUME_NONNULL_END
