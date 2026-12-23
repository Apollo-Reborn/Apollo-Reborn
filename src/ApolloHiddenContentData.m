#import "ApolloHiddenContentData.h"
#import "ApolloCommon.h"
#import "ApolloDeletedCommentsData.h"
#import "ApolloImageUploadHost.h"
#import "ApolloState.h"
#import "ApolloAccountCredentials.h"
#import "ApolloWebJSON.h"
#import "ApolloWebJSONRoutes.h"

// Soft cap on total items pulled per source so a prolific account can't turn
// one tap into thousands of requests; truncation is logged, not silent.
static NSUInteger const kApolloHiddenContentPageSize = 100;
static NSUInteger const kApolloHiddenContentLiveListingCap = 1000;   // 10 pages
static NSUInteger const kApolloHiddenContentArcticCap = 500;         // 5 pages
static NSUInteger const kApolloHiddenContentInfoBatchSize = 100;     // Reddit /api/info limit
static NSTimeInterval const kApolloHiddenContentRequestTimeout = 15.0;
static NSTimeInterval const kApolloHiddenContentCacheTTL = 3600.0;

@implementation ApolloHiddenContentItem
@end

#pragma mark - Result cache

@interface ApolloHiddenContentCacheEntry : NSObject
@property (nonatomic, copy) NSArray<ApolloHiddenContentItem *> *items;
@property (nonatomic) NSTimeInterval expiresAt;
@end
@implementation ApolloHiddenContentCacheEntry
@end

static NSMutableDictionary<NSString *, ApolloHiddenContentCacheEntry *> *sApolloHiddenContentCache;

static NSObject *ApolloHiddenContentCacheLock(void) {
    static NSObject *lock;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ lock = [NSObject new]; });
    return lock;
}

static NSArray<ApolloHiddenContentItem *> *ApolloHiddenContentCachedResult(NSString *cacheKey) {
    @synchronized (ApolloHiddenContentCacheLock()) {
        ApolloHiddenContentCacheEntry *entry = sApolloHiddenContentCache[cacheKey];
        if (!entry) return nil;
        if ([NSDate timeIntervalSinceReferenceDate] > entry.expiresAt) {
            [sApolloHiddenContentCache removeObjectForKey:cacheKey];
            return nil;
        }
        return entry.items;
    }
}

static void ApolloHiddenContentStoreResult(NSString *cacheKey, NSArray<ApolloHiddenContentItem *> *results) {
    ApolloHiddenContentCacheEntry *entry = [ApolloHiddenContentCacheEntry new];
    entry.items = results;
    entry.expiresAt = [NSDate timeIntervalSinceReferenceDate] + kApolloHiddenContentCacheTTL;
    @synchronized (ApolloHiddenContentCacheLock()) {
        if (!sApolloHiddenContentCache) {
            sApolloHiddenContentCache = [NSMutableDictionary dictionary];
        }
        sApolloHiddenContentCache[cacheKey] = entry;
    }
}

#pragma mark - Shared request helpers

static NSString *ApolloHiddenContentUserAgent(void) {
    return sUserAgent.length > 0 ? sUserAgent : @"ApolloReborn/1.0";
}

// Reddit reads go out as the active account. An API-key account's carry its
// bearer to oauth.reddit.com. An API-Key-Free account has no bearer of its own
// (ApolloActiveAccountRedditBearerToken is nil for it, even when another
// signed-in account's token has been captured), so its reads go to
// www.reddit.com without one and the request chokepoint (Tweak.xm) signs them
// with its web session.
static NSString *ApolloHiddenContentRedditBaseURL(NSString * _Nullable bearerToken) {
    return bearerToken.length > 0 ? @"https://oauth.reddit.com" : @"https://www.reddit.com";
}

static NSMutableURLRequest *ApolloHiddenContentAuthedRequest(NSURL *url, NSString * _Nullable bearerToken) {
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url];
    request.timeoutInterval = kApolloHiddenContentRequestTimeout;
    if (bearerToken.length > 0) {
        [request setValue:[@"Bearer " stringByAppendingString:bearerToken] forHTTPHeaderField:@"Authorization"];
    }
    [request setValue:ApolloHiddenContentUserAgent() forHTTPHeaderField:@"User-Agent"];
    return request;
}

static NSDate *ApolloHiddenContentDateFromCreatedUTC(id createdUTC) {
    double seconds = 0.0;
    if ([createdUTC isKindOfClass:[NSNumber class]]) {
        seconds = [(NSNumber *)createdUTC doubleValue];
    } else if ([createdUTC isKindOfClass:[NSString class]]) {
        seconds = [(NSString *)createdUTC doubleValue];
    }
    return seconds > 0 ? [NSDate dateWithTimeIntervalSince1970:seconds] : nil;
}

static NSString *ApolloHiddenContentLiveListingKind(ApolloHiddenContentKind kind) {
    return kind == ApolloHiddenContentKindPost ? @"submitted" : @"comments";
}

static NSString *ApolloHiddenContentFullNamePrefix(ApolloHiddenContentKind kind) {
    return kind == ApolloHiddenContentKindPost ? @"t3_" : @"t1_";
}

#pragma mark - Live listing (paginated, authenticated)

// Pages through /user/<username>/<listingKind>.json into `fullNames`. A page-1
// error is fatal (an empty live set would misclassify everything as hidden/
// deleted); a later-page error just marks the result incomplete and stops.
// `oldestCreatedUTCSeen` is the oldest created_utc paged through so far -- the
// cutoff below which a later-page failure leaves no live coverage at all.
static void ApolloHiddenContentFetchLiveListingPage(NSString *username, NSString *listingKind, NSString * _Nullable bearerToken,
                                                     NSString * _Nullable after, NSMutableSet<NSString *> *fullNames,
                                                     NSNumber * _Nullable oldestCreatedUTCSeen, ApolloHiddenContentProgress progress,
                                                     void (^completion)(BOOL fatalError, BOOL incomplete, NSNumber * _Nullable oldestCreatedUTCSeen)) {
    if (fullNames.count >= kApolloHiddenContentLiveListingCap) {
        ApolloLog(@"[HiddenContent] Live %@ listing capped at %lu items for u/%@", listingKind, (unsigned long)kApolloHiddenContentLiveListingCap, username);
        completion(NO, NO, oldestCreatedUTCSeen);
        return;
    }

    BOOL isFirstPage = (after.length == 0);

    NSURLComponents *components = [NSURLComponents componentsWithString:
        [NSString stringWithFormat:@"%@/user/%@/%@.json", ApolloHiddenContentRedditBaseURL(bearerToken), username, listingKind]];
    NSMutableArray<NSURLQueryItem *> *queryItems = [@[
        [NSURLQueryItem queryItemWithName:@"limit" value:[NSString stringWithFormat:@"%lu", (unsigned long)kApolloHiddenContentPageSize]],
        [NSURLQueryItem queryItemWithName:@"raw_json" value:@"1"],
    ] mutableCopy];
    if (after.length > 0) {
        [queryItems addObject:[NSURLQueryItem queryItemWithName:@"after" value:after]];
    }
    components.queryItems = queryItems;

    // Real Reddit usernames are URL-safe, but the username can also come from
    // the nav-title fallback in ApolloUsernameFromProfileViewController -- an
    // unexpected character makes componentsWithString: (and thus .URL) return
    // nil, and NSURLSession raises on a nil-URL request.
    NSURL *url = components.URL;
    if (!url) {
        ApolloLog(@"[HiddenContent] Live %@ listing skipped: couldn't build a URL for u/%@", listingKind, username);
        completion(YES, YES, oldestCreatedUTCSeen);
        return;
    }

    NSURLRequest *request = ApolloHiddenContentAuthedRequest(url, bearerToken);
    NSURLSessionDataTask *task = [[NSURLSession sharedSession] dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        NSHTTPURLResponse *http = [response isKindOfClass:[NSHTTPURLResponse class]] ? (NSHTTPURLResponse *)response : nil;
        if (error || !data.length || (http && (http.statusCode < 200 || http.statusCode >= 300))) {
            ApolloLog(@"[HiddenContent] Live %@ listing fetch stopped early on page %@ (status=%ld error=%@)",
                      listingKind, isFirstPage ? @"1" : @"N", (long)http.statusCode, error.localizedDescription ?: @"none");
            dispatch_async(dispatch_get_main_queue(), ^{ completion(isFirstPage, YES, oldestCreatedUTCSeen); });
            return;
        }

        NSDictionary *root = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        NSDictionary *listingData = [root[@"data"] isKindOfClass:[NSDictionary class]] ? root[@"data"] : nil;
        NSArray *children = [listingData[@"children"] isKindOfClass:[NSArray class]] ? listingData[@"children"] : nil;
        NSNumber *newOldestCreatedUTCSeen = oldestCreatedUTCSeen;
        for (id child in children) {
            NSDictionary *childData = [child[@"data"] isKindOfClass:[NSDictionary class]] ? child[@"data"] : nil;
            NSString *name = [childData[@"name"] isKindOfClass:[NSString class]] ? childData[@"name"] : nil;
            if (name.length > 0) [fullNames addObject:name];
            id createdUTC = childData[@"created_utc"];
            NSNumber *createdNumber = [createdUTC isKindOfClass:[NSNumber class]] ? createdUTC : nil;
            if (createdNumber && (!newOldestCreatedUTCSeen || createdNumber.doubleValue < newOldestCreatedUTCSeen.doubleValue)) {
                newOldestCreatedUTCSeen = createdNumber;
            }
        }

        NSString *nextAfter = [listingData[@"after"] isKindOfClass:[NSString class]] ? listingData[@"after"] : nil;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (progress) progress(MIN(1.0, (double)fullNames.count / kApolloHiddenContentLiveListingCap), @"Checking current content");
            if (nextAfter.length > 0 && children.count > 0) {
                ApolloHiddenContentFetchLiveListingPage(username, listingKind, bearerToken, nextAfter, fullNames, newOldestCreatedUTCSeen, progress, completion);
            } else {
                completion(NO, NO, newOldestCreatedUTCSeen);
            }
        });
    }];
    [task resume];
}

static void ApolloHiddenContentFetchLiveFullNames(NSString *username, ApolloHiddenContentKind kind, NSString * _Nullable bearerToken, ApolloHiddenContentProgress progress,
                                                   void (^completion)(NSSet<NSString *> *fullNames, BOOL fatalError, BOOL incomplete, NSNumber * _Nullable oldestCreatedUTCSeen)) {
    NSMutableSet<NSString *> *fullNames = [NSMutableSet set];
    ApolloHiddenContentFetchLiveListingPage(username, ApolloHiddenContentLiveListingKind(kind), bearerToken, nil, fullNames, nil, progress, ^(BOOL fatalError, BOOL incomplete, NSNumber * _Nullable oldestCreatedUTCSeen) {
        completion(fullNames, fatalError, incomplete, oldestCreatedUTCSeen);
    });
}

#pragma mark - Arctic Shift author search (paginated, unauthenticated)

static NSString *ApolloHiddenContentArcticSearchPath(ApolloHiddenContentKind kind) {
    return kind == ApolloHiddenContentKindPost ? @"/api/posts/search" : @"/api/comments/search";
}

// Pages through Arctic Shift's author-search endpoint using `before` (epoch
// seconds of the oldest item seen so far) as the pagination cursor, newest-first.
// Mirrors the live listing's fatal/incomplete split: a page-1 error is fatal,
// a later-page error just marks the pass incomplete.
static void ApolloHiddenContentFetchArcticPage(NSString *username, ApolloHiddenContentKind kind, NSNumber * _Nullable before,
                                                NSMutableArray<NSDictionary *> *items, ApolloHiddenContentProgress progress, void (^completion)(BOOL fatalError, BOOL incomplete)) {
    if (items.count >= kApolloHiddenContentArcticCap) {
        ApolloLog(@"[HiddenContent] Arctic %@ search capped at %lu items for u/%@", ApolloHiddenContentArcticSearchPath(kind), (unsigned long)kApolloHiddenContentArcticCap, username);
        completion(NO, NO);
        return;
    }

    BOOL isFirstPage = (before == nil);

    NSURLComponents *components = [NSURLComponents componentsWithString:
        [@"https://arctic-shift.photon-reddit.com" stringByAppendingString:ApolloHiddenContentArcticSearchPath(kind)]];
    NSMutableArray<NSURLQueryItem *> *queryItems = [@[
        [NSURLQueryItem queryItemWithName:@"author" value:username],
        [NSURLQueryItem queryItemWithName:@"limit" value:[NSString stringWithFormat:@"%lu", (unsigned long)kApolloHiddenContentPageSize]],
        [NSURLQueryItem queryItemWithName:@"sort" value:@"desc"],
        [NSURLQueryItem queryItemWithName:@"md2html" value:@"false"],
    ] mutableCopy];
    if (before) {
        [queryItems addObject:[NSURLQueryItem queryItemWithName:@"before" value:before.stringValue]];
    }
    components.queryItems = queryItems;

    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:components.URL];
    request.timeoutInterval = kApolloHiddenContentRequestTimeout;

    NSURLSessionDataTask *task = [[NSURLSession sharedSession] dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        NSHTTPURLResponse *http = [response isKindOfClass:[NSHTTPURLResponse class]] ? (NSHTTPURLResponse *)response : nil;
        if (error || !data.length || (http && (http.statusCode < 200 || http.statusCode >= 300))) {
            ApolloLog(@"[HiddenContent] Arctic %@ search stopped early on page %@ (status=%ld error=%@)",
                      ApolloHiddenContentArcticSearchPath(kind), isFirstPage ? @"1" : @"N", (long)http.statusCode, error.localizedDescription ?: @"none");
            dispatch_async(dispatch_get_main_queue(), ^{ completion(isFirstPage, YES); });
            return;
        }

        id root = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        NSArray *page = [root isKindOfClass:[NSDictionary class]] && [root[@"data"] isKindOfClass:[NSArray class]] ? root[@"data"] : nil;
        // Arctic Shift can also refuse with HTTP 200 and {"data":null,"error":…}
        // (ApolloDeletedCommentsFetchArcticComments): that isn't "nothing found".
        if (!page) {
            ApolloLog(@"[HiddenContent] Arctic %@ search answered without results on page %@", ApolloHiddenContentArcticSearchPath(kind), isFirstPage ? @"1" : @"N");
            dispatch_async(dispatch_get_main_queue(), ^{ completion(isFirstPage, YES); });
            return;
        }
        NSNumber *oldestSeen = before;
        for (NSDictionary *rawItem in page) {
            if (![rawItem isKindOfClass:[NSDictionary class]]) continue;
            [items addObject:rawItem];
            id createdUTC = rawItem[@"created_utc"];
            NSNumber *createdNumber = [createdUTC isKindOfClass:[NSNumber class]] ? createdUTC : nil;
            if (createdNumber && (!oldestSeen || createdNumber.doubleValue < oldestSeen.doubleValue)) {
                oldestSeen = createdNumber;
            }
        }

        dispatch_async(dispatch_get_main_queue(), ^{
            if (progress) progress(MIN(1.0, (double)items.count / kApolloHiddenContentArcticCap), @"Searching the archive");
            if (page.count >= kApolloHiddenContentPageSize && oldestSeen) {
                ApolloHiddenContentFetchArcticPage(username, kind, oldestSeen, items, progress, completion);
            } else {
                completion(NO, NO);
            }
        });
    }];
    [task resume];
}

// Arctic Shift is shared and rate-limited, and concurrent posts + comments
// searches occasionally trip a transient error on one of them. Searches queue
// up and run one at a time; everything else (the Reddit side) runs in parallel.
// Main thread only.
static NSMutableArray<void (^)(dispatch_block_t done)> *sApolloHiddenContentArcticQueue;
static BOOL sApolloHiddenContentArcticBusy;

static void ApolloHiddenContentArcticRunNext(void) {
    if (sApolloHiddenContentArcticBusy || sApolloHiddenContentArcticQueue.count == 0) return;
    void (^search)(dispatch_block_t) = sApolloHiddenContentArcticQueue.firstObject;
    [sApolloHiddenContentArcticQueue removeObjectAtIndex:0];
    sApolloHiddenContentArcticBusy = YES;
    search(^{
        sApolloHiddenContentArcticBusy = NO;
        ApolloHiddenContentArcticRunNext();
    });
}

static void ApolloHiddenContentFetchArcticItems(NSString *username, ApolloHiddenContentKind kind, ApolloHiddenContentProgress progress,
                                                 void (^completion)(NSArray<NSDictionary *> *items, BOOL fatalError, BOOL incomplete)) {
    if (!sApolloHiddenContentArcticQueue) sApolloHiddenContentArcticQueue = [NSMutableArray array];
    if (sApolloHiddenContentArcticBusy) ApolloLog(@"[HiddenContent] Arctic %@ search queued behind another search", ApolloHiddenContentArcticSearchPath(kind));
    [sApolloHiddenContentArcticQueue addObject:^(dispatch_block_t done) {
        NSMutableArray<NSDictionary *> *items = [NSMutableArray array];
        ApolloHiddenContentFetchArcticPage(username, kind, nil, items, progress, ^(BOOL fatalError, BOOL incomplete) {
            done();
            completion(items, fatalError, incomplete);
        });
    }];
    ApolloHiddenContentArcticRunNext();
}

#pragma mark - Classification (batched /api/info)

// Since about 10-29 oauth.reddit.com answers some API keys' /api/info with
// Reddit's block page, while its /.json form still answers (issue #1687,
// ApolloWebJSONRoutes.h). The request chokepoint sends later lookups by that
// form once one was refused this launch, but not the refused one itself, so
// when Hidden & Deleted's lookup is the first, it's sent once more here by the
// path ApolloOAuthReadPathAfterResponse gives. That's nil for anything but an
// API key's read refused on oauth: an API-Key-Free read moves on by its own
// route table, and a refused /.json form isn't sent again.
static void ApolloHiddenContentSendInfoRequest(NSURLRequest *request, BOOL mayResend,
                                               void (^completion)(NSData * _Nullable data, NSHTTPURLResponse * _Nullable http, NSError * _Nullable error)) {
    NSURLSessionDataTask *task = [[NSURLSession sharedSession] dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        NSHTTPURLResponse *http = [response isKindOfClass:[NSHTTPURLResponse class]] ? (NSHTTPURLResponse *)response : nil;
        NSString *resendPath = mayResend && http ? ApolloOAuthReadPathAfterResponse(@"GET", http.URL.path ?: @"/", http, NULL) : nil;
        NSURLComponents *components = resendPath ? [NSURLComponents componentsWithURL:request.URL resolvingAgainstBaseURL:NO] : nil;
        components.path = resendPath;
        if (components.URL) {
            ApolloLog(@"[HiddenContent] oauth.reddit.com sent Reddit's block page for %@; sending it again as %@", http.URL.path, resendPath);
            NSMutableURLRequest *resend = [request mutableCopy];
            resend.URL = components.URL;
            ApolloHiddenContentSendInfoRequest(resend, NO, completion);
            return;
        }
        completion(data, http, error);
    }];
    [task resume];
}

// Asks /api/info which candidates still resolve live, keyed by fullname to the
// full child object -- ApolloHiddenContentResolveReason needs the live
// author/selftext/body, not just presence. A chunk whose request itself failed
// is reported in `unresolvableFullNames` so the caller can drop those rather
// than guessing.
static void ApolloHiddenContentClassify(NSArray<NSString *> *candidateFullNames, NSString * _Nullable bearerToken, ApolloHiddenContentProgress progress,
                                         void (^completion)(NSDictionary<NSString *, NSDictionary *> *liveChildrenByFullName, NSSet<NSString *> *unresolvableFullNames)) {
    if (candidateFullNames.count == 0) {
        completion(@{}, [NSSet set]);
        return;
    }

    NSMutableArray<NSArray<NSString *> *> *chunks = [NSMutableArray array];
    for (NSUInteger i = 0; i < candidateFullNames.count; i += kApolloHiddenContentInfoBatchSize) {
        NSUInteger length = MIN(kApolloHiddenContentInfoBatchSize, candidateFullNames.count - i);
        [chunks addObject:[candidateFullNames subarrayWithRange:NSMakeRange(i, length)]];
    }

    NSMutableDictionary<NSString *, NSDictionary *> *liveChildren = [NSMutableDictionary dictionary];
    NSMutableSet<NSString *> *unresolvable = [NSMutableSet set];
    dispatch_group_t group = dispatch_group_create();
    NSObject *lock = [NSObject new];

    __block NSUInteger completedChunks = 0;
    for (NSArray<NSString *> *chunk in chunks) {
        dispatch_group_enter(group);
        NSURLComponents *components = [NSURLComponents componentsWithString:
            [ApolloHiddenContentRedditBaseURL(bearerToken) stringByAppendingString:@"/api/info.json"]];
        components.queryItems = @[
            [NSURLQueryItem queryItemWithName:@"id" value:[chunk componentsJoinedByString:@","]],
            [NSURLQueryItem queryItemWithName:@"raw_json" value:@"1"],
        ];
        NSURLRequest *request = ApolloHiddenContentAuthedRequest(components.URL, bearerToken);
        ApolloHiddenContentSendInfoRequest(request, YES, ^(NSData *data, NSHTTPURLResponse *http, NSError *error) {
            BOOL failed = error || !data.length || (http && (http.statusCode < 200 || http.statusCode >= 300));
            if (failed) {
                ApolloLogError(@"[HiddenContent] /api/info chunk of %lu id(s) failed (status=%ld error=%@) -- excluding those item(s) from results this pass",
                          (unsigned long)chunk.count, (long)(http ? http.statusCode : 0), error.localizedDescription ?: @"none");
                @synchronized (lock) {
                    [unresolvable addObjectsFromArray:chunk];
                }
            } else {
                NSDictionary *root = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
                NSDictionary *listingData = [root[@"data"] isKindOfClass:[NSDictionary class]] ? root[@"data"] : nil;
                NSArray *children = [listingData[@"children"] isKindOfClass:[NSArray class]] ? listingData[@"children"] : nil;
                @synchronized (lock) {
                    for (id child in children) {
                        NSDictionary *childData = [child[@"data"] isKindOfClass:[NSDictionary class]] ? child[@"data"] : nil;
                        NSString *name = [childData[@"name"] isKindOfClass:[NSString class]] ? childData[@"name"] : nil;
                        if (name.length > 0) liveChildren[name] = childData;
                    }
                }
            }
            dispatch_async(dispatch_get_main_queue(), ^{
                completedChunks++;
                if (progress) progress(0.75 + 0.24 * completedChunks / chunks.count, @"Checking archived items");
                dispatch_group_leave(group);
            });
        });
    }

    dispatch_group_notify(group, dispatch_get_main_queue(), ^{
        completion(liveChildren, unresolvable);
    });
}

#pragma mark - Reason resolution

// Unrecognized future categories fall through to localizedCapitalizedString
// rather than nil, so a new Reddit category still shows as "Removed by <X>"
// instead of silently losing the detail.
static NSString *ApolloHiddenContentRemovalDetailForCategory(NSString *category) {
    if ([category isEqualToString:@"moderator"]) return @"Moderator";
    if ([category isEqualToString:@"automod_filtered"]) return @"AutoMod";
    if ([category isEqualToString:@"reddit"]) return @"Reddit Admins";
    return category.length > 0 ? category.localizedCapitalizedString : nil;
}

// Deleted is only ever reached for a self/account-initiated removal, so
// "Author" is always an accurate qualifier for it.
static NSString *const kApolloHiddenContentDeletedByAuthor = @"Author";

// `archiveRaw` is the Arctic Shift copy, checked first since it's free and
// already fetched; `liveChildData` is this item's current /api/info object, or
// nil if it no longer resolves live at all. Known gap: link/gallery posts have
// no selftext, so a removal that happens after Arctic Shift's archive pass and
// doesn't touch the author has no live signal to key off, and falls through to
// Hidden.
static void ApolloHiddenContentResolveReason(NSDictionary *archiveRaw, ApolloHiddenContentKind kind, NSDictionary * _Nullable liveChildData,
                                              ApolloHiddenContentReason *outReason, NSString * _Nullable *outRemovalDetail) {
    NSString *archiveCategory = [archiveRaw[@"removed_by_category"] isKindOfClass:[NSString class]] ? archiveRaw[@"removed_by_category"] : nil;
    if ([archiveCategory isEqualToString:@"deleted"]) {
        *outReason = ApolloHiddenContentReasonDeleted;
        *outRemovalDetail = kApolloHiddenContentDeletedByAuthor;
        return;
    }
    if (archiveCategory.length > 0) {
        *outReason = ApolloHiddenContentReasonRemoved;
        *outRemovalDetail = ApolloHiddenContentRemovalDetailForCategory(archiveCategory);
        return;
    }

    // Arctic Shift saw it clean -- fall back to the live re-check for a removal
    // that happened after it archived the item.
    if (!liveChildData) {
        // No longer resolves at all; can't tell who did it from here.
        *outReason = ApolloHiddenContentReasonDeleted;
        *outRemovalDetail = kApolloHiddenContentDeletedByAuthor;
        return;
    }

    NSString *liveAuthor = [liveChildData[@"author"] isKindOfClass:[NSString class]] ? liveChildData[@"author"] : nil;
    if ([liveAuthor isEqualToString:@"[deleted]"]) {
        *outReason = ApolloHiddenContentReasonDeleted;
        *outRemovalDetail = kApolloHiddenContentDeletedByAuthor;
        return;
    }

    NSString *bodyKey = kind == ApolloHiddenContentKindPost ? @"selftext" : @"body";
    NSString *liveBody = [liveChildData[bodyKey] isKindOfClass:[NSString class]] ? liveChildData[bodyKey] : nil;
    if ([liveBody isEqualToString:@"[removed]"]) {
        *outReason = ApolloHiddenContentReasonRemoved;
        *outRemovalDetail = nil;
        return;
    }
    if ([liveBody isEqualToString:@"[deleted]"]) {
        *outReason = ApolloHiddenContentReasonDeleted;
        *outRemovalDetail = kApolloHiddenContentDeletedByAuthor;
        return;
    }

    *outReason = ApolloHiddenContentReasonHidden;
    *outRemovalDetail = nil;
}

#pragma mark - Item construction

static ApolloHiddenContentItem *ApolloHiddenContentItemFromArcticDict(NSDictionary *raw, ApolloHiddenContentKind kind, ApolloHiddenContentReason reason, NSString * _Nullable removalDetail) {
    ApolloHiddenContentItem *item = [ApolloHiddenContentItem new];
    NSString *rawID = [raw[@"id"] isKindOfClass:[NSString class]] ? raw[@"id"] : nil;
    NSString *name = [raw[@"name"] isKindOfClass:[NSString class]] ? raw[@"name"] : nil;
    if (name.length == 0 && rawID.length > 0) {
        name = [ApolloHiddenContentFullNamePrefix(kind) stringByAppendingString:rawID];
    }
    if (name.length == 0) return nil;

    item.author = [raw[@"author"] isKindOfClass:NSString.class] ? raw[@"author"] : nil;
    item.score = [raw[@"score"] isKindOfClass:NSNumber.class] ? raw[@"score"] : nil;
    item.parentPostTitle = [raw[@"link_title"] isKindOfClass:NSString.class] ? raw[@"link_title"] : nil;
    NSMutableArray<NSURL *> *mediaURLs = [NSMutableArray array];
    __block CGFloat previewAspectRatio = 0;
    void (^captureDimensions)(NSDictionary *) = ^(NSDictionary *source) {
        if (previewAspectRatio > 0 || ![source isKindOfClass:NSDictionary.class]) return;
        NSNumber *width = [source[@"x"] isKindOfClass:NSNumber.class] ? source[@"x"] : nil;
        NSNumber *height = [source[@"y"] isKindOfClass:NSNumber.class] ? source[@"y"] : nil;
        if (width.doubleValue > 0 && height.doubleValue > 0) {
            previewAspectRatio = width.doubleValue / height.doubleValue;
        }
    };
    void (^appendImage)(id, NSDictionary *) = ^(id value, NSDictionary *source) {
        if (![value isKindOfClass:NSString.class]) return;
        NSURL *url = [NSURL URLWithString:[value stringByReplacingOccurrencesOfString:@"&amp;" withString:@"&"]];
        if ([@[@"http", @"https"] containsObject:url.scheme.lowercaseString] && ![mediaURLs containsObject:url]) {
            if (!mediaURLs.count) captureDimensions(source);
            [mediaURLs addObject:url];
        }
    };
    NSDictionary *metadata = [raw[@"media_metadata"] isKindOfClass:NSDictionary.class] ? raw[@"media_metadata"] : nil;
    NSDictionary *gallery = [raw[@"gallery_data"] isKindOfClass:NSDictionary.class] ? raw[@"gallery_data"] : nil;
    NSArray *galleryItems = [gallery[@"items"] isKindOfClass:NSArray.class] ? gallery[@"items"] : nil;
    NSMutableArray *keys = [NSMutableArray array];
    for (id entry in galleryItems) {
        if ([entry isKindOfClass:NSDictionary.class] && [entry[@"media_id"] isKindOfClass:NSString.class]) [keys addObject:entry[@"media_id"]];
    }
    if (!keys.count) [keys addObjectsFromArray:[metadata.allKeys sortedArrayUsingSelector:@selector(compare:)]];
    for (NSString *key in keys) {
        NSDictionary *entry = [metadata[key] isKindOfClass:NSDictionary.class] ? metadata[key] : nil;
        NSDictionary *source = [entry[@"s"] isKindOfClass:NSDictionary.class] ? entry[@"s"] : nil;
        appendImage(source[@"gif"] ?: source[@"u"], source);
    }
    if (!mediaURLs.count) {
        NSString *direct = [raw[@"url_overridden_by_dest"] isKindOfClass:NSString.class] ? raw[@"url_overridden_by_dest"] : raw[@"url"];
        NSString *ext = [direct isKindOfClass:NSString.class] ? [NSURL URLWithString:direct].pathExtension.lowercaseString : nil;
        if ([@[@"jpg", @"jpeg", @"png", @"gif", @"webp"] containsObject:ext]) appendImage(direct, nil);
    }
    NSDictionary *preview = [raw[@"preview"] isKindOfClass:NSDictionary.class] ? raw[@"preview"] : nil;
    NSArray *images = [preview[@"images"] isKindOfClass:NSArray.class] ? preview[@"images"] : nil;
    for (id image in images) {
        if (![image isKindOfClass:NSDictionary.class]) continue;
        NSDictionary *source = [image[@"source"] isKindOfClass:NSDictionary.class] ? image[@"source"] : nil;
        if (!mediaURLs.count) appendImage(source[@"url"], source);
        else captureDimensions(source);
        break;
    }
    item.mediaURLs = mediaURLs;
    item.previewURL = mediaURLs.firstObject;
    item.previewAspectRatio = previewAspectRatio;
    if (!item.previewURL && [raw[@"thumbnail"] isKindOfClass:NSString.class]) {
        NSURL *thumbnail = [NSURL URLWithString:raw[@"thumbnail"]];
        if ([@[@"http", @"https"] containsObject:thumbnail.scheme.lowercaseString]) item.previewURL = thumbnail;
    }
    item.fullName = name;
    item.kind = kind;
    item.reason = reason;
    item.removalDetail = removalDetail;
    item.title = [raw[@"title"] isKindOfClass:[NSString class]] ? raw[@"title"] : nil;
    item.body = [raw[(kind == ApolloHiddenContentKindPost ? @"selftext" : @"body")] isKindOfClass:[NSString class]]
        ? raw[(kind == ApolloHiddenContentKindPost ? @"selftext" : @"body")] : nil;
    item.subreddit = [raw[@"subreddit"] isKindOfClass:[NSString class]] ? raw[@"subreddit"] : nil;
    NSString *permalink = [raw[@"permalink"] isKindOfClass:[NSString class]] ? raw[@"permalink"] : nil;
    item.permalink = permalink.length > 0 ? permalink : nil;
    item.createdDate = ApolloHiddenContentDateFromCreatedUTC(raw[@"created_utc"]);
    return item;
}

// The archived copy is the content: Reddit rewrites a live title or body once
// the item is removed, even when it still shows as Hidden here. Live counts and
// the account's own vote and save are layered on when the item still
// resolves. The fields Apollo's cells read for context (name, parent title)
// are filled in when the archive lacks them.
static void ApolloHiddenContentLayerLiveData(NSMutableDictionary *data, NSDictionary * _Nullable liveData) {
    for (NSString *key in @[@"score", @"ups", @"num_comments", @"upvote_ratio", @"saved"]) {
        if ([liveData[key] isKindOfClass:NSNumber.class]) data[key] = liveData[key];
    }
    // `likes` is true/false for a vote and null for none; the archive's copy
    // is never the viewer's.
    if (liveData) data[@"likes"] = liveData[@"likes"] ?: NSNull.null;
}

// Apollo draws a post's text, on its feed card and above its comments, only
// when the post has both selftext and selftext_html. The archive's copy comes
// without the HTML (the search doesn't ask for md2html), so a post with text
// gets this fixed stand-in. Apollo renders from the markdown and uses the HTML
// only as a hint: one tag other than div or p is what makes it parse the
// markdown instead of showing it as typed. Houston sends the same stand-in for
// the same reason (its spec, things.md "Self text").
static NSString *const kApolloHiddenContentSelfTextHTMLStandIn = @"<!-- SC_OFF --><div class=\"md\"><span></span></div><!-- SC_ON -->";

static NSDictionary *ApolloHiddenContentRedditData(NSDictionary *archiveRaw, ApolloHiddenContentItem *item, NSDictionary * _Nullable liveData) {
    NSMutableDictionary *data = [archiveRaw mutableCopy];
    ApolloHiddenContentLayerLiveData(data, liveData);
    if (item.kind == ApolloHiddenContentKindPost) {
        NSString *selfText = [data[@"selftext"] isKindOfClass:NSString.class] ? data[@"selftext"] : nil;
        NSString *selfTextHTML = [data[@"selftext_html"] isKindOfClass:NSString.class] ? data[@"selftext_html"] : nil;
        if (selfText.length > 0 && selfTextHTML.length == 0) data[@"selftext_html"] = kApolloHiddenContentSelfTextHTMLStandIn;
    }
    data[@"name"] = item.fullName;
    if (item.fullName.length > 3 && ![data[@"id"] isKindOfClass:NSString.class]) {
        data[@"id"] = [item.fullName substringFromIndex:3];
    }
    if (item.kind == ApolloHiddenContentKindComment && ![data[@"link_title"] isKindOfClass:NSString.class] && item.parentPostTitle.length) {
        data[@"link_title"] = item.parentPostTitle;
    }
    return data;
}

// Cached rows keep the archive diff, but the viewer may have voted or saved
// since: one batched /api/info pass brings those (and the counts) up to date.
// A failed pass serves the rows as they were.
static void ApolloHiddenContentRefreshViewerState(NSArray<ApolloHiddenContentItem *> *items, NSString * _Nullable bearerToken, BOOL hasSession, dispatch_block_t completion) {
    NSMutableArray<NSString *> *fullNames = [NSMutableArray arrayWithCapacity:items.count];
    for (ApolloHiddenContentItem *item in items) {
        if (item.fullName.length && item.redditData) [fullNames addObject:item.fullName];
    }
    if (!hasSession || fullNames.count == 0) {
        completion();
        return;
    }
    ApolloHiddenContentClassify(fullNames, bearerToken, nil, ^(NSDictionary<NSString *, NSDictionary *> *liveChildrenByFullName, NSSet<NSString *> *unresolvableFullNames) {
        for (ApolloHiddenContentItem *item in items) {
            NSDictionary *live = liveChildrenByFullName[item.fullName];
            if (!live || !item.redditData) continue;
            NSMutableDictionary *data = [item.redditData mutableCopy];
            ApolloHiddenContentLayerLiveData(data, live);
            item.redditData = data;
        }
        completion();
    });
}

#pragma mark - Public entry point

void ApolloHiddenContentFetchWithProgress(NSString *username, ApolloHiddenContentKind kind, BOOL forceRefresh, ApolloHiddenContentProgress progress, ApolloHiddenContentFetchCompletion completion) {
    if (!completion) return;
    if (progress) progress(0, @"Checking current content");
    if (username.length == 0) {
        completion(nil, @"No username to look up.");
        return;
    }

    // Per viewing account too: rows carry the viewer's own votes and saves.
    NSString *viewer = ApolloActiveAccountUsername().lowercaseString ?: @"";
    NSString *cacheKey = [NSString stringWithFormat:@"%@:%ld:%@", username.lowercaseString, (long)kind, viewer];
    // Nil for an API-Key-Free account, whose reads are signed with its web
    // session instead (ApolloHiddenContentRedditBaseURL).
    NSString *bearerToken = ApolloActiveAccountRedditBearerToken();
    BOOL hasSession = bearerToken.length > 0 || ApolloWebJSONHasUsableSession();
    ApolloLog(@"[HiddenContent] u/%@ (%@): reading Reddit %@", username, ApolloHiddenContentArcticSearchPath(kind),
              bearerToken.length > 0 ? @"with the account's bearer" : (hasSession ? @"through the account's web session" : @"with no session"));
    if (!forceRefresh) {
        NSArray<ApolloHiddenContentItem *> *cached = ApolloHiddenContentCachedResult(cacheKey);
        if (cached) {
            ApolloLog(@"[HiddenContent] u/%@ (%@): serving %lu cached result(s)", username, ApolloHiddenContentArcticSearchPath(kind), (unsigned long)cached.count);
            ApolloHiddenContentRefreshViewerState(cached, bearerToken, hasSession, ^{
                if (progress) progress(1, @"Ready");
                completion(cached, nil);
            });
            return;
        }
    }

    if (!hasSession) {
        completion(nil, @"No active Reddit session detected yet. Browse a screen that talks to Reddit (e.g. your feed) and try again.");
        return;
    }

    // The live listing (Reddit) and the archive search (Arctic Shift) don't
    // depend on each other, so both run at once and are diffed once both are in.
    __block double liveFraction = 0, arcticFraction = 0;
    __block BOOL arcticDone = NO;
    void (^reportFetchProgress)(void) = ^{
        if (progress) progress(0.375 * liveFraction + 0.375 * arcticFraction, arcticDone ? @"Checking current content" : @"Searching the archive");
    };

    __block NSSet<NSString *> *liveFullNames = nil;
    __block BOOL liveFatalError = NO, liveIncomplete = NO;
    __block NSNumber *liveOldestCreatedUTCSeen = nil;
    __block NSArray<NSDictionary *> *arcticItems = nil;
    __block BOOL arcticFatalError = NO, arcticIncomplete = NO;
    __block NSUInteger pendingFetches = 2;

    void (^diff)(void) = ^{
        if (liveFatalError) {
            completion(nil, @"Couldn't verify this account's current posts/comments (network or session error). Try again.");
            return;
        }
        if (arcticFatalError) {
            // Reddit answered (liveFatalError is checked first), so it's the
            // archive that didn't: down, rate limiting or timing out, rather
            // than the reader's own connection (issue #1951).
            completion(nil, ApolloArcticShiftUnavailableMessage);
            return;
        }

        // Only caches a complete result -- a failed/partial pass would otherwise
        // stick around wrong for kApolloHiddenContentCacheTTL. The same goes for
        // one that outlived an account switch: an API-Key-Free account's
        // requests are signed when each is sent, so the ones sent after the
        // switch ran as the new account. It still goes to the screen that asked,
        // but isn't kept under the old viewer's key.
        void (^finish)(NSArray<ApolloHiddenContentItem *> *, BOOL) = ^(NSArray<ApolloHiddenContentItem *> *results, BOOL complete) {
            BOOL sameViewer = [viewer isEqualToString:ApolloActiveAccountUsername().lowercaseString ?: @""];
            if (!sameViewer) {
                ApolloLog(@"[HiddenContent] u/%@ (%@): the active account changed during the fetch, result not cached",
                          username, ApolloHiddenContentArcticSearchPath(kind));
            }
            if (complete && sameViewer) ApolloHiddenContentStoreResult(cacheKey, results);
            if (progress) progress(1, @"Ready");
            completion(results, nil);
        };

        if (arcticItems.count == 0) {
            finish(@[], !liveIncomplete && !arcticIncomplete);
            return;
        }

        if (progress) progress(0.75, @"Checking archived items");
        // Candidates: archived items missing from the live listing, deduped
        // by fullname (Arctic Shift's cursor can repeat items sharing a
        // created_utc second across pages). If the live listing stopped
        // early, liveFullNames only covers down to liveOldestCreatedUTCSeen,
        // so an older item wasn't checked -- drop it instead of letting it
        // fall through to a false HIDDEN.
        NSString *prefix = ApolloHiddenContentFullNamePrefix(kind);
        NSMutableArray<NSDictionary *> *candidates = [NSMutableArray array];
        NSMutableOrderedSet<NSString *> *candidateFullNames = [NSMutableOrderedSet orderedSet];
        NSUInteger droppedForIncompleteLiveCoverage = 0;

        for (NSDictionary *raw in arcticItems) {
            NSString *rawID = [raw[@"id"] isKindOfClass:[NSString class]] ? raw[@"id"] : nil;
            NSString *name = [raw[@"name"] isKindOfClass:[NSString class]] ? raw[@"name"] : (rawID.length > 0 ? [prefix stringByAppendingString:rawID] : nil);
            if (name.length == 0 || [liveFullNames containsObject:name] || [candidateFullNames containsObject:name]) continue;

            if (liveIncomplete && liveOldestCreatedUTCSeen) {
                id createdUTC = raw[@"created_utc"];
                NSNumber *createdNumber = [createdUTC isKindOfClass:[NSNumber class]] ? createdUTC : nil;
                if (createdNumber && createdNumber.doubleValue < liveOldestCreatedUTCSeen.doubleValue) {
                    droppedForIncompleteLiveCoverage++;
                    continue;
                }
            }

            [candidates addObject:raw];
            [candidateFullNames addObject:name];
        }

        if (droppedForIncompleteLiveCoverage > 0) {
            ApolloLog(@"[HiddenContent] u/%@ (%@): dropped %lu candidate(s) older than the live listing's reachable range after a mid-pagination failure",
                      username, ApolloHiddenContentArcticSearchPath(kind), (unsigned long)droppedForIncompleteLiveCoverage);
        }

        if (candidateFullNames.count == 0) {
            finish(@[], !liveIncomplete && !arcticIncomplete);
            return;
        }

        // Parent-post metadata provides the same context card as a profile
        // overview. Batch it with classification, never one request per cell.
        NSMutableOrderedSet<NSString *> *lookupNames = [candidateFullNames mutableCopy];
        if (kind == ApolloHiddenContentKindComment) {
            for (NSDictionary *raw in candidates) {
                NSString *linkID = [raw[@"link_id"] isKindOfClass:NSString.class] ? raw[@"link_id"] : nil;
                if ([linkID hasPrefix:@"t3_"]) [lookupNames addObject:linkID];
            }
        }
        ApolloHiddenContentClassify(lookupNames.array, bearerToken, progress, ^(NSDictionary<NSString *, NSDictionary *> *liveChildrenByFullName, NSSet<NSString *> *unresolvableFullNames) {
            NSMutableArray<ApolloHiddenContentItem *> *results = [NSMutableArray array];
            NSUInteger unresolvedCandidates = 0;
            for (NSDictionary *raw in candidates) {
                NSString *rawID = [raw[@"id"] isKindOfClass:[NSString class]] ? raw[@"id"] : nil;
                NSString *name = [raw[@"name"] isKindOfClass:[NSString class]] ? raw[@"name"] : (rawID.length > 0 ? [prefix stringByAppendingString:rawID] : nil);
                if ([unresolvableFullNames containsObject:name]) {
                    unresolvedCandidates++;
                    continue;
                }

                ApolloHiddenContentReason reason;
                NSString *removalDetail;
                ApolloHiddenContentResolveReason(raw, kind, liveChildrenByFullName[name], &reason, &removalDetail);

                ApolloHiddenContentItem *item = ApolloHiddenContentItemFromArcticDict(raw, kind, reason, removalDetail);
                if (item) {
                    NSString *linkID = [raw[@"link_id"] isKindOfClass:NSString.class] ? raw[@"link_id"] : nil;
                    NSDictionary *parent = linkID ? liveChildrenByFullName[linkID] : nil;
                    if (!item.parentPostTitle.length && [parent[@"title"] isKindOfClass:NSString.class]) {
                        item.parentPostTitle = parent[@"title"];
                    }
                    item.redditData = ApolloHiddenContentRedditData(raw, item, liveChildrenByFullName[name]);
                    [results addObject:item];
                }
            }

            [results sortUsingComparator:^NSComparisonResult(ApolloHiddenContentItem *a, ApolloHiddenContentItem *b) {
                NSDate *da = a.createdDate ?: [NSDate distantPast];
                NSDate *db = b.createdDate ?: [NSDate distantPast];
                return [db compare:da];
            }];

            NSUInteger hiddenCount = 0, removedCount = 0, deletedCount = 0;
            for (ApolloHiddenContentItem *result in results) {
                if (result.reason == ApolloHiddenContentReasonHidden) hiddenCount++;
                else if (result.reason == ApolloHiddenContentReasonRemoved) removedCount++;
                else if (result.reason == ApolloHiddenContentReasonDeleted) deletedCount++;
            }
            ApolloLog(@"[HiddenContent] u/%@ (%@): %lu candidates (%lu hidden, %lu removed, %lu deleted, %lu unresolvable)", username, ApolloHiddenContentArcticSearchPath(kind),
                      (unsigned long)results.count,
                      (unsigned long)hiddenCount, (unsigned long)removedCount, (unsigned long)deletedCount,
                      (unsigned long)unresolvableFullNames.count);

            // Reddit couldn't be asked about any of them: say so rather than
            // "nothing hidden or deleted" (issue #1687).
            if (results.count == 0 && unresolvedCandidates > 0) {
                completion(nil, @"Couldn't check the archived posts/comments with Reddit. Try again.");
                return;
            }

            finish(results,!liveIncomplete && !arcticIncomplete && unresolvableFullNames.count == 0);
        });
    };
    dispatch_block_t fetchFinished = ^{
        if (--pendingFetches == 0) diff();
    };

    ApolloHiddenContentFetchLiveFullNames(username, kind, bearerToken, ^(double fraction, NSString *stage) {
        liveFraction = fraction;
        reportFetchProgress();
    }, ^(NSSet<NSString *> *fullNames, BOOL fatalError, BOOL incomplete, NSNumber * _Nullable oldestCreatedUTCSeen) {
        liveFullNames = fullNames;
        liveFatalError = fatalError;
        liveIncomplete = incomplete;
        liveOldestCreatedUTCSeen = oldestCreatedUTCSeen;
        liveFraction = 1;
        reportFetchProgress();
        fetchFinished();
    });
    ApolloHiddenContentFetchArcticItems(username, kind, ^(double fraction, NSString *stage) {
        arcticFraction = fraction;
        reportFetchProgress();
    }, ^(NSArray<NSDictionary *> *items, BOOL fatalError, BOOL incomplete) {
        arcticItems = items;
        arcticFatalError = fatalError;
        arcticIncomplete = incomplete;
        arcticFraction = 1;
        arcticDone = YES;
        reportFetchProgress();
        fetchFinished();
    });
}
