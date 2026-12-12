#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

#ifdef __cplusplus
extern "C" {
#endif

// Houston (beta): answers some of API-Key-Free accounts' reads from Reddit's
// GraphQL API instead of the cookie .json routes: /api/info.json by ID, a
// subreddit's listing (Best, Hot, New, Top) and details, r/popular's Hot, a
// thread (whole, or opened at one comment) and the "load more" of a thread it
// answered. Home keeps its usual route.
//
// Houston is a separate Swift library (no networking of its own) that turns a
// legacy request into rounds of GraphQL calls and renders the replies as the
// legacy JSON. Its sources (modules/Houston) are compiled into the tweak. It
// runs only while Use GraphQL (sHoustonEnabled, UDKeyHoustonEnabled; Settings →
// Apollo Reborn → Accounts & API Keys → Routes → GraphQL) is on, which is off
// by default; otherwise requests take their usual route.
//
// Called from the __NSCFLocalSessionTask resume hook (Tweak.xm) for
// oauth.reddit.com and www.reddit.com requests, before the Web JSON rewrite.
// Returns the request Houston should try (the caller then sends it on, for
// ApolloHoustonProtocol to answer), else nil: `request` itself, or for a POST
// a copy with its form attached as a property, since a URL protocol is handed
// a request without its body. A request Houston declines is sent again,
// marked to bypass Houston, through the usual route.
//
// It also sees every write on those hosts: one that names posts, comments or
// subreddits (a vote, save, hide, edit, reply or subscription) makes Houston
// forget them for that account, so the next read doesn't answer from a copy
// stored before the write.
NSURLRequest *_Nullable ApolloHoustonClaimRequest(NSURLRequest *request);

// Marks a request Houston must leave alone, so it goes out (and is signed)
// through the usual route. For reads that have to come from one specific
// account's own credential, such as Offline Mode's downloads.
void ApolloHoustonExcludeRequest(NSMutableURLRequest *request);

// Whether this build has Houston compiled in.
BOOL ApolloHoustonAvailable(void);

// The Use GraphQL switch: saves UDKeyHoustonEnabled and sets sHoustonEnabled.
// Applies from the next request; one already under way finishes as it began.
void ApolloHoustonSetEnabled(BOOL enabled);

// Makes Houston forget these fullnames (t3_ posts, t1_ comments, t5_
// subreddits) for the active API-Key-Free account, so the next lookup that
// needs one fetches it again instead of answering from Houston's store. For a
// caller polling one thing for a change (ApolloNewVideoPost). Does nothing
// without Houston or an active API-Key-Free account.
void ApolloHoustonForgetForActiveAccount(NSArray<NSString *> *fullnames);

// Whether a list's pages are coming from Houston: `path` is a listing's or a
// thread's legacy path in any form ("r/apple/hot.json", "comments/abc123.json"
// as RedditKit has them), `username` the account its requests go out as. YES
// while Houston is taking requests (Use GraphQL on, not paused or stopped) and
// it answered the last request for that listing or thread on that account; NO
// once it declines one, until it answers it again. For a list deciding whether
// its next page (a feed's next posts, a thread's "load more" at its end) waits
// for Reddit's rate limit on the account's cookie (ApolloListEmptyState.xm):
// the GraphQL API is counted separately, so what Houston answers isn't refused
// with it. Any thread.
BOOL ApolloHoustonAnswersListing(NSString *_Nullable path, NSString *_Nullable username);

#if APOLLO_SIM_BUILD
// Debug bridge ("houston decline <n>"): Houston declines the next `count`
// requests it takes as `failed` before making a call, as when the GraphQL API
// can't answer them, so each goes out by its usual route. 0 cancels.
void ApolloHoustonSimDeclineNext(NSInteger count);
#endif

// MARK: Status (since launch, for the GraphQL settings screen)

// Whether Houston is taking requests right now.
typedef NS_ENUM(NSInteger, ApolloHoustonState) {
    ApolloHoustonStateOff,      // Use GraphQL is off, or Houston isn't built in
    ApolloHoustonStateRunning,
    ApolloHoustonStatePaused,   // after a `rate-limited` decline, for a while
    ApolloHoustonStateStopped,  // after a `stale-hash` decline, until relaunch
};
ApolloHoustonState ApolloHoustonCurrentState(void);
// Seconds left in a rate-limit pause; 0 when not paused.
NSTimeInterval ApolloHoustonPauseRemaining(void);
// Ends a pause or a stop, so the next request goes to Houston again.
void ApolloHoustonResume(void);

// One dictionary per legacy path Houston has taken a request for, sorted by
// path:
//   path               NSString, the endpoint's name: "/api/info.json", or with
//                      placeholders where a request names a subreddit or a
//                      post, e.g. "/r/<sub>/<sort>.json"
//   answered           NSNumber, requests answered from GraphQL
//   averageMs          NSNumber, their average time (0 when none)
//   declines           NSDictionary, decline code -> NSNumber count. Houston's
//                      codes (unsupported, failed, rate-limited, stale-hash,
//                      not-found) plus the tweak's own: no-token, out-of-time,
//                      unexpected
//   fallbackOK         NSNumber, declined requests the usual route answered
//   fallbackFailed     NSNumber, declined requests it didn't (error or HTTP 4xx/5xx)
//   noRoute            NSNumber, declined requests that have no usual route and
//                      failed instead: a "load more" for one of Houston's own
//                      stubs, which Reddit doesn't know
//   cancelled          NSNumber, requests Apollo cancelled before Houston finished
//   joined             NSNumber, requests that waited on one already under way
//                      (the same request, or a lookup holding all their IDs)
//                      instead of making their own GraphQL calls
//   lastDeclineAt      NSNumber, seconds since 1970; 0 when none
//   lastDeclineCode    NSString, absent when none
//   lastDeclineReason  NSString, absent when none; IDs in it are cut to their kind ("t1_…")
NSArray<NSDictionary *> *ApolloHoustonStatusEndpoints(void);

// "Off", "On", "Paused" or "Stopped", for the row that opens the screen.
NSString *ApolloHoustonStatusHeadline(void);

// The status as plain text for a bug report.
NSString *ApolloHoustonStatusSummary(void);

#ifdef __cplusplus
}
#endif

NS_ASSUME_NONNULL_END
