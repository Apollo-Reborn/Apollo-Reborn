// ApolloHouston.xm
//
// Houston trial (see ApolloHouston.h): API-Key-Free accounts' GET
// /api/info.json answered from Reddit's GraphQL API.
//
// How a request flows:
//   1. The __NSCFLocalSessionTask resume hook (Tweak.xm) asks
//      ApolloHoustonClaimRequest first. For a cookie account's /api/info
//      lookup by fullname it sends the request on unchanged (no cookie
//      rewrite).
//   2. ApolloHoustonProtocol, added to every NSURLSession as it's created,
//      takes the same requests (ApolloHoustonAccountForRequest). It joins a
//      run already under way for the same request, or for a lookup holding
//      all its IDs ("Runs" below); otherwise it starts one. On a background
//      queue a run calls +[Houston handleRound:] with the legacy request;
//      while Houston answers `steps`, it sends each GraphQL step to
//      gql-fed.reddit.com with a website token minted from the account's
//      cookie and calls Houston again with the replies.
//   3. `reply`: its status and body go to Apollo as the HTTP response of
//      every request waiting on the run (cut to its own IDs for a smaller
//      lookup). `decline` (or anything unexpected): each request is sent
//      again, marked so steps 1 and 2 leave it alone, and takes the usual
//      cookie route; its response goes to Apollo instead.
//
// Houston's interface (input and output keys, decline codes) is defined in its
// spec, spec/README.md "Interface".

#import <Foundation/Foundation.h>
#import <objc/message.h>
#import <objc/runtime.h>

#import "ApolloCommon.h"
#import "ApolloHouston.h"
#import "ApolloRedditTokenMint.h"
#import "ApolloState.h"
#import "ApolloWebJSON.h"
#import "ApolloWebSessionStore.h"
#import "Defaults.h"
#import "UserDefaultConstants.h"

static NSString *const kApolloHoustonBypassKey = @"ApolloHoustonBypass";

// Houston's round cap is 8; this only guards against a loop if it misbehaves.
static const NSInteger kApolloHoustonMaxRounds = 12;
// RDKClient gives each request 30 s (setTimeoutInterval: at 0x100009158), and
// a declined request still has to go out through the usual route within that.
// So Houston gets at most half the request's timeout, measured from
// startLoading and covering every round and token mint, and no step waits
// longer than kApolloHoustonStepTimeout.
static const NSTimeInterval kApolloHoustonStepTimeout = 10;
static const NSTimeInterval kApolloHoustonMaxBudget = 15;
// After a `rate-limited` decline, every request takes the usual route for
// this long.
static const NSTimeInterval kApolloHoustonRateLimitPause = 120;

// The Swift class (@objc(Houston)) from modules/Houston. Resolved once in
// %ctor; if it's missing, nothing here is installed.
static Class sHoustonClass = Nil;
static volatile double sHoustonPausedUntil = 0;
// Set for the rest of the launch after a `stale-hash` decline: Reddit no
// longer knows the persisted query, so every later round would decline too.
static volatile BOOL sHoustonStaleHash = NO;

@interface ApolloHoustonProtocol : NSURLProtocol
@end

// MARK: - Claiming requests

static NSDictionary<NSString *, NSString *> *ApolloHoustonQuery(NSURL *url);

// The legacy path Houston handles, from the forms Apollo and the tweak send
// it in, or nil.
static NSString *ApolloHoustonLegacyPath(NSString *path) {
    static NSSet<NSString *> *infoPaths;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        infoPaths = [NSSet setWithArray:@[@"/api/info", @"/api/info.json", @"/api/info/.json"]];
    });
    return [infoPaths containsObject:path ?: @""] ? @"/api/info.json" : nil;
}

// RedditKit writes the header as "bearer <token>" (lowercase), so match it
// the way ApolloWebJSONRewriteRequest does. An empty result makes
// ApolloWebJSONWebSessionUsernameForBearer fall back to the active account.
static NSString *ApolloHoustonBearerFromRequest(NSURLRequest *request) {
    NSString *authorization = [request valueForHTTPHeaderField:@"Authorization"];
    if (authorization.length == 0) return @"";
    NSRange prefix = [authorization rangeOfString:@"Bearer " options:NSCaseInsensitiveSearch | NSAnchoredSearch];
    if (prefix.location == NSNotFound) return @"";
    return [[authorization substringFromIndex:NSMaxRange(prefix)]
            stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

// The web-session account whose request Houston should answer, or nil.
// `log` is NO on the URL-protocol path, which asks about every request.
static NSString *ApolloHoustonAccountForRequest(NSURLRequest *request, BOOL log) {
    if (!sHoustonClass || !sHoustonEnabled || !request.URL) return nil;
    if (![request.URL.host isEqualToString:@"oauth.reddit.com"] && ![request.URL.host isEqualToString:@"www.reddit.com"]) return nil;
    NSString *method = request.HTTPMethod ?: @"GET";
    if ([method caseInsensitiveCompare:@"GET"] != NSOrderedSame) return nil;
    if (!ApolloHoustonLegacyPath(request.URL.path)) return nil;
    if ([NSURLProtocol propertyForKey:kApolloHoustonBypassKey inRequest:request]) return nil;
    // Only lookups by fullname (`id`). /api/info.json also takes `sr_name`
    // (subreddits) and `url` (posts linking a URL), which Houston doesn't
    // answer yet; it would treat them as an empty `id` and reply with an
    // empty listing.
    NSDictionary *query = ApolloHoustonQuery(request.URL);
    if ([query[@"id"] length] == 0 || query[@"sr_name"] || query[@"url"]) {
        if (log) {
            ApolloLog(@"[Houston] not claiming %@ %@: not an id lookup (query keys: %@)", request.URL.host, request.URL.path,
                      [[query allKeys] componentsJoinedByString:@","]);
        }
        return nil;
    }
    if (sHoustonStaleHash || CFAbsoluteTimeGetCurrent() < sHoustonPausedUntil) return nil;
    if (ApolloWebJSONRequestIsInternal(request.URL)) {
        if (log) ApolloLog(@"[Houston] not claiming %@ %@: an internal (rewritten) request", request.URL.host, request.URL.path);
        return nil;
    }

    // Only API-Key-Free (cookie) accounts: their token_v2 is the website
    // client's token, which the GraphQL API accepts. An API-key account's
    // request isn't attributed to a web session and keeps its OAuth route.
    NSString *bearer = ApolloHoustonBearerFromRequest(request);
    NSString *username = ApolloWebJSONWebSessionUsernameForBearer(bearer);
    // A request with no bearer comes back as the active account whatever its
    // kind, so check for an API-Key-Free session the way ApolloWebJSONRewriteRequest
    // does. ApolloWebSessionFor hides the Chat-only session of an API-key account.
    if (username.length == 0 || ApolloWebSessionFor(username) == nil) {
        if (log) {
            ApolloLog(@"[Houston] not claiming %@ %@: not a web-session account's request (bearer %@)", request.URL.host,
                      request.URL.path, bearer.length ? (ApolloWebJSONBearerIsSynthetic(bearer) ? @"synthetic" : @"OAuth") : @"none");
        }
        return nil;
    }
    return username;
}

NSURLRequest *ApolloHoustonClaimRequest(NSURLRequest *request) {
    NSString *username = ApolloHoustonAccountForRequest(request, YES);
    if (!username) return nil;
    ApolloLog(@"[Houston] claiming %@ %@ (query keys: %@)", request.URL.host, request.URL.path,
              [[ApolloHoustonQuery(request.URL) allKeys] componentsJoinedByString:@","]);
    // Sent on unchanged: ApolloHoustonProtocol takes the request by the same
    // test whether NSURLSession asks it before or after this resume hook.
    return request;
}

// MARK: - Status

// Per legacy path since launch (ApolloHoustonStatusEndpoints). Every access
// holds @synchronized on the dictionary.
static NSMutableDictionary<NSString *, NSMutableDictionary *> *ApolloHoustonStats(void) {
    static NSMutableDictionary *stats;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ stats = [NSMutableDictionary dictionary]; });
    return stats;
}

static NSMutableDictionary *ApolloHoustonStatsEntry(NSMutableDictionary *stats, NSString *path) {
    NSMutableDictionary *entry = stats[path];
    if (!entry) {
        entry = [@{@"path": path, @"answered": @0, @"answeredMs": @0.0, @"declines": [NSMutableDictionary dictionary],
                   @"fallbackOK": @0, @"fallbackFailed": @0, @"cancelled": @0, @"joined": @0, @"lastDeclineAt": @0.0} mutableCopy];
        stats[path] = entry;
    }
    return entry;
}

static void ApolloHoustonStatsAdd(NSMutableDictionary *entry, NSString *key, double amount) {
    entry[key] = @([entry[key] doubleValue] + amount);
}

static void ApolloHoustonRecordAnswer(NSString *path, CFAbsoluteTime started) {
    if (!path) return;
    NSMutableDictionary *stats = ApolloHoustonStats();
    @synchronized (stats) {
        NSMutableDictionary *entry = ApolloHoustonStatsEntry(stats, path);
        ApolloHoustonStatsAdd(entry, @"answered", 1);
        ApolloHoustonStatsAdd(entry, @"answeredMs", (CFAbsoluteTimeGetCurrent() - started) * 1000);
    }
}

// A decline reason as the status screen and Copy Summary show it. Copy Summary
// is pasted into bug reports without going through the log export's redaction,
// and Houston's reasons can name the thing it declined ("t1_<id> isn't a plain
// t3_ or t5_ ID"), possibly the user's own comment. Keep the kind, drop the ID.
static NSString *ApolloHoustonDisplayReason(NSString *reason) {
    if (![reason isKindOfClass:[NSString class]] || reason.length == 0) return @"";
    static NSRegularExpression *fullname;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        fullname = [NSRegularExpression regularExpressionWithPattern:@"\\b(t[1-9]_)[0-9a-z]+\\b" options:0 error:NULL];
    });
    NSString *masked = ApolloRedactLogExport(reason, nil, nil);  // URLs, u/ names, tokens
    return [fullname stringByReplacingMatchesInString:masked options:0 range:NSMakeRange(0, masked.length)
                                         withTemplate:@"$1…"];
}

static void ApolloHoustonRecordDecline(NSString *path, NSString *code, NSString *reason) {
    if (!path) return;
    NSString *safeCode = [code isKindOfClass:[NSString class]] && code.length ? code : @"unexpected";
    NSString *shownReason = ApolloHoustonDisplayReason(reason);
    NSMutableDictionary *stats = ApolloHoustonStats();
    @synchronized (stats) {
        NSMutableDictionary *entry = ApolloHoustonStatsEntry(stats, path);
        NSMutableDictionary *declines = entry[@"declines"];
        declines[safeCode] = @([declines[safeCode] integerValue] + 1);
        entry[@"lastDeclineAt"] = @([[NSDate date] timeIntervalSince1970]);
        entry[@"lastDeclineCode"] = safeCode;
        entry[@"lastDeclineReason"] = shownReason;
    }
}

static void ApolloHoustonRecordCount(NSString *path, NSString *key) {
    if (!path) return;
    NSMutableDictionary *stats = ApolloHoustonStats();
    @synchronized (stats) {
        ApolloHoustonStatsAdd(ApolloHoustonStatsEntry(stats, path), key, 1);
    }
}

BOOL ApolloHoustonAvailable(void) {
    return sHoustonClass != Nil;
}

void ApolloHoustonForgetForActiveAccount(NSArray<NSString *> *fullnames) {
    SEL selector = @selector(forgetFullnames:forAccount:);
    if (!sHoustonClass || fullnames.count == 0 || ![sHoustonClass respondsToSelector:selector]) return;
    // The same account key ApolloHoustonExecuteRun gives Houston. Done even
    // with Use GraphQL off: the store may still hold copies from before.
    // Only an API-Key-Free account has Houston answering for it.
    // ApolloActiveWebSessionUsername alone is the active account of any kind.
    NSString *username = ApolloActiveWebSessionUsername();
    if (username.length == 0 || ApolloWebSessionFor(username) == nil) return;
    NSString *account = [username lowercaseString];
    void (*send)(id, SEL, NSArray *, NSString *) = (void (*)(id, SEL, NSArray *, NSString *))objc_msgSend;
    send(sHoustonClass, selector, fullnames, account);
    ApolloLog(@"[Houston] forgot %@ for the active account", [fullnames componentsJoinedByString:@","]);
}

void ApolloHoustonSetEnabled(BOOL enabled) {
    sHoustonEnabled = enabled;
    [[NSUserDefaults standardUserDefaults] setBool:enabled forKey:UDKeyHoustonEnabled];
    ApolloLog(@"[Houston] Use GraphQL turned %@", enabled ? @"on" : @"off");
}

ApolloHoustonState ApolloHoustonCurrentState(void) {
    if (!sHoustonClass || !sHoustonEnabled) return ApolloHoustonStateOff;
    if (sHoustonStaleHash) return ApolloHoustonStateStopped;
    if (CFAbsoluteTimeGetCurrent() < sHoustonPausedUntil) return ApolloHoustonStatePaused;
    return ApolloHoustonStateRunning;
}

NSTimeInterval ApolloHoustonPauseRemaining(void) {
    return MAX(0, sHoustonPausedUntil - CFAbsoluteTimeGetCurrent());
}

void ApolloHoustonResume(void) {
    sHoustonStaleHash = NO;
    sHoustonPausedUntil = 0;
    ApolloLog(@"[Houston] resumed from Settings");
}

NSArray<NSDictionary *> *ApolloHoustonStatusEndpoints(void) {
    NSMutableArray<NSDictionary *> *endpoints = [NSMutableArray array];
    NSMutableDictionary *stats = ApolloHoustonStats();
    @synchronized (stats) {
        for (NSString *path in [[stats allKeys] sortedArrayUsingSelector:@selector(compare:)]) {
            NSMutableDictionary *entry = [stats[path] mutableCopy];
            NSInteger answered = [entry[@"answered"] integerValue];
            entry[@"averageMs"] = @(answered ? [entry[@"answeredMs"] doubleValue] / answered : 0);
            [entry removeObjectForKey:@"answeredMs"];
            entry[@"declines"] = [entry[@"declines"] copy];
            [endpoints addObject:[entry copy]];
        }
    }
    return endpoints;
}

NSString *ApolloHoustonStatusHeadline(void) {
    switch (ApolloHoustonCurrentState()) {
        case ApolloHoustonStateOff: return @"Off";
        case ApolloHoustonStateRunning: return @"On";
        case ApolloHoustonStatePaused: return @"Paused";
        case ApolloHoustonStateStopped: return @"Stopped";
    }
    return @"Off";
}

NSString *ApolloHoustonStatusSummary(void) {
    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    NSString *state = ApolloHoustonStatusHeadline();
    if (!sHoustonClass) state = @"not in this build";
    else if (ApolloHoustonCurrentState() == ApolloHoustonStatePaused) {
        state = [state stringByAppendingFormat:@" (%.0f s left)", ApolloHoustonPauseRemaining()];
    }
    [lines addObject:[@"GraphQL (Houston): " stringByAppendingString:state]];
    for (NSDictionary *endpoint in ApolloHoustonStatusEndpoints()) {
        NSMutableArray<NSString *> *declines = [NSMutableArray array];
        NSDictionary *codes = endpoint[@"declines"];
        for (NSString *code in [[codes allKeys] sortedArrayUsingSelector:@selector(compare:)]) {
            [declines addObject:[NSString stringWithFormat:@"%@ %@", code, codes[code]]];
        }
        NSString *line = [NSString stringWithFormat:@"%@: %@ answered (avg %.0f ms), declined %@, usual route %@ ok / %@ failed, %@ cancelled, %@ joined another",
                          endpoint[@"path"], endpoint[@"answered"], [endpoint[@"averageMs"] doubleValue],
                          declines.count ? [declines componentsJoinedByString:@", "] : @"0",
                          endpoint[@"fallbackOK"], endpoint[@"fallbackFailed"], endpoint[@"cancelled"], endpoint[@"joined"]];
        if (endpoint[@"lastDeclineCode"]) {
            NSTimeInterval ago = [[NSDate date] timeIntervalSince1970] - [endpoint[@"lastDeclineAt"] doubleValue];
            line = [line stringByAppendingFormat:@"; last decline %.0f s ago: %@ (%@)", MAX(0, ago),
                    endpoint[@"lastDeclineCode"], endpoint[@"lastDeclineReason"]];
        }
        [lines addObject:line];
    }
    return [lines componentsJoinedByString:@"\n"];
}

// MARK: - Calling Houston

static NSDictionary *ApolloHoustonHandleRound(NSDictionary *input) {
    SEL selector = @selector(handleRound:);
    if (!sHoustonClass || ![sHoustonClass respondsToSelector:selector]) return nil;
    NSDictionary *(*send)(id, SEL, NSDictionary *) = (NSDictionary *(*)(id, SEL, NSDictionary *))objc_msgSend;
    id output = send(sHoustonClass, selector, input);
    return [output isKindOfClass:[NSDictionary class]] ? output : nil;
}

static NSDictionary<NSString *, NSString *> *ApolloHoustonQuery(NSURL *url) {
    NSURLComponents *components = [NSURLComponents componentsWithURL:url resolvingAgainstBaseURL:NO];
    NSMutableDictionary *query = [NSMutableDictionary dictionary];
    for (NSURLQueryItem *item in components.queryItems) {
        if (item.name.length == 0) continue;
        query[item.name] = item.value ?: @"";
    }
    return query;
}

static NSURLSession *ApolloHoustonStepSession(void) {
    static NSURLSession *session;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        // Ephemeral: no cookies or cache, so a step carries only its bearer.
        NSURLSessionConfiguration *configuration = [NSURLSessionConfiguration ephemeralSessionConfiguration];
        configuration.timeoutIntervalForRequest = kApolloHoustonStepTimeout;
        configuration.HTTPMaximumConnectionsPerHost = 4;
        NSOperationQueue *queue = [NSOperationQueue new];
        queue.name = @"app.apolloreborn.houston.steps";
        session = [NSURLSession sessionWithConfiguration:configuration delegate:nil delegateQueue:queue];
    });
    return session;
}

// The session a declined request is sent through again. Built from the hooked
// default configuration, so the other tweak protocols still apply, minus this
// one; the bypass marker keeps the resume hook from claiming it a second time.
static NSURLSession *ApolloHoustonFallbackSession(void) {
    static NSURLSession *session;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSURLSessionConfiguration *configuration = [NSURLSessionConfiguration defaultSessionConfiguration];
        NSMutableArray *protocols = [NSMutableArray arrayWithArray:configuration.protocolClasses ?: @[]];
        [protocols removeObject:[ApolloHoustonProtocol class]];
        configuration.protocolClasses = protocols;
        NSOperationQueue *queue = [NSOperationQueue new];
        queue.name = @"app.apolloreborn.houston.fallback";
        session = [NSURLSession sessionWithConfiguration:configuration delegate:nil delegateQueue:queue];
    });
    return session;
}

// The client a JWT bearer was issued to (its `cid` or `azp` claim), for logs
// only; never logs the token.
static NSString *ApolloHoustonBearerClient(NSString *bearer) {
    NSDictionary *claims = ApolloRedditJWTClaims(bearer);
    id client = claims[@"cid"] ?: claims[@"azp"];
    return [client isKindOfClass:[NSString class]] ? client : @"?";
}

// MARK: - The website token

// gql-fed.reddit.com takes the website client's token and answers the
// Android app's token, which the rest of the tweak uses, with Reddit's HTML
// block page (HTTP 403, seen in the simulator 2026-11-27), so Houston asks
// ApolloRedditTokenMint for the website client's. A step that got a 401
// passes the token it was sent with, which is dropped only if no other
// request has replaced it already. Synchronous: background queues only.
static NSString *ApolloHoustonWebBearer(NSString *username, NSString *rejected, NSTimeInterval timeout) {
    if (rejected) ApolloRedditTokenRejected(username, ApolloRedditTokenClientWeb, rejected, NO);
    return ApolloRedditToken(username, ApolloRedditTokenClientWeb, timeout);
}

// Sends one round's steps in parallel and returns Houston's `responses`: one
// entry per step, in step order. A step with no HTTP reply (offline, timed
// out) gets status 0 and an empty body, which Houston declines as `failed`.
static NSArray<NSDictionary *> *ApolloHoustonSendSteps(NSArray<NSDictionary *> *steps, NSString *bearer, NSTimeInterval timeout) {
    NSMutableArray *responses = [NSMutableArray arrayWithCapacity:steps.count];
    for (NSDictionary *step in steps) {
        [responses addObject:@{@"id": step[@"id"] ?: @"", @"status": @0, @"headers": @{}, @"body": [NSData data]}];
    }
    dispatch_group_t group = dispatch_group_create();
    NSMutableArray<NSURLSessionDataTask *> *tasks = [NSMutableArray array];
    [steps enumerateObjectsUsingBlock:^(NSDictionary *step, NSUInteger index, BOOL *stop) {
        NSString *host = step[@"host"], *path = step[@"path"];
        if (![host isKindOfClass:[NSString class]] || ![path isKindOfClass:[NSString class]]) return;
        NSURLComponents *components = [NSURLComponents new];
        components.scheme = @"https";
        components.host = host;
        components.percentEncodedPath = path;
        if (!components.URL) return;
        NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:ApolloWebJSONProbeURL(components.URL)];
        request.HTTPMethod = [step[@"method"] isKindOfClass:[NSString class]] ? step[@"method"] : @"POST";
        NSDictionary *headers = [step[@"headers"] isKindOfClass:[NSDictionary class]] ? step[@"headers"] : @{};
        [headers enumerateKeysAndObjectsUsingBlock:^(id key, id value, BOOL *innerStop) {
            if ([key isKindOfClass:[NSString class]] && [value isKindOfClass:[NSString class]]) {
                [request setValue:value forHTTPHeaderField:key];
            }
        }];
        [request setValue:[@"Bearer " stringByAppendingString:bearer] forHTTPHeaderField:@"Authorization"];
        [request setValue:defaultUserAgent forHTTPHeaderField:@"User-Agent"];
        if ([step[@"body"] isKindOfClass:[NSData class]]) request.HTTPBody = step[@"body"];
        request.timeoutInterval = timeout;

        dispatch_group_enter(group);
        NSURLSessionDataTask *task = [ApolloHoustonStepSession() dataTaskWithRequest:request
                                                                   completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
            NSHTTPURLResponse *http = [response isKindOfClass:[NSHTTPURLResponse class]] ? (NSHTTPURLResponse *)response : nil;
            NSMutableDictionary *lowered = [NSMutableDictionary dictionary];
            [http.allHeaderFields enumerateKeysAndObjectsUsingBlock:^(id key, id value, BOOL *innerStop) {
                if ([key isKindOfClass:[NSString class]] && [value isKindOfClass:[NSString class]]) {
                    lowered[[key lowercaseString]] = value;
                }
            }];
            NSDictionary *entry = @{
                @"id": step[@"id"] ?: @"",
                @"status": @(http ? http.statusCode : 0),
                @"headers": lowered,
                @"body": data ?: [NSData data],
            };
            @synchronized (responses) { responses[index] = entry; }
            if (error) ApolloLog(@"[Houston] step %@ transport error %@ %ld", step[@"id"], error.domain, (long)error.code);
            if (http && http.statusCode != 200) {
                NSString *text = data.length ? [[NSString alloc] initWithData:[data subdataWithRange:NSMakeRange(0, MIN(data.length, (NSUInteger)300))]
                                                                    encoding:NSUTF8StringEncoding] : @"";
                ApolloLog(@"[Houston] step %@ HTTP %ld (bearer client %@, content-type %@): %@", step[@"id"], (long)http.statusCode,
                          ApolloHoustonBearerClient(bearer), lowered[@"content-type"], text);
            }
            dispatch_group_leave(group);
        }];
        [tasks addObject:task];
    }];
    for (NSURLSessionDataTask *task in tasks) [task resume];
    long timedOut = dispatch_group_wait(group, dispatch_time(DISPATCH_TIME_NOW, (int64_t)((timeout + 1) * NSEC_PER_SEC)));
    if (timedOut) {
        for (NSURLSessionDataTask *task in tasks) [task cancel];
        ApolloLog(@"[Houston] steps timed out");
    }
    @synchronized (responses) { return [responses copy]; }
}

// MARK: - Runs

// One request's rounds with Houston, shared by every request waiting on its
// answer. Two kinds of request join a run already under way instead of
// starting their own:
//   - the same request: same account, legacy path and query (any order of
//     query items). It gets the run's reply as is.
//   - for /api/info.json, a lookup whose IDs are all in the run's lookup, with
//     the rest of the query the same. Its reply is cut from the run's listing.
//     Apollo's subreddit list sends its icon lookups a few ms apart with
//     overlapping IDs, e.g. 5 IDs, then 1 and 2 of them.
// A run stops at the next round once nobody is waiting on it, so Apollo
// cancelling the request that started it doesn't leave the others without an
// answer. When a run declines, each request takes its own usual route (see
// -runDeclinedWithCode:reason:).

@class ApolloHoustonRun;

@interface ApolloHoustonProtocol ()
@property (nonatomic, strong) NSThread *clientThread;
@property (nonatomic, copy) NSArray<NSString *> *clientModes;
@property (atomic) BOOL stopped;
@property (atomic, strong) NSURLSessionDataTask *fallbackTask;
@property (nonatomic) CFAbsoluteTime started;
@property (nonatomic) CFAbsoluteTime deadline;
// This request's IDs (deduplicated, in its order) when its reply is cut from a
// bigger lookup's; nil when it gets the run's reply as is.
@property (nonatomic, copy) NSArray<NSString *> *sliceIDs;
@property (atomic, strong) ApolloHoustonRun *run;
- (void)runAnsweredWithStatus:(NSInteger)status body:(NSData *)body;
- (void)runDeclinedWithCode:(NSString *)code reason:(NSString *)reason;
@end

@interface ApolloHoustonRun : NSObject
@property (nonatomic, copy) NSURLRequest *request;
@property (nonatomic, copy) NSString *username;
@property (nonatomic, copy) NSString *legacyPath;
@property (nonatomic, copy) NSDictionary<NSString *, NSString *> *query;
// Same-request key, and for /api/info.json the key of everything but `id`.
@property (nonatomic, copy) NSString *key;
@property (nonatomic, copy) NSString *lookupKey;
@property (nonatomic, copy) NSSet<NSString *> *ids;
@property (nonatomic) CFAbsoluteTime started;
@property (nonatomic) CFAbsoluteTime deadline;
// Guarded by ApolloHoustonRunsLock(), like the run list.
@property (nonatomic, strong) NSMutableArray<ApolloHoustonProtocol *> *waiting;
@property (nonatomic) BOOL finished;
@end

@implementation ApolloHoustonRun
@end

static NSObject *ApolloHoustonRunsLock(void) {
    static NSObject *lock;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ lock = [NSObject new]; });
    return lock;
}

// Runs under way. Guarded by ApolloHoustonRunsLock().
static NSMutableArray<ApolloHoustonRun *> *ApolloHoustonRuns(void) {
    static NSMutableArray *runs;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ runs = [NSMutableArray array]; });
    return runs;
}

// The `id` list without repeats, in its order (Houston fetches and renders a
// repeated ID once, at its first position).
static NSArray<NSString *> *ApolloHoustonLookupIDs(NSDictionary<NSString *, NSString *> *query) {
    NSMutableOrderedSet<NSString *> *ids = [NSMutableOrderedSet orderedSet];
    for (NSString *one in [query[@"id"] ?: @"" componentsSeparatedByString:@","]) {
        if (one.length) [ids addObject:one];
    }
    return ids.array;
}

static NSString *ApolloHoustonRunKey(NSString *account, NSString *legacyPath, NSDictionary<NSString *, NSString *> *query, BOOL withoutIDs) {
    NSMutableArray<NSString *> *pairs = [NSMutableArray array];
    for (NSString *name in [[query allKeys] sortedArrayUsingSelector:@selector(compare:)]) {
        if (withoutIDs && [name isEqualToString:@"id"]) continue;
        [pairs addObject:[NSString stringWithFormat:@"%@=%@", name, query[name]]];
    }
    return [NSString stringWithFormat:@"%@|%@?%@", account.lowercaseString, legacyPath, [pairs componentsJoinedByString:@"&"]];
}

// A run the request can join (setting its sliceIDs when the reply has to be
// cut), or nil. Caller holds ApolloHoustonRunsLock().
static ApolloHoustonRun *ApolloHoustonJoinableRun(NSString *key, NSString *lookupKey, NSArray<NSString *> *ids,
                                                  ApolloHoustonProtocol *protocol) {
    for (ApolloHoustonRun *run in ApolloHoustonRuns()) {
        if (!run.finished && [run.key isEqualToString:key]) return run;
    }
    if (!lookupKey || ids.count == 0) return nil;
    for (ApolloHoustonRun *run in ApolloHoustonRuns()) {
        if (run.finished || ![run.lookupKey isEqualToString:lookupKey]) continue;
        if ([[NSSet setWithArray:ids] isSubsetOfSet:run.ids]) {
            protocol.sliceIDs = ids;
            return run;
        }
    }
    return nil;
}

// The listing with only `ids`' children, in that order (legacy answers in
// request order). nil when `body` isn't a listing.
static NSData *ApolloHoustonCutListing(NSData *body, NSArray<NSString *> *ids) {
    NSDictionary *root = body.length ? [NSJSONSerialization JSONObjectWithData:body options:0 error:NULL] : nil;
    NSDictionary *data = [root isKindOfClass:[NSDictionary class]] ? root[@"data"] : nil;
    NSArray *children = [data isKindOfClass:[NSDictionary class]] ? data[@"children"] : nil;
    if (![children isKindOfClass:[NSArray class]]) return nil;
    NSMutableDictionary<NSString *, id> *byName = [NSMutableDictionary dictionary];
    for (NSDictionary *child in children) {
        NSDictionary *childData = [child isKindOfClass:[NSDictionary class]] ? child[@"data"] : nil;
        NSString *name = [childData isKindOfClass:[NSDictionary class]] ? childData[@"name"] : nil;
        if ([name isKindOfClass:[NSString class]] && !byName[name]) byName[name] = child;
    }
    NSMutableArray *kept = [NSMutableArray array];
    for (NSString *one in ids) {
        if (byName[one]) [kept addObject:byName[one]];
    }
    NSMutableDictionary *newData = [data mutableCopy];
    newData[@"children"] = kept;
    if (newData[@"dist"]) newData[@"dist"] = @(kept.count);
    NSMutableDictionary *newRoot = [root mutableCopy];
    newRoot[@"data"] = newData;
    return [NSJSONSerialization dataWithJSONObject:newRoot options:NSJSONWritingWithoutEscapingSlashes error:NULL];
}

static void ApolloHoustonExecuteRun(ApolloHoustonRun *run);

// Joins a run for `protocol`'s request, or starts one. Returns whether it
// joined.
static BOOL ApolloHoustonJoinOrStartRun(ApolloHoustonProtocol *protocol, CFAbsoluteTime deadline) {
    NSURLRequest *request = protocol.request;
    NSString *username = ApolloHoustonAccountForRequest(request, NO);
    NSString *legacyPath = ApolloHoustonLegacyPath(request.URL.path);
    NSDictionary *query = ApolloHoustonQuery(request.URL);
    NSArray<NSString *> *ids = ApolloHoustonLookupIDs(query);
    NSString *key = ApolloHoustonRunKey(username ?: @"", legacyPath ?: @"", query, NO);
    NSString *lookupKey = [legacyPath isEqualToString:@"/api/info.json"] ? ApolloHoustonRunKey(username ?: @"", legacyPath, query, YES) : nil;

    ApolloHoustonRun *run = nil;
    BOOL joined = NO;
    @synchronized (ApolloHoustonRunsLock()) {
        run = ApolloHoustonJoinableRun(key, lookupKey, ids, protocol);
        if (run) {
            joined = YES;
        } else {
            protocol.sliceIDs = nil;
            run = [ApolloHoustonRun new];
            run.request = request;
            run.username = username;
            run.legacyPath = legacyPath;
            run.query = query;
            run.key = key;
            run.lookupKey = lookupKey;
            run.ids = [NSSet setWithArray:ids];
            run.started = CFAbsoluteTimeGetCurrent();
            run.deadline = deadline;
            run.waiting = [NSMutableArray array];
            [ApolloHoustonRuns() addObject:run];
        }
        [run.waiting addObject:protocol];
        protocol.run = run;
    }
    if (joined) {
        ApolloLog(@"[Houston] %@ (%lu ids): %@ a request already under way (%lu ids)", legacyPath, (unsigned long)ids.count,
                  protocol.sliceIDs ? @"its IDs are all in" : @"the same as", (unsigned long)run.ids.count);
        ApolloHoustonRecordCount(legacyPath, @"joined");
        return YES;
    }
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        ApolloHoustonExecuteRun(run);
    });
    return NO;
}

// Ends the run and returns who was waiting on it.
static NSArray<ApolloHoustonProtocol *> *ApolloHoustonFinishRun(ApolloHoustonRun *run) {
    @synchronized (ApolloHoustonRunsLock()) {
        run.finished = YES;
        [ApolloHoustonRuns() removeObjectIdenticalTo:run];
        NSArray *waiting = [run.waiting copy];
        [run.waiting removeAllObjects];
        return waiting;
    }
}

static BOOL ApolloHoustonRunAbandoned(ApolloHoustonRun *run) {
    @synchronized (ApolloHoustonRunsLock()) {
        if (run.waiting.count > 0) return NO;
        run.finished = YES;
        [ApolloHoustonRuns() removeObjectIdenticalTo:run];
        return YES;
    }
}

static void ApolloHoustonRunDeclined(ApolloHoustonRun *run, NSString *code, NSString *reason) {
    for (ApolloHoustonProtocol *protocol in ApolloHoustonFinishRun(run)) {
        [protocol runDeclinedWithCode:code reason:reason];
    }
}

static void ApolloHoustonExecuteRun(ApolloHoustonRun *run) {
    CFAbsoluteTime started = run.started;
    CFAbsoluteTime deadline = run.deadline;
    NSString *username = run.username;
    NSString *legacyPath = run.legacyPath;
    NSDictionary *query = run.query;
    NSMutableDictionary *input = [@{
        @"account": [username lowercaseString] ?: @"",
        @"username": username ?: @"",
        @"method": @"GET",
        @"path": legacyPath ?: @"",
        @"query": query,
    } mutableCopy];
    NSUInteger idCount = run.ids.count;

    NSString *bearer = nil;
    // Why a request that didn't get a reply or a decline takes the usual route
    // (the tweak's own decline codes, ApolloHouston.h).
    NSString *giveUpCode = @"unexpected";
    NSString *giveUpReason = [NSString stringWithFormat:@"no answer after %ld rounds", (long)kApolloHoustonMaxRounds];
    for (NSInteger round = 1; round <= kApolloHoustonMaxRounds; round++) {
        if (ApolloHoustonRunAbandoned(run)) {
            ApolloLog(@"[Houston] %@ (%lu ids): every request waiting on it was cancelled; stopped after %ld round(s)",
                      legacyPath, (unsigned long)idCount, (long)round - 1);
            return;
        }
        input[@"now"] = @([[NSDate date] timeIntervalSince1970]);
        NSDictionary *output = ApolloHoustonHandleRound(input);
        NSString *kind = output[@"kind"];

        if ([kind isEqualToString:@"reply"]) {
            NSNumber *status = [output[@"status"] isKindOfClass:[NSNumber class]] ? output[@"status"] : @200;
            NSData *body = [output[@"body"] isKindOfClass:[NSData class]] ? output[@"body"] : nil;
            if (!body) {
                giveUpReason = @"reply without a body";
                break;
            }
            NSArray<ApolloHoustonProtocol *> *waiting = ApolloHoustonFinishRun(run);
            ApolloLog(@"[Houston] %@ (%lu ids): reply %@ after %ld round(s), %lu bytes, %.0f ms, for %lu request(s)", legacyPath,
                      (unsigned long)idCount, status, (long)round, (unsigned long)body.length,
                      (CFAbsoluteTimeGetCurrent() - started) * 1000, (unsigned long)waiting.count);
            for (ApolloHoustonProtocol *protocol in waiting) {
                [protocol runAnsweredWithStatus:status.integerValue body:body];
            }
            return;
        }

        if ([kind isEqualToString:@"decline"]) {
            NSString *code = output[@"code"];
            ApolloLog(@"[Houston] %@ (%lu ids): declined %@ (%@) after %ld round(s); using the usual route", legacyPath,
                      (unsigned long)idCount, code, output[@"reason"], (long)round);
            if ([code isEqualToString:@"rate-limited"]) {
                sHoustonPausedUntil = CFAbsoluteTimeGetCurrent() + kApolloHoustonRateLimitPause;
            } else if ([code isEqualToString:@"stale-hash"]) {
                sHoustonStaleHash = YES;
            }
            ApolloHoustonRunDeclined(run, code, output[@"reason"]);
            return;
        }

        NSArray *steps = output[@"steps"];
        if (![kind isEqualToString:@"steps"] || ![steps isKindOfClass:[NSArray class]] || steps.count == 0) {
            ApolloLog(@"[Houston] %@: unexpected output kind %@; using the usual route", legacyPath, kind);
            giveUpReason = [NSString stringWithFormat:@"output kind %@", kind ?: @"missing"];
            break;
        }

        // A step marked retry: "new-token" got a 401 last round: drop the
        // bearer it was sent with and get another.
        BOOL wantsNewToken = NO;
        for (NSDictionary *step in steps) {
            if ([step isKindOfClass:[NSDictionary class]] && [step[@"retry"] isEqual:@"new-token"]) wantsNewToken = YES;
        }
        if (!bearer || wantsNewToken) {
            NSTimeInterval mintTimeout = MAX(1, MIN(kApolloHoustonStepTimeout, deadline - CFAbsoluteTimeGetCurrent()));
            bearer = ApolloHoustonWebBearer(username, wantsNewToken ? bearer : nil, mintTimeout);
        }
        if (bearer.length == 0) {
            ApolloLog(@"[Houston] %@: no website token for the account; using the usual route", legacyPath);
            giveUpCode = @"no-token";
            giveUpReason = @"couldn't get a GraphQL token for the account";
            break;
        }

        NSTimeInterval remaining = deadline - CFAbsoluteTimeGetCurrent();
        if (remaining < 1) {
            ApolloLog(@"[Houston] %@ (%lu ids): out of time after %ld round(s), %.0f ms; using the usual route", legacyPath,
                      (unsigned long)idCount, (long)round, (CFAbsoluteTimeGetCurrent() - started) * 1000);
            giveUpCode = @"out-of-time";
            giveUpReason = [NSString stringWithFormat:@"%.0f s used after %ld round(s)", CFAbsoluteTimeGetCurrent() - started, (long)round];
            break;
        }

        input[@"state"] = output[@"state"];
        input[@"responses"] = ApolloHoustonSendSteps(steps, bearer, MIN(kApolloHoustonStepTimeout, remaining));
    }
    ApolloHoustonRunDeclined(run, giveUpCode, giveUpReason);
}

// MARK: - Protocol

@implementation ApolloHoustonProtocol

+ (BOOL)canInitWithRequest:(NSURLRequest *)request {
    BOOL take = ApolloHoustonAccountForRequest(request, NO) != nil;
    if (take) ApolloLog(@"[Houston] protocol taking %@ %@", request.URL.host, request.URL.path);
    return take;
}

+ (NSURLRequest *)canonicalRequestForRequest:(NSURLRequest *)request {
    return request;
}

- (void)startLoading {
    self.clientThread = [NSThread currentThread];
    NSString *mode = [[NSRunLoop currentRunLoop] currentMode];
    self.clientModes = (mode && ![mode isEqualToString:NSDefaultRunLoopMode])
        ? @[NSDefaultRunLoopMode, mode] : @[NSDefaultRunLoopMode];
    self.started = CFAbsoluteTimeGetCurrent();
    NSTimeInterval requestTimeout = self.request.timeoutInterval > 0 ? self.request.timeoutInterval : 2 * kApolloHoustonMaxBudget;
    self.deadline = self.started + MIN(kApolloHoustonMaxBudget, requestTimeout / 2);
    ApolloHoustonJoinOrStartRun(self, self.deadline);
}

- (void)stopLoading {
    self.stopped = YES;
    ApolloHoustonRun *run = self.run;
    if (run) {
        BOOL wasWaiting = NO;
        @synchronized (ApolloHoustonRunsLock()) {
            if ([run.waiting containsObject:self]) {
                [run.waiting removeObjectIdenticalTo:self];
                wasWaiting = YES;
            }
        }
        if (wasWaiting) ApolloHoustonRecordCount(ApolloHoustonLegacyPath(self.request.URL.path), @"cancelled");
    }
    [self.fallbackTask cancel];
    self.fallbackTask = nil;
}

- (void)runAnsweredWithStatus:(NSInteger)status body:(NSData *)body {
    NSString *legacyPath = ApolloHoustonLegacyPath(self.request.URL.path);
    NSData *answer = body;
    if (self.sliceIDs) {
        answer = ApolloHoustonCutListing(body, self.sliceIDs);
        if (!answer) {
            ApolloLog(@"[Houston] %@ (%lu ids): couldn't cut this lookup's reply from the shared one; using the usual route",
                      legacyPath, (unsigned long)self.sliceIDs.count);
            ApolloHoustonRecordDecline(legacyPath, @"unexpected", @"couldn't cut the reply from a shared lookup");
            [self sendThroughUsualRoute];
            return;
        }
        ApolloLog(@"[Houston] %@ (%lu ids): reply cut from the shared lookup, %lu of %lu bytes", legacyPath,
                  (unsigned long)self.sliceIDs.count, (unsigned long)answer.length, (unsigned long)body.length);
    }
    ApolloHoustonRecordAnswer(legacyPath, self.started);
    [self deliverStatus:status body:answer];
}

- (void)runDeclinedWithCode:(NSString *)code reason:(NSString *)reason {
    NSString *legacyPath = ApolloHoustonLegacyPath(self.request.URL.path);
    // A smaller lookup that joined a bigger one tries Houston on its own when
    // the bigger one declined over something this one may not hold: a
    // subreddit Houston can't answer (`unsupported`, e.g. a followed user's
    // profile) or a missing one (`not-found`). Any other decline would repeat.
    BOOL retryAlone = self.sliceIDs && ([code isEqual:@"unsupported"] || [code isEqual:@"not-found"]) &&
        !self.stopped && self.deadline - CFAbsoluteTimeGetCurrent() >= 1 && ApolloHoustonAccountForRequest(self.request, NO);
    if (retryAlone) {
        ApolloLog(@"[Houston] %@ (%lu ids): the lookup it joined declined %@; trying its own", legacyPath,
                  (unsigned long)self.sliceIDs.count, code);
        ApolloHoustonJoinOrStartRun(self, self.deadline);
        return;
    }
    ApolloHoustonRecordDecline(legacyPath, code, reason);
    [self sendThroughUsualRoute];
}

- (void)sendThroughUsualRoute {
    if (self.stopped) return;
    NSMutableURLRequest *request = [self.request mutableCopy];
    [NSURLProtocol setProperty:@YES forKey:kApolloHoustonBypassKey inRequest:request];
    NSString *legacyPath = ApolloHoustonLegacyPath(request.URL.path);
    __weak __typeof(self) weakSelf = self;
    NSURLSessionDataTask *task = [ApolloHoustonFallbackSession() dataTaskWithRequest:request
                                                                   completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        NSInteger status = [response isKindOfClass:[NSHTTPURLResponse class]] ? ((NSHTTPURLResponse *)response).statusCode : 0;
        ApolloHoustonRecordCount(legacyPath, (error || status >= 400) ? @"fallbackFailed" : @"fallbackOK");
        __strong __typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf || strongSelf.stopped) return;
        [strongSelf onClientThread:^{
            if (error) {
                [strongSelf.client URLProtocol:strongSelf didFailWithError:error];
                return;
            }
            [strongSelf.client URLProtocol:strongSelf didReceiveResponse:response cacheStoragePolicy:NSURLCacheStorageNotAllowed];
            if (data.length) [strongSelf.client URLProtocol:strongSelf didLoadData:data];
            [strongSelf.client URLProtocolDidFinishLoading:strongSelf];
        }];
    }];
    self.fallbackTask = task;
    [task resume];
}

// MARK: Client callbacks (always on the thread that called -startLoading)

- (void)onClientThread:(dispatch_block_t)block {
    if (!block) return;
    [self performSelector:@selector(apollo_runClientBlock:) onThread:self.clientThread
               withObject:[block copy] waitUntilDone:NO modes:self.clientModes];
}

- (void)apollo_runClientBlock:(dispatch_block_t)block {
    if (!self.stopped) block();
}

- (void)deliverStatus:(NSInteger)status body:(NSData *)body {
    NSHTTPURLResponse *response = [[NSHTTPURLResponse alloc] initWithURL:self.request.URL statusCode:status HTTPVersion:@"HTTP/1.1"
                                                            headerFields:@{
        @"Content-Type": @"application/json; charset=UTF-8",
        @"Content-Length": [NSString stringWithFormat:@"%lu", (unsigned long)body.length],
        @"Cache-Control": @"no-store",
    }];
    [self onClientThread:^{
        [self.client URLProtocol:self didReceiveResponse:response cacheStoragePolicy:NSURLCacheStorageNotAllowed];
        [self.client URLProtocol:self didLoadData:body];
        [self.client URLProtocolDidFinishLoading:self];
    }];
}

@end

// MARK: - Installation

static NSURLSessionConfiguration *ApolloHoustonConfigurationWithProtocol(NSURLSessionConfiguration *configuration) {
    if (!configuration) return configuration;
    NSArray *existing = configuration.protocolClasses ?: @[];
    if ([existing containsObject:[ApolloHoustonProtocol class]]) return configuration;
    NSURLSessionConfiguration *copy = [configuration copy];
    NSMutableArray *protocols = [NSMutableArray arrayWithArray:existing];
    [protocols insertObject:[ApolloHoustonProtocol class] atIndex:0];
    copy.protocolClasses = protocols;
    return copy;
}

// RedditKit's session isn't built from a hooked default configuration, so the
// protocol goes into every session as it's created. It only takes requests
// ApolloHoustonAccountForRequest accepts, so other sessions are unaffected;
// the fallback request carries the bypass marker, so the fallback session
// never hands it back to Houston.
%hook NSURLSession

+ (NSURLSession *)sessionWithConfiguration:(NSURLSessionConfiguration *)configuration
                                  delegate:(id)delegate
                             delegateQueue:(NSOperationQueue *)queue {
    return %orig(ApolloHoustonConfigurationWithProtocol(configuration), delegate, queue);
}

%end

%ctor {
    sHoustonClass = objc_getClass("Houston");
    if (!sHoustonClass) return;
    %init;
    [NSURLProtocol registerClass:[ApolloHoustonProtocol class]];
    ApolloLog(@"[Houston] hook installed (/api/info.json for API-Key-Free accounts via GraphQL)");
}
