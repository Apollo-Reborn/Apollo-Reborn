#import "ApolloAnimeDetection.h"

const NSUInteger ApolloAnimeMaxTitleCandidates = 6;
// How many names one request to a tracker searches (ApolloAnimeTracker's limit).
static const NSUInteger kApolloAnimeNamesPerTier = 3;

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

#pragma mark - Labels around a name

// ApolloAnimeTrim for a name cut out of a longer title: a closing dash that
// pairs with an opening one stays ("Re:ZERO -Starting Life in Another World-").
static NSString *ApolloAnimeTrimName(NSString *text) {
    NSString *trimmed = ApolloAnimeTrim(text);
    NSString *spaced = [text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if ([spaced hasPrefix:trimmed] && spaced.length == trimmed.length + 1 && [spaced hasSuffix:@"-"] &&
        [ApolloAnimeRegex(@"\\s-\\S") firstMatchInString:trimmed options:0 range:NSMakeRange(0, trimmed.length)]) {
        return spaced;
    }
    return trimmed;
}

// A trailer or news post wraps the series' name in words that label the post:
// "KAGURABACHI | Official First Trailer - Anime Coming April 3, 2027",
// "Girl meets Rock! Anime Teaser PV", "Haikyu!! VS The Little Giant | Movie
// Teaser PV". A tracker's search wants the name alone (one extra word and it
// finds nothing), so these helpers tell the label from the name.
typedef NS_OPTIONS(NSUInteger, ApolloAnimeWordKind) {
    ApolloAnimeWordName     = 0,
    // Only ever a label: "trailer", "teaser", "PV", "official", "anime".
    ApolloAnimeWordAnchor   = 1 << 0,
    // Describes a label and rarely ends a name: "new", "key", "main", "TV", "2nd".
    ApolloAnimeWordModifier = 1 << 1,
    // Sits inside a label but ends plenty of names too ("the", "first", "song",
    // "April", a bare number): dropped only with a surer label word to its left.
    ApolloAnimeWordWeak     = 1 << 2,
    // What the work is ("movie", "OVA"): a label, but worth one search with it kept.
    ApolloAnimeWordFormat   = 1 << 3,
    // Language and picture quality ("English", "dub", "4K"): a label by itself in brackets.
    ApolloAnimeWordTech     = 1 << 4,
    // Joins a label to the name ("PV for …", "Trailer of …") and ends no name.
    ApolloAnimeWordFiller   = 1 << 5,
};

// A word without the punctuation around it: "(English" -> "English", "#2" -> "2".
static NSString *ApolloAnimeWordCore(NSString *token) {
    static NSCharacterSet *edge;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSMutableCharacterSet *set = [NSMutableCharacterSet whitespaceAndNewlineCharacterSet];
        [set addCharactersInString:@"()[]{}:;,.!?#\"'“”‘’`-–—|/+*~&・「」『』"];
        edge = [set copy];
    });
    return [token stringByTrimmingCharactersInSet:edge];
}

static ApolloAnimeWordKind ApolloAnimeClassifyWord(NSString *token) {
    NSString *core = ApolloAnimeWordCore(token);
    if (core.length == 0) return ApolloAnimeWordWeak | ApolloAnimeWordFiller;   // a bare "-" or "&"
    static NSDictionary<NSString *, NSNumber *> *kinds;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSMutableDictionary<NSString *, NSNumber *> *table = [NSMutableDictionary dictionary];
        void (^add)(NSUInteger, NSArray<NSString *> *) = ^(NSUInteger kind, NSArray<NSString *> *words) {
            for (NSString *word in words) table[word] = @(kind);
        };
        add(ApolloAnimeWordAnchor, @[
            @"trailer", @"trailers", @"teaser", @"teasers", @"pv", @"cm", @"tvcm", @"promo", @"promotional",
            @"preview", @"previews", @"clip", @"clips", @"visual", @"visuals", @"announcement", @"announcements",
            @"announced", @"official", @"officially", @"anime", @"creditless", @"ncop", @"nced", @"ost", @"amv",
            @"mv", @"blu-ray", @"bluray", @"dvd", @"subbed", @"dubbed",
        ]);
        add(ApolloAnimeWordModifier, @[
            @"tv", @"key", @"main", @"new", @"full", @"exclusive", @"sneak", @"peek", @"anniversary",
            @"commemoration", @"commemorative", @"additional", @"character", @"cast", @"staff", @"version",
            @"ver", @"adaptation", @"project", @"streaming", @"release", @"releases", @"airing", @"broadcast",
            @"premiere", @"premieres", @"coming", @"soon", @"reveal", @"revealed", @"reveals", @"confirmed",
            @"announce", @"announces", @"non-credit", @"textless", @"tv-size", @"season", @"part", @"cour",
            @"poster", @"countdown", @"live-action",
        ]);
        add(ApolloAnimeWordModifier | ApolloAnimeWordFormat, @[
            @"movie", @"film", @"ova", @"ona", @"oad", @"special", @"specials",
        ]);
        add(ApolloAnimeWordWeak | ApolloAnimeWordTech, @[
            @"english", @"japanese", @"eng", @"jp", @"sub", @"dub", @"subs", @"subtitles", @"subtitled", @"hd",
            @"4k", @"uhd", @"1080p", @"60fps",
        ]);
        add(ApolloAnimeWordWeak | ApolloAnimeWordFiller, @[
            @"the", @"a", @"an", @"of", @"for", @"to", @"in", @"on", @"at", @"and", @"with", @"from", @"by",
        ]);
        add(ApolloAnimeWordWeak, @[
            @"is", @"this", @"its", @"first", @"second", @"third", @"fourth", @"final", @"song", @"music",
            @"video", @"look", @"short", @"long", @"theme", @"date", @"series",
            @"january", @"february", @"march", @"april", @"may", @"june", @"july", @"august", @"september",
            @"october", @"november", @"december", @"jan", @"feb", @"mar", @"apr", @"jun", @"jul", @"aug",
            @"sep", @"sept", @"oct", @"nov", @"dec", @"spring", @"summer", @"fall", @"autumn", @"winter",
            @"netflix", @"crunchyroll", @"hidive", @"hulu", @"toonami", @"aniplex", @"funimation", @"abema",
            @"bilibili",
        ]);
        kinds = [table copy];
    });
    // "OP" and "ED" are words in lower case ("the op art"): labels only in capitals.
    if ([core isEqualToString:@"OP"] || [core isEqualToString:@"ED"]) return ApolloAnimeWordAnchor;
    NSString *lower = core.lowercaseString;
    // "Creditless Opening" labels a video; "that ending" is somebody's sentence.
    if ([lower isEqualToString:@"opening"] || [lower isEqualToString:@"ending"]) {
        return [[NSCharacterSet uppercaseLetterCharacterSet] characterIsMember:[core characterAtIndex:0]]
            ? ApolloAnimeWordAnchor : ApolloAnimeWordName;
    }
    NSNumber *kind = kinds[lower];
    if (kind) return kind.unsignedIntegerValue;
    NSRange all = NSMakeRange(0, lower.length);
    if ([ApolloAnimeRegex(@"^(?:pv|cm|op|ed)\\d{1,2}$") firstMatchInString:lower options:0 range:all]) {
        return ApolloAnimeWordAnchor;                                           // "PV2", "CM3"
    }
    if ([ApolloAnimeRegex(@"^\\d{1,2}(?:st|nd|rd|th)$") firstMatchInString:lower options:0 range:all]) {
        return ApolloAnimeWordModifier;                                         // "2nd", "10th"
    }
    if ([ApolloAnimeRegex(@"^\\d{1,4}$|^\\d{1,2}[/.]\\d{1,2}(?:[/.]\\d{2,4})?$") firstMatchInString:lower options:0 range:all]) {
        return ApolloAnimeWordWeak;                                             // "2", "2027", "4/3"
    }
    return ApolloAnimeWordName;
}

static NSArray<NSTextCheckingResult *> *ApolloAnimeWords(NSString *text) {
    return [ApolloAnimeRegex(@"\\S+") matchesInString:text options:0 range:NSMakeRange(0, text.length)];
}

// "Season 2", "2nd Season", "Final Season", "Part 2", "Cour 2", "S2", and two of them in a row.
static NSString *const kApolloAnimeSeasonMarker =
    @"(?:(?:the\\s+)?(?:final|\\d{1,2}(?:st|nd|rd|th)|second|third|fourth|fifth|sixth)\\s+(?:season|cour)"
    @"|(?:season|part|cour)\\s+(?:\\d{1,2}|ii|iii|iv)\\b|s\\d{1,2}\\b)";

// Splits "One Punch Man Season 3 Part 2" into "One Punch Man" and "Season 3
// Part 2". Returns the text unchanged, and no marker, when it ends in none.
static NSString *ApolloAnimeSplitSeasonTail(NSString *text, NSString **marker) {
    if (marker) *marker = nil;
    NSString *pattern = [NSString stringWithFormat:@"^(.+?)(?:\\s+[:,\\-–—]*\\s*|[:,]\\s*)(%@(?:[\\s:,\\-–—]+%@)*)$",
                         kApolloAnimeSeasonMarker, kApolloAnimeSeasonMarker];
    NSTextCheckingResult *match = [ApolloAnimeRegex(pattern) firstMatchInString:text options:0
                                                                          range:NSMakeRange(0, text.length)];
    if (!match) return text;
    NSString *base = ApolloAnimeTrimName([text substringWithRange:[match rangeAtIndex:1]]);
    if (base.length < 2) return text;
    if (marker) *marker = ApolloAnimeTrim([text substringWithRange:[match rangeAtIndex:2]]);
    return base;
}

static BOOL ApolloAnimeEndsWithSeasonMarker(NSString *text) {
    NSString *pattern = [NSString stringWithFormat:@"(?:^|[\\s:,\\-–—])%@$", kApolloAnimeSeasonMarker];
    return [ApolloAnimeRegex(pattern) firstMatchInString:text options:0 range:NSMakeRange(0, text.length)] != nil;
}

// A streamer or studio credited by itself after the name ("… | Netflix").
static BOOL ApolloAnimeIsPlatformName(NSString *text) {
    static NSSet<NSString *> *names;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        names = [NSSet setWithArray:@[
            @"netflix", @"netflix anime", @"netflix japan", @"crunchyroll", @"crunchyroll anime", @"hidive",
            @"hulu", @"disney", @"disney plus", @"adult swim", @"toonami", @"aniplex", @"aniplex usa",
            @"aniplex of america", @"toho animation", @"toei animation", @"kadokawa", @"kadokawa anime",
            @"viz", @"viz media", @"sentai", @"sentai filmworks", @"gkids", @"muse asia", @"ani one",
            @"ani one asia", @"youtube", @"abema", @"funimation", @"bilibili", @"prime video",
            @"amazon prime video", @"amazon prime", @"mappa", @"mappa channel", @"science saru",
            @"kyoto animation", @"kyoani", @"ufotable", @"wit studio", @"studio trigger", @"trigger", @"bones",
            @"studio bones", @"madhouse", @"cloverworks", @"a 1 pictures", @"sunrise", @"production i g",
            @"studio ghibli", @"ghibli", @"comix wave films", @"shaft", @"p a works", @"david production",
            @"studio pierrot", @"pierrot", @"tms entertainment", @"j c staff", @"doga kobo", @"white fox",
            @"studio khara", @"khara", @"studio orange", @"orange",
        ]];
    });
    return [names containsObject:ApolloAnimeNormalizeTitle(text)];
}

// A piece of a title that is a label and nothing else: "Official First
// Trailer", "Movie Teaser PV", "Season 2", "English Dub", "Netflix".
static BOOL ApolloAnimeIsLabelGroup(NSString *text) {
    NSString *trimmed = ApolloAnimeTrim(text);
    if (trimmed.length == 0) return NO;
    if (ApolloAnimeIsPlatformName(trimmed)) return YES;
    BOOL anchor = NO, allTech = YES;
    for (NSTextCheckingResult *word in ApolloAnimeWords(trimmed)) {
        ApolloAnimeWordKind kind = ApolloAnimeClassifyWord([trimmed substringWithRange:word.range]);
        if (kind == ApolloAnimeWordName) return NO;
        if (kind & ApolloAnimeWordAnchor) anchor = YES;
        if (!(kind & ApolloAnimeWordTech)) allTech = NO;
    }
    if (anchor || allTech) return YES;
    NSString *onlyMarker = [NSString stringWithFormat:@"^%@$", kApolloAnimeSeasonMarker];
    return [ApolloAnimeRegex(onlyMarker) firstMatchInString:trimmed options:0 range:NSMakeRange(0, trimmed.length)] != nil;
}

// Drops the label that trails a name: "Girl meets Rock! Anime Teaser PV" ->
// "Girl meets Rock!". Only a run of label words with a sure one in it goes, and
// a word that also ends names stays unless a surer label stands to its left
// ("Lupin III: The First Official Trailer" keeps "The First"; "Your Lie in
// April" loses nothing). A season marker is left for the caller. `format`
// gets "Movie" / "OVA" when that was the word right after the name.
// `endsInLabel` is for a caller that already knows the last word is a label.
static NSString *ApolloAnimeStripTrailingLabel(NSString *text, BOOL endsInLabel, NSString *_Nullable *_Nullable format) {
    if (format) *format = nil;
    NSArray<NSTextCheckingResult *> *words = ApolloAnimeWords(text);
    NSUInteger start = words.count;   // first word of the label run
    while (start > 0) {
        NSRange range = words[start - 1].range;
        if (ApolloAnimeEndsWithSeasonMarker([text substringToIndex:NSMaxRange(range)])) break;
        if (ApolloAnimeClassifyWord([text substringWithRange:range]) == ApolloAnimeWordName) break;
        start--;
    }
    // Words that also end names stay with the name…
    NSUInteger keptFrom = start;
    BOOL keptOnlyFillers = YES;
    while (start < words.count) {
        ApolloAnimeWordKind kind = ApolloAnimeClassifyWord([text substringWithRange:words[start].range]);
        if (kind & (ApolloAnimeWordAnchor | ApolloAnimeWordModifier)) break;
        if (!(kind & ApolloAnimeWordFiller)) keptOnlyFillers = NO;
        start++;
    }
    // …unless they are only what joined the label on ("X the Official Trailer").
    if (keptOnlyFillers) start = keptFrom;
    BOOL anchor = endsInLabel;
    for (NSUInteger i = start; i < words.count; i++) {
        if (ApolloAnimeClassifyWord([text substringWithRange:words[i].range]) & ApolloAnimeWordAnchor) anchor = YES;
    }
    if (!anchor || start == 0 || start >= words.count) return text;
    NSString *first = [text substringWithRange:words[start].range];
    if (format && (ApolloAnimeClassifyWord(first) & ApolloAnimeWordFormat)) {
        *format = ApolloAnimeWordCore(first);
        // "… Special 2 Official Trailer": the second special.
        NSString *next = start + 1 < words.count ? ApolloAnimeWordCore([text substringWithRange:words[start + 1].range]) : @"";
        if ([ApolloAnimeRegex(@"^\\d{1,2}$") firstMatchInString:next options:0 range:NSMakeRange(0, next.length)]) {
            *format = [NSString stringWithFormat:@"%@ %@", *format, next];
        }
    }
    NSString *name = ApolloAnimeTrimName([text substringToIndex:words[start].range.location]);
    return name.length >= 2 ? name : text;
}

// Drops the label that leads a name: "TV Anime Witch Watch" -> "Witch Watch",
// "New PV for Sakamoto Days" -> "Sakamoto Days". One label word alone is left
// ("Visual Prison", "New Game!") unless it ends in a colon, a joining word
// follows it ("Trailer for …"), or it is "Anime" in what `sure` says is a
// headline already.
static NSString *ApolloAnimeStripLeadingLabel(NSString *text, BOOL sure) {
    NSArray<NSTextCheckingResult *> *words = ApolloAnimeWords(text);
    NSUInteger nameAt = 0;
    while (nameAt < words.count &&
           ApolloAnimeClassifyWord([text substringWithRange:words[nameAt].range]) != ApolloAnimeWordName) nameAt++;
    if (nameAt == 0 || nameAt >= words.count) return text;
    NSInteger last = -1;
    BOOL anchor = NO;
    for (NSUInteger i = 0; i < nameAt; i++) {
        ApolloAnimeWordKind kind = ApolloAnimeClassifyWord([text substringWithRange:words[i].range]);
        if (kind & (ApolloAnimeWordAnchor | ApolloAnimeWordModifier)) last = (NSInteger)i;
        if (kind & ApolloAnimeWordAnchor) anchor = YES;
    }
    if (last < 0 || !anchor) return text;
    NSString *lastWord = [text substringWithRange:words[(NSUInteger)last].range];
    NSUInteger end = (NSUInteger)last + 1;
    while (end < nameAt) {
        NSString *joiner = ApolloAnimeWordCore([text substringWithRange:words[end].range]).lowercaseString;
        if (joiner.length && ![@[@"for", @"of", @"from", @"to", @"on", @"with"] containsObject:joiner]) break;
        end++;
    }
    BOOL alone = end == 1;
    BOOL leadIn = sure && [ApolloAnimeWordCore(lastWord).lowercaseString isEqualToString:@"anime"];
    if (alone && !leadIn && ![lastWord hasSuffix:@":"]) return text;
    NSString *name = ApolloAnimeTrim([text substringFromIndex:words[end].range.location]);
    return name.length >= 2 ? name : text;
}

// "(Official Trailer)", "(English Dub)": labels in round brackets, anywhere.
static NSString *ApolloAnimeRemoveLabelParens(NSString *text) {
    NSRegularExpression *paren = ApolloAnimeRegex(@"[(（]([^()（）]{1,60})[)）]");
    NSMutableString *out = [text mutableCopy];
    for (NSTextCheckingResult *match in [paren matchesInString:text options:0 range:NSMakeRange(0, text.length)].reverseObjectEnumerator) {
        if (ApolloAnimeIsLabelGroup([text substringWithRange:[match rangeAtIndex:1]])) {
            [out replaceCharactersInRange:match.range withString:@" "];
        }
    }
    return ApolloAnimeTrim(out);
}

static NSArray<NSString *> *ApolloAnimeSplit(NSString *text, NSString *separatorPattern) {
    NSMutableArray<NSString *> *pieces = [NSMutableArray array];
    NSUInteger from = 0;
    for (NSTextCheckingResult *match in [ApolloAnimeRegex(separatorPattern) matchesInString:text options:0
                                                                                      range:NSMakeRange(0, text.length)]) {
        if (match.range.location > from) [pieces addObject:[text substringWithRange:NSMakeRange(from, match.range.location - from)]];
        from = NSMaxRange(match.range);
    }
    if (from < text.length) [pieces addObject:[text substringFromIndex:from]];
    return pieces;
}

static NSString *const kApolloAnimeBar = @"\\s*\\|+\\s*";
static NSString *const kApolloAnimeDash = @"\\s+[\\-–—~]+\\s+|\\s+//\\s+";

// The name's share of a headline whose pieces are set apart by bars or spaced
// dashes. Between bars it is the first piece that is not a label ("KAGURABACHI
// | Official First Trailer", "Official Trailer | To Your Eternity Season 3").
// Inside that, dashes can belong to the name, so it runs from the first piece
// that is not a label up to the next one that is ("Chainsaw Man – The Movie:
// Reze Arc - Official Trailer 2" keeps its first two). `cut` says a label
// piece was left out; `firstPiece` is the name's first dash piece when it has
// several, which is often the series by itself.
static NSString *ApolloAnimeNamePieces(NSString *text, NSString *_Nullable *_Nonnull firstPiece, BOOL *cut) {
    *firstPiece = nil;
    *cut = NO;
    NSString *segment = text;
    NSArray<NSString *> *bars = ApolloAnimeSplit(text, kApolloAnimeBar);
    if (bars.count > 1) {
        segment = nil;
        for (NSString *bar in bars) {
            if (ApolloAnimeTrim(bar).length >= 2 && !ApolloAnimeIsLabelGroup(bar)) {
                segment = bar;
                break;
            }
        }
        if (!segment) return text;   // labels all the way: nothing to tell apart
        *cut = YES;
    }
    NSArray<NSString *> *dashes = ApolloAnimeSplit(segment, kApolloAnimeDash);
    if (dashes.count < 2) return ApolloAnimeTrim(segment);
    NSUInteger first = 0;
    while (first < dashes.count && ApolloAnimeIsLabelGroup(dashes[first])) first++;
    if (first >= dashes.count) return ApolloAnimeTrim(segment);
    NSUInteger last = first + 1;
    while (last < dashes.count && !ApolloAnimeIsLabelGroup(dashes[last])) last++;
    if (first > 0 || last < dashes.count) *cut = YES;
    if (last - first == 1) return ApolloAnimeTrim(dashes[first]);
    *firstPiece = ApolloAnimeTrim(dashes[first]);
    // The pieces with whatever dash joined them, as written.
    NSRange start = [segment rangeOfString:dashes[first]];
    NSRange end = [segment rangeOfString:dashes[last - 1] options:NSBackwardsSearch];
    if (start.location == NSNotFound || end.location == NSNotFound || NSMaxRange(end) <= start.location) {
        return ApolloAnimeTrim(dashes[first]);
    }
    return ApolloAnimeTrim([segment substringWithRange:NSMakeRange(start.location, NSMaxRange(end) - start.location)]);
}

#pragma mark - Title candidates

// Bracketed words that label the post, not the series.
static BOOL ApolloAnimeIsTag(NSString *content) {
    NSString *text = ApolloAnimeTrim(content).lowercaseString;
    if (text.length < 2) return YES;
    // A studio, but in brackets it is far more often the series.
    if ([text isEqualToString:@"orange"]) return NO;
    // "[English Sub]", "[Official Trailer]", "[Netflix]", "[OP]".
    if (ApolloAnimeIsLabelGroup(content)) return YES;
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
            @"movie", @"film", @"ova", @"ona", @"special", @"tv",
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

// The part of a headline before the verb that starts talking ABOUT the series
// ("… Gets a Season 2", "… Anime Adaptation Announced").
static NSString *ApolloAnimeSubjectBeforeVerb(NSString *text) {
    NSString *pattern =
        @"^(.{2,80}?)[\\s\\-–—:|,]+(?:"
        @"(?:tv\\s+|new\\s+|original\\s+)?anime(?:\\s+(?:adaptation|series|film|movie|project))?\\s+(?:announced|confirmed|revealed|gets|to\\s|is\\s|will|reveals|unveils|premieres|adaptation)"
        @"|(?:gets|is\\s+getting|to\\s+get|will\\s+get|receives|announces|announced|confirms|confirmed|reveals|revealed|unveils|unveiled|premieres|premiered|returns|ends|is\\s+ending|will\\s+end|to\\s+end|enters|goes\\s+on|delayed|postponed|cancelled|canceled|licensed)\\b"
        @").*$";
    NSString *subject = ApolloAnimeTrim(ApolloAnimeFirstGroup(pattern, text) ?: @"");
    return subject.length >= 2 ? subject : nil;
}

// Where a label word in the middle of a headline ends ("Dandadan Trailer
// Reveals …" -> after "Trailer"); NSNotFound when the headline has none.
static NSUInteger ApolloAnimeLabelKeywordEnd(NSString *text) {
    NSString *pattern =
        @"^.{2,80}?[\\s\\-–—:|,]+(key\\s+visual|teaser\\s+visual|visual|teaser|trailer|pv\\d?\\b|promotional\\s+video"
        @"|preview|opening|ending|creditless|blu-?ray|bd\\b|character\\s+(?:visual|pv|trailer)|cast\\b|staff\\b|poster"
        @"|announcement|ed\\b|op\\b|ost\\b)";
    NSTextCheckingResult *match = [ApolloAnimeRegex(pattern) firstMatchInString:text options:0
                                                                          range:NSMakeRange(0, text.length)];
    if (!match) return NSNotFound;
    // To the end of the word the keyword is in ("trailers", "PV2:").
    NSUInteger end = NSMaxRange([match rangeAtIndex:1]);
    NSCharacterSet *space = [NSCharacterSet whitespaceAndNewlineCharacterSet];
    while (end < text.length && ![space characterIsMember:[text characterAtIndex:end]]) end++;
    return end;
}

// A headline down to the name it is about. "Witch Watch TV Anime 2nd Cour Key
// Visual" comes back as "Witch Watch" with `marker` "2nd Cour"; "Shirobako
// Movie Teaser PV" as "Shirobako" with `format` "Movie". `withMarker` is the
// name and its season marker as the post wrote them (nil without a marker).
// `cut` says words were dropped: without that, nothing here says the text is
// a headline at all.
static NSString *ApolloAnimeCutHeadline(NSString *text, NSString *_Nullable *_Nonnull withMarker,
                                        NSString *_Nullable *_Nonnull format, BOOL *cut) {
    NSString *name = text, *marker = nil, *written = nil;
    *format = nil;
    for (NSUInteger round = 0; round < 6; round++) {
        NSString *found = nil;
        NSString *stripped = ApolloAnimeStripTrailingLabel(name, NO, &found);
        if (![stripped isEqualToString:name]) {
            name = stripped;
            *format = found;
            *cut = YES;
            written = nil;          // a label stood between the name and its marker
            continue;
        }
        if (!marker) {
            NSString *base = ApolloAnimeSplitSeasonTail(name, &marker);
            if (marker) {
                written = name;
                name = base;
                continue;           // a label may sit just before the marker
            }
        }
        NSString *bare = ApolloAnimeStripLeadingLabel(name, *cut);
        if (![bare isEqualToString:name]) {
            name = bare;
            *cut = YES;
            written = nil;
            continue;
        }
        NSUInteger keywordEnd = ApolloAnimeLabelKeywordEnd(name);
        if (keywordEnd != NSNotFound) {
            NSString *through = [name substringToIndex:keywordEnd];
            stripped = ApolloAnimeStripTrailingLabel(through, YES, &found);
            if (![stripped isEqualToString:through]) {
                name = stripped;
                *format = found;
                *cut = YES;
                written = nil;
                continue;
            }
        }
        NSString *subject = ApolloAnimeSubjectBeforeVerb(name);
        if (subject) {
            name = subject;
            *format = nil;
            *cut = YES;
            // "… Gets a Third Season": that season is news, not part of a name.
            marker = nil;
            written = nil;
            continue;
        }
        break;
    }
    *withMarker = marker ? (written ?: [NSString stringWithFormat:@"%@ %@", name, marker]) : nil;
    return name;
}

// Whether `prefix` already reads as a name and its label ("Gintama: … -
// Opening |", "Dandadan OP"): what is quoted after it is a song or an episode,
// not the series.
static BOOL ApolloAnimeLabelFollowsName(NSString *prefix) {
    NSString *text = ApolloAnimeTrim(prefix);
    if (text.length < 2) return NO;
    BOOL sawName = NO;
    NSString *lastPiece = nil;
    NSString *separators = [NSString stringWithFormat:@"%@|%@", kApolloAnimeBar, kApolloAnimeDash];
    for (NSString *piece in ApolloAnimeSplit(text, separators)) {
        if (ApolloAnimeTrim(piece).length == 0) continue;
        BOOL label = ApolloAnimeIsLabelGroup(piece);
        if (label && sawName) return YES;
        if (!label) sawName = YES;
        lastPiece = piece;
    }
    if (!lastPiece) return NO;
    NSString *trimmed = ApolloAnimeTrim(lastPiece);
    return ![ApolloAnimeStripTrailingLabel(trimmed, NO, NULL) isEqualToString:trimmed];
}

// "Title - Episode 5 discussion", "Title - Chapter 12", "Title Ch. 100 - Group",
// "Title - Movie Discussion".
static NSString *ApolloAnimeSubjectBeforeInstallment(NSString *text) {
    NSString *pattern = @"^(.{2,120}?)[\\s\\-–—:|,(]+(?:episode|episodes|ep\\.?|chapter|chapters|chap\\.?|ch\\.?|volume|vol\\.?)\\s*#?\\d+(?:\\.\\d+)?\\b.*$";
    // A film's thread has no number: "<Title> - Movie Discussion".
    NSString *film = @"^(.{2,120}?)[\\s\\-–—:|,(]+(?:movie|film|ova|ona|special)s?\\s+discussion\\b.*$";
    NSString *subject = ApolloAnimeTrim(ApolloAnimeFirstGroup(pattern, text) ?: ApolloAnimeFirstGroup(film, text) ?: @"");
    if (subject.length < 2) return nil;
    // `"To Be Hero X" Episode 1 Preview`.
    NSString *unquoted = ApolloAnimeFirstGroup(@"^[\"“「『](.{2,})[\"”」』]$", subject);
    if (unquoted) subject = ApolloAnimeTrim(unquoted);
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
    detection.postTitle = text;
    // Video titles copied from Japanese channels divide their parts with a
    // full-width bar and no spaces ("KAGURABACHI｜Official First Trailer").
    text = ApolloAnimeTrim([ApolloAnimeRegex(@"[｜│┃¦]") stringByReplacingMatchesInString:text options:0
                                                                                  range:NSMakeRange(0, text.length)
                                                                           withTemplate:@" | "]);
    ApolloAnimeMediaKind kind = ApolloAnimeKindForSubreddit(subreddit);

    NSMutableArray<NSString *> *strong = [NSMutableArray array];   // [Series] source tags
    NSMutableArray<NSString *> *medium = [NSMutableArray array];   // discussion / quoted / headline
    NSMutableArray<NSString *> *fallback = [NSMutableArray array]; // shorter readings of a headline's name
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
    // "(Official Trailer)" and "(English Dub)" say nothing about which series.
    NSString *rest = ApolloAnimeRemoveLabelParens(ApolloAnimeTrim(remainder));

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

    BOOL isHeadline = NO;
    if (!isInstallmentThread) {
        // A name in quotation marks or Japanese title brackets. Single quotes
        // count only around whole words, so an apostrophe is not one.
        NSRegularExpression *quoted = ApolloAnimeRegex(@"[\"“「『]([^\"“”「」『』]{2,80})[\"”」』]|(?<!\\S)['‘](.{2,80}?)['’](?!\\w)");
        NSArray<NSTextCheckingResult *> *quotes = [quoted matchesInString:rest options:0 range:NSMakeRange(0, rest.length)];
        NSMutableArray<NSString *> *quotedNames = [NSMutableArray array];
        NSMutableString *unquoted = [rest mutableCopy];
        for (NSTextCheckingResult *match in quotes.reverseObjectEnumerator) {
            [unquoted replaceCharactersInRange:NSMakeRange(NSMaxRange(match.range) - 1, 1) withString:@" "];
            [unquoted replaceCharactersInRange:NSMakeRange(match.range.location, 1) withString:@" "];
        }
        for (NSTextCheckingResult *match in quotes) {
            BOOL single = [match rangeAtIndex:1].location == NSNotFound;
            NSString *content = ApolloAnimeTrim([rest substringWithRange:[match rangeAtIndex:single ? 2 : 1]]);
            if (content.length < 2 || ApolloAnimeIsTag(content)) continue;
            // 'like this' in a sentence is not a title: those start with a capital or are not Latin at all.
            unichar first = [content characterAtIndex:0];
            if (single && first < 0x80 && ![[NSCharacterSet uppercaseLetterCharacterSet] characterIsMember:first]) continue;
            // `Series - Opening | "Song"`: the name came first, this is the song.
            if (ApolloAnimeLabelFollowsName([rest substringToIndex:match.range.location])) continue;
            [quotedNames addObject:content];
        }
        [medium addObjectsFromArray:quotedNames];

        // A headline: the name with labels around it ("KAGURABACHI | Official
        // First Trailer - Anime Coming April 3, 2027", "Girl meets Rock! Anime
        // Teaser PV", "Solo Leveling Gets a Third Season").
        NSString *firstPiece = nil, *withMarker = nil, *format = nil;
        BOOL cut = NO;
        NSString *pieces = ApolloAnimeNamePieces(ApolloAnimeTrim(unquoted), &firstPiece, &cut);
        NSString *name = ApolloAnimeCutHeadline(pieces, &withMarker, &format, &cut);
        // (A question is somebody asking, whatever words it ends in.)
        if (cut && name.length >= 2 && ![rest hasSuffix:@"?"]) {
            isHeadline = YES;
            // `Crunchyroll to Stream 'Kagurabachi' Anime`: the quoted name is
            // the series and what leads up to it is a sentence, not more name.
            BOOL sentenceAroundQuote = NO;
            for (NSString *quotedName in quotedNames) {
                NSRange inside = [name rangeOfString:quotedName options:NSCaseInsensitiveSearch];
                if (inside.location == NSNotFound || inside.location == 0) continue;
                NSString *lead = ApolloAnimeTrim([name substringToIndex:inside.location]);
                if (lead.length && !ApolloAnimeIsLabelGroup(lead)) sentenceAroundQuote = YES;
            }
            if (!sentenceAroundQuote) {
                // "Shirobako Movie Teaser PV": the film is filed as "Shirobako Movie".
                if (format && !withMarker) [medium addObject:[NSString stringWithFormat:@"%@ %@", name, format]];
                if (withMarker) [medium addObject:withMarker];
                [medium addObject:name];
                // Shorter readings, asked only when those find nothing that fits:
                // the series ahead of a subtitle, and a sequel without its number.
                if (firstPiece.length >= 2) [fallback addObject:ApolloAnimeStripLeadingLabel(firstPiece, YES)];
                NSString *withoutNumber = ApolloAnimeFirstGroup(@"^(.{2,}?)\\s+[2-9]$", name);
                // ("Kaiju No. 8" is not the eighth of anything.)
                if (withoutNumber && ![withoutNumber.lowercaseString hasSuffix:@"no."] &&
                    ![withoutNumber.lowercaseString hasSuffix:@" no"]) {
                    [fallback addObject:ApolloAnimeTrim(withoutNumber)];
                }
                NSString *beforeColon = ApolloAnimeFirstGroup(@"^(.{3,}?):\\s", name);
                if (beforeColon) [fallback addObject:ApolloAnimeTrim(beforeColon)];
                // "Science SARU's Ghost in the Shell": the studio is not in the name
                // ("Takopi's Original Sin" is all name, so only known studios count).
                NSTextCheckingResult *owned = [ApolloAnimeRegex(@"^(\\S+(?:\\s\\S+)?)['’]s\\s+(.{3,})$")
                    firstMatchInString:name options:0 range:NSMakeRange(0, name.length)];
                if (owned && ApolloAnimeIsPlatformName([name substringWithRange:[owned rangeAtIndex:1]])) {
                    [fallback addObject:ApolloAnimeTrim([name substringWithRange:[owned rangeAtIndex:2]])];
                }
            }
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
    // Nor one whose labels have just been taken off.
    if (rest.length >= 2 && rest.length <= 48 && words <= 6 && ![rest hasSuffix:@"?"] && !isInstallmentThread &&
        !isHeadline && !namesSubreddit) {
        [weak addObject:rest];
    }

    // Season named anywhere in the title.
    NSInteger season = 0;
    NSString *seasonText = ApolloAnimeFirstGroup(@"\\bseason\\s+(\\d{1,2})\\b", text)
        ?: ApolloAnimeFirstGroup(@"\\b(\\d{1,2})(?:st|nd|rd|th)\\s+season\\b", text)
        ?: ApolloAnimeFirstGroup(@"\\bs(\\d{1,2})(?:\\s*e\\d{1,3})?\\b", text);
    if (seasonText) season = seasonText.integerValue;
    if (!seasonText) {
        NSString *word = ApolloAnimeFirstGroup(@"\\b(second|third|fourth|fifth|sixth)\\s+season\\b", text);
        if (word) season = ApolloAnimeOrdinalValue(word);
    }
    if (season < 1 || season > 30) season = 0;
    detection.seasonHint = season;
    detection.prefersMovie = [ApolloAnimeRegex(@"\\b(?:movie|film)\\b|劇場版|映画") firstMatchInString:text options:0
                                                                                       range:NSMakeRange(0, text.length)] != nil;

    NSMutableArray<NSString *> *ordered = [NSMutableArray array];
    NSMutableArray<NSArray<NSString *> *> *tiers = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    for (NSArray<NSString *> *tier in @[strong, medium, fallback, weak]) {
        NSMutableArray<NSString *> *kept = [NSMutableArray array];
        for (NSString *candidate in tier) {
            NSString *clean = ApolloAnimeTrimName(candidate);
            if (clean.length > 80) clean = ApolloAnimeTrim([clean substringToIndex:80]);
            NSString *key = ApolloAnimeNormalizeTitle(clean);
            if (key.length < 2 || [seen containsObject:key]) continue;
            [seen addObject:key];
            [ordered addObject:clean];
            [kept addObject:clean];
            // One request searches only so many names: the rest of a long
            // group becomes a group of its own.
            if (kept.count == kApolloAnimeNamesPerTier) {
                [tiers addObject:[kept copy]];
                [kept removeAllObjects];
            }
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

#pragma mark - A name someone else read out of the title

NSString *ApolloAnimeNameWrittenInTitle(NSString *answer, NSString *postTitle) {
    if (answer.length == 0 || postTitle.length == 0) return nil;
    // The first line, without the quotation marks and full stop a model likes to add.
    NSString *line = nil;
    for (NSString *part in [answer componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]]) {
        NSString *trimmed = [part stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (trimmed.length) {
            line = trimmed;
            break;
        }
    }
    NSCharacterSet *wrapping = [NSCharacterSet characterSetWithCharactersInString:@"\"“”'‘’「」『』*`_ "];
    line = [line stringByTrimmingCharactersInSet:wrapping];
    if (line.length < 2 || line.length > 80) return nil;
    NSString *normalized = ApolloAnimeNormalizeTitle(line);
    NSString *title = ApolloAnimeNormalizeTitle(postTitle);
    if (normalized.length < 2 || title.length == 0 || [normalized isEqualToString:@"none"]) return nil;
    if (ApolloAnimeIsLabelGroup(line)) return nil;   // "Official Trailer" is no series

    // Every word of it has to be in the title. The model swaps a name it
    // does not know for one it does ("Kagurabachi" comes back "Kagurazaka
    // Monogatari"), and that must not be searched in the post's name. A word a
    // letter or two off its spelling in the title still counts ("Haikyuu").
    NSArray<NSString *> *titleWords = [title componentsSeparatedByString:@" "];
    for (NSString *word in [normalized componentsSeparatedByString:@" "]) {
        BOOL written = NO;
        for (NSString *titleWord in titleWords) {
            if ([titleWord isEqualToString:word]) {
                written = YES;
            } else if ([word canBeConvertedToEncoding:NSASCIIStringEncoding]) {
                NSUInteger longer = MAX(word.length, titleWord.length);
                NSUInteger shared = [word commonPrefixWithString:titleWord options:0].length;
                written = shared >= 4 && shared * 10 >= longer * 7;
            } else {
                // Japanese, Chinese and Korean titles run into the words around them.
                written = [titleWord containsString:word];
            }
            if (written) break;
        }
        if (!written) return nil;
    }
    // As the post spells it, where it is there letter for letter.
    for (NSString *spelling in @[line, [line stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@".!?,:; "]]]) {
        if (spelling.length < 2) continue;
        NSRange inTitle = [postTitle rangeOfString:spelling
                                           options:(NSCaseInsensitiveSearch | NSDiacriticInsensitiveSearch | NSWidthInsensitiveSearch)];
        if (inTitle.location != NSNotFound) return [postTitle substringWithRange:inTitle];
    }
    return line;
}
