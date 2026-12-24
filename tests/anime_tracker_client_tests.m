// Runs Anime Lookup's client and sign-in code as shipped (ApolloAnimeTracker.m,
// ApolloAnimeTrackerAuth.m) against made-up trackers: every request is answered
// in this process and nothing is written to the Mac's preferences.

#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <os/log.h>

#import "ApolloAnimeTracker.h"
#import "ApolloAnimeTrackerAuth.h"
#import "UserDefaultConstants.h"

UIWindow *ApolloKeyWindow(void) { return nil; }
NSArray<UIWindow *> *ApolloAllWindows(void) { return @[]; }
void ApolloLogEmit(__unused os_log_type_t type, __unused NSString *format, ...) {}

static int sChecks = 0, sFailures = 0;

static void Check(BOOL condition, NSString *message) {
    sChecks++;
    if (condition) return;
    sFailures++;
    fprintf(stderr, "FAIL: %s\n", message.UTF8String);
}

#pragma mark - Stand-ins

static NSMutableDictionary *sStore;

@interface MemoryDefaults : NSUserDefaults
@end
@implementation MemoryDefaults
- (id)objectForKey:(NSString *)key { @synchronized (sStore) { return sStore[key]; } }
- (NSString *)stringForKey:(NSString *)key { id value = [self objectForKey:key]; return [value isKindOfClass:NSString.class] ? value : nil; }
- (NSInteger)integerForKey:(NSString *)key { return [[self objectForKey:key] integerValue]; }
- (double)doubleForKey:(NSString *)key { return [[self objectForKey:key] doubleValue]; }
- (BOOL)boolForKey:(NSString *)key { return [[self objectForKey:key] boolValue]; }
- (void)setObject:(id)value forKey:(NSString *)key { @synchronized (sStore) { sStore[key] = value; } }
- (void)setDouble:(double)value forKey:(NSString *)key { [self setObject:@(value) forKey:key]; }
- (void)removeObjectForKey:(NSString *)key { @synchronized (sStore) { [sStore removeObjectForKey:key]; } }
@end

static MemoryDefaults *sDefaults;
static id StandardDefaults(__unused id self, __unused SEL _cmd) { return sDefaults; }

// An answer: @{status, body, delay}, or nil for no connection.
typedef NSDictionary *(^Responder)(NSURLRequest *request);
static Responder sResponder;
static NSMutableArray<NSString *> *sRequests;   // "METHOD host/path bearer"

@interface FakeTracker : NSURLProtocol
@end
@implementation FakeTracker
+ (BOOL)canInitWithRequest:(__unused NSURLRequest *)request { return YES; }
+ (NSURLRequest *)canonicalRequestForRequest:(NSURLRequest *)request { return request; }
- (void)startLoading {
    NSURLRequest *request = self.request;
    NSString *bearer = [[request valueForHTTPHeaderField:@"Authorization"] stringByReplacingOccurrencesOfString:@"Bearer " withString:@""];
    @synchronized (sRequests) {
        [sRequests addObject:[NSString stringWithFormat:@"%@ %@%@ %@", request.HTTPMethod, request.URL.host, request.URL.path, bearer ?: @"-"]];
    }
    NSDictionary *answer = sResponder(request);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)([answer[@"delay"] doubleValue] * NSEC_PER_SEC)),
                   dispatch_get_global_queue(0, 0), ^{
        if (!answer) {
            [self.client URLProtocol:self didFailWithError:[NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorNotConnectedToInternet
                                                                           userInfo:nil]];
            return;
        }
        NSHTTPURLResponse *response = [[NSHTTPURLResponse alloc] initWithURL:request.URL statusCode:[answer[@"status"] integerValue]
                                                                 HTTPVersion:@"HTTP/1.1"
                                                                headerFields:@{@"Content-Type": @"application/json"}];
        [self.client URLProtocol:self didReceiveResponse:response cacheStoragePolicy:NSURLCacheStorageNotAllowed];
        [self.client URLProtocol:self didLoadData:[answer[@"body"] dataUsingEncoding:NSUTF8StringEncoding]];
        [self.client URLProtocolDidFinishLoading:self];
    });
}
- (void)stopLoading {}
@end

static NSURLSessionConfiguration *(*sOriginalConfiguration)(id, SEL);
static NSURLSessionConfiguration *FakeConfiguration(id self, SEL _cmd) {
    NSURLSessionConfiguration *configuration = sOriginalConfiguration(self, _cmd);
    configuration.protocolClasses = @[FakeTracker.class];
    return configuration;
}

#pragma mark - Helpers

static NSDictionary *Answer(NSInteger status, NSString *body) { return @{@"status": @(status), @"body": body}; }

static void Reset(void) {
    sStore = [NSMutableDictionary dictionary];
    sRequests = [NSMutableArray array];
    [ApolloAnimeTrackerClient forgetCachedLookups];
}

static void WaitFor(BOOL (^done)(void)) {
    NSDate *end = [NSDate dateWithTimeIntervalSinceNow:5];
    while (!done() && end.timeIntervalSinceNow > 0) {
        [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    }
    Check(done(), @"an answer came");
}

static ApolloAnimeMedia *Media(void) {
    ApolloAnimeMedia *media = [ApolloAnimeMedia new];
    media.anilistID = 1;
    media.malID = 2;
    media.kitsuID = 3;
    media.kitsuResolved = YES;
    media.kind = ApolloAnimeMediaKindAnime;
    media.titleEnglish = @"Some Show";
    return media;
}

static void SignIn(ApolloAnimeTrackerService service, NSString *access, NSString *refresh, NSTimeInterval lifetime) {
    NSNumber *expiry = @(NSDate.date.timeIntervalSince1970 + lifetime);
    if (service == ApolloAnimeTrackerServiceMyAnimeList) {
        sStore[UDKeyMyAnimeListClientID] = @"client";
        sStore[UDKeyMyAnimeListAccessToken] = access;
        sStore[UDKeyMyAnimeListRefreshToken] = refresh;
        sStore[UDKeyMyAnimeListTokenExpiry] = expiry;
    } else if (service == ApolloAnimeTrackerServiceKitsu) {
        sStore[UDKeyKitsuAccessToken] = access;
        sStore[UDKeyKitsuRefreshToken] = refresh;
        sStore[UDKeyKitsuTokenExpiry] = expiry;
        sStore[UDKeyKitsuUserID] = @"77";
    } else {
        sStore[UDKeyAniListAccessToken] = access;
        sStore[UDKeyAniListTokenExpiry] = expiry;
    }
}

static NSError *Save(ApolloAnimeTrackerService service) {
    __block NSError *result = nil;
    __block BOOL done = NO;
    ApolloAnimeMedia *media = Media();
    media.listStatusKnown = YES;
    [ApolloAnimeTrackerClient setListStatus:ApolloAnimeListStatusPlanning forMedia:media service:service
                                 completion:^(NSError *error) { result = error; done = YES; }];
    WaitFor(^{ return done; });
    return result;
}

static NSError *Read(ApolloAnimeTrackerService service, ApolloAnimeMedia *media) {
    __block NSError *result = nil;
    __block BOOL done = NO;
    [ApolloAnimeTrackerClient loadListStatusForMedia:media service:service
                                          completion:^(NSError *error) { result = error; done = YES; }];
    WaitFor(^{ return done; });
    return result;
}

static NSArray<ApolloAnimeMedia *> *Search(NSString *title, NSError **error) {
    __block NSArray<ApolloAnimeMedia *> *found = nil;
    __block NSError *result = nil;
    __block BOOL done = NO;
    [ApolloAnimeTrackerClient searchTitle:title kind:ApolloAnimeMediaKindAnime
                               completion:^(NSArray<ApolloAnimeMedia *> *results, NSError *failure) {
        found = results;
        result = failure;
        done = YES;
    }];
    WaitFor(^{ return done; });
    if (error) *error = result;
    return found;
}

static BOOL IsTokenRequest(NSURLRequest *request) { return [request.URL.path containsString:@"token"]; }

#pragma mark - Sign-ins

static NSString *const kRenewed = @"{\"access_token\":\"new\",\"refresh_token\":\"new-refresh\",\"expires_in\":3600}";

static void TestRefusedTokenIsRenewed(void) {
    for (NSNumber *raw in @[@(ApolloAnimeTrackerServiceMyAnimeList), @(ApolloAnimeTrackerServiceKitsu)]) {
        ApolloAnimeTrackerService service = raw.integerValue;
        NSString *name = ApolloAnimeTrackerServiceName(service);
        // Good by its date, but the tracker says no to it.
        Responder responder = ^NSDictionary *(NSURLRequest *request) {
            if (IsTokenRequest(request)) return Answer(200, kRenewed);
            if (![[request valueForHTTPHeaderField:@"Authorization"] isEqualToString:@"Bearer new"]) return Answer(401, @"{\"error\":\"invalid_token\"}");
            if (service == ApolloAnimeTrackerServiceMyAnimeList) {
                return Answer(200, [request.HTTPMethod isEqualToString:@"PUT"] ? @"{\"status\":\"plan_to_watch\"}"
                                                                               : @"{\"my_list_status\":{\"status\":\"completed\"}}");
            }
            return Answer(200, [request.HTTPMethod isEqualToString:@"GET"]
                ? @"{\"data\":[{\"id\":\"9\",\"attributes\":{\"status\":\"completed\"}}]}" : @"{\"data\":{\"id\":\"9\"}}");
        };
        Reset();
        sResponder = responder;
        SignIn(service, @"old", @"refresh", 20 * 86400);
        Check(Save(service) == nil, [name stringByAppendingString:@": a save goes through after one renewal"]);
        Check(sRequests.count == 3, [NSString stringWithFormat:@"%@: save, renewal, save (%@)", name, sRequests]);
        Check([ApolloAnimeTrackerAuth isSignedInToService:service], [name stringByAppendingString:@": still signed in"]);

        Reset();
        SignIn(service, @"old", @"refresh", 20 * 86400);
        ApolloAnimeMedia *media = Media();
        Check(Read(service, media) == nil && media.listStatusKnown && media.listStatus == ApolloAnimeListStatusCompleted,
              [name stringByAppendingString:@": a list read goes through after one renewal"]);

        // Refused whatever we send: the sign-in is over, and the sheet offers a new one.
        Reset();
        sResponder = ^NSDictionary *(NSURLRequest *request) {
            return IsTokenRequest(request) ? Answer(200, kRenewed) : Answer(401, @"{}");
        };
        SignIn(service, @"old", @"refresh", 20 * 86400);
        Check(Save(service).code == ApolloAnimeTrackerErrorNotSignedIn && ![ApolloAnimeTrackerAuth isSignedInToService:service],
              [name stringByAppendingString:@": refused after a renewal too: signed out"]);
        Check(sRequests.count == 3, [NSString stringWithFormat:@"%@: tried twice, not forever (%@)", name, sRequests]);
    }

    // Nothing renews an AniList token.
    Reset();
    sResponder = ^NSDictionary *(__unused NSURLRequest *request) {
        return Answer(400, @"{\"errors\":[{\"message\":\"Invalid token\",\"status\":400}],\"data\":null}");
    };
    SignIn(ApolloAnimeTrackerServiceAniList, @"old", nil, 86400);
    Check(Save(ApolloAnimeTrackerServiceAniList).code == ApolloAnimeTrackerErrorNotSignedIn &&
          ![ApolloAnimeTrackerAuth isSignedInToService:ApolloAnimeTrackerServiceAniList], @"AniList: a refused token signs out");
}

static void TestRenewalFailures(void) {
    ApolloAnimeTrackerService service = ApolloAnimeTrackerServiceMyAnimeList;
    for (NSString *how in @[@"offline", @"503"]) {
        Reset();
        sResponder = ^NSDictionary *(__unused NSURLRequest *request) {
            return [how isEqualToString:@"503"] ? Answer(503, @"<html>busy</html>") : nil;
        };
        SignIn(service, @"old", @"refresh", -10);
        Check(Save(service).code == ApolloAnimeTrackerErrorNetwork && [ApolloAnimeTrackerAuth isSignedInToService:service],
              [how stringByAppendingString:@" during a renewal: not \"sign in again\", and still signed in"]);
    }
    Reset();
    sResponder = ^NSDictionary *(__unused NSURLRequest *request) { return Answer(400, @"{\"error\":\"invalid_grant\"}"); };
    SignIn(service, @"old", @"refresh", -10);
    Check(Save(service).code == ApolloAnimeTrackerErrorNotSignedIn && ![ApolloAnimeTrackerAuth isSignedInToService:service],
          @"a refused renewal signs out");
}

static void TestSignOutDuringRenewal(void) {
    ApolloAnimeTrackerService service = ApolloAnimeTrackerServiceMyAnimeList;
    for (NSNumber *newSignIn in @[@NO, @YES]) {
        Reset();
        sResponder = ^NSDictionary *(__unused NSURLRequest *request) {
            return @{@"status": @200, @"body": kRenewed, @"delay": @0.2};
        };
        SignIn(service, @"old", @"refresh", -10);
        __block BOOL done = NO;
        __block NSString *got = nil;
        [ApolloAnimeTrackerAuth validTokenForService:service completion:^(NSString *token, __unused BOOL unreachable) {
            got = token;
            done = YES;
        }];
        [ApolloAnimeTrackerAuth signOutOfService:service];
        if (newSignIn.boolValue) SignIn(service, @"other", @"other-refresh", 3600);
        WaitFor(^{ return done; });
        if (newSignIn.boolValue) {
            Check([got isEqualToString:@"other"] && [sStore[UDKeyMyAnimeListAccessToken] isEqualToString:@"other"],
                  @"a renewal's answer doesn't replace the account signed in meanwhile");
        } else {
            Check(got == nil && ![ApolloAnimeTrackerAuth isSignedInToService:service], @"a renewal's answer doesn't undo Sign Out");
        }
    }
}

static void TestOneRenewalForAll(void) {
    ApolloAnimeTrackerService service = ApolloAnimeTrackerServiceKitsu;
    Reset();
    sResponder = ^NSDictionary *(__unused NSURLRequest *request) {
        return @{@"status": @200, @"body": kRenewed, @"delay": @0.1};
    };
    SignIn(service, @"old", @"refresh", -10);
    NSMutableArray<NSString *> *tokens = [NSMutableArray array];
    for (int i = 0; i < 3; i++) {
        [ApolloAnimeTrackerAuth validTokenForService:service completion:^(NSString *token, __unused BOOL unreachable) {
            @synchronized (tokens) { [tokens addObject:token ?: @"none"]; }
        }];
    }
    WaitFor(^BOOL { @synchronized (tokens) { return tokens.count == 3; } });
    Check([tokens isEqualToArray:@[@"new", @"new", @"new"]] && sRequests.count == 1, @"three callers share one renewal");
}

#pragma mark - Lookups

static NSString *const kSomeShow =
    @"{\"data\":{\"s0\":{\"media\":[{\"id\":5,\"type\":\"ANIME\",\"title\":{\"english\":\"Some Show\"}}]}}}";

static void TestServerErrors(void) {
    NSError *error = nil;
    Reset();
    sResponder = ^NSDictionary *(__unused NSURLRequest *request) {
        return Answer(500, @"{\"errors\":[{\"message\":\"Internal Server Error\",\"status\":500}],\"data\":{\"s0\":null}}");
    };
    Check(Search(@"Some Show", &error).count == 0 && error.code == ApolloAnimeTrackerErrorBusy, @"AniList's own trouble isn't \"nothing found\"");
    sResponder = ^NSDictionary *(__unused NSURLRequest *request) { return Answer(403, @"{\"data\":{\"s0\":null}}"); };
    Search(@"Some Show", &error);
    Check(error.code == ApolloAnimeTrackerErrorBadResponse, @"nor is a refusal");
    sResponder = ^NSDictionary *(__unused NSURLRequest *request) { return Answer(200, kSomeShow); };
    Check([Search(@"Some Show", &error).firstObject anilistID] == 5 && !error, @"and the next try asks again");

    // An id AniList doesn't have: HTTP 404 with the rest of the answer in it.
    Reset();
    sResponder = ^NSDictionary *(__unused NSURLRequest *request) {
        return Answer(404, @"{\"errors\":[{\"message\":\"Not Found.\",\"status\":404}],\"data\":{\"exact\":null}}");
    };
    Check(Search(@"https://anilist.co/anime/99999999", &error).count == 0 && !error, @"404 is \"nothing found\"");
}

static void TestIDMapDown(void) {
    NSError *error = nil;
    for (NSNumber *status in @[@502, @403, @0]) {
        Reset();
        sResponder = ^NSDictionary *(NSURLRequest *request) {
            if ([request.URL.host containsString:@"anilist"]) return Answer(200, kSomeShow);
            return status.integerValue ? Answer(status.integerValue, @"<html>no</html>") : nil;
        };
        Check(Search(@"https://anidb.net/anime/17617", &error).count == 0 && error, @"a link whose id can't be looked up is an error");
        // The post's title stands in, but only until the map answers again.
        ApolloAnimeDetection *detection =
            ApolloAnimeDetect(@"Some Show", @"anime", [NSURL URLWithString:@"https://anidb.net/anime/17617"], nil);
        NSUInteger before = sRequests.count;
        for (int i = 0; i < 2; i++) {
            __block BOOL done = NO;
            [ApolloAnimeTrackerClient lookUpDetection:detection kind:ApolloAnimeMediaKindAnime
                                           completion:^(NSArray<ApolloAnimeMedia *> *results, NSError *failure) {
                Check([results.firstObject anilistID] == 5 && !failure, @"the title's match is shown");
                done = YES;
            }];
            WaitFor(^{ return done; });
        }
        Check(sRequests.count == before + 4, [NSString stringWithFormat:@"map %@: the guess isn't remembered (%@)", status, sRequests]);
    }
    // The map's "I don't have that one" is a whole answer.
    Reset();
    sResponder = ^NSDictionary *(NSURLRequest *request) {
        return [request.URL.host containsString:@"anilist"] ? Answer(200, kSomeShow) : Answer(200, @"null");
    };
    Check(Search(@"https://anidb.net/anime/17617", &error).count == 0 && !error, @"an id the map doesn't have is \"nothing found\"");
}

static NSArray<ApolloAnimeMedia *> *LookUp(ApolloAnimeDetection *detection) {
    __block NSArray<ApolloAnimeMedia *> *found = nil;
    __block BOOL done = NO;
    [ApolloAnimeTrackerClient lookUpDetection:detection kind:ApolloAnimeMediaKindAnime
                                   completion:^(NSArray<ApolloAnimeMedia *> *results, __unused NSError *failure) {
        found = results;
        done = YES;
    }];
    WaitFor(^{ return done; });
    return found;
}

// A lookup answered from the cache is the same series, but where it sits on
// the user's list is asked again: marked Completed on the tracker's site since,
// the card must not still offer "Add to Planning" (a tap would move it back).
// AniList's lookup carries the list entry itself; MyAnimeList's is read per
// entry (as Kitsu's is).
static void TestCachedLookupReadsTheListAgain(void) {
    for (NSNumber *raw in @[@(ApolloAnimeTrackerServiceAniList), @(ApolloAnimeTrackerServiceMyAnimeList)]) {
        ApolloAnimeTrackerService service = raw.integerValue;
        NSString *name = ApolloAnimeTrackerServiceName(service);
        __block BOOL completed = NO;   // the user's list, on the tracker
        Reset();
        sStore[UDKeyAnimeTrackerService] = @(service);
        SignIn(service, @"token", @"refresh", 20 * 86400);
        sResponder = ^NSDictionary *(NSURLRequest *request) {
            if ([request.URL.host containsString:@"myanimelist"]) {
                return Answer(200, completed ? @"{\"id\":7,\"my_list_status\":{\"status\":\"completed\"}}" : @"{\"id\":7}");
            }
            // One body for AniList's two questions: a lookup reads s0, a list read reads Media.
            NSString *entry = completed ? @"{\"status\":\"COMPLETED\"}" : @"null";
            return Answer(200, [NSString stringWithFormat:
                @"{\"data\":{\"s0\":{\"media\":[{\"id\":5,\"idMal\":7,\"type\":\"ANIME\",\"title\":{\"english\":\"Some Show\"},"
                @"\"mediaListEntry\":%@}]},\"Media\":{\"mediaListEntry\":%@}}}", entry, entry]);
        };
        ApolloAnimeDetection *detection = ApolloAnimeDetect(@"Some Show", @"anime", nil, nil);
        ApolloAnimeMedia *media = LookUp(detection).firstObject;
        Check(media.anilistID == 5 && Read(service, media) == nil && media.listStatusKnown &&
              media.listStatus == ApolloAnimeListStatusNone, [name stringByAppendingString:@": first on no list"]);
        NSUInteger asked = sRequests.count;
        Check(Read(service, media) == nil && sRequests.count == asked,
              [name stringByAppendingString:@": a place on the list that was just read isn't asked for twice"]);

        completed = YES;   // marked on the tracker's site
        ApolloAnimeMedia *again = LookUp(detection).firstObject;
        Check(again == media && sRequests.count == asked,
              [NSString stringWithFormat:@"%@: the same lookup comes from the cache (%@)", name, sRequests]);
        Check(!again.listStatusKnown, [name stringByAppendingString:@": and doesn't vouch for the list any more"]);
        Check(Read(service, again) == nil && again.listStatusKnown && again.listStatus == ApolloAnimeListStatusCompleted &&
              sRequests.count == asked + 1,
              [NSString stringWithFormat:@"%@: the card's read finds it Completed, in one request (%@)", name, sRequests]);
    }
}

static ApolloAnimeMedia *Named(NSInteger identifier, NSString *english, NSString *format, NSInteger popularity) {
    ApolloAnimeMedia *media = [ApolloAnimeMedia new];
    media.anilistID = identifier;
    media.kind = ApolloAnimeMediaKindAnime;
    media.titleEnglish = english;
    media.format = format;
    media.popularity = popularity;
    return media;
}

static void TestRanking(void) {
    NSArray<ApolloAnimeMedia *> *frieren = @[Named(1, @"Frieren: Beyond Journey's End", @"TV", 100),
                                             Named(2, @"Frieren: Beyond Journey's End Season 2", @"TV", 50), Named(3, @"Free!", @"TV", 900)];
    Check(ApolloAnimeRankMedia(frieren, @[@"Frieren: Beyond Journey's End"], 0, NO).firstObject.anilistID == 1, @"the name itself first");
    Check(ApolloAnimeRankMedia(frieren, @[@"Frieren: Beyond Journey's End"], 2, NO).firstObject.anilistID == 2, @"the season the post names");
    ApolloAnimeMedia *linked = Named(4, @"Something Else", @"TV", 1);
    linked.exact = YES;
    Check(ApolloAnimeRankMedia([frieren arrayByAddingObject:linked], @[@"Frieren"], 0, NO).firstObject.anilistID == 4,
          @"the linked series before any name");
    NSArray<ApolloAnimeMedia *> *shirobako = @[Named(5, @"Shirobako", @"TV", 100), Named(6, @"Shirobako Movie", @"MOVIE", 10)];
    Check(ApolloAnimeRankMedia(shirobako, @[@"Shirobako Movie", @"Shirobako"], 0, YES).firstObject.anilistID == 6, @"the film when the post is about it");
    Check(ApolloAnimeRankMedia(@[frieren[0], Named(1, @"Frieren: Beyond Journey's End", @"TV", 100)], @[@"Frieren"], 0, NO).count == 1,
          @"one row an entry");
}

int main(void) {
    @autoreleasepool {
        sStore = [NSMutableDictionary dictionary];
        sDefaults = [MemoryDefaults new];
        method_setImplementation(class_getClassMethod(NSUserDefaults.class, @selector(standardUserDefaults)), (IMP)StandardDefaults);
        Method configuration = class_getClassMethod(NSURLSessionConfiguration.class, @selector(ephemeralSessionConfiguration));
        sOriginalConfiguration = (void *)method_getImplementation(configuration);
        method_setImplementation(configuration, (IMP)FakeConfiguration);

        TestRefusedTokenIsRenewed();
        TestRenewalFailures();
        TestSignOutDuringRenewal();
        TestOneRenewalForAll();
        TestServerErrors();
        TestIDMapDown();
        TestCachedLookupReadsTheListAgain();
        TestRanking();
        printf("anime tracker client tests: %d checks, %d failed\n", sChecks, sFailures);
    }
    return sFailures ? 1 : 0;
}
