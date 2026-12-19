#import "ApolloAnimeDetection.h"

const NSUInteger ApolloAnimeMaxTitleCandidates = 4;

@implementation ApolloAnimeReference
- (NSString *)description {
    return [NSString stringWithFormat:@"<ref site=%ld kind=%ld id=%ld slug=%@>",
            (long)self.site, (long)self.kind, (long)self.numericID, self.slugTitle ?: @"-"];
}
@end

@implementation ApolloAnimeDetection
- (instancetype)init {
    if ((self = [super init])) {
        _references = @[];
        _titleCandidates = @[];
    }
    return self;
}
@end

#pragma mark - Small helpers

static NSRegularExpression *ApolloAnimeRegex(NSString *pattern) {
    static NSMutableDictionary<NSString *, NSRegularExpression *> *cache;
    static NSLock *lock;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        cache = [NSMutableDictionary dictionary];
        lock = [NSLock new];
    });
    [lock lock];
    NSRegularExpression *regex = cache[pattern];
    if (!regex) {
        regex = [NSRegularExpression regularExpressionWithPattern:pattern
                                                          options:NSRegularExpressionCaseInsensitive
                                                            error:nil];
        if (regex) cache[pattern] = regex;
    }
    [lock unlock];
    return regex;
}

static NSString *ApolloAnimeTrim(NSString *string) {
    if (string.length == 0) return @"";
    NSString *collapsed = [ApolloAnimeRegex(@"\\s+") stringByReplacingMatchesInString:string
                                                                              options:0
                                                                                range:NSMakeRange(0, string.length)
                                                                         withTemplate:@" "];
    // Separators a pattern leaves hanging at either end ("Title -", ": Title").
    NSMutableCharacterSet *edge = [NSMutableCharacterSet whitespaceAndNewlineCharacterSet];
    [edge addCharactersInString:@"-–—:|•·,/~"];
    return [collapsed stringByTrimmingCharactersInSet:edge];
}

static NSString *ApolloAnimeDecodeEntities(NSString *string) {
    if ([string rangeOfString:@"&"].location == NSNotFound) return string;
    NSMutableString *decoded = [string mutableCopy];
    NSDictionary<NSString *, NSString *> *entities = @{
        @"&amp;": @"&", @"&lt;": @"<", @"&gt;": @">", @"&quot;": @"\"", @"&#39;": @"'", @"&#x27;": @"'",
    };
    for (NSString *entity in entities) {
        [decoded replaceOccurrencesOfString:entity withString:entities[entity]
                                    options:NSCaseInsensitiveSearch range:NSMakeRange(0, decoded.length)];
    }
    return decoded;
}

static NSString *ApolloAnimeFirstGroup(NSString *pattern, NSString *string) {
    if (string.length == 0) return nil;
    NSTextCheckingResult *match = [ApolloAnimeRegex(pattern) firstMatchInString:string options:0
                                                                         range:NSMakeRange(0, string.length)];
    if (!match || match.numberOfRanges < 2) return nil;
    NSRange range = [match rangeAtIndex:1];
    return range.location == NSNotFound ? nil : [string substringWithRange:range];
}

#pragma mark - Normalising and comparing titles

NSString *ApolloAnimeNormalizeTitle(NSString *title) {
    if (title.length == 0) return @"";
    // NFKC folds full-width forms; the transform drops accents and lowercases.
    NSString *folded = [[title precomposedStringWithCompatibilityMapping]
        stringByFoldingWithOptions:(NSCaseInsensitiveSearch | NSDiacriticInsensitiveSearch | NSWidthInsensitiveSearch)
                            locale:[NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"]];
    NSMutableString *out = [NSMutableString stringWithCapacity:folded.length];
    NSCharacterSet *alnum = [NSCharacterSet alphanumericCharacterSet];
    __block BOOL pendingSpace = NO;
    [folded enumerateSubstringsInRange:NSMakeRange(0, folded.length)
                               options:NSStringEnumerationByComposedCharacterSequences
                            usingBlock:^(NSString *chunk, __unused NSRange r, __unused NSRange e, __unused BOOL *stop) {
        unichar first = [chunk characterAtIndex:0];
        // Apostrophes vanish ("Journey's" == "Journeys"); other punctuation is a word break.
        if (first == '\'' || first == 0x2019 || first == 0x2018 || first == '`') return;
        BOOL keep = [alnum characterIsMember:first] || CFStringIsSurrogateHighCharacter(first);
        if (!keep) {
            pendingSpace = out.length > 0;
            return;
        }
        if (pendingSpace) [out appendString:@" "];
        pendingSpace = NO;
        [out appendString:chunk];
    }];
    return out;
}

static NSInteger ApolloAnimeOrdinalValue(NSString *word) {
    NSDictionary<NSString *, NSNumber *> *words = @{
        @"first": @1, @"second": @2, @"third": @3, @"fourth": @4, @"fifth": @5, @"sixth": @6,
        @"final": @0, @"ii": @2, @"iii": @3, @"iv": @4,
    };
    NSNumber *value = words[word.lowercaseString];
    if (value) return value.integerValue;
    return [word integerValue];
}

NSString *ApolloAnimeStripSeason(NSString *title, NSInteger *season) {
    if (season) *season = 0;
    if (title.length == 0) return title ?: @"";
    // "… Season 2", "… 2nd Season", "… S2", "… Part 2", "… Cour 2", "… II",
    // and what trails them ("Season 2 Part 2", "2nd Season: Subtitle").
    NSArray<NSString *> *patterns = @[
        @"^(.+?)[\\s:,\\-–—]+(?:the\\s+)?season\\s+(\\d{1,2}|ii|iii|iv)\\b.*$",
        @"^(.+?)[\\s:,\\-–—]+(\\d{1,2})(?:st|nd|rd|th)\\s+season\\b.*$",
        @"^(.+?)[\\s:,\\-–—]+(second|third|fourth|fifth|sixth)\\s+season\\b.*$",
        @"^(.+?)\\s+s(\\d{1,2})$",
        @"^(.+?)[\\s:,\\-–—]+(?:part|cour)\\s+(\\d{1,2}|ii|iii|iv)$",
        @"^(.+?)\\s+(ii|iii|iv)$",
        @"^(.+?)\\s+第(\\d{1,2})期.*$",
        @"^(.+?)\\s+(\\d{1,2})기$",
    ];
    for (NSString *pattern in patterns) {
        NSTextCheckingResult *match = [ApolloAnimeRegex(pattern) firstMatchInString:title options:0
                                                                              range:NSMakeRange(0, title.length)];
        if (!match) continue;
        NSString *base = ApolloAnimeTrim([title substringWithRange:[match rangeAtIndex:1]]);
        NSInteger value = ApolloAnimeOrdinalValue([title substringWithRange:[match rangeAtIndex:2]]);
        if (base.length < 2 || value < 1 || value > 30) continue;
        if (season) *season = value;
        return base;
    }
    return title;
}

static NSSet<NSString *> *ApolloAnimeBigrams(NSString *normalized) {
    NSString *packed = [normalized stringByReplacingOccurrencesOfString:@" " withString:@""];
    NSMutableSet<NSString *> *set = [NSMutableSet set];
    if (packed.length < 2) {
        if (packed.length) [set addObject:packed];
        return set;
    }
    for (NSUInteger i = 0; i + 2 <= packed.length; i++) {
        [set addObject:[packed substringWithRange:NSMakeRange(i, 2)]];
    }
    return set;
}

// 0…1 likeness of two already-normalised titles.
static double ApolloAnimeSimilarity(NSString *a, NSString *b) {
    if (a.length == 0 || b.length == 0) return 0;
    if ([a isEqualToString:b]) return 1.0;
    // A title that begins the other at a word break ("frieren" in "frieren
    // beyond journeys end"): the longer the share, the closer.
    NSString *shorter = a.length <= b.length ? a : b;
    NSString *longer = a.length <= b.length ? b : a;
    double share = (double)shorter.length / (double)longer.length;
    if ([longer hasPrefix:shorter]) {
        BOOL wordBreak = [longer characterAtIndex:shorter.length] == ' ';
        if (wordBreak) return 0.72 + 0.2 * share;
    }
    NSString *padded = [NSString stringWithFormat:@" %@ ", longer];
    if (shorter.length >= 4 && [padded containsString:[NSString stringWithFormat:@" %@ ", shorter]]) {
        return 0.6 + 0.2 * share;
    }
    // Otherwise how many character pairs they share (works without spaces, so
    // it also compares Japanese, Korean and Chinese titles).
    NSSet<NSString *> *first = ApolloAnimeBigrams(a), *second = ApolloAnimeBigrams(b);
    if (first.count == 0 || second.count == 0) return 0;
    NSMutableSet<NSString *> *common = [first mutableCopy];
    [common intersectSet:second];
    double dice = (2.0 * common.count) / (double)(first.count + second.count);
    return 0.7 * dice;
}

double ApolloAnimeTitleMatchScore(NSString *candidate, NSInteger seasonHint, NSArray<NSString *> *entryTitles) {
    NSInteger candidateSeason = 0;
    NSString *candidateBase = ApolloAnimeNormalizeTitle(ApolloAnimeStripSeason(candidate ?: @"", &candidateSeason));
    NSString *candidateFull = ApolloAnimeNormalizeTitle(candidate);
    if (candidateFull.length == 0) return 0;
    NSInteger wantedSeason = candidateSeason > 0 ? candidateSeason : seasonHint;

    double best = 0;
    for (NSString *title in entryTitles) {
        if (![title isKindOfClass:[NSString class]] || title.length == 0) continue;
        NSInteger entrySeason = 0;
        NSString *entryBase = ApolloAnimeNormalizeTitle(ApolloAnimeStripSeason(title, &entrySeason));
        NSString *entryFull = ApolloAnimeNormalizeTitle(title);
        double score = ApolloAnimeSimilarity(candidateFull, entryFull);
        double baseScore = ApolloAnimeSimilarity(candidateBase, entryBase);
        if (baseScore > score || wantedSeason > 0 || entrySeason > 0) {
            // Same series; how far apart are the seasons? No season named
            // means the first one.
            NSInteger wanted = MAX(wantedSeason, 1), has = MAX(entrySeason, 1);
            double seasonFactor = wanted == has ? 1.0 : 0.86;
            score = MAX(score * (wanted == has ? 1.0 : 0.9), baseScore * seasonFactor);
        }
        if (score > best) best = score;
    }
    return best;
}

#pragma mark - Tracker links

static NSString *ApolloAnimeSlugToTitle(NSString *slug) {
    if (slug.length == 0) return nil;
    NSString *decoded = [slug stringByRemovingPercentEncoding] ?: slug;
    NSString *words = [ApolloAnimeRegex(@"[-_+]+") stringByReplacingMatchesInString:decoded options:0
                                                                             range:NSMakeRange(0, decoded.length)
                                                                      withTemplate:@" "];
    words = ApolloAnimeTrim(words);
    // A slug that is only an id tells a search nothing.
    if (words.length < 2 || [ApolloAnimeRegex(@"^[0-9a-f\\s]+$") firstMatchInString:words options:0
                                                                             range:NSMakeRange(0, words.length)]) {
        return nil;
    }
    return words;
}

// The whole word, not its start: myanimelist.net/animelist/<user> and
// /mangalist/<user> are a person's list, and a numeric username there would
// read as a series id.
static ApolloAnimeMediaKind ApolloAnimeKindForPathWord(NSString *word) {
    NSString *lower = word.lowercaseString;
    if ([@[@"anime", @"animes", @"anime.php"] containsObject:lower]) return ApolloAnimeMediaKindAnime;
    if ([@[@"manga", @"mangas", @"manga.php", @"ranobe", @"novel", @"novels"] containsObject:lower]) {
        return ApolloAnimeMediaKindManga;
    }
    return ApolloAnimeMediaKindUnknown;
}

ApolloAnimeReference *ApolloAnimeReferenceFromURL(NSURL *url) {
    if (![url isKindOfClass:[NSURL class]]) return nil;
    NSString *scheme = url.scheme.lowercaseString;
    if (![scheme isEqualToString:@"https"] && ![scheme isEqualToString:@"http"]) return nil;
    NSString *host = url.host.lowercaseString;
    if (host.length == 0) return nil;
    for (NSString *prefix in @[@"www.", @"m.", @"mobile."]) {
        if ([host hasPrefix:prefix]) {
            host = [host substringFromIndex:prefix.length];
            break;
        }
    }
    // Path components without the leading "/" (and no empty trailing one).
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    for (NSString *part in url.pathComponents) {
        if (![part isEqualToString:@"/"] && part.length) [parts addObject:part];
    }
    NSString *first = parts.count > 0 ? parts[0] : nil;
    NSString *second = parts.count > 1 ? parts[1] : nil;
    NSString *third = parts.count > 2 ? parts[2] : nil;

    ApolloAnimeReference *reference = [ApolloAnimeReference new];
    reference.URL = url;

    BOOL (^isNumber)(NSString *) = ^BOOL(NSString *string) {
        return string.length > 0 && string.length <= 9 &&
            [string rangeOfCharacterFromSet:NSCharacterSet.decimalDigitCharacterSet.invertedSet].location == NSNotFound;
    };

    if ([host isEqualToString:@"anilist.co"]) {
        // anilist.co/anime/154587/Sousou-no-Frieren
        ApolloAnimeMediaKind kind = ApolloAnimeKindForPathWord(first ?: @"");
        if (kind == ApolloAnimeMediaKindUnknown || !isNumber(second)) return nil;
        reference.site = ApolloAnimeSiteAniList;
        reference.kind = kind;
        reference.numericID = second.integerValue;
        reference.slugTitle = ApolloAnimeSlugToTitle(third);
        return reference;
    }
    if ([host isEqualToString:@"myanimelist.net"]) {
        // myanimelist.net/anime/52991/Sousou_no_Frieren, or the old
        // myanimelist.net/anime.php?id=52991
        ApolloAnimeMediaKind kind = ApolloAnimeKindForPathWord(first ?: @"");
        if (kind == ApolloAnimeMediaKindUnknown) return nil;
        NSString *identifier = second;
        if ([first.lowercaseString hasSuffix:@".php"]) {
            identifier = nil;
            for (NSURLQueryItem *item in [NSURLComponents componentsWithURL:url resolvingAgainstBaseURL:NO].queryItems) {
                if ([item.name isEqualToString:@"id"]) identifier = item.value;
            }
        }
        if (!isNumber(identifier)) return nil;
        reference.site = ApolloAnimeSiteMyAnimeList;
        reference.kind = kind;
        reference.numericID = identifier.integerValue;
        reference.slugTitle = ApolloAnimeSlugToTitle(third);
        return reference;
    }
    if ([host isEqualToString:@"kitsu.app"] || [host isEqualToString:@"kitsu.io"]) {
        // kitsu.app/anime/sousou-no-frieren (a slug, sometimes the id)
        ApolloAnimeMediaKind kind = ApolloAnimeKindForPathWord(first ?: @"");
        if (kind == ApolloAnimeMediaKindUnknown || second.length == 0) return nil;
        reference.site = ApolloAnimeSiteKitsu;
        reference.kind = kind;
        if (isNumber(second)) reference.numericID = second.integerValue;
        else reference.slugTitle = ApolloAnimeSlugToTitle(second);
        return (reference.numericID || reference.slugTitle) ? reference : nil;
    }
    if ([host isEqualToString:@"anidb.net"]) {
        // anidb.net/anime/17617, or the short anidb.net/a17617
        NSString *identifier = nil;
        if ([first.lowercaseString isEqualToString:@"anime"] && isNumber(second)) identifier = second;
        else identifier = ApolloAnimeFirstGroup(@"^a(\\d{1,9})$", first ?: @"");
        if (!identifier) return nil;
        reference.site = ApolloAnimeSiteAniDB;
        reference.kind = ApolloAnimeMediaKindAnime;
        reference.numericID = identifier.integerValue;
        return reference;
    }
    if ([host isEqualToString:@"anime-planet.com"]) {
        // anime-planet.com/anime/frieren-beyond-journeys-end
        ApolloAnimeMediaKind kind = ApolloAnimeKindForPathWord(first ?: @"");
        if (kind == ApolloAnimeMediaKindUnknown || second.length == 0) return nil;
        // Its section pages share the prefix (/anime/all, /anime/seasons/…).
        if ([@[@"all", @"seasons", @"top-anime", @"top-manga", @"tags", @"recommendations", @"watch-online",
               @"read-online", @"magazines", @"studios", @"primary-source"] containsObject:second.lowercaseString]) {
            return nil;
        }
        reference.site = ApolloAnimeSiteAnimePlanet;
        reference.kind = kind;
        reference.slugTitle = ApolloAnimeSlugToTitle(second);
        return reference.slugTitle ? reference : nil;
    }
    if ([host isEqualToString:@"livechart.me"]) {
        // livechart.me/anime/11535
        if (![first.lowercaseString isEqualToString:@"anime"] || !isNumber(second)) return nil;
        reference.site = ApolloAnimeSiteLiveChart;
        reference.kind = ApolloAnimeMediaKindAnime;
        reference.numericID = second.integerValue;
        return reference;
    }
    if ([host hasPrefix:@"shikimori."]) {
        // shikimori.one/animes/52991-sousou-no-frieren — its ids are MAL's,
        // sometimes behind a letter ("z52991-…").
        ApolloAnimeMediaKind kind = ApolloAnimeKindForPathWord(first ?: @"");
        NSString *identifier = ApolloAnimeFirstGroup(@"^[a-z]?(\\d{1,9})(?:-|$)", second ?: @"");
        if (kind == ApolloAnimeMediaKindUnknown || !identifier) return nil;
        reference.site = ApolloAnimeSiteShikimori;
        reference.kind = kind;
        reference.numericID = identifier.integerValue;
        return reference;
    }
    if ([host isEqualToString:@"mangadex.org"]) {
        // mangadex.org/title/<uuid>/sousou-no-frieren
        if (![first.lowercaseString isEqualToString:@"title"] || second.length == 0) return nil;
        reference.site = ApolloAnimeSiteMangaDex;
        reference.kind = ApolloAnimeMediaKindManga;
        reference.slugTitle = ApolloAnimeSlugToTitle(third);
        return reference.slugTitle ? reference : nil;
    }
    if ([host isEqualToString:@"mangaupdates.com"]) {
        // mangaupdates.com/series/<id>/sousou-no-frieren
        if (![first.lowercaseString isEqualToString:@"series"] || third.length == 0) return nil;
        reference.site = ApolloAnimeSiteMangaUpdates;
        reference.kind = ApolloAnimeMediaKindManga;
        reference.slugTitle = ApolloAnimeSlugToTitle(third);
        return reference.slugTitle ? reference : nil;
    }
    return nil;
}

ApolloAnimeReference *ApolloAnimeReferenceForTappedURL(NSURL *url) {
    ApolloAnimeReference *reference = ApolloAnimeReferenceFromURL(url);
    if (!reference) return nil;
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    for (NSString *part in url.pathComponents) {
        if (![part isEqualToString:@"/"]) [parts addObject:part.lowercaseString];
    }
    switch (reference.site) {
        case ApolloAnimeSiteAniList:
            // /anime/154587 or /anime/154587/Sousou-no-Frieren; its tabs sit
            // where the name does when the name is left out.
            if (parts.count > 3) return nil;
            if (parts.count == 3 && [@[@"characters", @"staff", @"stats", @"social", @"reviews", @"watch"]
                                        containsObject:parts[2]]) return nil;
            return reference;
        case ApolloAnimeSiteMyAnimeList:
            // /anime/52991/Sousou_no_Frieren; reviews, episodes, forum and the
            // rest come after the name.
            return parts.count <= 3 ? reference : nil;
        case ApolloAnimeSiteKitsu:
        case ApolloAnimeSiteAniDB:
            // /anime/sousou-no-frieren, /anime/17617, /a17617
            return parts.count <= 2 ? reference : nil;
        default:
            // Read from a post for its name or id, but opened as the page it is
            // (MangaDex and MangaUpdates are where the reading happens).
            return nil;
    }
}

static NSArray<ApolloAnimeReference *> *ApolloAnimeReferencesInHTML(NSString *html) {
    if (html.length == 0) return @[];
    // Cheap gate: most bodies name none of these sites.
    BOOL mentions = NO;
    for (NSString *needle in @[@"anilist.co", @"myanimelist.net", @"kitsu.", @"anidb.net", @"anime-planet.com",
                               @"livechart.me", @"shikimori.", @"mangadex.org", @"mangaupdates.com"]) {
        if ([html rangeOfString:needle options:NSCaseInsensitiveSearch].location != NSNotFound) {
            mentions = YES;
            break;
        }
    }
    if (!mentions) return @[];
    NSMutableArray<ApolloAnimeReference *> *found = [NSMutableArray array];
    NSRegularExpression *href = ApolloAnimeRegex(@"href\\s*=\\s*(?:\"([^\"]+)\"|'([^']+)')");
    [href enumerateMatchesInString:html options:0 range:NSMakeRange(0, html.length)
                        usingBlock:^(NSTextCheckingResult *match, __unused NSMatchingFlags flags, BOOL *stop) {
        NSRange range = [match rangeAtIndex:1];
        if (range.location == NSNotFound) range = [match rangeAtIndex:2];
        if (range.location == NSNotFound) return;
        NSString *raw = ApolloAnimeDecodeEntities([html substringWithRange:range]);
        ApolloAnimeReference *reference = ApolloAnimeReferenceFromURL([NSURL URLWithString:raw]);
        if (reference) [found addObject:reference];
        if (found.count >= 12) *stop = YES;
    }];
    return found;
}

#pragma mark - Title candidates

// Bracketed words that label the post, not the series.
static BOOL ApolloAnimeIsTag(NSString *content) {
    NSString *text = ApolloAnimeTrim(content).lowercaseString;
    if (text.length < 2) return YES;
    static NSSet<NSString *> *tags;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        tags = [NSSet setWithArray:@[
            @"disc", @"art", @"news", @"sl", @"rt!", @"rt", @"oc", @"fanart", @"fan art", @"oc fanart",
            @"original", @"original content", @"misc", @"misc.", @"meta", @"discussion", @"rewatch",
            @"question", @"help", @"request", @"recommendation", @"recommendations", @"rec", @"video",
            @"clip", @"official media", @"official", @"weekly", @"daily", @"amv", @"cosplay", @"self",
            @"raw", @"raws", @"scans", @"pv", @"trailer", @"teaser", @"loop", @"tl", @"nsfw", @"sfw",
            @"mod", @"wt!", @"wt", @"watch this!", @"watch this", @"writing", @"essay", @"review",
            @"contest", @"giveaway", @"merch", @"figure", @"collection", @"ama", @"casual", @"serious",
            @"x-post", @"xpost", @"crosspost", @"update", @"psa", @"megathread", @"poll", @"results",
            @"fluff", @"humor", @"meme", @"shitpost", @"video edit", @"edit", @"gif", @"image", @"media",
            @"link", @"text", @"cover", @"promo", @"release", @"licensed", @"scanlation", @"translation",
            @"translated", @"colored", @"colorized", @"oneshot", @"one-shot", @"one shot", @"doujin",
            @"novel", @"light novel", @"web novel", @"ln", @"wn", @"manhwa", @"manhua", @"manga", @"anime",
            @"webtoon", @"eng", @"english", @"jp", @"kr", @"cn", @"sub", @"dub", @"4k", @"hd", @"uhd",
            @"spoiler", @"spoilers", @"no spoilers", @"media spoilers", @"long", @"short", @"clean",
            @"wallpaper", @"animated", @"sketch", @"wip", @"commission", @"infographic", @"guide",
            @"interview", @"rumor", @"leak", @"leaks", @"announcement", @"art by me", @"my art",
            @"mine", @"repost", @"source", @"sauce", @"unknown", @"various", @"multiple", @"mixed",
        ]];
    });
    if ([tags containsObject:text]) return YES;
    NSRange all = NSMakeRange(0, text.length);
    for (NSString *pattern in @[
             @"^[\\d\\s.,:/x×\\-]+$",                              // 2023, 12, 1920x1080
             @"^(?:episode|ep|chapter|ch|vol|volume|season|part|page|day|week)\\.?\\s*[\\d.\\-]*$",
             @"^s\\d{1,2}(?:\\s*e\\d{1,3})?$",                     // S2, S2E5
             @"^(?:by|artist|source|credit|credits|via|from|art by|drawn by)\\b.*$",
             @"^[@/]?(?:u|r)/.*$",                                 // u/someone
             @"^@.*$",
             @"^(?:anime|manga|ln|wn|source|novel|game|vn)?\\s*spoilers?\\b.*$",
             @"^(?:oc|fanart|art|disc|news)\\b[\\s:\\-]*(?:oc|fanart|art|disc|news)?$",
             @"^https?:.*$",
         ]) {
        if ([ApolloAnimeRegex(pattern) firstMatchInString:text options:0 range:all]) return YES;
    }
    return NO;
}

static ApolloAnimeMediaKind ApolloAnimeKindForSubreddit(NSString *subreddit) {
    NSString *name = subreddit.lowercaseString;
    if (name.length == 0) return ApolloAnimeMediaKindUnknown;
    for (NSString *word in @[@"manga", @"manhwa", @"manhua", @"webtoon", @"lightnovel", @"novel", @"scanlation"]) {
        if ([name containsString:word]) return ApolloAnimeMediaKindManga;
    }
    for (NSString *word in @[@"anime", @"animemes", @"animeme", @"hentai", @"crunchyroll", @"hidive"]) {
        if ([name containsString:word]) return ApolloAnimeMediaKindAnime;
    }
    return ApolloAnimeMediaKindUnknown;
}

// Subreddits about anime or manga in general, whose NAME is not a series.
static BOOL ApolloAnimeIsGeneralSubreddit(NSString *subreddit) {
    NSString *name = subreddit.lowercaseString;
    if (name.length == 0) return YES;
    for (NSString *word in @[@"anime", @"manga", @"manhwa", @"manhua", @"webtoon", @"novel", @"otaku", @"weeb",
                             @"waifu", @"moe", @"cosplay", @"figure", @"wallpaper", @"meme", @"irl", @"art",
                             @"ask", @"news", @"pics", @"videos", @"gifs", @"funny", @"gaming", @"movies",
                             @"television", @"all", @"popular", @"home", @"japan", @"korea", @"crunchyroll",
                             @"suggest", @"recommend", @"piracy", @"scan"]) {
        if ([name containsString:word]) return YES;
    }
    return NO;
}

// "JuJutsuKaisen" / "one_piece" -> "Ju Jutsu Kaisen" / "one piece".
static NSString *ApolloAnimeWordsFromSubreddit(NSString *subreddit) {
    if (subreddit.length < 3) return nil;
    NSString *spaced = [ApolloAnimeRegex(@"_+") stringByReplacingMatchesInString:subreddit options:0
                                                                          range:NSMakeRange(0, subreddit.length)
                                                                   withTemplate:@" "];
    NSRegularExpression *camel = [NSRegularExpression regularExpressionWithPattern:@"(?<=[a-z])(?=[A-Z])"
                                                                           options:0 error:nil];
    spaced = [camel stringByReplacingMatchesInString:spaced options:0 range:NSMakeRange(0, spaced.length)
                                        withTemplate:@" "];
    return ApolloAnimeTrim(spaced);
}

// The part of a headline before the words that start talking ABOUT the series
// ("… Anime Adaptation Announced", "… - New Key Visual", "… Gets a Season 2").
static NSString *ApolloAnimeHeadlineSubject(NSString *text) {
    NSString *pattern =
        @"^(.{2,80}?)[\\s\\-–—:|,]+(?:"
        @"(?:tv\\s+|new\\s+|original\\s+)?anime(?:\\s+(?:adaptation|series|film|movie|project))?\\s+(?:announced|confirmed|revealed|gets|to\\s|is\\s|will|reveals|unveils|premieres|adaptation)"
        @"|(?:gets|is\\s+getting|to\\s+get|will\\s+get|receives|announces|announced|confirms|confirmed|reveals|revealed|unveils|unveiled|premieres|premiered|returns|ends|is\\s+ending|will\\s+end|to\\s+end|enters|goes\\s+on|delayed|postponed|cancelled|canceled|licensed)\\b"
        @"|(?:new\\s+|main\\s+|official\\s+|1st\\s+|2nd\\s+|3rd\\s+|first\\s+|second\\s+|final\\s+)*(?:key\\s+visual|teaser\\s+visual|visual|teaser|trailer|pv\\b|promotional\\s+video|preview|opening|ending|creditless|blu-?ray|bd\\b|character\\s+(?:visual|pv|trailer)|cast\\b|staff\\b|poster|announcement|ed\\b|op\\b|ost\\b)"
        @").*$";
    NSString *subject = ApolloAnimeFirstGroup(pattern, text);
    subject = ApolloAnimeTrim(subject ?: @"");
    return subject.length >= 2 ? subject : nil;
}

// "Title - Episode 5 discussion", "Title - Chapter 12", "Title Ch. 100 - Group".
static NSString *ApolloAnimeSubjectBeforeInstallment(NSString *text) {
    NSString *pattern = @"^(.{2,120}?)[\\s\\-–—:|,(]+(?:episode|episodes|ep\\.?|chapter|chapters|chap\\.?|ch\\.?|volume|vol\\.?)\\s*#?\\d+(?:\\.\\d+)?\\b.*$";
    NSString *subject = ApolloAnimeTrim(ApolloAnimeFirstGroup(pattern, text) ?: @"");
    if (subject.length < 2) return nil;
    // The rewatch threads' "<Title> Rewatch - Episode 5 Discussion".
    NSString *withoutRewatch = ApolloAnimeFirstGroup(@"^(.+?)\\s+rewatch$", subject);
    return ApolloAnimeTrim(withoutRewatch ?: subject);
}

ApolloAnimeDetection *ApolloAnimeDetect(NSString *title, NSString *subreddit, NSURL *linkURL, NSString *bodyHTML) {
    ApolloAnimeDetection *detection = [ApolloAnimeDetection new];

    // --- Links ---------------------------------------------------------------
    NSMutableArray<ApolloAnimeReference *> *references = [NSMutableArray array];
    NSMutableSet<NSString *> *seenReferences = [NSMutableSet set];
    void (^addReference)(ApolloAnimeReference *) = ^(ApolloAnimeReference *reference) {
        if (!reference) return;
        NSString *key = [NSString stringWithFormat:@"%ld|%ld|%ld|%@", (long)reference.site, (long)reference.kind,
                         (long)reference.numericID, reference.slugTitle.lowercaseString ?: @""];
        if ([seenReferences containsObject:key]) return;
        [seenReferences addObject:key];
        [references addObject:reference];
    };
    addReference(ApolloAnimeReferenceFromURL(linkURL));
    for (ApolloAnimeReference *reference in ApolloAnimeReferencesInHTML(bodyHTML)) addReference(reference);
    detection.references = references;

    // --- Title ---------------------------------------------------------------
    NSString *text = ApolloAnimeTrim(ApolloAnimeDecodeEntities(title ?: @""));
    ApolloAnimeMediaKind kind = ApolloAnimeKindForSubreddit(subreddit);

    NSMutableArray<NSString *> *strong = [NSMutableArray array];   // [Series] source tags
    NSMutableArray<NSString *> *medium = [NSMutableArray array];   // discussion / quoted / headline
    NSMutableArray<NSString *> *weak = [NSMutableArray array];     // trailing (…), subreddit, the rest

    // Square and corner brackets: a tag ("[DISC]") or the source ("[Frieren]").
    NSMutableString *remainder = [text mutableCopy];
    BOOL sawLeadingTag = NO;
    NSRegularExpression *square = ApolloAnimeRegex(@"[\\[【]([^\\[\\]【】]{1,90})[\\]】]");
    NSArray<NSTextCheckingResult *> *squares = [square matchesInString:text options:0 range:NSMakeRange(0, text.length)];
    for (NSTextCheckingResult *match in squares.reverseObjectEnumerator) {
        NSString *content = ApolloAnimeTrim([text substringWithRange:[match rangeAtIndex:1]]);
        if (ApolloAnimeIsTag(content)) {
            NSString *lower = content.lowercaseString;
            if (match.range.location == 0) sawLeadingTag = YES;
            if ([lower isEqualToString:@"disc"] || [lower isEqualToString:@"sl"] || [lower hasPrefix:@"chapter"] ||
                [lower hasPrefix:@"ch"] || [lower isEqualToString:@"scans"] || [lower isEqualToString:@"raws"]) {
                if (kind == ApolloAnimeMediaKindUnknown) kind = ApolloAnimeMediaKindManga;
            }
        } else {
            // "[Frieren x Bocchi the Rock]" is a crossover: the first is as good a guess as any.
            NSArray<NSString *> *pieces = [content componentsSeparatedByString:@" x "];
            if (pieces.count < 2) pieces = [content componentsSeparatedByString:@" / "];
            if (pieces.count >= 2 && pieces.count <= 3) {
                for (NSString *piece in pieces.reverseObjectEnumerator) {
                    NSString *trimmed = ApolloAnimeTrim(piece);
                    if (trimmed.length >= 2) [strong insertObject:trimmed atIndex:0];
                }
                // The whole tag goes first: "Spy x Family" is one title, and
                // its halves alone find other works ("Family").
                [strong insertObject:content atIndex:0];
            } else {
                [strong insertObject:content atIndex:0];
            }
        }
        [remainder replaceCharactersInRange:match.range withString:@" "];
    }
    NSString *rest = ApolloAnimeTrim(remainder);

    // A closing "(Series)" — r/manga's habit for art posts.
    NSString *trailingParen = ApolloAnimeFirstGroup(@"\\(([^()]{2,90})\\)\\s*$", rest);
    if (trailingParen && !ApolloAnimeIsTag(trailingParen)) {
        NSString *content = ApolloAnimeTrim(trailingParen);
        if (sawLeadingTag) [strong addObject:content];
        else [weak addObject:content];
        NSRange open = [rest rangeOfString:@"(" options:NSBackwardsSearch];
        if (open.location != NSNotFound) rest = ApolloAnimeTrim([rest substringToIndex:open.location]);
    }

    // The episode threads name the series twice: "Romaji • English - Episode N discussion".
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    for (NSString *part in [rest componentsSeparatedByString:@"•"]) {
        NSString *trimmed = ApolloAnimeTrim(part);
        if (trimmed.length) [parts addObject:trimmed];
    }
    BOOL isInstallmentThread = NO;
    NSString *lastPart = parts.lastObject;
    NSString *beforeInstallment = lastPart ? ApolloAnimeSubjectBeforeInstallment(lastPart) : nil;
    if (beforeInstallment) {
        isInstallmentThread = YES;
        for (NSUInteger i = 0; i + 1 < parts.count; i++) [medium addObject:parts[i]];
        [medium addObject:beforeInstallment];
        if (kind == ApolloAnimeMediaKindUnknown &&
            [ApolloAnimeRegex(@"\\b(?:chapter|chapters|chap\\.?|ch\\.?|volume|vol\\.?)\\s*#?\\d") firstMatchInString:lastPart options:0
                                                                                                         range:NSMakeRange(0, lastPart.length)]) {
            kind = ApolloAnimeMediaKindManga;
        }
    } else if (parts.count == 2) {
        // "Romaji • English" with nothing after it.
        [medium addObjectsFromArray:parts];
    }

    if (!isInstallmentThread) {
        // A name in quotation marks or Japanese title brackets.
        NSRegularExpression *quoted = ApolloAnimeRegex(@"[\"“「『]([^\"“”「」『』]{2,80})[\"”」』]");
        for (NSTextCheckingResult *match in [quoted matchesInString:rest options:0 range:NSMakeRange(0, rest.length)]) {
            NSString *content = ApolloAnimeTrim([rest substringWithRange:[match rangeAtIndex:1]]);
            if (content.length >= 2 && !ApolloAnimeIsTag(content)) [medium addObject:content];
        }
        NSString *subject = ApolloAnimeHeadlineSubject(rest);
        if (subject) {
            // `"Title" TV Anime …` leaves the quotes on; the quoted pass already has it bare.
            NSString *bare = [ApolloAnimeRegex(@"[\"“”「」『』]") stringByReplacingMatchesInString:subject options:0
                                                                                        range:NSMakeRange(0, subject.length)
                                                                                 withTemplate:@" "];
            bare = ApolloAnimeTrim(bare);
            // "The <Title>" / "TV Anime <Title>" lead-ins.
            NSString *withoutLead = ApolloAnimeFirstGroup(@"^(?:the\\s+)?(?:tv\\s+|new\\s+|original\\s+)?anime\\s+(.+)$", bare);
            [medium addObject:ApolloAnimeTrim(withoutLead ?: bare)];
        }
    }

    // A series' own subreddit says it for every post in it.
    if (!ApolloAnimeIsGeneralSubreddit(subreddit)) {
        NSString *words = ApolloAnimeWordsFromSubreddit(subreddit);
        if (words.length >= 3) [weak addObject:words];
    }
    // Last resort: a short title may simply BE the name (a question or a
    // sentence is not one).
    NSUInteger words = [rest componentsSeparatedByString:@" "].count;
    // Nor is a title that only repeats the subreddit's name (every r/anime_irl
    // post is titled "anime_irl").
    BOOL namesSubreddit = subreddit.length && [rest caseInsensitiveCompare:subreddit] == NSOrderedSame;
    if (rest.length >= 2 && rest.length <= 48 && words <= 6 && ![rest hasSuffix:@"?"] && !isInstallmentThread &&
        !namesSubreddit) {
        [weak addObject:rest];
    }

    // Season named anywhere in the title.
    NSInteger season = 0;
    NSString *seasonText = ApolloAnimeFirstGroup(@"\\bseason\\s+(\\d{1,2})\\b", text)
        ?: ApolloAnimeFirstGroup(@"\\b(\\d{1,2})(?:st|nd|rd|th)\\s+season\\b", text)
        ?: ApolloAnimeFirstGroup(@"\\bs(\\d{1,2})(?:\\s*e\\d{1,3})?\\b", text);
    if (seasonText) season = seasonText.integerValue;
    if (season < 1 || season > 30) season = 0;
    detection.seasonHint = season;

    NSMutableArray<NSString *> *ordered = [NSMutableArray array];
    NSMutableArray<NSArray<NSString *> *> *tiers = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    for (NSArray<NSString *> *tier in @[strong, medium, weak]) {
        NSMutableArray<NSString *> *kept = [NSMutableArray array];
        for (NSString *candidate in tier) {
            NSString *clean = ApolloAnimeTrim(candidate);
            if (clean.length > 80) clean = ApolloAnimeTrim([clean substringToIndex:80]);
            NSString *key = ApolloAnimeNormalizeTitle(clean);
            if (key.length < 2 || [seen containsObject:key]) continue;
            [seen addObject:key];
            [ordered addObject:clean];
            [kept addObject:clean];
            if (ordered.count >= ApolloAnimeMaxTitleCandidates) break;
        }
        if (kept.count) [tiers addObject:kept];
        if (ordered.count >= ApolloAnimeMaxTitleCandidates) break;
    }
    detection.titleCandidates = ordered;
    detection.candidateTiers = tiers;
    detection.preferredKind = kind;
    return detection;
}
