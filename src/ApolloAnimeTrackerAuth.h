// ApolloAnimeTrackerAuth — the user's sign-in to their anime tracker, which is
// what "add to my list" needs (looking a series up needs none).
//
// AniList and MyAnimeList sign in with OAuth through an API client. The build
// carries the project's own (ApolloAnimeTrackerBuiltInClientID), so signing in
// is one tap. MyAnimeList's is only in a build made with APOLLO_MAL_CLIENT_ID
// set; without it, MyAnimeList takes an id the user registers on its site and
// pastes into Settings. Neither flow uses a secret:
//   - AniList: the implicit grant. The year-long token comes back in the
//     redirect's fragment; there is nothing to refresh.
//   - MyAnimeList: the authorization-code grant with PKCE ("plain", the only
//     method it supports), for a client registered as a non-web app. Its access
//     token is short-lived and renewed with the refresh token.
// Their sign-in page is the system's web sign-in sheet, so the user's saved
// passwords and passkeys work, and the tracker's redirect comes back on the
// apolloreborn:// scheme the session watches for.
//   - Kitsu has no sign-in page for apps and no API clients to register: its
//     one grant takes the account's email and password and returns a 30-day
//     token plus a refresh token. They are asked for in an alert, sent to
//     Kitsu's token endpoint once, and never stored or logged; only the tokens
//     and the account's id and name are kept.

#import <Foundation/Foundation.h>
#import "ApolloAnimeTracker.h"

@class UIViewController;

NS_ASSUME_NONNULL_BEGIN
__BEGIN_DECLS

// YES for a tracker's sign-in page. Tweak.xm's ASWebAuthenticationSession hooks
// treat every session as Apollo's Reddit sign-in; they leave these alone.
BOOL ApolloAnimeTrackerOwnsAuthURL(NSURL *_Nullable url);

@interface ApolloAnimeTrackerAuth : NSObject

// The redirect URL to register with the tracker's API client.
+ (NSString *)redirectURIForService:(ApolloAnimeTrackerService)service;
// Where on the tracker's site an API client is made.
+ (NSURL *)developerPageURLForService:(ApolloAnimeTrackerService)service;

// The build's own id, else the one the user pasted; nil when there is neither.
+ (nullable NSString *)clientIDForService:(ApolloAnimeTrackerService)service;
+ (nullable NSString *)savedClientIDForService:(ApolloAnimeTrackerService)service;
// Saving a different id signs the old sign-in out (its tokens belong to the old client).
+ (void)saveClientID:(nullable NSString *)clientID forService:(ApolloAnimeTrackerService)service;

// Whether the user has to paste an id of their own: NO for Kitsu, which has
// no API clients, and for a tracker the build carries a client for.
+ (BOOL)needsClientIDForService:(ApolloAnimeTrackerService)service;
// Whether Sign In can start now: a tracker that needs a Client ID has one.
+ (BOOL)canStartSignInForService:(ApolloAnimeTrackerService)service;

+ (BOOL)isSignedInToService:(ApolloAnimeTrackerService)service;
+ (nullable NSString *)accountNameForService:(ApolloAnimeTrackerService)service;
// The stored token when there is one that has not expired (AniList), or the
// last MyAnimeList / Kitsu access token, which may be stale: use
// +validTokenForService:completion: before a request to those.
+ (nullable NSString *)accessTokenForService:(ApolloAnimeTrackerService)service;
// An access token good for a request now, on any tracker: MyAnimeList's and
// Kitsu's is refreshed first when it is about to expire. nil when not signed in
// or the refresh was refused (which signs out); also, with `unreachable` YES,
// when the tracker could not be asked and the sign-in stands. Completion on an
// arbitrary queue.
+ (void)validTokenForService:(ApolloAnimeTrackerService)service
                  completion:(void (^)(NSString *_Nullable token, BOOL unreachable))completion;
// The tracker answered 401 to a request with `token`. The next valid token is a
// renewed one; a tracker that has nothing to renew with (AniList) signs out.
+ (void)noteRefusedToken:(NSString *)token forService:(ApolloAnimeTrackerService)service;
// The signed-in Kitsu account's id: its library is addressed by it.
+ (nullable NSString *)kitsuUserID;

// Shows the tracker's sign-in page over `presenter` (for Kitsu, the alert that
// asks for the email and password). `message` is one short sentence when it
// did not end signed in for a reason worth telling (nil when the user simply
// closed it). Completion on the main queue.
+ (void)signInToService:(ApolloAnimeTrackerService)service
     fromViewController:(UIViewController *)presenter
             completion:(void (^)(BOOL signedIn, NSString *_Nullable message))completion;
+ (void)signOutOfService:(ApolloAnimeTrackerService)service;

@end

__END_DECLS
NS_ASSUME_NONNULL_END
