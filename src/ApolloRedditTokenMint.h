#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

#ifdef __cplusplus
extern "C" {
#endif

// OAuth bearers minted from an account's stored web session (an API-key-free
// account's, or the one an OAuth account keeps for Reddit's web features such
// as Chat): a POST to accounts.reddit.com/api/access_token with the session
// cookie and the public client id of one of Reddit's own clients (Basic auth,
// empty secret). A live session gets a signed-in token that lasts 24 hours.
//
// Tokens are kept in memory only, one per account and client, and a token
// with under 5 minutes left counts as expired. A failed mint is remembered
// for 60 s, during which ApolloRedditToken returns nil without trying.
// Usernames are matched case-insensitively.
typedef NS_ENUM(NSInteger, ApolloRedditTokenClient) {
    // Reddit's Android app (ohXpoqrZYub1kg). oauth.reddit.com accepts it for
    // post search, which it refuses the website client's token for, so
    // bearer routes use this one.
    ApolloRedditTokenClientAndroidApp,
    // Reddit's website, desktop and mobile alike (0R-WAMhuoo-MyQ, the client
    // token_v2 is issued to).
    // gql-fed.reddit.com answers the Android app's token with Reddit's HTML
    // block page (HTTP 403), so Houston uses this one. So does oauth.reddit.com
    // for everything tried but post search (flair, widgets, modmail, the
    // moderator lists, submit, the media lease), so the API-Key-Free OAuth
    // bearer (ApolloWebJSONKeylessOAuthBearer) is this one too.
    ApolloRedditTokenClientWeb,
};

// The cached token, else a new one. Blocks for up to `timeout` seconds, plus
// the wait for a mint of the same account and client already in progress, so
// call it from a background queue only. nil when the account has no web
// session, the mint fails or times out, or one failed in the last 60 s.
NSString *_Nullable ApolloRedditToken(NSString *username, ApolloRedditTokenClient client, NSTimeInterval timeout);

// The cached token, if it has 5 minutes left. Never touches the network.
NSString *_Nullable ApolloRedditCachedToken(NSString *username, ApolloRedditTokenClient client);

// Whether a mint for this account and client failed in the last 60 s.
BOOL ApolloRedditTokenFailedRecently(NSString *username, ApolloRedditTokenClient client);

// A request sent with `bearer` was refused (401/403). Drops the token only if
// it's still the cached one, so a token another request has minted since
// stays. With `backOff`, also counts as a failed mint, for when the refusal
// means the session itself is dead. Returns whether a token was dropped.
BOOL ApolloRedditTokenRejected(NSString *username, ApolloRedditTokenClient client, NSString *_Nullable bearer, BOOL backOff);

// A request with this account's token succeeded: forget a remembered failure.
void ApolloRedditTokenConfirmed(NSString *username, ApolloRedditTokenClient client);

// "android-app" or "web", for logs.
NSString *ApolloRedditTokenClientName(ApolloRedditTokenClient client);

// A JWT's claims (token_v2 and minted tokens are three-part JWTs), or nil.
NSDictionary *_Nullable ApolloRedditJWTClaims(NSString *_Nullable jwt);

// A JWT's `exp` as a Unix time, or 0 when it can't be read (treat as expired).
NSTimeInterval ApolloRedditJWTExpiry(NSString *_Nullable jwt);

#ifdef __cplusplus
}
#endif

NS_ASSUME_NONNULL_END
