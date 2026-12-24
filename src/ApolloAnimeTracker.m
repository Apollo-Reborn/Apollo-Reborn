#import "ApolloAnimeTracker.h"
#import "ApolloAnimeTrackerAuth.h"
#import "UserDefaultConstants.h"

#if __has_include("ApolloCommon.h") && !defined(APOLLO_ANIME_HOST_TEST)
#import "ApolloCommon.h"
#else
#define ApolloLog(fmt, ...) NSLog(fmt, ##__VA_ARGS__)
#endif

NSErrorDomain const ApolloAnimeTrackerErrorDomain = @"ApolloAnimeTrackerErrorDomain";

static NSString *const kAniListEndpoint = @"https://graphql.anilist.co";
static NSString *const kMALAPIBase = @"https://api.myanimelist.net/v2";
static NSString *const kARMEndpoint = @"https://arm.haglund.dev/api/v2/ids";
// Kitsu's JSON:API. Its id map ("mappings") and series pages answer without a
// sign-in; a library entry is read and changed with the user's.
static NSString *const kKitsuAPIBase = @"https://kitsu.io/api/edge";
static NSString *const kKitsuMediaType = @"application/vnd.api+json";
// The fields every lookup reads. `mediaListEntry` is appended only for a
// signed-in request (it is an error to ask for it anonymously on some paths).
static NSString *const kAniListMediaFields =
    @"id idMal type format status seasonYear startDate{year} episodes chapters countryOfOrigin isAdult "
    @"popularity averageScore title{romaji english native} synonyms coverImage{large}";
static const NSUInteger kAnimeResultsPerSearch = 8;
// AniList counts every search in a request against its per-minute allowance (a
// request with four searches costs four of 30), so a request asks for at most
// this many names, and a lookup stops at the first group of names that fits.
static const NSUInteger kAnimeSearchesPerRequest = 3;
// A best match at or over this ends the lookup; under it the next, less sure
// group of names is asked too.
static const double kAnimeGoodEnoughScore = 0.6;
static const NSUInteger kAnimeMaximumResponseBytes = 2 * 1024 * 1024;

#pragma mark - Preferences

ApolloAnimeTrackerService ApolloAnimeTrackerPreferredService(void) {
    NSInteger raw = [[NSUserDefaults standardUserDefaults] integerForKey:UDKeyAnimeTrackerService];
    if (raw == ApolloAnimeTrackerServiceMyAnimeList || raw == ApolloAnimeTrackerServiceKitsu) return raw;
    return ApolloAnimeTrackerServiceAniList;
}

ApolloAnimeTitleLanguage ApolloAnimeTrackerPreferredTitleLanguage(void) {
    NSInteger raw = [[NSUserDefaults standardUserDefaults] integerForKey:UDKeyAnimeTrackerTitleLanguage];
    if (raw == ApolloAnimeTitleLanguageRomaji || raw == ApolloAnimeTitleLanguageNative) return raw;
    return ApolloAnimeTitleLanguageEnglish;
}

ApolloAnimeOpenDestination ApolloAnimeTrackerPreferredOpenDestination(void) {
    NSInteger raw = [[NSUserDefaults standardUserDefaults] integerForKey:UDKeyAnimeTrackerOpenIn];
    // Anything unknown (a value from a newer build, a hand-edited backup) is
    // the default.
    if (raw == ApolloAnimeOpenDestinationApollo || raw == ApolloAnimeOpenDestinationBrowser) return raw;
    return ApolloAnimeOpenDestinationTrackerApp;
}

NSString *ApolloAnimeOpenDestinationName(ApolloAnimeOpenDestination destination) {
    switch (destination) {
        case ApolloAnimeOpenDestinationApollo:     return @"Apollo";
        case ApolloAnimeOpenDestinationBrowser:    return @"Browser";
        case ApolloAnimeOpenDestinationTrackerApp: break;
    }
    return @"Tracker App";
}

NSString *ApolloAnimeTrackerServiceName(ApolloAnimeTrackerService service) {
    switch (service) {
        case ApolloAnimeTrackerServiceMyAnimeList: return @"MyAnimeList";
        case ApolloAnimeTrackerServiceKitsu:       return @"Kitsu";
        case ApolloAnimeTrackerServiceAniList:     break;
    }
    return @"AniList";
}

NSString *ApolloAnimeListStatusTitle(ApolloAnimeListStatus status, ApolloAnimeMediaKind kind,
                                     ApolloAnimeTrackerService service) {
    BOOL read = kind == ApolloAnimeMediaKindManga;
    BOOL mal = service == ApolloAnimeTrackerServiceMyAnimeList;
    BOOL kitsu = service == ApolloAnimeTrackerServiceKitsu;
    switch (status) {
        case ApolloAnimeListStatusPlanning:
            // AniList calls the list "Planning"; MyAnimeList "Plan to
            // Watch/Read"; Kitsu "Want to Watch/Read".
            if (kitsu) return read ? @"Want to Read" : @"Want to Watch";
            return mal ? (read ? @"Plan to Read" : @"Plan to Watch") : @"Planning";
        case ApolloAnimeListStatusCurrent:   return read ? @"Reading" : @"Watching";
        case ApolloAnimeListStatusCompleted: return @"Completed";
        case ApolloAnimeListStatusPaused:    return (mal || kitsu) ? @"On Hold" : @"Paused";
        case ApolloAnimeListStatusDropped:   return @"Dropped";
        case ApolloAnimeListStatusNone:      break;
    }
    return @"";
}

static NSString *ApolloAnimeAniListStatusName(ApolloAnimeListStatus status) {
    switch (status) {
        case ApolloAnimeListStatusPlanning:  return @"PLANNING";
        case ApolloAnimeListStatusCurrent:   return @"CURRENT";
        case ApolloAnimeListStatusCompleted: return @"COMPLETED";
        case ApolloAnimeListStatusPaused:    return @"PAUSED";
        case ApolloAnimeListStatusDropped:   return @"DROPPED";
        case ApolloAnimeListStatusNone:      break;
    }
    return nil;
}

static ApolloAnimeListStatus ApolloAnimeListStatusFromAniList(NSString *name) {
    if (![name isKindOfClass:[NSString class]]) return ApolloAnimeListStatusNone;
    if ([name isEqualToString:@"PLANNING"]) return ApolloAnimeListStatusPlanning;
    if ([name isEqualToString:@"CURRENT"] || [name isEqualToString:@"REPEATING"]) return ApolloAnimeListStatusCurrent;
    if ([name isEqualToString:@"COMPLETED"]) return ApolloAnimeListStatusCompleted;
    if ([name isEqualToString:@"PAUSED"]) return ApolloAnimeListStatusPaused;
    if ([name isEqualToString:@"DROPPED"]) return ApolloAnimeListStatusDropped;
    return ApolloAnimeListStatusNone;
}

static NSString *ApolloAnimeMALStatusName(ApolloAnimeListStatus status, ApolloAnimeMediaKind kind) {
    BOOL read = kind == ApolloAnimeMediaKindManga;
    switch (status) {
        case ApolloAnimeListStatusPlanning:  return read ? @"plan_to_read" : @"plan_to_watch";
        case ApolloAnimeListStatusCurrent:   return read ? @"reading" : @"watching";
        case ApolloAnimeListStatusCompleted: return @"completed";
        case ApolloAnimeListStatusPaused:    return @"on_hold";
        case ApolloAnimeListStatusDropped:   return @"dropped";
        case ApolloAnimeListStatusNone:      break;
    }
    return nil;
}

static ApolloAnimeListStatus ApolloAnimeListStatusFromMAL(NSString *name) {
    if (![name isKindOfClass:[NSString class]]) return ApolloAnimeListStatusNone;
    if ([name isEqualToString:@"plan_to_watch"] || [name isEqualToString:@"plan_to_read"]) return ApolloAnimeListStatusPlanning;
    if ([name isEqualToString:@"watching"] || [name isEqualToString:@"reading"]) return ApolloAnimeListStatusCurrent;
    if ([name isEqualToString:@"completed"]) return ApolloAnimeListStatusCompleted;
    if ([name isEqualToString:@"on_hold"]) return ApolloAnimeListStatusPaused;
    if ([name isEqualToString:@"dropped"]) return ApolloAnimeListStatusDropped;
    return ApolloAnimeListStatusNone;
}

static NSString *ApolloAnimeKitsuStatusName(ApolloAnimeListStatus status) {
    switch (status) {
        case ApolloAnimeListStatusPlanning:  return @"planned";
        case ApolloAnimeListStatusCurrent:   return @"current";
        case ApolloAnimeListStatusCompleted: return @"completed";
        case ApolloAnimeListStatusPaused:    return @"on_hold";
        case ApolloAnimeListStatusDropped:   return @"dropped";
        case ApolloAnimeListStatusNone:      break;
    }
    return nil;
}

static ApolloAnimeListStatus ApolloAnimeListStatusFromKitsu(NSString *name) {
    if (![name isKindOfClass:[NSString class]]) return ApolloAnimeListStatusNone;
    if ([name isEqualToString:@"planned"]) return ApolloAnimeListStatusPlanning;
    if ([name isEqualToString:@"current"]) return ApolloAnimeListStatusCurrent;
    if ([name isEqualToString:@"completed"]) return ApolloAnimeListStatusCompleted;
    if ([name isEqualToString:@"on_hold"] || [name isEqualToString:@"onHold"]) return ApolloAnimeListStatusPaused;
    if ([name isEqualToString:@"dropped"]) return ApolloAnimeListStatusDropped;
    return ApolloAnimeListStatusNone;
}

#pragma mark - Model

static NSString *ApolloAnimeString(id value) {
    return ([value isKindOfClass:[NSString class]] && [(NSString *)value length] > 0) ? value : nil;
}

static NSInteger ApolloAnimeInteger(id value) {
    return [value isKindOfClass:[NSNumber class]] ? [(NSNumber *)value integerValue] : 0;
}

@implementation ApolloAnimeMedia

- (instancetype)init {
    if ((self = [super init])) _synonyms = @[];
    return self;
}

- (NSString *)displayTitle {
    NSArray<NSString *> *order;
    switch (ApolloAnimeTrackerPreferredTitleLanguage()) {
        case ApolloAnimeTitleLanguageRomaji:
            order = @[self.titleRomaji ?: @"", self.titleEnglish ?: @"", self.titleNative ?: @""];
            break;
        case ApolloAnimeTitleLanguageNative:
            order = @[self.titleNative ?: @"", self.titleRomaji ?: @"", self.titleEnglish ?: @""];
            break;
        case ApolloAnimeTitleLanguageEnglish:
            order = @[self.titleEnglish ?: @"", self.titleRomaji ?: @"", self.titleNative ?: @""];
            break;
    }
    for (NSString *title in order) {
        if (title.length) return title;
    }
    return @"Untitled";
}

- (NSString *)secondaryTitle {
    NSString *shown = self.displayTitle;
    NSString *shownKey = ApolloAnimeNormalizeTitle(shown);
    // Romaji under an English title (and the other way round); the native
    // name only when there is nothing else to tell two entries apart.
    for (NSString *title in @[self.titleRomaji ?: @"", self.titleEnglish ?: @"", self.titleNative ?: @""]) {
        if (title.length && ![ApolloAnimeNormalizeTitle(title) isEqualToString:shownKey]) return title;
    }
    return nil;
}

- (NSString *)formatLabel {
    NSString *format = self.format ?: @"";
    NSDictionary<NSString *, NSString *> *labels = @{
        @"TV": @"TV", @"TV_SHORT": @"TV Short", @"MOVIE": @"Movie", @"SPECIAL": @"Special", @"OVA": @"OVA",
        @"ONA": @"ONA", @"MUSIC": @"Music Video", @"NOVEL": @"Light Novel", @"ONE_SHOT": @"One-shot",
    };
    if ([format isEqualToString:@"MANGA"]) {
        // The trackers file Korean and Chinese comics under "manga" too.
        if ([self.countryOfOrigin isEqualToString:@"KR"]) return @"Manhwa";
        if ([self.countryOfOrigin isEqualToString:@"CN"] || [self.countryOfOrigin isEqualToString:@"TW"]) return @"Manhua";
        return @"Manga";
    }
    return labels[format] ?: (self.kind == ApolloAnimeMediaKindManga ? @"Manga" : @"Anime");
}

- (NSString *)statusLabel {
    NSString *status = self.status ?: @"";
    BOOL read = self.kind == ApolloAnimeMediaKindManga;
    if ([status isEqualToString:@"FINISHED"]) return @"Finished";
    if ([status isEqualToString:@"RELEASING"]) return read ? @"Publishing" : @"Airing";
    if ([status isEqualToString:@"NOT_YET_RELEASED"]) return @"Upcoming";
    if ([status isEqualToString:@"CANCELLED"]) return @"Cancelled";
    if ([status isEqualToString:@"HIATUS"]) return @"On Hiatus";
    return nil;
}

- (NSString *)formatLine {
    NSMutableArray<NSString *> *parts = [NSMutableArray arrayWithObject:[self formatLabel]];
    if (self.year > 0) [parts addObject:[NSString stringWithFormat:@"%ld", (long)self.year]];
    if (self.kind == ApolloAnimeMediaKindManga) {
        if (self.chapters > 0) {
            [parts addObject:[NSString stringWithFormat:@"%ld chapter%@", (long)self.chapters, self.chapters == 1 ? @"" : @"s"]];
        }
    } else if (self.episodes > 1) {
        [parts addObject:[NSString stringWithFormat:@"%ld episodes", (long)self.episodes]];
    }
    return [parts componentsJoinedByString:@" · "];
}

- (NSString *)statusLine {
    return [self statusLabel];
}

- (NSString *)detailLine {
    NSString *status = [self statusLabel];
    return status ? [NSString stringWithFormat:@"%@ · %@", [self formatLine], status] : [self formatLine];
}

- (NSArray<NSString *> *)allTitles {
    NSMutableArray<NSString *> *titles = [NSMutableArray array];
    for (NSString *title in @[self.titleRomaji ?: @"", self.titleEnglish ?: @"", self.titleNative ?: @""]) {
        if (title.length) [titles addObject:title];
    }
    for (id synonym in self.synonyms) {
        if ([synonym isKindOfClass:[NSString class]] && [(NSString *)synonym length]) [titles addObject:synonym];
    }
    return titles;
}

- (NSURL *)webURLForService:(ApolloAnimeTrackerService)service {
    NSString *section = self.kind == ApolloAnimeMediaKindManga ? @"manga" : @"anime";
    if (service == ApolloAnimeTrackerServiceMyAnimeList) {
        if (self.malID <= 0) return nil;
        return [NSURL URLWithString:[NSString stringWithFormat:@"https://myanimelist.net/%@/%ld", section, (long)self.malID]];
    }
    if (service == ApolloAnimeTrackerServiceKitsu) {
        if (self.kitsuID <= 0) return nil;
        // Kitsu's addresses take the readable name or the id.
        NSString *name = self.kitsuSlug.length ? self.kitsuSlug : [NSString stringWithFormat:@"%ld", (long)self.kitsuID];
        NSString *escaped = [name stringByAddingPercentEncodingWithAllowedCharacters:NSCharacterSet.URLPathAllowedCharacterSet];
        return [NSURL URLWithString:[NSString stringWithFormat:@"https://kitsu.app/%@/%@", section, escaped ?: @""]];
    }
    if (self.anilistID <= 0) return nil;
    return [NSURL URLWithString:[NSString stringWithFormat:@"https://anilist.co/%@/%ld", section, (long)self.anilistID]];
}

- (BOOL)pageKnownForService:(ApolloAnimeTrackerService)service {
    return service != ApolloAnimeTrackerServiceKitsu || self.kitsuResolved;
}

- (NSString *)description {
    return [NSString stringWithFormat:@"<media al=%ld mal=%ld %@ score=%.2f>", (long)self.anilistID, (long)self.malID,
            self.titleRomaji ?: self.titleEnglish ?: self.titleNative, self.matchScore];
}

@end

ApolloAnimeMedia *ApolloAnimeMediaFromAniListJSON(NSDictionary *json) {
    if (![json isKindOfClass:[NSDictionary class]]) return nil;
    NSInteger identifier = ApolloAnimeInteger(json[@"id"]);
    if (identifier <= 0) return nil;
    ApolloAnimeMedia *media = [ApolloAnimeMedia new];
    media.anilistID = identifier;
    media.malID = ApolloAnimeInteger(json[@"idMal"]);
    media.kind = [ApolloAnimeString(json[@"type"]) isEqualToString:@"MANGA"] ? ApolloAnimeMediaKindManga
                                                                              : ApolloAnimeMediaKindAnime;
    NSDictionary *title = [json[@"title"] isKindOfClass:[NSDictionary class]] ? json[@"title"] : nil;
    media.titleRomaji = ApolloAnimeString(title[@"romaji"]);
    media.titleEnglish = ApolloAnimeString(title[@"english"]);
    media.titleNative = ApolloAnimeString(title[@"native"]);
    NSMutableArray<NSString *> *synonyms = [NSMutableArray array];
    if ([json[@"synonyms"] isKindOfClass:[NSArray class]]) {
        for (id synonym in (NSArray *)json[@"synonyms"]) {
            if (ApolloAnimeString(synonym)) [synonyms addObject:synonym];
        }
    }
    media.synonyms = synonyms;
    media.format = ApolloAnimeString(json[@"format"]);
    media.status = ApolloAnimeString(json[@"status"]);
    media.year = ApolloAnimeInteger(json[@"seasonYear"]);
    if (media.year == 0 && [json[@"startDate"] isKindOfClass:[NSDictionary class]]) {
        media.year = ApolloAnimeInteger(json[@"startDate"][@"year"]);
    }
    media.episodes = ApolloAnimeInteger(json[@"episodes"]);
    media.chapters = ApolloAnimeInteger(json[@"chapters"]);
    media.popularity = ApolloAnimeInteger(json[@"popularity"]);
    media.averageScore = ApolloAnimeInteger(json[@"averageScore"]);
    media.countryOfOrigin = ApolloAnimeString(json[@"countryOfOrigin"]);
    media.isAdult = [json[@"isAdult"] isKindOfClass:[NSNumber class]] && [json[@"isAdult"] boolValue];
    NSDictionary *cover = [json[@"coverImage"] isKindOfClass:[NSDictionary class]] ? json[@"coverImage"] : nil;
    NSString *coverString = ApolloAnimeString(cover[@"large"]);
    NSURL *coverURL = coverString ? [NSURL URLWithString:coverString] : nil;
    if ([coverURL.scheme.lowercaseString isEqualToString:@"https"]) media.coverURL = coverURL;
    NSDictionary *entry = [json[@"mediaListEntry"] isKindOfClass:[NSDictionary class]] ? json[@"mediaListEntry"] : nil;
    media.listStatus = ApolloAnimeListStatusFromAniList(entry[@"status"]);
    return media;
}

#pragma mark - Ranking

NSArray<ApolloAnimeMedia *> *ApolloAnimeRankMedia(NSArray<ApolloAnimeMedia *> *media,
                                                 NSArray<NSString *> *candidates,
                                                 NSInteger seasonHint,
                                                 BOOL prefersMovie) {
    NSMutableArray<ApolloAnimeMedia *> *unique = [NSMutableArray array];
    NSMutableSet<NSNumber *> *seen = [NSMutableSet set];
    for (ApolloAnimeMedia *entry in media) {
        if ([seen containsObject:@(entry.anilistID)]) continue;
        [seen addObject:@(entry.anilistID)];
        [unique addObject:entry];
    }
    NSMutableDictionary<NSNumber *, NSNumber *> *sortKeys = [NSMutableDictionary dictionary];
    NSUInteger position = 0;
    for (ApolloAnimeMedia *entry in unique) {
        if (!entry.exact) {
            double best = 0;
            NSArray<NSString *> *titles = [entry allTitles];
            for (NSUInteger i = 0; i < candidates.count; i++) {
                // A later candidate was a weaker reading of the post.
                double score = ApolloAnimeTitleMatchScore(candidates[i], seasonHint, titles) * (1.0 - 0.04 * i);
                if (score > best) best = score;
            }
            entry.matchScore = best;
        } else {
            entry.matchScore = 1.0;
        }
        // Among equally good names: the series over its specials and music
        // videos, then the one more people follow, then the tracker's order.
        double key = entry.matchScore + (entry.exact ? 1.0 : 0);
        NSString *format = entry.format ?: @"";
        if ([@[@"TV", @"MOVIE", @"MANGA", @"NOVEL"] containsObject:format]) key += 0.015;
        else if ([@[@"MUSIC", @"SPECIAL", @"ONE_SHOT"] containsObject:format]) key -= 0.015;
        // The post said "movie": a series' film goes ahead of the series its
        // name was searched by, though not ahead of a much closer name.
        if (prefersMovie && format.length && ![format isEqualToString:@"MOVIE"]) key -= 0.2;
        if (entry.popularity > 0) key += MIN(0.02, log10((double)entry.popularity) / 300.0);
        key -= 0.0001 * position++;
        sortKeys[@(entry.anilistID)] = @(key);
    }
    [unique sortUsingComparator:^NSComparisonResult(ApolloAnimeMedia *a, ApolloAnimeMedia *b) {
        return [sortKeys[@(b.anilistID)] compare:sortKeys[@(a.anilistID)]];
    }];
    return unique;
}

#pragma mark - Transport

static NSURLSession *ApolloAnimeSession(void) {
    static NSURLSession *session;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSURLSessionConfiguration *configuration = [NSURLSessionConfiguration ephemeralSessionConfiguration];
        configuration.timeoutIntervalForRequest = 15;
        configuration.timeoutIntervalForResource = 30;
        configuration.HTTPCookieStorage = nil;
        configuration.HTTPShouldSetCookies = NO;
        configuration.URLCache = nil;
        session = [NSURLSession sessionWithConfiguration:configuration];
    });
    return session;
}

static NSError *ApolloAnimeError(ApolloAnimeTrackerError code, NSString *detail) {
    return [NSError errorWithDomain:ApolloAnimeTrackerErrorDomain code:code
                           userInfo:detail ? @{NSLocalizedFailureReasonErrorKey: detail} : nil];
}

// A step that gave no answer (not reached, busy, broken, blocked), as against
// one that answered "nothing" (404, or an empty body): what a lookup found
// without it is shown, but not kept as the whole answer.
static BOOL ApolloAnimeStepFailed(NSInteger status, NSError *error) {
    if (error && (error.code == ApolloAnimeTrackerErrorNetwork || error.code == ApolloAnimeTrackerErrorBusy)) return YES;
    return status == 401 || status == 403 || status == 408;
}

// One lookup's bookkeeping, shared by its steps (they run one after another).
@interface ApolloAnimeLookupPass : NSObject
@property (atomic, assign) BOOL partial;
@property (atomic, assign) BOOL prefersMovie;
@end
@implementation ApolloAnimeLookupPass
@end

// One JSON round trip. `completion` runs on a background queue with the parsed
// top-level object (a dictionary for every endpoint used here) and the status.
static void ApolloAnimeSendJSON(NSURLRequest *request,
                                void (^completion)(NSDictionary *_Nullable json, NSInteger status, NSError *_Nullable error)) {
    [[ApolloAnimeSession() dataTaskWithRequest:request
                             completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        NSInteger status = [response isKindOfClass:[NSHTTPURLResponse class]] ? ((NSHTTPURLResponse *)response).statusCode : 0;
        if (error || status == 0) {
            completion(nil, status, ApolloAnimeError(ApolloAnimeTrackerErrorNetwork, error.localizedDescription));
            return;
        }
        if (status == 429 || status >= 500) {
            completion(nil, status, ApolloAnimeError(ApolloAnimeTrackerErrorBusy, [NSString stringWithFormat:@"HTTP %ld", (long)status]));
            return;
        }
        id json = nil;
        if (data.length > 0 && data.length <= kAnimeMaximumResponseBytes) {
            json = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        }
        if (![json isKindOfClass:[NSDictionary class]]) {
            completion(nil, status, ApolloAnimeError(ApolloAnimeTrackerErrorBadResponse,
                                                     [NSString stringWithFormat:@"HTTP %ld", (long)status]));
            return;
        }
        completion(json, status, nil);
    }] resume];
}

static NSMutableURLRequest *ApolloAnimeAniListRequest(NSString *query, NSDictionary *variables, NSString *token) {
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:kAniListEndpoint]];
    request.HTTPMethod = @"POST";
    [request setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    [request setValue:@"application/json" forHTTPHeaderField:@"Accept"];
    if (token.length) [request setValue:[@"Bearer " stringByAppendingString:token] forHTTPHeaderField:@"Authorization"];
    request.HTTPBody = [NSJSONSerialization dataWithJSONObject:@{@"query": query, @"variables": variables ?: @{}}
                                                       options:0 error:nil];
    return request;
}

// A Kitsu API request. `query` is name/value pairs in order (its bracketed
// names, filter[slug], are percent-encoded by NSURLComponents, which Kitsu's
// own links do too); the token is sent only when given.
static NSMutableURLRequest *ApolloAnimeKitsuRequest(NSString *path, NSArray<NSString *> *query, NSString *token) {
    NSURLComponents *components = [NSURLComponents componentsWithString:[kKitsuAPIBase stringByAppendingString:path]];
    NSMutableArray<NSURLQueryItem *> *items = [NSMutableArray array];
    for (NSUInteger i = 0; i + 1 < query.count; i += 2) {
        [items addObject:[NSURLQueryItem queryItemWithName:query[i] value:query[i + 1]]];
    }
    if (items.count) components.queryItems = items;
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:components.URL];
    [request setValue:kKitsuMediaType forHTTPHeaderField:@"Accept"];
    if (token.length) [request setValue:[@"Bearer " stringByAppendingString:token] forHTTPHeaderField:@"Authorization"];
    request.timeoutInterval = 12;
    return request;
}

// Kitsu files an id as a string.
static NSInteger ApolloAnimeKitsuInteger(id value) {
    if ([value isKindOfClass:[NSNumber class]]) return [(NSNumber *)value integerValue];
    if ([value isKindOfClass:[NSString class]]) {
        // "154587", and on old rows "anime/154587".
        NSString *last = [(NSString *)value componentsSeparatedByString:@"/"].lastObject;
        NSInteger number = last.integerValue;
        return number > 0 ? number : 0;
    }
    return 0;
}

static NSString *ApolloAnimeKitsuSection(ApolloAnimeMediaKind kind) {
    return kind == ApolloAnimeMediaKindManga ? @"manga" : @"anime";
}

// The first message of a Kitsu error body.
static NSString *ApolloAnimeKitsuErrorDetail(NSDictionary *json) {
    NSDictionary *first = [json[@"errors"] isKindOfClass:[NSArray class]] ? [json[@"errors"] firstObject] : nil;
    if (![first isKindOfClass:[NSDictionary class]]) return nil;
    return ApolloAnimeString(first[@"detail"]) ?: ApolloAnimeString(first[@"title"]);
}

// AniList answers a lookup that found nothing with HTTP 404 plus a normal
// GraphQL body, and a bad token with 400/401 — the body decides.
static BOOL ApolloAnimeAniListTokenWasRefused(NSDictionary *json, NSInteger status) {
    if (status == 401) return YES;
    for (NSDictionary *error in [json[@"errors"] isKindOfClass:[NSArray class]] ? json[@"errors"] : @[]) {
        if (![error isKindOfClass:[NSDictionary class]]) continue;
        NSString *message = ApolloAnimeString(error[@"message"]).lowercaseString;
        if ([message containsString:@"invalid token"] || [message containsString:@"unauthorized"]) return YES;
    }
    return NO;
}

#pragma mark - Lookups

@implementation ApolloAnimeTrackerClient

+ (NSCache<NSString *, NSArray<ApolloAnimeMedia *> *> *)cache {
    static NSCache *cache;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        cache = [NSCache new];
        cache.countLimit = 60;
    });
    return cache;
}

+ (void)forgetCachedLookups {
    [[self cache] removeAllObjects];
}

// "<kind>|<AniList id>" -> @[Kitsu id, slug] (id 0: Kitsu has no page for
// it). Kitsu's ids don't change with who is signed in, so these outlive the
// lookups above.
+ (NSCache<NSString *, NSArray *> *)kitsuPages {
    static NSCache *cache;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        cache = [NSCache new];
        cache.countLimit = 200;
    });
    return cache;
}

+ (NSString *)kitsuPageKeyForKind:(ApolloAnimeMediaKind)kind anilistID:(NSInteger)anilistID {
    return [NSString stringWithFormat:@"%ld|%ld", (long)kind, (long)anilistID];
}

// One question to Kitsu's id map: which of its series is this other site's
// `externalID`? `completion` (arbitrary queue) gets 0 when it has no row.
+ (void)askKitsuForSite:(NSString *)site
             externalID:(NSInteger)externalID
                   kind:(ApolloAnimeMediaKind)kind
             completion:(void (^)(NSInteger kitsuID, NSString *_Nullable slug, NSError *_Nullable error))completion {
    NSString *section = ApolloAnimeKitsuSection(kind);
    NSArray<NSString *> *query = @[
        @"filter[externalSite]", [NSString stringWithFormat:@"%@/%@", site, section],
        @"filter[externalId]", [NSString stringWithFormat:@"%ld", (long)externalID],
        @"include", @"item",
        [NSString stringWithFormat:@"fields[%@]", section], @"slug",
        @"page[limit]", @"1",
    ];
    ApolloAnimeSendJSON(ApolloAnimeKitsuRequest(@"/mappings", query, nil), ^(NSDictionary *json, NSInteger status, NSError *error) {
        if (error || status < 200 || status >= 300) {
            completion(0, nil, error ?: ApolloAnimeError(ApolloAnimeTrackerErrorBadResponse,
                                                         [NSString stringWithFormat:@"HTTP %ld", (long)status]));
            return;
        }
        NSDictionary *row = [json[@"data"] isKindOfClass:[NSArray class]] ? [json[@"data"] firstObject] : nil;
        NSDictionary *relationships = [row isKindOfClass:[NSDictionary class]] ? row[@"relationships"] : nil;
        NSDictionary *item = [relationships isKindOfClass:[NSDictionary class]] ? relationships[@"item"] : nil;
        NSDictionary *data = [item isKindOfClass:[NSDictionary class]] ? item[@"data"] : nil;
        NSInteger kitsuID = 0;
        if ([data isKindOfClass:[NSDictionary class]] && [ApolloAnimeString(data[@"type"]) isEqualToString:section]) {
            kitsuID = ApolloAnimeKitsuInteger(data[@"id"]);
        }
        NSString *slug = nil;
        for (NSDictionary *included in [json[@"included"] isKindOfClass:[NSArray class]] ? json[@"included"] : @[]) {
            if (![included isKindOfClass:[NSDictionary class]]) continue;
            if (ApolloAnimeKitsuInteger(included[@"id"]) != kitsuID) continue;
            NSDictionary *attributes = [included[@"attributes"] isKindOfClass:[NSDictionary class]] ? included[@"attributes"] : nil;
            slug = ApolloAnimeString(attributes[@"slug"]);
        }
        completion(kitsuID, slug, nil);
    });
}

+ (void)resolvePageForMedia:(ApolloAnimeMedia *)media
                    service:(ApolloAnimeTrackerService)service
                 completion:(void (^)(NSError *_Nullable))completion {
    void (^finish)(NSInteger, NSString *, NSError *) = ^(NSInteger kitsuID, NSString *slug, NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!error) {
                media.kitsuID = kitsuID;
                media.kitsuSlug = slug;
                media.kitsuResolved = YES;
                [[self kitsuPages] setObject:@[@(kitsuID), slug ?: @""]
                                      forKey:[self kitsuPageKeyForKind:media.kind anilistID:media.anilistID]];
                ApolloLog(@"[AnimeTracker] Kitsu id map: AniList %ld -> Kitsu %ld", (long)media.anilistID, (long)kitsuID);
            }
            completion(error);
        });
    };
    if ([media pageKnownForService:service]) {
        dispatch_async(dispatch_get_main_queue(), ^{ completion(nil); });
        return;
    }
    NSArray *known = [[self kitsuPages] objectForKey:[self kitsuPageKeyForKind:media.kind anilistID:media.anilistID]];
    if (known.count == 2) {
        finish([known[0] integerValue], [known[1] length] ? known[1] : nil, nil);
        return;
    }
    // By its AniList id; a series Kitsu has only tied to MyAnimeList, by that.
    [self askKitsuForSite:@"anilist" externalID:media.anilistID kind:media.kind
               completion:^(NSInteger kitsuID, NSString *slug, NSError *error) {
        if (error || kitsuID > 0 || media.malID <= 0) {
            finish(kitsuID, slug, error);
            return;
        }
        [self askKitsuForSite:@"myanimelist" externalID:media.malID kind:media.kind completion:finish];
    }];
}

// The other direction, for a Kitsu link: the AniList and MyAnimeList ids
// Kitsu's id map has for its series (0 each when it has none), plus the
// series' own id and slug. `completion` on an arbitrary queue.
+ (void)mapKitsuReference:(ApolloAnimeReference *)reference
               completion:(void (^)(NSInteger anilistID, NSInteger malID, NSInteger kitsuID, NSString *_Nullable slug,
                                    BOOL failed))completion {
    NSString *section = ApolloAnimeKitsuSection(reference.kind);
    NSArray<NSString *> *fields = @[
        @"include", @"mappings",
        [NSString stringWithFormat:@"fields[%@]", section], @"slug",
        @"fields[mappings]", @"externalSite,externalId",
    ];
    NSString *path;
    NSArray<NSString *> *query = fields;
    if (reference.numericID > 0) {
        path = [NSString stringWithFormat:@"/%@/%ld", section, (long)reference.numericID];
    } else {
        // The readable name is the address's second part, as written.
        NSArray<NSString *> *parts = reference.URL.pathComponents;
        NSString *slug = parts.count > 2 ? parts[2].lowercaseString : nil;
        if (slug.length == 0) {
            completion(0, 0, 0, nil, NO);
            return;
        }
        path = [@"/" stringByAppendingString:section];
        query = [@[@"filter[slug]", slug, @"page[limit]", @"1"] arrayByAddingObjectsFromArray:fields];
    }
    ApolloAnimeSendJSON(ApolloAnimeKitsuRequest(path, query, nil), ^(NSDictionary *json, NSInteger status, NSError *error) {
        id data = json[@"data"];
        if ([data isKindOfClass:[NSArray class]]) data = [(NSArray *)data firstObject];
        NSInteger kitsuID = [data isKindOfClass:[NSDictionary class]] ? ApolloAnimeKitsuInteger(data[@"id"]) : 0;
        NSDictionary *attributes = (kitsuID > 0 && [data[@"attributes"] isKindOfClass:[NSDictionary class]]) ? data[@"attributes"] : nil;
        NSInteger anilistID = 0, malID = 0;
        for (NSDictionary *included in [json[@"included"] isKindOfClass:[NSArray class]] ? json[@"included"] : @[]) {
            if (![included isKindOfClass:[NSDictionary class]]) continue;
            NSDictionary *mapping = [included[@"attributes"] isKindOfClass:[NSDictionary class]] ? included[@"attributes"] : nil;
            NSString *site = ApolloAnimeString(mapping[@"externalSite"]).lowercaseString;
            NSInteger identifier = ApolloAnimeKitsuInteger(mapping[@"externalId"]);
            if (identifier <= 0) continue;
            if ([site hasPrefix:@"anilist"] && anilistID == 0) anilistID = identifier;
            else if ([site hasPrefix:@"myanimelist"] && malID == 0) malID = identifier;
        }
        ApolloLog(@"[AnimeTracker] Kitsu link: Kitsu %ld -> AniList %ld, MyAnimeList %ld (HTTP %ld)", (long)kitsuID,
                  (long)anilistID, (long)malID, (long)status);
        completion(anilistID, malID, kitsuID, ApolloAnimeString(attributes[@"slug"]), ApolloAnimeStepFailed(status, error));
    });
}

// One AniList request: an optional lookup by id plus a search per candidate.
// `completion` runs on a background queue with every entry it returned, the
// one reached by id first and marked exact.
+ (void)fetchAniListExactID:(NSInteger)anilistID
                      malID:(NSInteger)malID
                 candidates:(NSArray<NSString *> *)candidates
                       kind:(ApolloAnimeMediaKind)kind
                allowsToken:(BOOL)allowsToken
                 completion:(void (^)(NSArray<ApolloAnimeMedia *> *found, NSError *_Nullable error))completion {
    NSString *type = kind == ApolloAnimeMediaKindManga ? @"MANGA" : @"ANIME";
    // The entry's place on the user's list rides along only while AniList is
    // the chosen tracker. With MyAnimeList or Kitsu chosen (and an AniList
    // sign-in still stored) AniList's answer would pass for theirs: the card
    // would offer "Add" for a series that tracker already has as Completed.
    BOOL wantsList = allowsToken && ApolloAnimeTrackerPreferredService() == ApolloAnimeTrackerServiceAniList;
    NSString *token = wantsList ? [ApolloAnimeTrackerAuth accessTokenForService:ApolloAnimeTrackerServiceAniList] : nil;
    NSString *fields = token.length ? [kAniListMediaFields stringByAppendingString:@" mediaListEntry{status}"]
                                    : kAniListMediaFields;

    // AniList refuses a query that declares a variable it never uses (HTTP
    // 400, "Variable "$type" is never used"), and a lookup by AniList id alone
    // uses no type: anime and manga share one id space there. So each
    // variable is declared only by the part that uses it.
    NSMutableArray<NSString *> *declared = [NSMutableArray array];
    NSMutableDictionary *variables = [NSMutableDictionary dictionary];
    NSMutableString *body = [NSMutableString string];
    NSUInteger count = MIN(candidates.count, kAnimeSearchesPerRequest);
    if (count > 0 || (anilistID <= 0 && malID > 0)) {
        [declared addObject:@"$type:MediaType"];
        variables[@"type"] = type;
    }
    if (anilistID > 0) {
        [declared addObject:@"$id:Int"];
        variables[@"id"] = @(anilistID);
        [body appendFormat:@" exact:Media(id:$id){%@}", fields];
    } else if (malID > 0) {
        [declared addObject:@"$idMal:Int"];
        variables[@"idMal"] = @(malID);
        [body appendFormat:@" exact:Media(idMal:$idMal,type:$type){%@}", fields];
    }
    for (NSUInteger i = 0; i < count; i++) {
        [declared addObject:[NSString stringWithFormat:@"$s%lu:String", (unsigned long)i]];
        variables[[NSString stringWithFormat:@"s%lu", (unsigned long)i]] = candidates[i];
        [body appendFormat:@" s%lu:Page(perPage:%lu){media(search:$s%lu,type:$type,sort:SEARCH_MATCH){%@}}",
         (unsigned long)i, (unsigned long)kAnimeResultsPerSearch, (unsigned long)i, fields];
    }
    if (body.length == 0) {
        completion(@[], nil);
        return;
    }
    NSString *query = [NSString stringWithFormat:@"query(%@){%@ }", [declared componentsJoinedByString:@","], body];

    ApolloAnimeSendJSON(ApolloAnimeAniListRequest(query, variables, token), ^(NSDictionary *json, NSInteger status, NSError *error) {
        if (!error && token.length && ApolloAnimeAniListTokenWasRefused(json, status)) {
            // An expired or revoked sign-in must not break looking things up,
            // and nothing renews it: it is dropped, so the sheet offers to sign
            // in, and the lookup goes on without it.
            [ApolloAnimeTrackerAuth noteRefusedToken:token forService:ApolloAnimeTrackerServiceAniList];
            [self fetchAniListExactID:anilistID malID:malID candidates:candidates kind:kind allowsToken:NO completion:completion];
            return;
        }
        NSDictionary *data = [json[@"data"] isKindOfClass:[NSDictionary class]] ? json[@"data"] : nil;
        // 404 is AniList's answer for an id it doesn't have; the names asked in
        // the same request are answered beside it. Any other refusal is not the
        // answer "no such series".
        BOOL answered = (status >= 200 && status < 300) || status == 404;
        if (error || !data || !answered) {
            completion(@[], error ?: ApolloAnimeError(ApolloAnimeTrackerErrorBadResponse,
                                                      [NSString stringWithFormat:@"HTTP %ld", (long)status]));
            return;
        }
        NSMutableArray<ApolloAnimeMedia *> *found = [NSMutableArray array];
        ApolloAnimeMedia *exact = ApolloAnimeMediaFromAniListJSON(data[@"exact"]);
        if (exact) {
            exact.exact = YES;
            [found addObject:exact];
        }
        for (NSUInteger i = 0; i < count; i++) {
            NSDictionary *page = data[[NSString stringWithFormat:@"s%lu", (unsigned long)i]];
            NSArray *list = [page isKindOfClass:[NSDictionary class]] ? page[@"media"] : nil;
            if (![list isKindOfClass:[NSArray class]]) continue;
            for (id item in list) {
                ApolloAnimeMedia *media = ApolloAnimeMediaFromAniListJSON(item);
                if (media) [found addObject:media];
            }
        }
        // A signed-in answer says where each entry sits on the user's list.
        for (ApolloAnimeMedia *media in found) media.listStatusKnown = token.length > 0;
        completion(found, nil);
    });
}

// Asks one group of candidates, then the next only while nothing found so far
// fits (see candidateTiers). The lookup by id rides the first request.
// `pass.partial` is set when a later group failed: what the earlier ones found
// is still shown, but it is not the whole answer and must not be cached.
+ (void)lookUpTiers:(NSArray<NSArray<NSString *> *> *)tiers
               pass:(ApolloAnimeLookupPass *)pass
              index:(NSUInteger)index
            exactID:(NSInteger)anilistID
              malID:(NSInteger)malID
               kind:(ApolloAnimeMediaKind)kind
         seasonHint:(NSInteger)seasonHint
              found:(NSArray<ApolloAnimeMedia *> *)found
              asked:(NSArray<NSString *> *)asked
         completion:(ApolloAnimeLookupCompletion)completion {
    NSArray<NSString *> *tier = index < tiers.count ? tiers[index] : @[];
    if (tier.count > kAnimeSearchesPerRequest) tier = [tier subarrayWithRange:NSMakeRange(0, kAnimeSearchesPerRequest)];
    BOOL first = index == 0;
    [self fetchAniListExactID:first ? anilistID : 0 malID:first ? malID : 0 candidates:tier kind:kind allowsToken:YES
                   completion:^(NSArray<ApolloAnimeMedia *> *more, NSError *error) {
        NSArray<ApolloAnimeMedia *> *all = [found arrayByAddingObjectsFromArray:more];
        NSArray<NSString *> *allAsked = [asked arrayByAddingObjectsFromArray:tier];
        NSArray<ApolloAnimeMedia *> *ranked = ApolloAnimeRankMedia(all, allAsked, seasonHint, pass.prefersMovie);
        ApolloAnimeMedia *best = ranked.firstObject;
        BOOL settled = best.exact || best.matchScore >= kAnimeGoodEnoughScore;
        if (!error && !settled && index + 1 < tiers.count) {
            ApolloLog(@"[AnimeTracker] best match so far %.2f; asking the next %lu name(s)", best.matchScore,
                      (unsigned long)tiers[index + 1].count);
            [self lookUpTiers:tiers pass:pass index:index + 1 exactID:0 malID:0 kind:kind seasonHint:seasonHint
                        found:all asked:allAsked completion:completion];
            return;
        }
        // A later group that failed leaves what the earlier ones found.
        NSError *reported = ranked.count ? nil : error;
        if (error && ranked.count) pass.partial = YES;
        dispatch_async(dispatch_get_main_queue(), ^{ completion(ranked, reported); });
    }];
}

// AniDB / Kitsu / LiveChart / Anime-Planet ids -> AniList's, through the
// community id map (arm.haglund.dev; it is sent the public id from the link
// and nothing else). `completion` gets 0 when it has no row for the id, and
// `failed` when the map could not be reached at all.
+ (void)mapReferenceToAniListID:(ApolloAnimeReference *)reference
                     completion:(void (^)(NSInteger anilistID, BOOL failed))completion {
    NSString *source = nil, *identifier = nil;
    switch (reference.site) {
        case ApolloAnimeSiteAniDB:     source = @"anidb"; break;
        case ApolloAnimeSiteKitsu:     source = @"kitsu"; break;
        case ApolloAnimeSiteLiveChart: source = @"livechart"; break;
        case ApolloAnimeSiteAnimePlanet:
            source = @"anime-planet";
            identifier = reference.URL.pathComponents.count > 2 ? reference.URL.pathComponents[2] : nil;
            break;
        default: break;
    }
    if (!identifier && reference.numericID > 0) identifier = [NSString stringWithFormat:@"%ld", (long)reference.numericID];
    // The map only knows anime.
    if (!source || identifier.length == 0 || reference.kind == ApolloAnimeMediaKindManga) {
        completion(0, NO);
        return;
    }
    NSURLComponents *components = [NSURLComponents componentsWithString:kARMEndpoint];
    components.queryItems = @[[NSURLQueryItem queryItemWithName:@"source" value:source],
                              [NSURLQueryItem queryItemWithName:@"id" value:identifier]];
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:components.URL];
    [request setValue:@"application/json" forHTTPHeaderField:@"Accept"];
    request.timeoutInterval = 8;
    ApolloAnimeSendJSON(request, ^(NSDictionary *json, NSInteger status, NSError *error) {
        NSInteger anilistID = ApolloAnimeInteger(json[@"anilist"]);
        ApolloLog(@"[AnimeTracker] id map: %@ id -> AniList %ld (HTTP %ld%@)", source, (long)anilistID, (long)status,
                  error ? [NSString stringWithFormat:@", %@", error.localizedDescription] : @"");
        completion(anilistID, ApolloAnimeStepFailed(status, error));
    });
}

+ (void)lookUpDetection:(ApolloAnimeDetection *)detection
                   kind:(ApolloAnimeMediaKind)kind
             completion:(ApolloAnimeLookupCompletion)completion {
    ApolloAnimeReference *reference = detection.references.firstObject;
    if (kind == ApolloAnimeMediaKindUnknown) kind = reference.kind;
    if (kind == ApolloAnimeMediaKindUnknown) kind = detection.preferredKind;
    if (kind == ApolloAnimeMediaKindUnknown) kind = ApolloAnimeMediaKindAnime;

    // A link's readable part is as sure a name as any the title offers.
    NSMutableArray<NSArray<NSString *> *> *tiers = [NSMutableArray array];
    if (reference.slugTitle.length) [tiers addObject:@[reference.slugTitle]];
    if (detection.candidateTiers.count) [tiers addObjectsFromArray:detection.candidateTiers];
    else if (detection.titleCandidates.count) [tiers addObject:detection.titleCandidates];
    // A link to the other kind's page (a manga link under an anime search)
    // can't be the exact entry of this search.
    BOOL referenceApplies = reference && (reference.kind == kind || reference.kind == ApolloAnimeMediaKindUnknown);
    NSInteger seasonHint = detection.seasonHint;

    NSMutableArray<NSString *> *tierKeys = [NSMutableArray array];
    for (NSArray<NSString *> *tier in tiers) [tierKeys addObject:[tier componentsJoinedByString:@"\x1f"]];
    // Signed-in answers carry the user's list, so they are their own entries.
    // So are the chosen tracker's: an entry's list status is that tracker's.
    NSString *cacheKey = [NSString stringWithFormat:@"%ld|%ld|%ld|%ld%d|%@|%ld%d%d%d", (long)kind,
                          referenceApplies ? (long)reference.site : 0L, referenceApplies ? (long)reference.numericID : 0L,
                          (long)seasonHint, detection.prefersMovie, [tierKeys componentsJoinedByString:@"\x1e"],
                          (long)ApolloAnimeTrackerPreferredService(),
                          [ApolloAnimeTrackerAuth isSignedInToService:ApolloAnimeTrackerServiceAniList],
                          [ApolloAnimeTrackerAuth isSignedInToService:ApolloAnimeTrackerServiceMyAnimeList],
                          [ApolloAnimeTrackerAuth isSignedInToService:ApolloAnimeTrackerServiceKitsu]];
    NSArray<ApolloAnimeMedia *> *cached = [[self cache] objectForKey:cacheKey];
    if (cached) {
        dispatch_async(dispatch_get_main_queue(), ^{
            // What is kept is the series, not where it sits on the user's
            // list: that can have changed since (the tracker's site, another
            // app), so the card reads it again before it offers Add.
            for (ApolloAnimeMedia *media in cached) media.listStatusKnown = NO;
            completion(cached, nil);
        });
        return;
    }
    // Only a whole answer is kept: one built while a step was unreachable
    // (a later name group, an id map) would otherwise stand in for it all session.
    ApolloAnimeLookupPass *pass = [ApolloAnimeLookupPass new];
    pass.prefersMovie = kind == ApolloAnimeMediaKindAnime && detection.prefersMovie;
    ApolloAnimeLookupCompletion finish = ^(NSArray<ApolloAnimeMedia *> *results, NSError *error) {
        if (!error && results.count && !pass.partial) [[self cache] setObject:results forKey:cacheKey];
        // A link whose id could not be looked up is not "no such series".
        if (!error && results.count == 0 && pass.partial) error = ApolloAnimeError(ApolloAnimeTrackerErrorBusy, nil);
        completion(results, error);
    };
    void (^run)(NSInteger, NSInteger) = ^(NSInteger anilistID, NSInteger malID) {
        [self lookUpTiers:tiers pass:pass index:0 exactID:anilistID malID:malID kind:kind seasonHint:seasonHint
                    found:@[] asked:@[] completion:finish];
    };
    if (!referenceApplies) {
        run(0, 0);
        return;
    }
    switch (reference.site) {
        case ApolloAnimeSiteAniList:
            run(reference.numericID, 0);
            return;
        case ApolloAnimeSiteMyAnimeList:
        case ApolloAnimeSiteShikimori:   // its ids are MyAnimeList's
            run(0, reference.numericID);
            return;
        case ApolloAnimeSiteKitsu: {
            // Kitsu's own id map knows anime and manga, by id or by the
            // address's readable name; the community map below only anime ids.
            [self mapKitsuReference:reference completion:^(NSInteger anilistID, NSInteger malID, NSInteger kitsuID,
                                                           NSString *slug, BOOL failed) {
                if (failed) pass.partial = YES;
                if (anilistID <= 0 && malID <= 0) {
                    if (reference.numericID > 0) {
                        [self mapReferenceToAniListID:reference completion:^(NSInteger mapped, BOOL mapFailed) {
                            if (mapFailed) pass.partial = YES;
                            run(mapped, 0);
                        }];
                    } else {
                        run(0, 0);
                    }
                    return;
                }
                // The entry the link reaches is Kitsu's own: no need to ask again.
                [self lookUpTiers:tiers pass:pass index:0 exactID:anilistID malID:malID kind:kind seasonHint:seasonHint
                            found:@[] asked:@[] completion:^(NSArray<ApolloAnimeMedia *> *results, NSError *error) {
                    for (ApolloAnimeMedia *media in results) {
                        if (!media.exact || kitsuID <= 0) continue;
                        media.kitsuID = kitsuID;
                        media.kitsuSlug = slug;
                        media.kitsuResolved = YES;
                    }
                    finish(results, error);
                }];
            }];
            return;
        }
        default:
            [self mapReferenceToAniListID:reference completion:^(NSInteger anilistID, BOOL mapFailed) {
                if (mapFailed) pass.partial = YES;
                run(anilistID, 0);
            }];
            return;
    }
}

+ (void)searchTitle:(NSString *)title kind:(ApolloAnimeMediaKind)kind completion:(ApolloAnimeLookupCompletion)completion {
    NSString *trimmed = [title stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (trimmed.length == 0) {
        dispatch_async(dispatch_get_main_queue(), ^{ completion(@[], nil); });
        return;
    }
    // A pasted tracker link is a lookup by id, not a search for the URL's text.
    ApolloAnimeDetection *detection = [ApolloAnimeDetection new];
    ApolloAnimeReference *reference = ApolloAnimeReferenceFromURL([NSURL URLWithString:trimmed]);
    if (reference) {
        detection.references = @[reference];
        if (kind == ApolloAnimeMediaKindUnknown || reference.kind != ApolloAnimeMediaKindUnknown) kind = reference.kind;
    } else {
        if (trimmed.length > 100) trimmed = [trimmed substringToIndex:100];
        detection.titleCandidates = @[trimmed];
        detection.candidateTiers = @[@[trimmed]];
    }
    [self lookUpDetection:detection kind:kind completion:completion];
}

#pragma mark - Lists

// One request with the user's token, which `build` gets. A token the tracker
// refuses is renewed and the request sent once more. The error is NotSignedIn
// only when there is no sign-in left to use. `completion` on an arbitrary queue.
+ (void)sendToService:(ApolloAnimeTrackerService)service
              request:(NSURLRequest *(^)(NSString *token))build
           completion:(void (^)(NSDictionary *_Nullable json, NSInteger status, NSError *_Nullable error))completion {
    [self sendToService:service retrying:NO request:build completion:completion];
}

+ (void)sendToService:(ApolloAnimeTrackerService)service
             retrying:(BOOL)retrying
              request:(NSURLRequest *(^)(NSString *token))build
           completion:(void (^)(NSDictionary *_Nullable json, NSInteger status, NSError *_Nullable error))completion {
    [ApolloAnimeTrackerAuth validTokenForService:service completion:^(NSString *token, BOOL unreachable) {
        if (token.length == 0) {
            completion(nil, 0, ApolloAnimeError(unreachable ? ApolloAnimeTrackerErrorNetwork : ApolloAnimeTrackerErrorNotSignedIn, nil));
            return;
        }
        ApolloAnimeSendJSON(build(token), ^(NSDictionary *json, NSInteger status, NSError *error) {
            BOOL refused = status == 401 ||
                (service == ApolloAnimeTrackerServiceAniList && ApolloAnimeAniListTokenWasRefused(json, status));
            if (!refused) {
                completion(json, status, error);
                return;
            }
            ApolloLog(@"[AnimeTracker] %@ refused the token (HTTP %ld)%@", ApolloAnimeTrackerServiceName(service), (long)status,
                      retrying ? @" again" : @"");
            if (retrying) {
                // Refused fresh from a renewal: only a new sign-in helps.
                [ApolloAnimeTrackerAuth signOutOfService:service];
                completion(nil, status, ApolloAnimeError(ApolloAnimeTrackerErrorNotSignedIn, nil));
                return;
            }
            [ApolloAnimeTrackerAuth noteRefusedToken:token forService:service];
            [self sendToService:service retrying:YES request:build completion:completion];
        });
    }];
}

+ (void)setListStatus:(ApolloAnimeListStatus)status
             forMedia:(ApolloAnimeMedia *)media
              service:(ApolloAnimeTrackerService)service
           completion:(void (^)(NSError *_Nullable))completion {
    void (^finish)(NSError *) = ^(NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!error) {
                media.listStatus = status;
                media.listStatusKnown = YES;
                // Cached lookups carry the old list status.
                [self forgetCachedLookups];
            }
            completion(error);
        });
    };
    if (status == ApolloAnimeListStatusNone) {
        finish(ApolloAnimeError(ApolloAnimeTrackerErrorRejected, nil));
        return;
    }
    if (service == ApolloAnimeTrackerServiceKitsu) {
        [self resolvePageForMedia:media service:service completion:^(NSError *resolveError) {
            if (resolveError || media.kitsuID <= 0) {
                finish(resolveError ?: ApolloAnimeError(ApolloAnimeTrackerErrorNotOnTracker, nil));
                return;
            }
            NSString *userID = [ApolloAnimeTrackerAuth kitsuUserID];
            if (userID.length == 0) {
                finish(ApolloAnimeError(ApolloAnimeTrackerErrorNotSignedIn, nil));
                return;
            }
            // Kitsu's list is a set of library entries: a series already
            // on one has its entry changed, a new one gets an entry made.
            NSString *section = ApolloAnimeKitsuSection(media.kind);
            NSString *entryID = media.kitsuEntryID;
            NSMutableDictionary *data = [NSMutableDictionary dictionary];
            data[@"type"] = @"libraryEntries";
            data[@"attributes"] = @{@"status": ApolloAnimeKitsuStatusName(status)};
            if (entryID.length) {
                data[@"id"] = entryID;
            } else {
                data[@"relationships"] = @{
                    @"user": @{@"data": @{@"type": @"users", @"id": userID}},
                    section: @{@"data": @{@"type": section, @"id": [NSString stringWithFormat:@"%ld", (long)media.kitsuID]}},
                };
            }
            [self sendToService:service request:^NSURLRequest *(NSString *token) {
                NSString *path = entryID.length ? [@"/library-entries/" stringByAppendingString:entryID] : @"/library-entries";
                NSMutableURLRequest *request = ApolloAnimeKitsuRequest(path, @[], token);
                request.HTTPMethod = entryID.length ? @"PATCH" : @"POST";
                [request setValue:kKitsuMediaType forHTTPHeaderField:@"Content-Type"];
                request.HTTPBody = [NSJSONSerialization dataWithJSONObject:@{@"data": data} options:0 error:nil];
                return request;
            } completion:^(NSDictionary *json, NSInteger httpStatus, NSError *error) {
                if (error) {
                    finish(error);
                    return;
                }
                NSDictionary *saved = [json[@"data"] isKindOfClass:[NSDictionary class]] ? json[@"data"] : nil;
                NSInteger savedID = ApolloAnimeKitsuInteger(saved[@"id"]);
                if (httpStatus < 200 || httpStatus >= 300 || savedID <= 0) {
                    finish(ApolloAnimeError(ApolloAnimeTrackerErrorRejected, ApolloAnimeKitsuErrorDetail(json)));
                    return;
                }
                dispatch_async(dispatch_get_main_queue(), ^{
                    media.kitsuEntryID = [NSString stringWithFormat:@"%ld", (long)savedID];
                });
                finish(nil);
            }];
        }];
        return;
    }
    if (service == ApolloAnimeTrackerServiceMyAnimeList) {
        if (media.malID <= 0) {
            finish(ApolloAnimeError(ApolloAnimeTrackerErrorNotOnTracker, nil));
            return;
        }
        NSString *section = media.kind == ApolloAnimeMediaKindManga ? @"manga" : @"anime";
        NSURL *url = [NSURL URLWithString:[NSString stringWithFormat:@"%@/%@/%ld/my_list_status", kMALAPIBase,
                                           section, (long)media.malID]];
        NSData *body = [[@"status=" stringByAppendingString:ApolloAnimeMALStatusName(status, media.kind)]
                        dataUsingEncoding:NSUTF8StringEncoding];
        [self sendToService:service request:^NSURLRequest *(NSString *token) {
            NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url];
            // MyAnimeList's own examples and the other clients send PUT.
            request.HTTPMethod = @"PUT";
            [request setValue:[@"Bearer " stringByAppendingString:token] forHTTPHeaderField:@"Authorization"];
            [request setValue:@"application/x-www-form-urlencoded" forHTTPHeaderField:@"Content-Type"];
            request.HTTPBody = body;
            return request;
        } completion:^(NSDictionary *json, NSInteger httpStatus, NSError *error) {
            if (error) {
                finish(error);
            } else if (httpStatus < 200 || httpStatus >= 300 || !ApolloAnimeString(json[@"status"])) {
                finish(ApolloAnimeError(ApolloAnimeTrackerErrorRejected,
                                        ApolloAnimeString(json[@"message"]) ?: ApolloAnimeString(json[@"error"])));
            } else {
                finish(nil);
            }
        }];
        return;
    }

    NSString *mutation = @"mutation($id:Int,$status:MediaListStatus){SaveMediaListEntry(mediaId:$id,status:$status){id status}}";
    NSDictionary *variables = @{@"id": @(media.anilistID), @"status": ApolloAnimeAniListStatusName(status)};
    [self sendToService:service request:^NSURLRequest *(NSString *token) {
        return ApolloAnimeAniListRequest(mutation, variables, token);
    } completion:^(NSDictionary *json, __unused NSInteger httpStatus, NSError *error) {
        if (error) {
            finish(error);
            return;
        }
        NSDictionary *data = [json[@"data"] isKindOfClass:[NSDictionary class]] ? json[@"data"] : nil;
        NSDictionary *saved = [data[@"SaveMediaListEntry"] isKindOfClass:[NSDictionary class]] ? data[@"SaveMediaListEntry"] : nil;
        if (!ApolloAnimeString(saved[@"status"])) {
            NSDictionary *first = [json[@"errors"] isKindOfClass:[NSArray class]] ? [json[@"errors"] firstObject] : nil;
            finish(ApolloAnimeError(ApolloAnimeTrackerErrorRejected,
                                    [first isKindOfClass:[NSDictionary class]] ? ApolloAnimeString(first[@"message"]) : nil));
            return;
        }
        finish(nil);
    }];
}

+ (void)loadListStatusForMedia:(ApolloAnimeMedia *)media
                       service:(ApolloAnimeTrackerService)service
                    completion:(void (^)(NSError *_Nullable))completion {
    void (^finish)(NSError *) = ^(NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{ completion(error); });
    };
    if (media.listStatusKnown) {
        finish(nil);
        return;
    }
    if (service == ApolloAnimeTrackerServiceKitsu) {
        // Its Kitsu page first (the lookup is AniList's), then the user's
        // library entry for it.
        [self resolvePageForMedia:media service:service completion:^(NSError *resolveError) {
            if (resolveError) {
                completion(resolveError);
                return;
            }
            if (media.kitsuID <= 0) {
                // No page there, so nothing it could be on.
                media.listStatus = ApolloAnimeListStatusNone;
                media.listStatusKnown = YES;
                completion(nil);
                return;
            }
            NSString *userID = [ApolloAnimeTrackerAuth kitsuUserID];
            if (userID.length == 0) {
                finish(ApolloAnimeError(ApolloAnimeTrackerErrorNotSignedIn, nil));
                return;
            }
            NSArray<NSString *> *query = @[
                @"filter[userId]", userID,
                media.kind == ApolloAnimeMediaKindManga ? @"filter[mangaId]" : @"filter[animeId]",
                [NSString stringWithFormat:@"%ld", (long)media.kitsuID],
                @"fields[libraryEntries]", @"status",
                @"page[limit]", @"1",
            ];
            [self sendToService:service request:^NSURLRequest *(NSString *token) {
                return ApolloAnimeKitsuRequest(@"/library-entries", query, token);
            } completion:^(NSDictionary *json, NSInteger httpStatus, NSError *error) {
                if (error || httpStatus < 200 || httpStatus >= 300 || ![json[@"data"] isKindOfClass:[NSArray class]]) {
                    finish(error ?: ApolloAnimeError(ApolloAnimeTrackerErrorBadResponse,
                                                     [NSString stringWithFormat:@"HTTP %ld", (long)httpStatus]));
                    return;
                }
                // Empty when the series is on none of the user's lists.
                NSDictionary *entry = [(NSArray *)json[@"data"] firstObject];
                if (![entry isKindOfClass:[NSDictionary class]]) entry = nil;
                NSDictionary *attributes = [entry[@"attributes"] isKindOfClass:[NSDictionary class]] ? entry[@"attributes"] : nil;
                NSInteger entryID = ApolloAnimeKitsuInteger(entry[@"id"]);
                ApolloAnimeListStatus status = ApolloAnimeListStatusFromKitsu(ApolloAnimeString(attributes[@"status"]));
                dispatch_async(dispatch_get_main_queue(), ^{
                    media.kitsuEntryID = entryID > 0 ? [NSString stringWithFormat:@"%ld", (long)entryID] : nil;
                    media.listStatus = entryID > 0 ? status : ApolloAnimeListStatusNone;
                    media.listStatusKnown = YES;
                    completion(nil);
                });
            }];
        }];
        return;
    }
    if (service != ApolloAnimeTrackerServiceMyAnimeList) {
        // A signed-in AniList lookup already carries it; this is for an entry
        // that was looked up before the sign-in.
        NSString *query = @"query($id:Int){Media(id:$id){mediaListEntry{status}}}";
        NSDictionary *variables = @{@"id": @(media.anilistID)};
        [self sendToService:service request:^NSURLRequest *(NSString *token) {
            return ApolloAnimeAniListRequest(query, variables, token);
        } completion:^(NSDictionary *json, __unused NSInteger httpStatus, NSError *error) {
            NSDictionary *data = [json[@"data"] isKindOfClass:[NSDictionary class]] ? json[@"data"] : nil;
            NSDictionary *entry = [data[@"Media"] isKindOfClass:[NSDictionary class]] ? data[@"Media"] : nil;
            if (error || !entry) {
                finish(error ?: ApolloAnimeError(ApolloAnimeTrackerErrorBadResponse, nil));
                return;
            }
            NSDictionary *listEntry = [entry[@"mediaListEntry"] isKindOfClass:[NSDictionary class]] ? entry[@"mediaListEntry"] : nil;
            ApolloAnimeListStatus status = ApolloAnimeListStatusFromAniList(listEntry[@"status"]);
            dispatch_async(dispatch_get_main_queue(), ^{
                media.listStatus = status;
                media.listStatusKnown = YES;
                completion(nil);
            });
        }];
        return;
    }
    if (media.malID <= 0) {
        // No page there, so nothing it could be on.
        dispatch_async(dispatch_get_main_queue(), ^{
            media.listStatus = ApolloAnimeListStatusNone;
            media.listStatusKnown = YES;
            completion(nil);
        });
        return;
    }
    NSString *section = media.kind == ApolloAnimeMediaKindManga ? @"manga" : @"anime";
    NSURL *url = [NSURL URLWithString:[NSString stringWithFormat:@"%@/%@/%ld?fields=my_list_status", kMALAPIBase,
                                       section, (long)media.malID]];
    [self sendToService:service request:^NSURLRequest *(NSString *token) {
        NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url];
        [request setValue:[@"Bearer " stringByAppendingString:token] forHTTPHeaderField:@"Authorization"];
        [request setValue:@"application/json" forHTTPHeaderField:@"Accept"];
        return request;
    } completion:^(NSDictionary *json, NSInteger httpStatus, NSError *error) {
        if (error || httpStatus < 200 || httpStatus >= 300) {
            finish(error ?: ApolloAnimeError(ApolloAnimeTrackerErrorBadResponse,
                                             [NSString stringWithFormat:@"HTTP %ld", (long)httpStatus]));
            return;
        }
        // Absent when the entry is on none of the user's lists.
        NSDictionary *entry = [json[@"my_list_status"] isKindOfClass:[NSDictionary class]] ? json[@"my_list_status"] : nil;
        ApolloAnimeListStatus status = ApolloAnimeListStatusFromMAL(ApolloAnimeString(entry[@"status"]));
        dispatch_async(dispatch_get_main_queue(), ^{
            media.listStatus = status;
            media.listStatusKnown = YES;
            completion(nil);
        });
    }];
}

+ (NSString *)messageForError:(NSError *)error {
    if (![error.domain isEqualToString:ApolloAnimeTrackerErrorDomain]) return @"Something went wrong. Try again.";
    switch ((ApolloAnimeTrackerError)error.code) {
        case ApolloAnimeTrackerErrorNetwork:      return @"Couldn’t reach the tracker. Check your connection.";
        case ApolloAnimeTrackerErrorBusy:         return @"The tracker is busy. Try again in a minute.";
        case ApolloAnimeTrackerErrorBadResponse:  return @"The tracker sent an answer Apollo couldn’t read.";
        case ApolloAnimeTrackerErrorNotSignedIn:  return @"Sign in again to add to your list.";
        case ApolloAnimeTrackerErrorNotOnTracker: return @"This entry isn’t on that tracker.";
        case ApolloAnimeTrackerErrorRejected:     return @"The tracker didn’t accept the change.";
    }
    return @"Something went wrong. Try again.";
}

@end
