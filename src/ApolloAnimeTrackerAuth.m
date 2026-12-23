#import "ApolloAnimeTrackerAuth.h"

#import <AuthenticationServices/AuthenticationServices.h>
#import <Security/Security.h>
#import <UIKit/UIKit.h>

#import "ApolloCommon.h"
#import "UserDefaultConstants.h"

// The scheme both redirects come back on. Nothing has to register it: the
// system sign-in session watches for it itself.
static NSString *const kAnimeAuthCallbackScheme = @"apolloreborn";
static NSString *const kAniListRedirectURI = @"apolloreborn://anilist";
static NSString *const kMyAnimeListRedirectURI = @"apolloreborn://myanimelist";

static NSString *const kAniListAuthorizeURL = @"https://anilist.co/api/v2/oauth/authorize";
static NSString *const kAniListGraphQLURL = @"https://graphql.anilist.co";
static NSString *const kMyAnimeListAuthorizeURL = @"https://myanimelist.net/v1/oauth2/authorize";
static NSString *const kMyAnimeListTokenURL = @"https://myanimelist.net/v1/oauth2/token";
static NSString *const kMyAnimeListProfileURL = @"https://api.myanimelist.net/v2/users/@me";
static NSString *const kKitsuTokenURL = @"https://kitsu.io/api/oauth/token";
// filter[self]=true: the account the token belongs to.
static NSString *const kKitsuProfileURL = @"https://kitsu.io/api/edge/users?filter%5Bself%5D=true&fields%5Busers%5D=name,slug";

// The project's own API clients, so signing in is one tap on Sign In. Neither
// flow uses a secret. AniList's id is public by design (it rides in every
// sign-in URL) and lives here. MyAnimeList asks that a Client ID isn't
// published, so the project's is kept out of the repo and comes in at build
// time: APOLLO_MAL_CLIENT_ID in the build's environment (see the Makefile). A
// build without it has no MyAnimeList client, and the user pastes their own in
// Settings.
#define APOLLO_ANIME_STRINGIFY_(x) #x
#define APOLLO_ANIME_STRINGIFY(x) APOLLO_ANIME_STRINGIFY_(x)

static NSString *ApolloAnimeTrackerBuiltInClientID(ApolloAnimeTrackerService service) {
    switch (service) {
        case ApolloAnimeTrackerServiceAniList:
            return @"60668";   // "Apollo Reborn" on anilist.co
        case ApolloAnimeTrackerServiceMyAnimeList:
#ifdef APOLLO_MAL_CLIENT_ID
            return @APOLLO_ANIME_STRINGIFY(APOLLO_MAL_CLIENT_ID);
#else
            break;
#endif
        case ApolloAnimeTrackerServiceKitsu:
            break;
    }
    return nil;
}

BOOL ApolloAnimeTrackerOwnsAuthURL(NSURL *url) {
    if (![url isKindOfClass:[NSURL class]]) return NO;
    NSString *string = url.absoluteString;
    return [string hasPrefix:kAniListAuthorizeURL] || [string hasPrefix:kMyAnimeListAuthorizeURL];
}

#pragma mark - Storage

static NSUserDefaults *Defaults(void) { return [NSUserDefaults standardUserDefaults]; }

static NSString *ApolloAnimeAuthTrimmed(NSString *string) {
    if (![string isKindOfClass:[NSString class]]) return nil;
    NSString *trimmed = [string stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    return trimmed.length ? trimmed : nil;
}

static NSString *ApolloAnimeAuthKey(ApolloAnimeTrackerService service, NSString *aniList, NSString *myAnimeList,
                                    NSString *kitsu) {
    switch (service) {
        case ApolloAnimeTrackerServiceMyAnimeList: return myAnimeList;
        case ApolloAnimeTrackerServiceKitsu:       return kitsu;
        case ApolloAnimeTrackerServiceAniList:     break;
    }
    return aniList;
}

static NSString *ApolloAnimeAuthAccessKey(ApolloAnimeTrackerService service) {
    return ApolloAnimeAuthKey(service, UDKeyAniListAccessToken, UDKeyMyAnimeListAccessToken, UDKeyKitsuAccessToken);
}

static NSString *ApolloAnimeAuthNameKey(ApolloAnimeTrackerService service) {
    return ApolloAnimeAuthKey(service, UDKeyAniListUserName, UDKeyMyAnimeListUserName, UDKeyKitsuUserName);
}

// nil for Kitsu: it has no API clients.
static NSString *ApolloAnimeAuthClientIDKey(ApolloAnimeTrackerService service) {
    return ApolloAnimeAuthKey(service, UDKeyAniListClientID, UDKeyMyAnimeListClientID, nil);
}

#pragma mark - Requests

static NSURLSession *ApolloAnimeAuthSession(void) {
    static NSURLSession *session;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSURLSessionConfiguration *configuration = [NSURLSessionConfiguration ephemeralSessionConfiguration];
        configuration.timeoutIntervalForRequest = 20;
        configuration.HTTPCookieStorage = nil;
        configuration.HTTPShouldSetCookies = NO;
        configuration.URLCache = nil;
        session = [NSURLSession sessionWithConfiguration:configuration];
    });
    return session;
}

static void ApolloAnimeAuthSend(NSURLRequest *request, void (^completion)(NSDictionary *_Nullable json, NSInteger status)) {
    [[ApolloAnimeAuthSession() dataTaskWithRequest:request
                                 completionHandler:^(NSData *data, NSURLResponse *response, __unused NSError *error) {
        NSInteger status = [response isKindOfClass:[NSHTTPURLResponse class]] ? ((NSHTTPURLResponse *)response).statusCode : 0;
        id json = (data.length > 0 && data.length < 512 * 1024) ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
        completion([json isKindOfClass:[NSDictionary class]] ? json : nil, status);
    }] resume];
}

static NSData *ApolloAnimeAuthFormBody(NSDictionary<NSString *, NSString *> *fields) {
    NSMutableCharacterSet *allowed = [NSMutableCharacterSet alphanumericCharacterSet];
    [allowed addCharactersInString:@"-._~"];
    NSMutableArray<NSString *> *pairs = [NSMutableArray array];
    for (NSString *name in fields) {
        [pairs addObject:[NSString stringWithFormat:@"%@=%@", name,
                          [fields[name] stringByAddingPercentEncodingWithAllowedCharacters:allowed] ?: @""]];
    }
    return [[pairs componentsJoinedByString:@"&"] dataUsingEncoding:NSUTF8StringEncoding];
}

// URL-safe random text for the PKCE verifier and the state value.
static NSString *ApolloAnimeAuthRandomString(NSUInteger length) {
    static const char alphabet[] = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~";
    NSMutableData *bytes = [NSMutableData dataWithLength:length];
    if (SecRandomCopyBytes(kSecRandomDefault, length, bytes.mutableBytes) != errSecSuccess) {
        arc4random_buf(bytes.mutableBytes, length);
    }
    NSMutableString *out = [NSMutableString stringWithCapacity:length];
    const uint8_t *raw = bytes.bytes;
    for (NSUInteger i = 0; i < length; i++) [out appendFormat:@"%c", alphabet[raw[i] % (sizeof(alphabet) - 1)]];
    return out;
}

// name=value pairs of a query or fragment.
static NSDictionary<NSString *, NSString *> *ApolloAnimeAuthParameters(NSString *encoded) {
    NSMutableDictionary<NSString *, NSString *> *out = [NSMutableDictionary dictionary];
    for (NSString *pair in [encoded componentsSeparatedByString:@"&"]) {
        NSRange equals = [pair rangeOfString:@"="];
        if (equals.location == NSNotFound) continue;
        NSString *name = [pair substringToIndex:equals.location];
        NSString *value = [[pair substringFromIndex:equals.location + 1] stringByRemovingPercentEncoding];
        if (name.length && value) out[name] = value;
    }
    return out;
}

#pragma mark - Presentation anchor

@interface ApolloAnimeAuthAnchor : NSObject <ASWebAuthenticationPresentationContextProviding>
@property (nonatomic, weak) UIWindow *window;
@end

@implementation ApolloAnimeAuthAnchor
- (ASPresentationAnchor)presentationAnchorForWebAuthenticationSession:(ASWebAuthenticationSession *)session {
    return self.window ?: ApolloKeyWindow() ?: ApolloAllWindows().firstObject;
}
@end

// The session in flight and its anchor: nothing else keeps them alive. The
// ticket says whose they are, so a sign-in that ends late (its token exchange
// outliving a second sign-in's start) lets go of nothing but its own.
static ASWebAuthenticationSession *sAnimeAuthSession;
static ApolloAnimeAuthAnchor *sAnimeAuthAnchor;
static id sAnimeAuthTicket;

@implementation ApolloAnimeTrackerAuth

+ (NSString *)redirectURIForService:(ApolloAnimeTrackerService)service {
    return service == ApolloAnimeTrackerServiceMyAnimeList ? kMyAnimeListRedirectURI : kAniListRedirectURI;
}

+ (NSURL *)developerPageURLForService:(ApolloAnimeTrackerService)service {
    return [NSURL URLWithString:service == ApolloAnimeTrackerServiceMyAnimeList ? @"https://myanimelist.net/apiconfig"
                                                                                : @"https://anilist.co/settings/developer"];
}

+ (BOOL)needsClientIDForService:(ApolloAnimeTrackerService)service {
    // Kitsu has no API clients, and a tracker the build carries a client for
    // asks the user for nothing.
    return service != ApolloAnimeTrackerServiceKitsu && ApolloAnimeTrackerBuiltInClientID(service) == nil;
}

+ (BOOL)canStartSignInForService:(ApolloAnimeTrackerService)service {
    return service == ApolloAnimeTrackerServiceKitsu || [self clientIDForService:service] != nil;
}

+ (NSString *)savedClientIDForService:(ApolloAnimeTrackerService)service {
    NSString *key = ApolloAnimeAuthClientIDKey(service);
    return key ? ApolloAnimeAuthTrimmed([Defaults() stringForKey:key]) : nil;
}

+ (NSString *)clientIDForService:(ApolloAnimeTrackerService)service {
    if (service == ApolloAnimeTrackerServiceKitsu) return nil;
    // The build's own client wins: with one, Settings has no row to change a pasted id.
    return ApolloAnimeTrackerBuiltInClientID(service) ?: [self savedClientIDForService:service];
}

+ (void)saveClientID:(NSString *)clientID forService:(ApolloAnimeTrackerService)service {
    NSString *key = ApolloAnimeAuthClientIDKey(service);
    if (!key) return;
    NSString *cleaned = ApolloAnimeAuthTrimmed(clientID);
    NSString *previous = [self clientIDForService:service];
    if (cleaned) [Defaults() setObject:cleaned forKey:key];
    else [Defaults() removeObjectForKey:key];
    NSString *current = [self clientIDForService:service];
    if ((previous || current) && ![previous isEqualToString:current ?: @""]) [self signOutOfService:service];
}

+ (NSString *)accessTokenForService:(ApolloAnimeTrackerService)service {
    NSString *token = ApolloAnimeAuthTrimmed([Defaults() stringForKey:ApolloAnimeAuthAccessKey(service)]);
    if (!token) return nil;
    if (service == ApolloAnimeTrackerServiceAniList) {
        // Nothing renews an AniList token: past its date it is no sign-in.
        NSTimeInterval expiry = [Defaults() doubleForKey:UDKeyAniListTokenExpiry];
        if (expiry > 0 && expiry <= [NSDate date].timeIntervalSince1970) return nil;
    }
    return token;
}

+ (BOOL)isSignedInToService:(ApolloAnimeTrackerService)service {
    if (service != ApolloAnimeTrackerServiceAniList) {
        // A stale access token is still a sign-in while there is a refresh token.
        NSString *refreshKey = service == ApolloAnimeTrackerServiceKitsu ? UDKeyKitsuRefreshToken : UDKeyMyAnimeListRefreshToken;
        return ApolloAnimeAuthTrimmed([Defaults() stringForKey:refreshKey]) != nil ||
               [self accessTokenForService:service] != nil;
    }
    return [self accessTokenForService:service] != nil;
}

+ (NSString *)accountNameForService:(ApolloAnimeTrackerService)service {
    return ApolloAnimeAuthTrimmed([Defaults() stringForKey:ApolloAnimeAuthNameKey(service)]);
}

+ (NSString *)kitsuUserID {
    return ApolloAnimeAuthTrimmed([Defaults() stringForKey:UDKeyKitsuUserID]);
}

+ (void)signOutOfService:(ApolloAnimeTrackerService)service {
    NSArray<NSString *> *keys;
    switch (service) {
        case ApolloAnimeTrackerServiceMyAnimeList:
            keys = @[UDKeyMyAnimeListAccessToken, UDKeyMyAnimeListRefreshToken, UDKeyMyAnimeListTokenExpiry, UDKeyMyAnimeListUserName];
            break;
        case ApolloAnimeTrackerServiceKitsu:
            keys = @[UDKeyKitsuAccessToken, UDKeyKitsuRefreshToken, UDKeyKitsuTokenExpiry, UDKeyKitsuUserName, UDKeyKitsuUserID];
            break;
        case ApolloAnimeTrackerServiceAniList:
            keys = @[UDKeyAniListAccessToken, UDKeyAniListTokenExpiry, UDKeyAniListUserName];
            break;
    }
    for (NSString *key in keys) [Defaults() removeObjectForKey:key];
    // Remembered lookups say what was on this account's list.
    [ApolloAnimeTrackerClient forgetCachedLookups];
    ApolloLog(@"[AnimeTracker] signed out of %@", ApolloAnimeTrackerServiceName(service));
}

#pragma mark - Renewable tokens (MyAnimeList, Kitsu)

// Stores a token response; NO when it carries no access token.
+ (BOOL)storeTokens:(NSDictionary *)json forService:(ApolloAnimeTrackerService)service {
    BOOL kitsu = service == ApolloAnimeTrackerServiceKitsu;
    NSString *access = ApolloAnimeAuthTrimmed(json[@"access_token"]);
    if (!access) return NO;
    [Defaults() setObject:access forKey:ApolloAnimeAuthAccessKey(service)];
    NSString *refresh = ApolloAnimeAuthTrimmed(json[@"refresh_token"]);
    if (refresh) [Defaults() setObject:refresh forKey:kitsu ? UDKeyKitsuRefreshToken : UDKeyMyAnimeListRefreshToken];
    NSTimeInterval lifetime = [json[@"expires_in"] isKindOfClass:[NSNumber class]] ? [json[@"expires_in"] doubleValue] : 3600;
    [Defaults() setDouble:[NSDate date].timeIntervalSince1970 + lifetime
                   forKey:kitsu ? UDKeyKitsuTokenExpiry : UDKeyMyAnimeListTokenExpiry];
    return YES;
}

// Callers waiting on a tracker's renewal in flight, by service. Guarded by
// @synchronized(self): the callers come from the main thread and from request
// completions.
static NSMutableDictionary<NSNumber *, NSMutableArray *> *sRenewalWaiters;

+ (void)validTokenForService:(ApolloAnimeTrackerService)service
                  completion:(void (^)(NSString *_Nullable, BOOL))completion {
    if (service == ApolloAnimeTrackerServiceAniList) {
        completion([self accessTokenForService:service], NO);
        return;
    }
    BOOL kitsu = service == ApolloAnimeTrackerServiceKitsu;
    NSString *name = ApolloAnimeTrackerServiceName(service);
    NSString *access = ApolloAnimeAuthTrimmed([Defaults() stringForKey:ApolloAnimeAuthAccessKey(service)]);
    NSTimeInterval expiry = [Defaults() doubleForKey:kitsu ? UDKeyKitsuTokenExpiry : UDKeyMyAnimeListTokenExpiry];
    // Good for at least another minute: use it as it is.
    if (access && expiry - [NSDate date].timeIntervalSince1970 > 60) {
        completion(access, NO);
        return;
    }
    NSString *refresh = ApolloAnimeAuthTrimmed([Defaults() stringForKey:kitsu ? UDKeyKitsuRefreshToken
                                                                              : UDKeyMyAnimeListRefreshToken]);
    NSString *clientID = [self clientIDForService:service];
    if (!refresh || (!kitsu && !clientID)) {
        completion(nil, NO);
        return;
    }
    // One renewal at a time per tracker. A second caller (another card's list
    // read, a save) waits for this one's answer instead of spending the same
    // refresh token again: a tracker that hands out a new refresh token with
    // each renewal refuses the second, and that refusal must not sign out the
    // sign-in the first has just renewed.
    NSNumber *waitKey = @(service);
    BOOL renewing;
    @synchronized (self) {
        if (!sRenewalWaiters) sRenewalWaiters = [NSMutableDictionary dictionary];
        NSMutableArray *waiters = sRenewalWaiters[waitKey];
        renewing = waiters != nil;
        if (!waiters) sRenewalWaiters[waitKey] = waiters = [NSMutableArray array];
        [waiters addObject:[completion copy]];
    }
    if (renewing) return;
    completion = ^(NSString *token, BOOL unreachable) {
        NSArray *waiters;
        @synchronized (self) {
            waiters = [sRenewalWaiters[waitKey] copy];
            [sRenewalWaiters removeObjectForKey:waitKey];
        }
        for (void (^waiter)(NSString *, BOOL) in waiters) waiter(token, unreachable);
    };

    NSMutableDictionary<NSString *, NSString *> *fields = [NSMutableDictionary dictionary];
    fields[@"grant_type"] = @"refresh_token";
    fields[@"refresh_token"] = refresh;
    if (clientID) fields[@"client_id"] = clientID;
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:kitsu ? kKitsuTokenURL
                                                                                                  : kMyAnimeListTokenURL]];
    request.HTTPMethod = @"POST";
    [request setValue:@"application/x-www-form-urlencoded" forHTTPHeaderField:@"Content-Type"];
    request.HTTPBody = ApolloAnimeAuthFormBody(fields);
    ApolloAnimeAuthSend(request, ^(NSDictionary *json, NSInteger status) {
        // The user signed out, or in again, while this was in flight: the answer
        // is about a sign-in that is gone.
        NSString *stored = ApolloAnimeAuthTrimmed([Defaults() stringForKey:kitsu ? UDKeyKitsuRefreshToken
                                                                                 : UDKeyMyAnimeListRefreshToken]);
        if (![stored isEqualToString:refresh]) {
            ApolloLog(@"[AnimeTracker] %@ sign-in changed during its renewal; keeping what is there now", name);
            completion(stored ? ApolloAnimeAuthTrimmed([Defaults() stringForKey:ApolloAnimeAuthAccessKey(service)]) : nil, NO);
            return;
        }
        if ([self storeTokens:json forService:service]) {
            ApolloLog(@"[AnimeTracker] %@ sign-in renewed", name);
            completion(ApolloAnimeAuthTrimmed([Defaults() stringForKey:ApolloAnimeAuthAccessKey(service)]), NO);
            return;
        }
        // 400/401: the refresh token is spent or revoked. Anything else (no
        // network, a server error) leaves the sign-in for the next try.
        BOOL refused = status == 400 || status == 401;
        if (refused) {
            ApolloLog(@"[AnimeTracker] %@ refused the refresh (HTTP %ld); signing out", name, (long)status);
            [self signOutOfService:service];
        }
        completion(nil, !refused);
    });
}

+ (void)noteRefusedToken:(NSString *)token forService:(ApolloAnimeTrackerService)service {
    // A newer one may have been stored since that request went out.
    if (![ApolloAnimeAuthTrimmed([Defaults() stringForKey:ApolloAnimeAuthAccessKey(service)]) isEqualToString:token]) return;
    NSString *refreshKey = service == ApolloAnimeTrackerServiceKitsu ? UDKeyKitsuRefreshToken
                         : service == ApolloAnimeTrackerServiceMyAnimeList ? UDKeyMyAnimeListRefreshToken : nil;
    if (!refreshKey || !ApolloAnimeAuthTrimmed([Defaults() stringForKey:refreshKey])) {
        ApolloLog(@"[AnimeTracker] %@ refused the saved sign-in; signing out", ApolloAnimeTrackerServiceName(service));
        [self signOutOfService:service];
        return;
    }
    [Defaults() removeObjectForKey:service == ApolloAnimeTrackerServiceKitsu ? UDKeyKitsuTokenExpiry : UDKeyMyAnimeListTokenExpiry];
}

#pragma mark - Sign-in

+ (void)fetchAccountNameForService:(ApolloAnimeTrackerService)service token:(NSString *)token completion:(dispatch_block_t)completion {
    NSMutableURLRequest *request;
    if (service == ApolloAnimeTrackerServiceKitsu) {
        request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:kKitsuProfileURL]];
    } else if (service == ApolloAnimeTrackerServiceMyAnimeList) {
        request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:kMyAnimeListProfileURL]];
    } else {
        request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:kAniListGraphQLURL]];
        request.HTTPMethod = @"POST";
        [request setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
        request.HTTPBody = [NSJSONSerialization dataWithJSONObject:@{@"query": @"{Viewer{name}}"} options:0 error:nil];
    }
    [request setValue:service == ApolloAnimeTrackerServiceKitsu ? @"application/vnd.api+json" : @"application/json"
   forHTTPHeaderField:@"Accept"];
    [request setValue:[@"Bearer " stringByAppendingString:token] forHTTPHeaderField:@"Authorization"];
    ApolloAnimeAuthSend(request, ^(NSDictionary *json, __unused NSInteger status) {
        NSString *name = nil;
        if (service == ApolloAnimeTrackerServiceKitsu) {
            // The account's id too: Kitsu's library calls are addressed by it.
            NSDictionary *user = [json[@"data"] isKindOfClass:[NSArray class]] ? [json[@"data"] firstObject] : nil;
            if (![user isKindOfClass:[NSDictionary class]]) user = nil;
            NSDictionary *attributes = [user[@"attributes"] isKindOfClass:[NSDictionary class]] ? user[@"attributes"] : nil;
            name = ApolloAnimeAuthTrimmed(attributes[@"name"]) ?: ApolloAnimeAuthTrimmed(attributes[@"slug"]);
            id identifier = user[@"id"];
            if ([identifier isKindOfClass:[NSNumber class]]) identifier = [identifier stringValue];
            NSString *userID = ApolloAnimeAuthTrimmed(identifier);
            if (userID && userID.integerValue > 0) [Defaults() setObject:userID forKey:UDKeyKitsuUserID];
        } else if (service == ApolloAnimeTrackerServiceMyAnimeList) {
            name = ApolloAnimeAuthTrimmed(json[@"name"]);
        } else {
            NSDictionary *data = [json[@"data"] isKindOfClass:[NSDictionary class]] ? json[@"data"] : nil;
            NSDictionary *viewer = [data[@"Viewer"] isKindOfClass:[NSDictionary class]] ? data[@"Viewer"] : nil;
            name = ApolloAnimeAuthTrimmed(viewer[@"name"]);
        }
        // The name is only for the Settings row; a sign-in without one still works.
        if (name) [Defaults() setObject:name forKey:ApolloAnimeAuthNameKey(service)];
        dispatch_async(dispatch_get_main_queue(), completion);
    });
}

+ (void)signInToService:(ApolloAnimeTrackerService)service
     fromViewController:(UIViewController *)presenter
             completion:(void (^)(BOOL, NSString *_Nullable))completion {
    if (service == ApolloAnimeTrackerServiceKitsu) {
        [self askForKitsuSignInFromViewController:presenter completion:completion];
        return;
    }
    NSString *serviceName = ApolloAnimeTrackerServiceName(service);
    NSString *clientID = [self clientIDForService:service];
    if (!clientID) {
        completion(NO, [NSString stringWithFormat:@"Add your %@ Client ID first.", serviceName]);
        return;
    }
    BOOL mal = service == ApolloAnimeTrackerServiceMyAnimeList;
    NSString *verifier = ApolloAnimeAuthRandomString(64);
    NSString *state = ApolloAnimeAuthRandomString(24);
    NSURLComponents *components = [NSURLComponents componentsWithString:mal ? kMyAnimeListAuthorizeURL : kAniListAuthorizeURL];
    if (mal) {
        components.queryItems = @[
            [NSURLQueryItem queryItemWithName:@"response_type" value:@"code"],
            [NSURLQueryItem queryItemWithName:@"client_id" value:clientID],
            [NSURLQueryItem queryItemWithName:@"state" value:state],
            [NSURLQueryItem queryItemWithName:@"redirect_uri" value:kMyAnimeListRedirectURI],
            [NSURLQueryItem queryItemWithName:@"code_challenge" value:verifier],
            [NSURLQueryItem queryItemWithName:@"code_challenge_method" value:@"plain"],
        ];
    } else {
        components.queryItems = @[
            [NSURLQueryItem queryItemWithName:@"client_id" value:clientID],
            [NSURLQueryItem queryItemWithName:@"response_type" value:@"token"],
        ];
    }
    NSURL *authorizeURL = components.URL;
    if (!authorizeURL) {
        completion(NO, [NSString stringWithFormat:@"That %@ Client ID doesn’t look right.", serviceName]);
        return;
    }

    NSObject *ticket = [NSObject new];
    void (^finish)(BOOL, NSString *) = ^(BOOL signedIn, NSString *message) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (sAnimeAuthTicket == ticket) {
                sAnimeAuthSession = nil;
                sAnimeAuthAnchor = nil;
                sAnimeAuthTicket = nil;
            }
            // Lookups remembered while signed out say nothing of this account's list.
            if (signedIn) [ApolloAnimeTrackerClient forgetCachedLookups];
            completion(signedIn, message);
        });
    };
    // With the build's own client there is no id of the user's to check.
    NSString *refused = [self needsClientIDForService:service]
        ? [NSString stringWithFormat:@"%@ didn’t sign you in. Check the Client ID and its redirect URL.", serviceName]
        : [NSString stringWithFormat:@"%@ didn’t sign you in. Try again.", serviceName];

    ASWebAuthenticationSession *session =
        [[ASWebAuthenticationSession alloc] initWithURL:authorizeURL
                                      callbackURLScheme:kAnimeAuthCallbackScheme
                                      completionHandler:^(NSURL *callbackURL, NSError *error) {
        if (!callbackURL) {
            BOOL closed = [error.domain isEqualToString:ASWebAuthenticationSessionErrorDomain] &&
                          error.code == ASWebAuthenticationSessionErrorCodeCanceledLogin;
            ApolloLog(@"[AnimeTracker] %@ sign-in ended without a redirect (%@ %ld)", serviceName, error.domain, (long)error.code);
            finish(NO, closed ? nil : [NSString stringWithFormat:@"Couldn’t open %@’s sign-in page.", serviceName]);
            return;
        }
        NSURLComponents *callback = [NSURLComponents componentsWithURL:callbackURL resolvingAgainstBaseURL:NO];
        if (!mal) {
            // Implicit grant: the token rides the fragment.
            NSDictionary<NSString *, NSString *> *values = ApolloAnimeAuthParameters(callback.percentEncodedFragment ?: @"");
            NSString *token = ApolloAnimeAuthTrimmed(values[@"access_token"]);
            if (!token) {
                ApolloLog(@"[AnimeTracker] AniList redirect carried no token");
                finish(NO, refused);
                return;
            }
            NSTimeInterval lifetime = values[@"expires_in"].doubleValue;
            if (lifetime <= 0) lifetime = 365.0 * 24 * 3600;
            [Defaults() setObject:token forKey:UDKeyAniListAccessToken];
            [Defaults() setDouble:[NSDate date].timeIntervalSince1970 + lifetime forKey:UDKeyAniListTokenExpiry];
            ApolloLog(@"[AnimeTracker] signed in to AniList");
            [self fetchAccountNameForService:service token:token completion:^{ finish(YES, nil); }];
            return;
        }
        // Authorization code + PKCE: trade the code for tokens.
        NSDictionary<NSString *, NSString *> *values = ApolloAnimeAuthParameters(callback.percentEncodedQuery ?: @"");
        NSString *code = ApolloAnimeAuthTrimmed(values[@"code"]);
        if (!code || ![values[@"state"] isEqualToString:state]) {
            ApolloLog(@"[AnimeTracker] MyAnimeList redirect carried no code, or another sign-in's state");
            finish(NO, refused);
            return;
        }
        NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:kMyAnimeListTokenURL]];
        request.HTTPMethod = @"POST";
        [request setValue:@"application/x-www-form-urlencoded" forHTTPHeaderField:@"Content-Type"];
        request.HTTPBody = ApolloAnimeAuthFormBody(@{@"client_id": clientID, @"grant_type": @"authorization_code",
                                                     @"code": code, @"code_verifier": verifier,
                                                     @"redirect_uri": kMyAnimeListRedirectURI});
        ApolloAnimeAuthSend(request, ^(NSDictionary *json, NSInteger status) {
            if (![self storeTokens:json forService:service]) {
                ApolloLog(@"[AnimeTracker] MyAnimeList token exchange failed (HTTP %ld)", (long)status);
                finish(NO, refused);
                return;
            }
            ApolloLog(@"[AnimeTracker] signed in to MyAnimeList");
            NSString *token = ApolloAnimeAuthTrimmed([Defaults() stringForKey:UDKeyMyAnimeListAccessToken]);
            [self fetchAccountNameForService:service token:token completion:^{ finish(YES, nil); }];
        });
    }];
    ApolloAnimeAuthAnchor *anchor = [ApolloAnimeAuthAnchor new];
    anchor.window = presenter.viewIfLoaded.window;
    session.presentationContextProvider = anchor;
    // Safari's own cookies: someone already signed in there only has to approve.
    session.prefersEphemeralWebBrowserSession = NO;
    [sAnimeAuthSession cancel];
    sAnimeAuthSession = session;
    sAnimeAuthAnchor = anchor;
    sAnimeAuthTicket = ticket;
    ApolloLog(@"[AnimeTracker] opening the %@ sign-in page", serviceName);
    if (![session start]) {
        finish(NO, [NSString stringWithFormat:@"Couldn’t open %@’s sign-in page.", serviceName]);
    }
}

#pragma mark - Kitsu sign-in

// Kitsu offers apps one way in: the account's email (or profile name) and
// password, traded at its token endpoint for a token. They are typed into this
// alert, sent there once, and kept nowhere.
+ (void)askForKitsuSignInFromViewController:(UIViewController *)presenter
                                 completion:(void (^)(BOOL, NSString *_Nullable))completion {
    UIAlertController *alert =
        [UIAlertController alertControllerWithTitle:@"Sign In to Kitsu"
                                            message:@"Your email and password go straight to Kitsu and aren’t saved."
                                     preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
        field.placeholder = @"Email or profile name";
        field.keyboardType = UIKeyboardTypeEmailAddress;
        field.textContentType = UITextContentTypeUsername;
        field.autocorrectionType = UITextAutocorrectionTypeNo;
        field.autocapitalizationType = UITextAutocapitalizationTypeNone;
        field.clearButtonMode = UITextFieldViewModeWhileEditing;
    }];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
        field.placeholder = @"Password";
        field.secureTextEntry = YES;
        field.textContentType = UITextContentTypePassword;
    }];
    __weak UIAlertController *weakAlert = alert;
    [alert addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel
                                            handler:^(__unused UIAlertAction *action) { completion(NO, nil); }]];
    UIAlertAction *signIn = [UIAlertAction actionWithTitle:@"Sign In" style:UIAlertActionStyleDefault
                                                   handler:^(__unused UIAlertAction *action) {
        NSString *account = ApolloAnimeAuthTrimmed(weakAlert.textFields.firstObject.text);
        // A password is taken as typed: spaces at its ends can be part of it.
        NSString *password = weakAlert.textFields.lastObject.text;
        if (!account || password.length == 0) {
            completion(NO, @"Enter your Kitsu email and password.");
            return;
        }
        [self signInToKitsuWithAccount:account password:password completion:completion];
    }];
    [alert addAction:signIn];
    alert.preferredAction = signIn;
    UIViewController *host = presenter;
    while (host.presentedViewController && !host.presentedViewController.isBeingDismissed) host = host.presentedViewController;
    if (!host.viewIfLoaded.window) {
        completion(NO, nil);
        return;
    }
    [host presentViewController:alert animated:YES completion:nil];
}

+ (void)signInToKitsuWithAccount:(NSString *)account
                        password:(NSString *)password
                      completion:(void (^)(BOOL, NSString *_Nullable))completion {
    void (^finish)(BOOL, NSString *) = ^(BOOL signedIn, NSString *message) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (signedIn) [ApolloAnimeTrackerClient forgetCachedLookups];
            completion(signedIn, message);
        });
    };
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:kKitsuTokenURL]];
    request.HTTPMethod = @"POST";
    [request setValue:@"application/x-www-form-urlencoded" forHTTPHeaderField:@"Content-Type"];
    [request setValue:@"application/json" forHTTPHeaderField:@"Accept"];
    // The form encoder escapes everything but letters, digits and -._~, which
    // is what Kitsu asks of the password field.
    request.HTTPBody = ApolloAnimeAuthFormBody(@{@"grant_type": @"password", @"username": account, @"password": password});
    ApolloAnimeAuthSend(request, ^(NSDictionary *json, NSInteger status) {
        ApolloAnimeTrackerService service = ApolloAnimeTrackerServiceKitsu;
        if (![self storeTokens:json forService:service]) {
            // Neither what was typed nor Kitsu's reply is logged: only that it failed.
            ApolloLog(@"[AnimeTracker] Kitsu sign-in failed (HTTP %ld)", (long)status);
            BOOL refused = status == 400 || status == 401;
            finish(NO, refused ? @"Kitsu didn’t accept that email or password."
                               : @"Couldn’t reach Kitsu. Check your connection.");
            return;
        }
        NSString *token = ApolloAnimeAuthTrimmed([Defaults() stringForKey:UDKeyKitsuAccessToken]);
        [self fetchAccountNameForService:service token:token completion:^{
            if (![self kitsuUserID]) {
                // Its library can't be addressed without the account's id.
                ApolloLog(@"[AnimeTracker] Kitsu signed in but gave no account id");
                [self signOutOfService:service];
                finish(NO, @"Couldn’t read your Kitsu account. Try again.");
                return;
            }
            ApolloLog(@"[AnimeTracker] signed in to Kitsu");
            finish(YES, nil);
        }];
    });
}

@end
