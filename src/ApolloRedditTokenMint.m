#import "ApolloRedditTokenMint.h"

#import "ApolloCommon.h"
#import "ApolloWebJSON.h"
#import "ApolloWebSessionStore.h"
#import "Defaults.h"

// A token with less than this left counts as expired, so it can't run out
// partway through a request.
static const NSTimeInterval kTokenExpiryMargin = 300;
// How long a failed mint is remembered. A dead web session fails every mint,
// and each attempt costs a full round trip while the caller waits.
static const NSTimeInterval kMintFailureCooldown = 60;

static NSString *ApolloRedditTokenClientID(ApolloRedditTokenClient client) {
    switch (client) {
        case ApolloRedditTokenClientAndroidApp: return @"ohXpoqrZYub1kg";
        case ApolloRedditTokenClientWeb: return @"0R-WAMhuoo-MyQ";
    }
    return @"ohXpoqrZYub1kg";
}

NSString *ApolloRedditTokenClientName(ApolloRedditTokenClient client) {
    switch (client) {
        case ApolloRedditTokenClientAndroidApp: return @"android-app";
        case ApolloRedditTokenClientWeb: return @"web";
    }
    return @"?";
}

NSDictionary *ApolloRedditJWTClaims(NSString *jwt) {
    NSArray<NSString *> *parts = [jwt componentsSeparatedByString:@"."];
    if (parts.count < 2) return nil;
    NSString *payload = [[parts[1] stringByReplacingOccurrencesOfString:@"-" withString:@"+"]
                         stringByReplacingOccurrencesOfString:@"_" withString:@"/"];
    while (payload.length % 4 != 0) payload = [payload stringByAppendingString:@"="];
    NSData *data = [[NSData alloc] initWithBase64EncodedString:payload options:0];
    NSDictionary *claims = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
    return [claims isKindOfClass:[NSDictionary class]] ? claims : nil;
}

NSTimeInterval ApolloRedditJWTExpiry(NSString *jwt) {
    id exp = ApolloRedditJWTClaims(jwt)[@"exp"];
    return [exp respondsToSelector:@selector(doubleValue)] ? [exp doubleValue] : 0;
}

static BOOL ApolloRedditTokenStillUsable(NSString *token) {
    return token.length > 0 && ApolloRedditJWTExpiry(token) > [[NSDate date] timeIntervalSince1970] + kTokenExpiryMargin;
}

#pragma mark - State

// Keyed by "<client>:<lowercased username>". All three dictionaries are
// guarded by ApolloRedditTokenStateLock, which is never held across a network
// call; the per-key mint lock is.
static NSMutableDictionary<NSString *, NSString *> *sTokens;
static NSMutableDictionary<NSString *, NSNumber *> *sFailedAt;
static NSMutableDictionary<NSString *, NSObject *> *sMintLocks;

static NSObject *ApolloRedditTokenStateLock(void) {
    static NSObject *lock;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        lock = [NSObject new];
        sTokens = [NSMutableDictionary dictionary];
        sFailedAt = [NSMutableDictionary dictionary];
        sMintLocks = [NSMutableDictionary dictionary];
    });
    return lock;
}

static NSString *ApolloRedditTokenKey(NSString *username, ApolloRedditTokenClient client) {
    NSString *user = username.lowercaseString;
    if (user.length == 0) return nil;
    return [NSString stringWithFormat:@"%ld:%@", (long)client, user];
}

// One mint at a time per account and client. Different clients, or accounts,
// don't wait for each other.
static NSObject *ApolloRedditTokenMintLock(NSString *key) {
    @synchronized (ApolloRedditTokenStateLock()) {
        NSObject *lock = sMintLocks[key];
        if (!lock) sMintLocks[key] = lock = [NSObject new];
        return lock;
    }
}

static NSString *ApolloRedditCachedTokenForKey(NSString *key) {
    @synchronized (ApolloRedditTokenStateLock()) {
        NSString *token = sTokens[key];
        if (token && !ApolloRedditTokenStillUsable(token)) {
            [sTokens removeObjectForKey:key];
            token = nil;
        }
        return token;
    }
}

static BOOL ApolloRedditTokenFailedRecentlyForKey(NSString *key) {
    @synchronized (ApolloRedditTokenStateLock()) {
        NSTimeInterval failedAt = [sFailedAt[key] doubleValue];
        return failedAt > 0 && [[NSDate date] timeIntervalSince1970] - failedAt < kMintFailureCooldown;
    }
}

static void ApolloRedditTokenRecordFailure(NSString *key) {
    @synchronized (ApolloRedditTokenStateLock()) {
        sFailedAt[key] = @([[NSDate date] timeIntervalSince1970]);
    }
}

NSString *ApolloRedditCachedToken(NSString *username, ApolloRedditTokenClient client) {
    NSString *key = ApolloRedditTokenKey(username, client);
    return key ? ApolloRedditCachedTokenForKey(key) : nil;
}

BOOL ApolloRedditTokenFailedRecently(NSString *username, ApolloRedditTokenClient client) {
    NSString *key = ApolloRedditTokenKey(username, client);
    return key && ApolloRedditTokenFailedRecentlyForKey(key);
}

BOOL ApolloRedditTokenRejected(NSString *username, ApolloRedditTokenClient client, NSString *bearer, BOOL backOff) {
    NSString *key = ApolloRedditTokenKey(username, client);
    if (!key || bearer.length == 0) return NO;
    @synchronized (ApolloRedditTokenStateLock()) {
        if (![sTokens[key] isEqualToString:bearer]) return NO;
        [sTokens removeObjectForKey:key];
        if (backOff) sFailedAt[key] = @([[NSDate date] timeIntervalSince1970]);
    }
    ApolloLog(@"[Token] Dropped u/%@'s refused %@ token%@", username.lowercaseString,
              ApolloRedditTokenClientName(client), backOff ? @"; not minting another for 60 s" : @"");
    return YES;
}

void ApolloRedditTokenConfirmed(NSString *username, ApolloRedditTokenClient client) {
    NSString *key = ApolloRedditTokenKey(username, client);
    if (!key) return;
    @synchronized (ApolloRedditTokenStateLock()) {
        [sFailedAt removeObjectForKey:key];
    }
}

#pragma mark - Minting

static NSURLSession *ApolloRedditTokenSession(void) {
    static NSURLSession *session;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        // Ephemeral, so the only cookie sent is the one set on the request.
        NSURLSessionConfiguration *configuration = [NSURLSessionConfiguration ephemeralSessionConfiguration];
        NSOperationQueue *queue = [NSOperationQueue new];
        queue.name = @"app.apolloreborn.token-mint";
        session = [NSURLSession sessionWithConfiguration:configuration delegate:nil delegateQueue:queue];
    });
    return session;
}

NSString *ApolloRedditToken(NSString *username, ApolloRedditTokenClient client, NSTimeInterval timeout) {
    NSString *key = ApolloRedditTokenKey(username, client);
    if (!key) return nil;
    NSString *user = username.lowercaseString;
    NSString *clientName = ApolloRedditTokenClientName(client);

    NSString *cached = ApolloRedditCachedTokenForKey(key);
    if (cached) return cached;

    @synchronized (ApolloRedditTokenMintLock(key)) {
        // A request that waited here gets the token the one ahead of it minted.
        cached = ApolloRedditCachedTokenForKey(key);
        if (cached) return cached;
        if (ApolloRedditTokenFailedRecentlyForKey(key)) {
            ApolloLog(@"[Token] Not minting a %@ token for u/%@: one failed in the last 60 s", clientName, user);
            return nil;
        }
        // Either kind of stored session: the Chat poller mints for OAuth
        // accounts from the session it keeps for Reddit's web features.
        ApolloWebSessionEntry *session = ApolloWebSessionPollFor(username);
        if (session.cookieHeader.length == 0) return nil;

        // The probe marker keeps the tweak's request hooks off this request;
        // it never reaches the network.
        NSURL *url = ApolloWebJSONProbeURL([NSURL URLWithString:@"https://accounts.reddit.com/api/access_token"]);
        NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url];
        request.HTTPMethod = @"POST";
        NSString *basic = [[[ApolloRedditTokenClientID(client) stringByAppendingString:@":"] dataUsingEncoding:NSUTF8StringEncoding]
                           base64EncodedStringWithOptions:0];
        [request setValue:[@"Basic " stringByAppendingString:basic] forHTTPHeaderField:@"Authorization"];
        [request setValue:session.cookieHeader forHTTPHeaderField:@"Cookie"];
        [request setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
        [request setValue:@"application/json" forHTTPHeaderField:@"Accept"];
        [request setValue:defaultUserAgent forHTTPHeaderField:@"User-Agent"];
        request.HTTPBody = [@"{\"scopes\":[\"*\"]}" dataUsingEncoding:NSUTF8StringEncoding];
        request.HTTPShouldHandleCookies = NO;
        request.timeoutInterval = MAX(1, timeout);

        CFAbsoluteTime started = CFAbsoluteTimeGetCurrent();
        dispatch_semaphore_t done = dispatch_semaphore_create(0);
        __block NSData *body = nil;
        __block NSInteger status = 0;
        [[ApolloRedditTokenSession() dataTaskWithRequest:request
                                       completionHandler:^(NSData *data, NSURLResponse *response, __unused NSError *error) {
            body = data;
            if ([response isKindOfClass:[NSHTTPURLResponse class]]) status = ((NSHTTPURLResponse *)response).statusCode;
            dispatch_semaphore_signal(done);
        }] resume];
        if (dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, (int64_t)((MAX(1, timeout) + 1) * NSEC_PER_SEC))) != 0) {
            ApolloRedditTokenRecordFailure(key);
            ApolloLog(@"[Token] %@ token mint for u/%@ timed out", clientName, user);
            return nil;
        }

        NSDictionary *json = body.length ? [NSJSONSerialization JSONObjectWithData:body options:0 error:NULL] : nil;
        NSString *token = [json isKindOfClass:[NSDictionary class]] ? json[@"access_token"] : nil;
        if (status != 200 || ![token isKindOfClass:[NSString class]] || !ApolloRedditTokenStillUsable(token)) {
            ApolloRedditTokenRecordFailure(key);
            ApolloLog(@"[Token] %@ token mint for u/%@ failed (HTTP %ld)", clientName, user, (long)status);
            return nil;
        }
        // A signed-out cookie still gets HTTP 200, with an anonymous token
        // (subject "loid…"). It can't act as the account, and the moderator
        // endpoints refuse it with a 403 that reads like a permissions error,
        // so it's never cached.
        id subject = ApolloRedditJWTClaims(token)[@"sub"];
        if ([subject isKindOfClass:[NSString class]] && [subject hasPrefix:@"loid"]) {
            ApolloRedditTokenRecordFailure(key);
            ApolloLog(@"[Token] %@ token mint for u/%@ gave a signed-out token; is the web session signed out?", clientName, user);
            return nil;
        }

        @synchronized (ApolloRedditTokenStateLock()) {
            sTokens[key] = token;
        }
        ApolloLog(@"[Token] Minted a %@ token for u/%@ in %.0f ms", clientName, user, (CFAbsoluteTimeGetCurrent() - started) * 1000);
        return token;
    }
}
