// ApolloHouston.xm
//
// Houston trial (see ApolloHouston.h): API-Key-Free accounts' reads answered
// from Reddit's GraphQL API: /api/info.json, a subreddit's listing and
// details, r/popular, a thread and its "load more" (ApolloHoustonEndpoint).
//
// How a request flows:
//   1. The __NSCFLocalSessionTask resume hook (Tweak.xm) asks
//      ApolloHoustonClaimRequest first. For a cookie account's request to one
//      of those endpoints it sends the request on unchanged (no cookie
//      rewrite); a "load more" POST gets its form attached, since a URL
//      protocol is handed a request without its body.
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
// A POST's form as the resume hook saw it (NSData), carried on the request
// for ApolloHoustonProtocol.
static NSString *const kApolloHoustonFormBodyKey = @"ApolloHoustonFormBody";
// No form Houston reads is anywhere near this; a larger body isn't a form.
static const NSUInteger kApolloHoustonMaxFormBytes = 64 * 1024;

// The Swift class (@objc(Houston)) from modules/Houston. Resolved once in
// %ctor; if it's missing, nothing here is installed.
static Class sHoustonClass = Nil;
static volatile double sHoustonPausedUntil = 0;
// Set for the rest of the launch after a `stale-hash` decline: Reddit no
// longer knows the persisted query, so every later round would decline too.
static volatile BOOL sHoustonStaleHash = NO;
// Whether Houston has been given a request since launch. Its store is in
// memory, so until then it holds nothing for a write to make stale.
static volatile BOOL sHoustonHasRun = NO;

@interface ApolloHoustonProtocol : NSURLProtocol
@end

// MARK: - Claiming requests

static NSDictionary<NSString *, NSString *> *ApolloHoustonQuery(NSURL *url);

static NSString *const kApolloHoustonInfoEndpoint = @"/api/info.json";
static NSString *const kApolloHoustonMoreChildrenEndpoint = @"/api/morechildren.json";
static NSString *const kApolloHoustonSubredditListingEndpoint = @"/r/<sub>/<sort>.json";
static NSString *const kApolloHoustonPopularEndpoint = @"/r/popular/hot.json";
static NSString *const kApolloHoustonThreadEndpoint = @"/comments/<post>.json";
static NSString *const kApolloHoustonSingleThreadEndpoint = @"/comments/<post>/_/<comment>.json";

// A request path as Houston takes it: the legacy path ending in ".json", from
// the forms Apollo and the tweak send it in ("/api/info", "/api/info.json" and
// "/api/info/.json" are one path). nil for the root.
static NSString *ApolloHoustonNormalizedPath(NSString *path) {
    NSString *trimmed = path ?: @"";
    if ([trimmed hasSuffix:@"/.json"]) {
        trimmed = [trimmed substringToIndex:trimmed.length - 6];
    } else if ([trimmed hasSuffix:@".json"]) {
        trimmed = [trimmed substringToIndex:trimmed.length - 5];
    }
    while ([trimmed hasSuffix:@"/"]) trimmed = [trimmed substringToIndex:trimmed.length - 1];
    if (trimmed.length < 2 || ![trimmed hasPrefix:@"/"]) return nil;
    return [trimmed stringByAppendingString:@".json"];
}

static BOOL ApolloHoustonStringIsOnly(NSString *string, NSCharacterSet *allowed) {
    return string.length > 0 && [string rangeOfCharacterFromSet:allowed.invertedSet].location == NSNotFound;
}

// Which of Houston's endpoints a request is for, or nil. The result is the
// endpoint's name for the status screen and the logs: it never holds a
// subreddit or a post. Houston checks the request itself and declines what it
// doesn't answer; this only keeps the requests it is known to decline (a
// subreddit's Rising and Controversial, r/all, a profile's subreddit) from
// making the trip. The front page (/best.json) isn't here on purpose: Houston
// has it, but its feed isn't the legacy one (spec/endpoints/front-page.md
// "Fit: close, not identical"), so Home keeps its usual route.
static NSString *ApolloHoustonEndpoint(NSString *method, NSString *legacyPath) {
    static NSCharacterSet *idCharacters, *nameCharacters;
    static NSSet<NSString *> *listingSorts, *specialSubreddits;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        idCharacters = [NSCharacterSet characterSetWithCharactersInString:@"0123456789abcdefghijklmnopqrstuvwxyz"];
        nameCharacters = [NSCharacterSet characterSetWithCharactersInString:
                          @"0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ_"];
        listingSorts = [NSSet setWithArray:@[@"best", @"hot", @"new", @"top"]];
        specialSubreddits = [NSSet setWithArray:@[@"all", @"mod", @"friends", @"random", @"randnsfw", @"myrandom"]];
    });
    if (![legacyPath hasSuffix:@".json"]) return nil;
    NSArray<NSString *> *segments = [[legacyPath substringWithRange:NSMakeRange(1, legacyPath.length - 6)]
                                     componentsSeparatedByString:@"/"];
    BOOL isGet = [method isEqualToString:@"GET"];
    NSString *first = segments.firstObject;

    if ([first isEqualToString:@"api"] && segments.count == 2) {
        if (isGet && [segments[1] isEqualToString:@"info"]) return kApolloHoustonInfoEndpoint;
        if ([method isEqualToString:@"POST"] && [segments[1] isEqualToString:@"morechildren"]) return kApolloHoustonMoreChildrenEndpoint;
        return nil;
    }
    if (!isGet) return nil;

    if ([first isEqualToString:@"comments"]) {
        if (segments.count == 2 && ApolloHoustonStringIsOnly(segments[1], idCharacters)) return kApolloHoustonThreadEndpoint;
        if (segments.count == 4 && ApolloHoustonStringIsOnly(segments[1], idCharacters) && [segments[2] isEqualToString:@"_"] &&
            ApolloHoustonStringIsOnly(segments[3], idCharacters)) {
            return kApolloHoustonSingleThreadEndpoint;
        }
        return nil;
    }

    if ([first isEqualToString:@"r"] && (segments.count == 2 || segments.count == 3) &&
        ApolloHoustonStringIsOnly(segments[1], nameCharacters)) {
        NSString *subreddit = [segments[1] lowercaseString];
        NSString *last = segments.count == 3 ? segments[2] : nil;
        if ([specialSubreddits containsObject:subreddit] || [subreddit hasPrefix:@"u_"]) return nil;
        if ([subreddit isEqualToString:@"popular"]) return [last isEqualToString:@"hot"] ? kApolloHoustonPopularEndpoint : nil;
        if (!last || [listingSorts containsObject:last]) return kApolloHoustonSubredditListingEndpoint;
        if ([last isEqualToString:@"about"]) return @"/r/<sub>/about.json";
    }
    return nil;
}

static NSString *ApolloHoustonMethod(NSURLRequest *request) {
    return [(request.HTTPMethod ?: @"GET") uppercaseString];
}

// The request's endpoint (ApolloHoustonEndpoint), or nil.
static NSString *ApolloHoustonEndpointForRequest(NSURLRequest *request) {
    NSString *legacyPath = ApolloHoustonNormalizedPath(request.URL.path);
    return legacyPath ? ApolloHoustonEndpoint(ApolloHoustonMethod(request), legacyPath) : nil;
}

// A form-encoded body as a dictionary, or nil when it isn't text.
static NSDictionary<NSString *, NSString *> *ApolloHoustonForm(NSData *body) {
    if (body.length == 0 || body.length > kApolloHoustonMaxFormBytes) return nil;
    NSString *text = [[NSString alloc] initWithData:body encoding:NSUTF8StringEncoding];
    if (!text) return nil;
    NSMutableDictionary<NSString *, NSString *> *form = [NSMutableDictionary dictionary];
    for (NSString *pair in [text componentsSeparatedByString:@"&"]) {
        if (pair.length == 0) continue;
        NSRange equals = [pair rangeOfString:@"="];
        NSString *name = equals.location == NSNotFound ? pair : [pair substringToIndex:equals.location];
        NSString *value = equals.location == NSNotFound ? @"" : [pair substringFromIndex:NSMaxRange(equals)];
        name = [[name stringByReplacingOccurrencesOfString:@"+" withString:@" "] stringByRemovingPercentEncoding];
        value = [[value stringByReplacingOccurrencesOfString:@"+" withString:@" "] stringByRemovingPercentEncoding];
        if (name.length) form[name] = value ?: @"";
    }
    return form;
}

// A POST's body as ApolloHoustonProtocol can get at it: the copy the resume
// hook attached, else the request's own body or body stream (NSURLSession
// turns HTTPBody into a stream before a URL protocol sees the request).
static NSData *ApolloHoustonRequestBody(NSURLRequest *request) {
    NSData *attached = [NSURLProtocol propertyForKey:kApolloHoustonFormBodyKey inRequest:request];
    if ([attached isKindOfClass:[NSData class]]) return attached;
    if (request.HTTPBody) return request.HTTPBody;
    NSInputStream *stream = request.HTTPBodyStream;
    if (!stream) return nil;
    NSMutableData *body = [NSMutableData data];
    uint8_t buffer[4096];
    [stream open];
    while (body.length <= kApolloHoustonMaxFormBytes) {
        NSInteger count = [stream read:buffer maxLength:sizeof(buffer)];
        if (count <= 0) break;
        [body appendBytes:buffer length:(NSUInteger)count];
    }
    [stream close];
    return body;
}

// Whether a "load more" form asks for one of Houston's own stubs. Their IDs
// start with "hz-" (spec/endpoints/morechildren.md "The stub's key"); a stub
// from a thread the usual route loaded is Reddit's, and only Reddit can
// answer it.
static BOOL ApolloHoustonFormHasHoustonStub(NSDictionary<NSString *, NSString *> *form) {
    return [form[@"children"] hasPrefix:@"hz-"] || [form[@"id"] hasPrefix:@"t1_hz-"];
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
    if (!sHoustonClass || !request.URL) return nil;
    if (![request.URL.host isEqualToString:@"oauth.reddit.com"] && ![request.URL.host isEqualToString:@"www.reddit.com"]) return nil;
    // With Use GraphQL off, only a "load more" can still be Houston's (below),
    // so every other request leaves here without being looked at.
    if (!sHoustonEnabled && [request.URL.path rangeOfString:@"/api/morechildren"].location == NSNotFound) return nil;
    NSString *endpoint = ApolloHoustonEndpointForRequest(request);
    if (!endpoint) return nil;
    if ([NSURLProtocol propertyForKey:kApolloHoustonBypassKey inRequest:request]) return nil;
    BOOL ownStub = NO;
    if ([endpoint isEqualToString:kApolloHoustonInfoEndpoint]) {
        // Only lookups by fullname (`id`). /api/info.json also takes `sr_name`
        // (subreddits) and `url` (posts linking a URL), which Houston doesn't
        // answer yet; it would treat them as an empty `id` and reply with an
        // empty listing.
        NSDictionary *query = ApolloHoustonQuery(request.URL);
        if ([query[@"id"] length] == 0 || query[@"sr_name"] || query[@"url"]) {
            if (log) {
                ApolloLog(@"[Houston] not claiming %@ %@: not an id lookup (query keys: %@)", request.URL.host, endpoint,
                          [[query allKeys] componentsJoinedByString:@","]);
            }
            return nil;
        }
    } else if ([endpoint isEqualToString:kApolloHoustonMoreChildrenEndpoint]) {
        // Only a "load more" for one of Houston's own stubs, which the resume
        // hook marks by attaching the form (ApolloHoustonClaimRequest). The
        // resume hook's own call still has the body to read.
        NSData *body = [NSURLProtocol propertyForKey:kApolloHoustonFormBodyKey inRequest:request] ?: request.HTTPBody;
        if (!ApolloHoustonFormHasHoustonStub(ApolloHoustonForm(body))) return nil;
        ownStub = YES;
    }
    // One of Houston's own stubs goes to Houston whatever its state (switched
    // off since the thread loaded, paused, stopped): Reddit doesn't know the
    // stub and answers HTTP 400, which Apollo shows as "Reply was deleted" in
    // the row's place. Houston answers it, or the request fails and the row
    // stays (-runDeclinedWithCode:reason:).
    if (!ownStub && (!sHoustonEnabled || sHoustonStaleHash || CFAbsoluteTimeGetCurrent() < sHoustonPausedUntil)) return nil;
    if (ApolloWebJSONRequestIsInternal(request.URL)) {
        if (log) ApolloLog(@"[Houston] not claiming %@ %@: an internal (rewritten) request", request.URL.host, endpoint);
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
                      endpoint, bearer.length ? (ApolloWebJSONBearerIsSynthetic(bearer) ? @"synthetic" : @"OAuth") : @"none");
        }
        return nil;
    }
    return username;
}

static void ApolloHoustonNoteWrite(NSURLRequest *request);
static void ApolloHoustonNoteUnclaimed(NSURLRequest *request);

NSURLRequest *ApolloHoustonClaimRequest(NSURLRequest *request) {
    ApolloHoustonNoteWrite(request);
    NSString *username = ApolloHoustonAccountForRequest(request, YES);
    if (!username) {
        ApolloHoustonNoteUnclaimed(request);
        return nil;
    }
    ApolloLog(@"[Houston] claiming %@ %@ (query keys: %@)", request.URL.host, ApolloHoustonEndpointForRequest(request),
              [[ApolloHoustonQuery(request.URL) allKeys] componentsJoinedByString:@","]);
    // A POST's form goes along as a property: NSURLSession hands a URL
    // protocol the request without its HTTPBody.
    if (request.HTTPBody.length && [ApolloHoustonMethod(request) isEqualToString:@"POST"]) {
        NSMutableURLRequest *withForm = [request mutableCopy];
        [NSURLProtocol setProperty:request.HTTPBody forKey:kApolloHoustonFormBodyKey inRequest:withForm];
        return withForm;
    }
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
                   @"fallbackOK": @0, @"fallbackFailed": @0, @"noRoute": @0, @"cancelled": @0, @"joined": @0,
                   @"lastDeclineAt": @0.0} mutableCopy];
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

// Makes Houston forget `fullnames` for `username`'s account. Returns whether
// it was asked to (an API-Key-Free account, and a Houston that can forget).
static BOOL ApolloHoustonForget(NSString *username, NSArray<NSString *> *fullnames) {
    SEL selector = @selector(forgetFullnames:forAccount:);
    if (!sHoustonClass || fullnames.count == 0 || ![sHoustonClass respondsToSelector:selector]) return NO;
    // Only an API-Key-Free account has Houston answering for it.
    if (username.length == 0 || ApolloWebSessionFor(username) == nil) return NO;
    // The same account key ApolloHoustonExecuteRun gives Houston.
    NSString *account = [username lowercaseString];
    void (*send)(id, SEL, NSArray *, NSString *) = (void (*)(id, SEL, NSArray *, NSString *))objc_msgSend;
    send(sHoustonClass, selector, fullnames, account);
    return YES;
}

void ApolloHoustonForgetForActiveAccount(NSArray<NSString *> *fullnames) {
    // Done even with Use GraphQL off: the store may still hold copies from
    // before. ApolloActiveWebSessionUsername alone is the active account of
    // any kind; ApolloHoustonForget checks for an API-Key-Free session.
    if (ApolloHoustonForget(ApolloActiveWebSessionUsername(), fullnames)) {
        ApolloLog(@"[Houston] forgot %lu thing(s) for the active account", (unsigned long)fullnames.count);
    }
}

// Subreddit fullnames by lowercased name, from the subreddits Houston has
// answered for. /api/subscribe can name subreddits by `sr_name` instead of
// `sr`, and Houston only forgets by fullname. Only a subreddit Houston has
// answered can be in its store, so this holds every one it could need to
// forget. Capped; emptied when full.
static NSMutableDictionary<NSString *, NSString *> *ApolloHoustonSubredditFullnames(void) {
    static NSMutableDictionary *names;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ names = [NSMutableDictionary dictionary]; });
    return names;
}

static void ApolloHoustonNoteSubreddit(id thing) {
    if (![thing isKindOfClass:[NSDictionary class]] || ![thing[@"kind"] isEqual:@"t5"]) return;
    NSDictionary *data = [thing[@"data"] isKindOfClass:[NSDictionary class]] ? thing[@"data"] : nil;
    NSString *name = data[@"display_name"], *fullname = data[@"name"];
    if (![name isKindOfClass:[NSString class]] || ![fullname isKindOfClass:[NSString class]] ||
        name.length == 0 || ![fullname hasPrefix:@"t5_"]) return;
    NSMutableDictionary *names = ApolloHoustonSubredditFullnames();
    @synchronized (names) {
        if (names.count >= 1000) [names removeAllObjects];
        names[name.lowercaseString] = fullname;
    }
}

// Notes the subreddits in a reply to /r/<sub>/about.json (one t5 thing) or
// /api/info.json (a listing that may hold t5 things).
static void ApolloHoustonNoteSubreddits(NSString *endpoint, NSData *body) {
    BOOL about = [endpoint isEqualToString:@"/r/<sub>/about.json"];
    if (!about && ![endpoint isEqualToString:kApolloHoustonInfoEndpoint]) return;
    id json = body.length ? [NSJSONSerialization JSONObjectWithData:body options:0 error:NULL] : nil;
    if (![json isKindOfClass:[NSDictionary class]]) return;
    if (about) {
        ApolloHoustonNoteSubreddit(json);
        return;
    }
    NSDictionary *data = [json[@"data"] isKindOfClass:[NSDictionary class]] ? json[@"data"] : nil;
    NSArray *children = [data[@"children"] isKindOfClass:[NSArray class]] ? data[@"children"] : nil;
    for (id child in children) ApolloHoustonNoteSubreddit(child);
}

// Subscription states written in the last few minutes, by "account|t5_…" and
// "account|name". GraphQL reads lag a subscribe or unsubscribe by 1–3 s while
// the legacy routes are current at once, and Apollo reads the subreddit again
// right after the write (the subreddit header reloads about.json within
// milliseconds). So a Houston reply in that window carries the state from
// before the write, and Houston's store and the header's info cache keep it.
// So Houston's subreddit replies get the state the write left for as long as
// Houston can keep a subreddit (10 minutes). Only writes Reddit accepted are
// recorded, so a failed one changes nothing.
static const NSTimeInterval kApolloHoustonWrittenSubscriptionLifetime = 600;

static NSMutableDictionary<NSString *, NSArray *> *ApolloHoustonWrittenSubscriptions(void) {
    static NSMutableDictionary *written;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ written = [NSMutableDictionary dictionary]; });
    return written;
}

static void ApolloHoustonRecordSubscriptionWrite(NSString *account, NSArray<NSString *> *keys, BOOL subscribed) {
    if (account.length == 0 || keys.count == 0) return;
    NSString *prefix = [account.lowercaseString stringByAppendingString:@"|"];
    NSArray *entry = @[@(subscribed), @(CFAbsoluteTimeGetCurrent())];
    NSMutableDictionary *written = ApolloHoustonWrittenSubscriptions();
    @synchronized (written) {
        if (written.count >= 500) [written removeAllObjects];
        for (NSString *key in keys) written[[prefix stringByAppendingString:key.lowercaseString]] = entry;
    }
}

// The written state for a subreddit, matched by fullname or name; nil when
// there's no write younger than the lifetime.
static NSNumber *ApolloHoustonWrittenSubscription(NSString *account, NSString *fullname, NSString *name) {
    if (account.length == 0) return nil;
    NSString *prefix = [account.lowercaseString stringByAppendingString:@"|"];
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    NSArray *best = nil;
    NSMutableDictionary *written = ApolloHoustonWrittenSubscriptions();
    @synchronized (written) {
        for (NSString *key in @[fullname ?: @"", name ?: @""]) {
            if (key.length == 0) continue;
            NSString *full = [prefix stringByAppendingString:key.lowercaseString];
            NSArray *entry = written[full];
            if (!entry) continue;
            if (now - [entry[1] doubleValue] > kApolloHoustonWrittenSubscriptionLifetime) {
                [written removeObjectForKey:full];
                continue;
            }
            // Both keys are set by one write; if two writes disagree, the later one wins.
            if (!best || [entry[1] doubleValue] > [best[1] doubleValue]) best = entry;
        }
    }
    return best[0];
}

// Gives the t5 things in a Houston reply to about.json or /api/info.json the
// subscription state a recent write left. Returns the body unchanged when
// nothing applies.
static NSData *ApolloHoustonApplySubscriptionWrites(NSString *account, NSString *endpoint, NSData *body) {
    BOOL about = [endpoint isEqualToString:@"/r/<sub>/about.json"];
    if (!about && ![endpoint isEqualToString:kApolloHoustonInfoEndpoint]) return body;
    NSMutableDictionary *written = ApolloHoustonWrittenSubscriptions();
    @synchronized (written) {
        if (written.count == 0) return body;
    }
    id json = body.length ? [NSJSONSerialization JSONObjectWithData:body options:NSJSONReadingMutableContainers error:NULL] : nil;
    if (![json isKindOfClass:[NSMutableDictionary class]]) return body;
    NSMutableArray *things = [NSMutableArray array];
    if (about) {
        [things addObject:json];
    } else {
        NSDictionary *data = [json[@"data"] isKindOfClass:[NSDictionary class]] ? json[@"data"] : nil;
        NSArray *children = [data[@"children"] isKindOfClass:[NSArray class]] ? data[@"children"] : nil;
        if (children) [things addObjectsFromArray:children];
    }
    NSUInteger changed = 0;
    for (id thing in things) {
        if (![thing isKindOfClass:[NSDictionary class]] || ![thing[@"kind"] isEqual:@"t5"]) continue;
        NSMutableDictionary *data = [thing[@"data"] isKindOfClass:[NSMutableDictionary class]] ? thing[@"data"] : nil;
        NSString *fullname = [data[@"name"] isKindOfClass:[NSString class]] ? data[@"name"] : nil;
        NSString *name = [data[@"display_name"] isKindOfClass:[NSString class]] ? data[@"display_name"] : nil;
        NSNumber *state = ApolloHoustonWrittenSubscription(account, fullname, name);
        if (!state || [data[@"user_is_subscriber"] isEqual:state]) continue;
        data[@"user_is_subscriber"] = state;
        changed++;
    }
    if (changed == 0) return body;
    NSData *patched = [NSJSONSerialization dataWithJSONObject:json options:0 error:NULL];
    if (!patched) return body;
    ApolloLog(@"[Houston] %@: gave %lu subreddit(s) the subscription state a recent write left (GraphQL lags the write)",
              endpoint, (unsigned long)changed);
    return patched;
}

// Votes, saves, hides, edits, replies and subscriptions still go out on the
// usual routes, where Houston never sees them, and Houston answers a post from
// its store for a short while (the post above a thread, /api/info.json) and a
// subreddit's details for longer. So a write that names things makes Houston
// forget them, and the next read fetches them as the write left them: without
// this, voting on a post in a feed and opening it within the store's 30
// seconds would show it without the vote. Called for every Reddit request the
// resume hook sees, where a POST still has its body.
static void ApolloHoustonNoteWrite(NSURLRequest *request) {
    if (!sHoustonClass || !sHoustonHasRun || !request.URL) return;
    if (![ApolloHoustonMethod(request) isEqualToString:@"POST"]) return;
    NSString *path = request.URL.path ?: @"";
    if (![path hasPrefix:@"/api/"] || [path hasPrefix:@"/api/morechildren"]) return;
    NSDictionary<NSString *, NSString *> *form = ApolloHoustonForm(request.HTTPBody);
    if (form.count == 0) return;

    static NSRegularExpression *fullname;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        fullname = [NSRegularExpression regularExpressionWithPattern:@"^t[135]_[0-9a-z]+$" options:0 error:NULL];
    });
    // `id`: vote, save, unsave, hide, unhide, del and the mod actions;
    // `thing_id`: editusertext, and comment (a reply changes its post's
    // comment count); `sr`: subscribe (or `sr_name`, below). Some take a
    // comma-separated list.
    NSMutableOrderedSet<NSString *> *named = [NSMutableOrderedSet orderedSet];
    for (NSString *key in @[@"id", @"thing_id", @"sr"]) {
        for (NSString *one in [form[key] ?: @"" componentsSeparatedByString:@","]) {
            if ([fullname numberOfMatchesInString:one options:0 range:NSMakeRange(0, one.length)] == 1) [named addObject:one];
        }
    }
    // `sr_name`: subscribe by name. Only names Houston has answered for map.
    if (form[@"sr_name"].length) {
        NSMutableDictionary *names = ApolloHoustonSubredditFullnames();
        @synchronized (names) {
            for (NSString *one in [form[@"sr_name"] componentsSeparatedByString:@","]) {
                NSString *fullname = names[[one stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]].lowercaseString];
                if (fullname) [named addObject:fullname];
            }
        }
    }
    if (named.count == 0) return;
    NSString *username = ApolloWebJSONWebSessionUsernameForBearer(ApolloHoustonBearerFromRequest(request));
    if (ApolloHoustonForget(username, named.array)) {
        ApolloLog(@"[Houston] forgot %lu thing(s) a write to %@ names", (unsigned long)named.count, path);
    }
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
        NSString *line = [NSString stringWithFormat:@"%@: %@ answered (avg %.0f ms), declined %@, usual route %@ ok / %@ failed / %@ had none, %@ cancelled, %@ joined another",
                          endpoint[@"path"], endpoint[@"answered"], [endpoint[@"averageMs"] doubleValue],
                          declines.count ? [declines componentsJoinedByString:@", "] : @"0",
                          endpoint[@"fallbackOK"], endpoint[@"fallbackFailed"], endpoint[@"noRoute"] ?: @0, endpoint[@"cancelled"],
                          endpoint[@"joined"]];
        if (endpoint[@"lastDeclineCode"]) {
            NSTimeInterval ago = [[NSDate date] timeIntervalSince1970] - [endpoint[@"lastDeclineAt"] doubleValue];
            line = [line stringByAppendingFormat:@"; last decline %.0f s ago: %@ (%@)", MAX(0, ago),
                    endpoint[@"lastDeclineCode"], endpoint[@"lastDeclineReason"]];
        }
        [lines addObject:line];
    }
    return [lines componentsJoinedByString:@"\n"];
}

// MARK: - Lists Houston is answering

// Listings and threads whose last request Houston answered, as "<account>
// <legacy path>", lowercased. A decline takes one out again, so a list here is
// one whose pages are coming from the GraphQL API right now
// (ApolloHoustonAnswersListing). In memory only, and a path in it is never
// logged. Every access holds @synchronized on the set.
static NSMutableSet<NSString *> *ApolloHoustonAnsweredListings(void) {
    static NSMutableSet *listings;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ listings = [NSMutableSet set]; });
    return listings;
}

// More listings and threads than anyone opens in a launch; past it the record
// starts over, and the lists it forgets wait for a rate limit like any other.
static const NSUInteger kApolloHoustonMaxAnsweredListings = 256;

// The record's key for a listing or a thread Houston has an endpoint for, or
// nil. `path` in any form a request or RedditKit writes it
// ("/r/apple/hot.json", "r/apple/hot", "comments/abc123.json"). A thread is
// keyed by its post, whether it was asked for whole or at one comment.
static NSString *ApolloHoustonListingKey(NSString *username, NSString *path) {
    if (username.length == 0 || path.length == 0) return nil;
    NSString *legacyPath = ApolloHoustonNormalizedPath([path hasPrefix:@"/"] ? path : [@"/" stringByAppendingString:path]);
    NSString *endpoint = legacyPath ? ApolloHoustonEndpoint(@"GET", legacyPath) : nil;
    if ([endpoint isEqualToString:kApolloHoustonThreadEndpoint] || [endpoint isEqualToString:kApolloHoustonSingleThreadEndpoint]) {
        // "/comments/<post>.json" or "/comments/<post>/_/<comment>.json"
        NSArray<NSString *> *segments = [[legacyPath stringByDeletingPathExtension] componentsSeparatedByString:@"/"];
        legacyPath = [NSString stringWithFormat:@"/comments/%@.json", segments[2]];
    } else if (![endpoint isEqualToString:kApolloHoustonSubredditListingEndpoint] && ![endpoint isEqualToString:kApolloHoustonPopularEndpoint]) {
        return nil;
    }
    return [NSString stringWithFormat:@"%@ %@", username.lowercaseString, legacyPath.lowercaseString];
}

// A request for `legacyPath` on `username`'s account ended: answered
// (`declineCode` nil) or declined. A `rate-limited` or `stale-hash` decline is
// about Houston, not the listing: it pauses or stops Houston, which
// ApolloHoustonAnswersListing reads for itself, and the record stays for when
// Houston is back. Requests ending out of order can leave the older one's
// outcome; the next request for the listing corrects it.
static void ApolloHoustonNoteListing(NSString *username, NSString *legacyPath, NSString *declineCode) {
    if ([declineCode isEqualToString:@"rate-limited"] || [declineCode isEqualToString:@"stale-hash"]) return;
    NSString *key = ApolloHoustonListingKey(username, legacyPath);
    if (!key) return;
    NSMutableSet *listings = ApolloHoustonAnsweredListings();
    @synchronized (listings) {
        if (declineCode) {
            [listings removeObject:key];
            return;
        }
        if (listings.count >= kApolloHoustonMaxAnsweredListings) [listings removeAllObjects];
        [listings addObject:key];
    }
}

// A listing or thread request Houston isn't taking (Use GraphQL off, paused or
// stopped) goes out by its usual route, so what's on screen for it afterwards
// isn't Houston's: a thread loaded that way has Reddit's own "load more"
// stubs, which only the cookie can ask for. Take it out of the record. Not for
// a request Houston declined and sent on (marked to bypass it): the decline
// already decided that (ApolloHoustonNoteListing). Called for every request
// the resume hook doesn't claim, so it leaves on the first thing that rules
// one out, and does nothing until Houston has answered something.
static void ApolloHoustonNoteUnclaimed(NSURLRequest *request) {
    if (!sHoustonHasRun || !request.URL) return;
    if (![request.URL.host isEqualToString:@"oauth.reddit.com"] && ![request.URL.host isEqualToString:@"www.reddit.com"]) return;
    if ([NSURLProtocol propertyForKey:kApolloHoustonBypassKey inRequest:request]) return;
    NSString *endpoint = ApolloHoustonEndpointForRequest(request);
    if (![endpoint isEqualToString:kApolloHoustonSubredditListingEndpoint] && ![endpoint isEqualToString:kApolloHoustonPopularEndpoint] &&
        ![endpoint isEqualToString:kApolloHoustonThreadEndpoint] && ![endpoint isEqualToString:kApolloHoustonSingleThreadEndpoint]) return;
    if (ApolloWebJSONRequestIsInternal(request.URL)) return;
    NSString *username = ApolloWebJSONWebSessionUsernameForBearer(ApolloHoustonBearerFromRequest(request));
    ApolloHoustonNoteListing(username, request.URL.path, @"unclaimed");
}

BOOL ApolloHoustonAnswersListing(NSString *path, NSString *username) {
    if (ApolloHoustonCurrentState() != ApolloHoustonStateRunning) return NO;
    NSString *key = ApolloHoustonListingKey(username, path);
    if (!key) return NO;
    NSMutableSet *listings = ApolloHoustonAnsweredListings();
    @synchronized (listings) {
        return [listings containsObject:key];
    }
}

#if APOLLO_SIM_BUILD
// How many of the next requests the debug bridge wants declined. Guarded by
// @synchronized on the answered-listings set, which is always there.
static NSInteger sHoustonSimDeclines = 0;

void ApolloHoustonSimDeclineNext(NSInteger count) {
    @synchronized (ApolloHoustonAnsweredListings()) {
        sHoustonSimDeclines = MAX(0, count);
    }
}

static BOOL ApolloHoustonSimTakeDecline(void) {
    @synchronized (ApolloHoustonAnsweredListings()) {
        if (sHoustonSimDeclines <= 0) return NO;
        sHoustonSimDeclines--;
        return YES;
    }
}
#endif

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
// A POST's body, read once in -startLoading: Houston's `form` comes from it,
// and a declined request needs it back to go out on the usual route.
@property (nonatomic, copy) NSData *formBody;
@property (atomic, strong) ApolloHoustonRun *run;
// Whether a "load more" request has had its one retry after a `failed` decline.
@property (nonatomic) BOOL retriedAfterFailure;
- (void)runAnsweredWithStatus:(NSInteger)status body:(NSData *)body;
- (void)runDeclinedWithCode:(NSString *)code reason:(NSString *)reason;
@end

@interface ApolloHoustonRun : NSObject
@property (nonatomic, copy) NSURLRequest *request;
@property (nonatomic, copy) NSString *username;
@property (nonatomic, copy) NSString *method;
// What Houston gets as `path`, and the endpoint's name for logs and status.
@property (nonatomic, copy) NSString *legacyPath;
@property (nonatomic, copy) NSString *endpoint;
@property (nonatomic, copy) NSDictionary<NSString *, NSString *> *query;
// A POST's form; nil for a GET.
@property (nonatomic, copy) NSDictionary<NSString *, NSString *> *form;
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

static NSString *ApolloHoustonRunKey(NSString *account, NSString *method, NSString *legacyPath, NSDictionary<NSString *, NSString *> *query,
                                     NSDictionary<NSString *, NSString *> *form, BOOL withoutIDs) {
    NSMutableArray<NSString *> *pairs = [NSMutableArray array];
    for (NSString *name in [[query allKeys] sortedArrayUsingSelector:@selector(compare:)]) {
        if (withoutIDs && [name isEqualToString:@"id"]) continue;
        [pairs addObject:[NSString stringWithFormat:@"%@=%@", name, query[name]]];
    }
    NSMutableArray<NSString *> *fields = [NSMutableArray array];
    for (NSString *name in [[form allKeys] sortedArrayUsingSelector:@selector(compare:)]) {
        [fields addObject:[NSString stringWithFormat:@"%@=%@", name, form[name]]];
    }
    return [NSString stringWithFormat:@"%@|%@ %@?%@#%@", account.lowercaseString, method, legacyPath,
            [pairs componentsJoinedByString:@"&"], [fields componentsJoinedByString:@"&"]];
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
    NSString *method = ApolloHoustonMethod(request);
    NSString *legacyPath = ApolloHoustonNormalizedPath(request.URL.path) ?: @"";
    NSString *endpoint = ApolloHoustonEndpointForRequest(request);
    BOOL isLookup = [endpoint isEqualToString:kApolloHoustonInfoEndpoint];
    NSDictionary *query = ApolloHoustonQuery(request.URL);
    NSDictionary *form = [method isEqualToString:@"POST"] ? (ApolloHoustonForm(protocol.formBody) ?: @{}) : nil;
    NSArray<NSString *> *ids = isLookup ? ApolloHoustonLookupIDs(query) : @[];
    NSString *key = ApolloHoustonRunKey(username ?: @"", method, legacyPath, query, form, NO);
    NSString *lookupKey = isLookup ? ApolloHoustonRunKey(username ?: @"", method, legacyPath, query, nil, YES) : nil;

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
            run.method = method;
            run.legacyPath = legacyPath;
            run.endpoint = endpoint;
            run.query = query;
            run.form = form;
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
        ApolloLog(@"[Houston] %@ (%lu ids): %@ a request already under way (%lu ids)", endpoint, (unsigned long)ids.count,
                  protocol.sliceIDs ? @"its IDs are all in" : @"the same as", (unsigned long)run.ids.count);
        ApolloHoustonRecordCount(endpoint, @"joined");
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
    ApolloHoustonNoteListing(run.username, run.legacyPath, code.length ? code : @"unexpected");
    for (ApolloHoustonProtocol *protocol in ApolloHoustonFinishRun(run)) {
        [protocol runDeclinedWithCode:code reason:reason];
    }
}

static void ApolloHoustonExecuteRun(ApolloHoustonRun *run) {
    CFAbsoluteTime started = run.started;
    CFAbsoluteTime deadline = run.deadline;
    NSString *username = run.username;
    sHoustonHasRun = YES;
    // `endpoint` is what the logs name the request by: the path itself can
    // hold a subreddit or a post.
    NSString *endpoint = run.endpoint;
    NSDictionary *query = run.query;
    NSMutableDictionary *input = [@{
        @"account": [username lowercaseString] ?: @"",
        @"username": username ?: @"",
        @"method": run.method ?: @"GET",
        @"path": run.legacyPath ?: @"",
        @"query": query,
    } mutableCopy];
    if (run.form) input[@"form"] = run.form;
    // The request as the logs name it: its endpoint, with a lookup's ID count.
    NSString *label = run.ids.count ? [NSString stringWithFormat:@"%@ (%lu ids)", endpoint, (unsigned long)run.ids.count] : endpoint;

#if APOLLO_SIM_BUILD
    if (ApolloHoustonSimTakeDecline()) {
        ApolloLog(@"[Houston] %@: declined failed (the debug bridge asked for it); using the usual route", label);
        ApolloHoustonRunDeclined(run, @"failed", @"declined by the debug bridge");
        return;
    }
#endif

    NSString *bearer = nil;
    // Why a request that didn't get a reply or a decline takes the usual route
    // (the tweak's own decline codes, ApolloHouston.h).
    NSString *giveUpCode = @"unexpected";
    NSString *giveUpReason = [NSString stringWithFormat:@"no answer after %ld rounds", (long)kApolloHoustonMaxRounds];
    for (NSInteger round = 1; round <= kApolloHoustonMaxRounds; round++) {
        if (ApolloHoustonRunAbandoned(run)) {
            ApolloLog(@"[Houston] %@: every request waiting on it was cancelled; stopped after %ld round(s)", label, (long)round - 1);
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
            // Only a page of posts counts as an answer (a reply with an
            // error status would be the listing failing).
            ApolloHoustonNoteListing(run.username, run.legacyPath, status.integerValue < 300 ? nil : @"status");
            if (status.integerValue < 300) {
                body = ApolloHoustonApplySubscriptionWrites(run.username, endpoint, body);
                ApolloHoustonNoteSubreddits(endpoint, body);
            }
            NSArray<ApolloHoustonProtocol *> *waiting = ApolloHoustonFinishRun(run);
            ApolloLog(@"[Houston] %@: reply %@ after %ld round(s), %lu bytes, %.0f ms, for %lu request(s)", label, status,
                      (long)round, (unsigned long)body.length, (CFAbsoluteTimeGetCurrent() - started) * 1000,
                      (unsigned long)waiting.count);
            for (ApolloHoustonProtocol *protocol in waiting) {
                [protocol runAnsweredWithStatus:status.integerValue body:body];
            }
            return;
        }

        if ([kind isEqualToString:@"decline"]) {
            NSString *code = output[@"code"];
            // The reason as the status screen shows it: Houston's reasons can
            // quote Reddit's error text and name the thing declined.
            ApolloLog(@"[Houston] %@: declined %@ (%@) after %ld round(s); using the usual route", label, code,
                      ApolloHoustonDisplayReason(output[@"reason"]), (long)round);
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
            ApolloLog(@"[Houston] %@: unexpected output kind %@; using the usual route", endpoint, kind);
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
            ApolloLog(@"[Houston] %@: no website token for the account; using the usual route", endpoint);
            giveUpCode = @"no-token";
            giveUpReason = @"couldn't get a GraphQL token for the account";
            break;
        }

        NSTimeInterval remaining = deadline - CFAbsoluteTimeGetCurrent();
        if (remaining < 1) {
            ApolloLog(@"[Houston] %@: out of time after %ld round(s), %.0f ms; using the usual route", label, (long)round,
                      (CFAbsoluteTimeGetCurrent() - started) * 1000);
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
    if (take) ApolloLog(@"[Houston] protocol taking %@ %@", request.URL.host, ApolloHoustonEndpointForRequest(request));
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
    if ([ApolloHoustonMethod(self.request) isEqualToString:@"POST"]) self.formBody = ApolloHoustonRequestBody(self.request);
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
        if (wasWaiting) ApolloHoustonRecordCount(ApolloHoustonEndpointForRequest(self.request), @"cancelled");
    }
    [self.fallbackTask cancel];
    self.fallbackTask = nil;
}

- (void)runAnsweredWithStatus:(NSInteger)status body:(NSData *)body {
    NSString *endpoint = ApolloHoustonEndpointForRequest(self.request);
    NSData *answer = body;
    if (self.sliceIDs) {
        answer = ApolloHoustonCutListing(body, self.sliceIDs);
        if (!answer) {
            ApolloLog(@"[Houston] %@ (%lu ids): couldn't cut this lookup's reply from the shared one; using the usual route",
                      endpoint, (unsigned long)self.sliceIDs.count);
            ApolloHoustonRecordDecline(endpoint, @"unexpected", @"couldn't cut the reply from a shared lookup");
            [self sendThroughUsualRoute];
            return;
        }
        ApolloLog(@"[Houston] %@ (%lu ids): reply cut from the shared lookup, %lu of %lu bytes", endpoint,
                  (unsigned long)self.sliceIDs.count, (unsigned long)answer.length, (unsigned long)body.length);
    }
    ApolloHoustonRecordAnswer(endpoint, self.started);
    [self deliverStatus:status body:answer];
}

- (void)runDeclinedWithCode:(NSString *)code reason:(NSString *)reason {
    NSString *endpoint = ApolloHoustonEndpointForRequest(self.request);
    // A smaller lookup that joined a bigger one tries Houston on its own when
    // the bigger one declined over something this one may not hold: a
    // subreddit Houston can't answer (`unsupported`, e.g. a followed user's
    // profile) or a missing one (`not-found`). Any other decline would repeat.
    BOOL retryAlone = self.sliceIDs && ([code isEqual:@"unsupported"] || [code isEqual:@"not-found"]) &&
        !self.stopped && self.deadline - CFAbsoluteTimeGetCurrent() >= 1 && ApolloHoustonAccountForRequest(self.request, NO);
    if (retryAlone) {
        ApolloLog(@"[Houston] %@ (%lu ids): the lookup it joined declined %@; trying its own", endpoint,
                  (unsigned long)self.sliceIDs.count, code);
        ApolloHoustonJoinOrStartRun(self, self.deadline);
        return;
    }
    ApolloHoustonRecordDecline(endpoint, code, reason);
    if ([endpoint isEqualToString:kApolloHoustonMoreChildrenEndpoint]) {
        // A `failed` decline is a network error, an HTTP error or a reply
        // without the data: often gone on a second try. With no usual route
        // to fall back on, try once more before failing the row. Other codes
        // would decline again (`rate-limited` pauses Houston).
        if ([code isEqual:@"failed"] && !self.retriedAfterFailure && !self.stopped &&
            self.deadline - CFAbsoluteTimeGetCurrent() >= 1 && ApolloHoustonAccountForRequest(self.request, NO)) {
            self.retriedAfterFailure = YES;
            ApolloLog(@"[Houston] %@: declined failed; trying once more", endpoint);
            ApolloHoustonRecordCount(endpoint, @"retried");
            ApolloHoustonJoinOrStartRun(self, self.deadline);
            return;
        }
        // Only Houston's own stubs get here (ApolloHoustonAccountForRequest),
        // and they have no usual route: Reddit answers HTTP 400 for an ID it
        // never issued, RedditKit hands Apollo an empty result, and Apollo
        // replaces the row with "Reply was deleted". A failed request leaves
        // the row as it is; a pull to refresh loads the thread again with
        // stubs Houston knows.
        ApolloLog(@"[Houston] %@: no usual route for one of Houston's own stubs; failing the request", endpoint);
        ApolloHoustonRecordCount(endpoint, @"noRoute");
        NSError *error = [NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorResourceUnavailable userInfo:nil];
        [self onClientThread:^{
            [self.client URLProtocol:self didFailWithError:error];
        }];
        return;
    }
    [self sendThroughUsualRoute];
}

- (void)sendThroughUsualRoute {
    if (self.stopped) return;
    NSMutableURLRequest *request = [self.request mutableCopy];
    [NSURLProtocol setProperty:@YES forKey:kApolloHoustonBypassKey inRequest:request];
    if (self.formBody) {
        // This copy has no body (see -startLoading), and the usual route needs it.
        request.HTTPBody = self.formBody;
        [NSURLProtocol removePropertyForKey:kApolloHoustonFormBodyKey inRequest:request];
    }
    NSString *endpoint = ApolloHoustonEndpointForRequest(request);
    __weak __typeof(self) weakSelf = self;
    NSURLSessionDataTask *task = [ApolloHoustonFallbackSession() dataTaskWithRequest:request
                                                                   completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        NSInteger status = [response isKindOfClass:[NSHTTPURLResponse class]] ? ((NSHTTPURLResponse *)response).statusCode : 0;
        ApolloHoustonRecordCount(endpoint, (error || status >= 400) ? @"fallbackFailed" : @"fallbackOK");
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

// Every RedditKit subscribe call (Apollo's own buttons by `sr`, the subreddit
// header's Join button by `sr_name`, bulk subscribes) goes through this
// method, whose completion is ^(NSError *): nil when Reddit accepted it. On
// success the subreddits are recorded as written (see
// ApolloHoustonWrittenSubscriptions) and forgotten again: the forget when the
// write was sent can race a read that lands while it's in flight.
%hook RDKClient

- (id)basicPostTaskWithPath:(id)path parameters:(id)parameters completion:(id)completion {
    if (![path isKindOfClass:[NSString class]] || ![parameters isKindOfClass:[NSDictionary class]]) return %orig;
    NSString *route = [path stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"/"]];
    if (![route isEqualToString:@"api/subscribe"]) return %orig;
    NSString *action = parameters[@"action"];
    if (!([action isEqual:@"sub"] || [action isEqual:@"unsub"])) return %orig;
    BOOL subscribed = [action isEqual:@"sub"];

    // The subreddits the write names, as fullnames and as names.
    NSMutableOrderedSet<NSString *> *keys = [NSMutableOrderedSet orderedSet];
    NSMutableArray<NSString *> *fullnames = [NSMutableArray array];
    NSCharacterSet *space = [NSCharacterSet whitespaceCharacterSet];
    NSString *sr = [parameters[@"sr"] isKindOfClass:[NSString class]] ? parameters[@"sr"] : @"";
    for (NSString *raw in [sr componentsSeparatedByString:@","]) {
        NSString *one = [raw stringByTrimmingCharactersInSet:space];
        if ([one hasPrefix:@"t5_"]) {
            [keys addObject:one];
            [fullnames addObject:one];
        }
    }
    NSString *srName = [parameters[@"sr_name"] isKindOfClass:[NSString class]] ? parameters[@"sr_name"] : @"";
    NSMutableDictionary *names = ApolloHoustonSubredditFullnames();
    for (NSString *raw in [srName componentsSeparatedByString:@","]) {
        NSString *one = [raw stringByTrimmingCharactersInSet:space].lowercaseString;
        if (one.length == 0) continue;
        [keys addObject:one];
        NSString *fullname;
        @synchronized (names) { fullname = names[one]; }
        if (fullname) {
            [keys addObject:fullname];
            [fullnames addObject:fullname];
        }
    }
    id user = ApolloSendObject(self, @selector(currentUser));
    id usernameValue = ApolloSendObject(user, @selector(username));
    NSString *username = [usernameValue isKindOfClass:[NSString class]] ? [usernameValue copy] : nil;
    if (keys.count == 0 || username.length == 0) return %orig;

    NSArray<NSString *> *recorded = keys.array;
    void (^original)(NSError *) = completion;
    void (^wrapped)(NSError *) = ^(NSError *error) {
        if (![error isKindOfClass:[NSError class]]) {
            ApolloHoustonRecordSubscriptionWrite(username, recorded, subscribed);
            if (fullnames.count) ApolloHoustonForget(username, fullnames);
            ApolloLog(@"[Houston] recorded a successful %@ (%lu key(s)) for Houston's subreddit replies",
                      subscribed ? @"subscribe" : @"unsubscribe", (unsigned long)recorded.count);
        }
        if (original) original(error);
    };
    return %orig(path, parameters, wrapped);
}

%end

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
    ApolloLog(@"[Houston] hook installed (API-Key-Free accounts' lookups, subreddit listings and threads via GraphQL)");
}
