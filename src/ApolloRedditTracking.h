#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// Reddit Tracking (Settings > Apollo Reborn > Privacy > Reddit Tracking).
//
// Two identifiers reached Reddit that are the same for every account on one
// install, so they tie those accounts together:
//
//   1. `device_id` on the logged-out token request. RedditKit fills it with the
//      first 30 characters of -[UIDevice identifierForVendor]
//      (-[RDKClient retrieveAccessTokenForApplicationOnlyWithCompletion:]).
//   2. Reddit's visitor cookies (loid, session_tracker, edgebucket, csv) in the
//      app-wide NSHTTPCookieStorage. RedditKit's own requests never use that jar
//      (-[RDKClient taskWithMethod:path:parameters:completion:] turns cookie
//      handling off on its serializer), but every other Reddit request sent on a
//      default NSURLSession does: Reddit sets the cookies on one answer and they
//      then ride along on the next request, whichever account's token it carries.
//
// Both are off by default (sSendRedditDeviceID / sKeepRedditCookies, ApolloState.h)
// and each has a switch that puts Apollo's old behaviour back. The web sign-in's
// leftover site data is handled where that sign-in clears its cookies
// (ApolloWebSessionLoginViewController.m).
//
// None of this hides the IP address, the API key an account signs in with, or
// what the account does. It only stops Apollo adding two more shared values.

#ifdef __cplusplus
extern "C" {
#endif

// What Reddit's OAuth documentation gives for `device_id` when a client doesn't
// track devices.
extern NSString *const ApolloRedditTrackingOptOutDeviceID;

// The parameters RedditKit should send for a request. Only the logged-out token
// request (grant_type = https://oauth.reddit.com/grants/installed_client) is
// changed: unless Send Device ID is on, its device_id becomes
// ApolloRedditTrackingOptOutDeviceID. Any other parameters come back as the
// same object.
id _Nullable ApolloRedditTrackingTokenParameters(id _Nullable parameters);

// YES for reddit.com and its subdomains, the hosts a `.reddit.com` cookie is
// sent to. `host` may also be a cookie domain with its leading dot.
BOOL ApolloRedditTrackingHostIsReddit(NSString * _Nullable host);

// A copy of `request` that neither sends nor stores cookies from the app-wide
// jar, or nil when the request should go out as it is. Only a request to a
// Reddit host that names who is asking (an Authorization header: an account's
// bearer token, or the API key on the token endpoint) is changed. A request
// with no Authorization header keeps its cookies: a visitor cookie that never
// travels with an account's token says nothing about that account.
NSURLRequest * _Nullable ApolloRedditTrackingRequestWithoutSharedCookies(NSURLRequest * _Nullable request);

// Deletes the Reddit cookies already in the app-wide jar, off the calling
// thread. They may have travelled with an account's token before this existed
// (or while Keep Reddit Cookies was on). Does nothing while Keep Reddit Cookies
// is on, or while any account has a web sign-in stored (API-Key-Free, or the
// Chat/Modmail/Polls sign-in): that login's own cookies must not be at risk.
// Called at launch and when the switch is turned off.
void ApolloRedditTrackingForgetStoredCookies(void);

#ifdef __cplusplus
}
#endif

NS_ASSUME_NONNULL_END
