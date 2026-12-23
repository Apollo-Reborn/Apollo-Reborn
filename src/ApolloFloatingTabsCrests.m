#import "ApolloFloatingTabsCrests.h"

// =============================================================================
// MARK: - Title → two sides
// =============================================================================

static NSRegularExpression *ApolloFTCrestRegex(NSString *pattern) {
    // Compiled once per pattern; the patterns below are process-lifetime.
    static NSMutableDictionary<NSString *, NSRegularExpression *> *cache;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ cache = [NSMutableDictionary dictionary]; });
    @synchronized (cache) {
        NSRegularExpression *regex = cache[pattern];
        if (!regex) {
            regex = [NSRegularExpression regularExpressionWithPattern:pattern
                                                              options:NSRegularExpressionCaseInsensitive
                                                                error:NULL];
            if (regex) cache[pattern] = regex;
        }
        return regex;
    }
}

static NSString *ApolloFTCrestCollapseWhitespace(NSString *text) {
    NSArray<NSString *> *parts = [text componentsSeparatedByCharactersInSet:
                                  [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSMutableArray<NSString *> *kept = [NSMutableArray array];
    for (NSString *part in parts) if (part.length > 0) [kept addObject:part];
    return [kept componentsJoinedByString:@" "];
}

// Trims separators/punctuation left over from the split ("Boston Celtics -",
// "- Barcelona") and anything after a second separator or a comma.
static NSString *ApolloFTCrestCleanSide(NSString *side) {
    NSCharacterSet *junk = [NSCharacterSet characterSetWithCharactersInString:@" \t-–—:;,.|"];
    NSString *cleaned = [side stringByTrimmingCharactersInSet:junk];
    // "Barcelona - El Clásico", "Chelsea, Premier League": keep the team, drop the tagline.
    NSRange tail = [cleaned rangeOfString:@"\\s+[-–—|]\\s+|,\\s" options:NSRegularExpressionSearch];
    if (tail.location != NSNotFound) cleaned = [cleaned substringToIndex:tail.location];
    cleaned = [cleaned stringByTrimmingCharactersInSet:junk];
    if (cleaned.length < 2 || cleaned.length > 40) return nil;
    if ([cleaned rangeOfCharacterFromSet:[NSCharacterSet letterCharacterSet]].location == NSNotFound) return nil;
    return cleaned;
}

BOOL ApolloFTCrestTeamsFromTitle(NSString *title, NSString **outHome, NSString **outAway) {
    if (outHome) *outHome = nil;
    if (outAway) *outAway = nil;
    NSString *trimmed = ApolloFTCrestCollapseWhitespace(title ?: @"");
    if (trimmed.length < 6) return NO;

    // Gate + body: "<Kind> Thread: body" or "[<Kind> Thread] body". The prefix
    // must say thread/game/GDT/PGT so an ordinary "Messi vs Ronaldo?" post
    // never gets crests.
    NSString *prefix = nil, *body = nil;
    NSRegularExpression *bracket = ApolloFTCrestRegex(@"^\\[([^\\]]{1,40})\\]\\s*(.+)$");
    NSRegularExpression *colon = ApolloFTCrestRegex(@"^([^:\\[\\]]{1,40}):\\s*(.+)$");
    NSRange whole = NSMakeRange(0, trimmed.length);
    NSTextCheckingResult *match = [bracket firstMatchInString:trimmed options:0 range:whole]
                               ?: [colon firstMatchInString:trimmed options:0 range:whole];
    if (!match) return NO;
    prefix = [[trimmed substringWithRange:[match rangeAtIndex:1]] lowercaseString];
    body = [trimmed substringWithRange:[match rangeAtIndex:2]];
    BOOL namesMatch = NO;
    for (NSString *word in @[@"game", @"gdt", @"pgt", @"match"]) {
        if ([prefix rangeOfString:word].location != NSNotFound) { namesMatch = YES; break; }
    }
    if (!namesMatch && [prefix rangeOfString:@"thread"].location == NSNotFound) return NO;

    // Body: stop at the competition/date segment, drop records, "(aet)" and
    // "[Matchday 10]".
    NSRange pipe = [body rangeOfString:@"|"];
    if (pipe.location != NSNotFound) body = [body substringToIndex:pipe.location];
    body = [ApolloFTCrestRegex(@"\\([^)]*\\)|\\[[^\\]]*\\]") stringByReplacingMatchesInString:body options:0
                                                                           range:NSMakeRange(0, body.length)
                                                                    withTemplate:@" "];
    body = ApolloFTCrestCollapseWhitespace(body);
    if (body.length < 5) return NO;

    // Score form first ("Spain 1 - 0 Argentina", "México 2-3 Inglaterra"),
    // then a plain separator ("A vs B", "A vs. B", "A v B", "A x B", "A @ B",
    // "A at B"), then a lone dash ("A - B") where the prefix names a match: a
    // "Weekly Thread: Transfers - Rumours" is no fixture.
    NSMutableArray<NSString *> *patterns = [@[
        @"^(.+?)\\s+\\d{1,3}\\s*[-–—]\\s*\\d{1,3}\\s+(.+)$",
        @"^(.+?)\\s+(?:vs\\.?|v\\.?|x|@|at)\\s+(.+)$",
    ] mutableCopy];
    if (namesMatch) [patterns addObject:@"^(.+?)\\s+[-–—]\\s+(.+)$"];
    for (NSString *pattern in patterns) {
        NSTextCheckingResult *split = [ApolloFTCrestRegex(pattern) firstMatchInString:body options:0
                                                                                  range:NSMakeRange(0, body.length)];
        if (!split) continue;
        NSString *home = ApolloFTCrestCleanSide([body substringWithRange:[split rangeAtIndex:1]]);
        NSString *away = ApolloFTCrestCleanSide([body substringWithRange:[split rangeAtIndex:2]]);
        if (!home || !away) return NO;
        if (outHome) *outHome = home;
        if (outAway) *outAway = away;
        return YES;
    }
    return NO;
}

// =============================================================================
// MARK: - Side → catalogue entry
// =============================================================================

// Club-form filler that carries no identity ("FC Porto" and "Porto" are the
// same club). Deliberately excludes suffixes like "FA"/"AB" that the catalogue
// uses to tell variants apart ("Argentina" vs "Argentina_FA").
static NSSet<NSString *> *ApolloFTCrestFillerTokens(void) {
    static NSSet<NSString *> *set;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        set = [NSSet setWithArray:@[
            @"fc", @"cf", @"sc", @"ac", @"afc", @"ssc", @"as", @"us", @"ss", @"cd", @"ud", @"rcd", @"rc",
            @"sd", @"ad", @"fk", @"sk", @"bk", @"if", @"fsv", @"vfb", @"vfl", @"tsg", @"tsv", @"sv",
            @"spvgg", @"club", @"de", @"del", @"di", @"da", @"do", @"la", @"le", @"los", @"las", @"the",
            @"of", @"and", @"y", @"e", @"cp", @"cs", @"ca", @"kv", @"rsc", @"nk", @"hnk", @"gnk", @"ks",
            @"pfc", @"jk", @"sf", @"cfc", @"sfc", @"cb", @"rb", @"sl", @"cr", @"se",
        ]];
    });
    return set;
}

// Spellings the thread titles use that the catalogue writes differently.
static NSDictionary<NSString *, NSString *> *ApolloFTCrestAliases(void) {
    static NSDictionary<NSString *, NSString *> *aliases;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        aliases = @{
            @"man": @"manchester", @"utd": @"united", @"munchen": @"munich", @"muenchen": @"munich",
            @"st": @"saint", @"psg": @"paris saint germain", @"spurs": @"tottenham hotspur",
        };
    });
    return aliases;
}

// Lowercase, accent-folded, punctuation-free identity tokens for a name.
static NSArray<NSString *> *ApolloFTCrestTokens(NSString *name, BOOL applyAliases) {
    NSString *folded = [name stringByFoldingWithOptions:(NSDiacriticInsensitiveSearch | NSCaseInsensitiveSearch |
                                                         NSWidthInsensitiveSearch)
                                                 locale:[NSLocale localeWithLocaleIdentifier:@"en_US"]];
    NSMutableString *spaced = [NSMutableString stringWithCapacity:folded.length];
    NSCharacterSet *alnum = [NSCharacterSet alphanumericCharacterSet];
    for (NSUInteger i = 0; i < folded.length; i++) {
        unichar c = [folded characterAtIndex:i];
        unichar out = [alnum characterIsMember:c] ? c : (unichar)' ';
        [spaced appendFormat:@"%C", out];
    }
    NSMutableArray<NSString *> *tokens = [NSMutableArray array];
    NSSet<NSString *> *filler = ApolloFTCrestFillerTokens();
    NSCharacterSet *digits = [NSCharacterSet decimalDigitCharacterSet];
    for (NSString *raw in [spaced componentsSeparatedByString:@" "]) {
        NSString *token = raw.lowercaseString;
        if (token.length == 0 || [filler containsObject:token]) continue;
        if ([token rangeOfCharacterFromSet:digits.invertedSet].location == NSNotFound) continue; // "04", "1919"
        NSString *alias = applyAliases ? ApolloFTCrestAliases()[token] : nil;
        if (alias) [tokens addObjectsFromArray:[alias componentsSeparatedByString:@" "]];
        else [tokens addObject:token];
    }
    return tokens;
}

// Same folding without the filler/alias/digit rules: the whole name as typed.
static NSArray<NSString *> *ApolloFTCrestRawTokens(NSString *name) {
    NSString *folded = [name stringByFoldingWithOptions:(NSDiacriticInsensitiveSearch | NSCaseInsensitiveSearch |
                                                         NSWidthInsensitiveSearch)
                                                 locale:[NSLocale localeWithLocaleIdentifier:@"en_US"]];
    NSMutableArray<NSString *> *tokens = [NSMutableArray array];
    NSCharacterSet *alnum = [NSCharacterSet alphanumericCharacterSet];
    for (NSString *raw in [folded componentsSeparatedByCharactersInSet:alnum.invertedSet]) {
        if (raw.length > 0) [tokens addObject:raw.lowercaseString];
    }
    return tokens;
}

// Football subreddits that aren't named after their club, and the club's name as
// the thread titles spell it.
static NSDictionary<NSString *, NSString *> *ApolloFTCrestNicknamedSubreddits(void) {
    static NSDictionary<NSString *, NSString *> *clubs;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        clubs = @{
            @"gunners": @"arsenal", @"reddevils": @"manchester", @"mcfc": @"manchester", @"coys": @"tottenham",
            @"avfc": @"aston", @"hammers": @"west", @"nufc": @"newcastle", @"nffc": @"nottingham",
            @"lcfc": @"leicester", @"wwfc": @"wolverhampton", @"barca": @"barcelona", @"juve": @"juventus",
            @"psg": @"paris",
        };
    });
    return clubs;
}

// Subreddits about a whole football league or cup.
static BOOL ApolloFTCrestIsFootballSubreddit(NSString *key) {
    static NSSet<NSString *> *set;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        set = [NSSet setWithArray:@[
            @"primeiraliga", @"premierleague", @"laliga", @"bundesliga", @"seriea", @"ligue1", @"eredivisie",
            @"mls", @"nwsl", @"championship", @"championsleague", @"worldcup", @"football", @"futebol",
        ]];
    });
    return [set containsObject:key];
}

NSArray<NSString *> *ApolloFTCrestCatalogueSubreddits(NSString *subreddit, NSString *home, NSString *away) {
    NSString *const footballSubreddit = @"soccer";
    NSString *key = [ApolloFTCrestRawTokens(subreddit ?: @"") componentsJoinedByString:@""];
    if (key.length == 0 || [key isEqualToString:footballSubreddit]) return @[subreddit ?: @""];
    BOOL football = ApolloFTCrestIsFootballSubreddit(key);
    // "realmadrid" for "Real Madrid", "fcbayern" for "Bayern München". Words half
    // the clubs share, and other sports' teams with them, prove nothing.
    static NSSet<NSString *> *shared;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        shared = [NSSet setWithArray:@[ @"united", @"city", @"town", @"union", @"real", @"county", @"club", @"team" ]];
    });
    NSString *nickname = ApolloFTCrestNicknamedSubreddits()[key];
    for (NSString *side in @[home ?: @"", away ?: @""]) {
        for (NSString *token in ApolloFTCrestTokens(side, YES)) {
            if ([token isEqualToString:nickname]) football = YES;
            else if (token.length >= 4 && ![shared containsObject:token] && [key containsString:token]) football = YES;
        }
    }
    return football ? @[subreddit, footballSubreddit] : @[subreddit];
}

// Whole side names that mean one club in a thread title but fit several entries:
// "Sporting" is the one in Lisbon, the others are never written that short.
static NSString *ApolloFTCrestFullName(NSString *team) {
    static NSDictionary<NSString *, NSString *> *names;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        names = @{
            @"sporting": @"Sporting CP", @"barcelona": @"FC Barcelona", @"inter": @"Inter Milan",
            @"tottenham": @"Tottenham Hotspur", @"estoril": @"Estoril Praia", @"vitoria sc": @"Vitoria Guimaraes",
        };
    });
    return names[[ApolloFTCrestRawTokens(team) componentsJoinedByString:@" "]] ?: team;
}

@interface ApolloFTCrestEntry : NSObject
@property (nonatomic, copy) NSString *name;
@property (nonatomic, copy) NSString *url;
@property (nonatomic, copy) NSArray<NSString *> *tokens;     // filler-free identity tokens
@property (nonatomic, copy) NSArray<NSString *> *rawTokens;  // with fillers ("fc barcelona" vs "barcelona sc")
@end
@implementation ApolloFTCrestEntry
@end

// Normalised catalogue per subreddit, keyed on the catalogue array's identity
// so a refreshed list re-indexes and a repeated lookup is a dictionary hit.
static NSArray<ApolloFTCrestEntry *> *ApolloFTCrestIndexForCatalogue(NSString *subreddit,
                                                                     NSArray<NSDictionary<NSString *, NSString *> *> *catalogue) {
    static NSCache<NSString *, NSArray<ApolloFTCrestEntry *> *> *cache;
    static NSMutableDictionary<NSString *, NSValue *> *sources;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        cache = [NSCache new];
        cache.countLimit = 8;
        sources = [NSMutableDictionary dictionary];
    });
    NSString *key = subreddit.lowercaseString ?: @"";
    @synchronized (sources) {
        NSArray<ApolloFTCrestEntry *> *index = [cache objectForKey:key];
        if (index && [sources[key] pointerValue] == (__bridge void *)catalogue) return index;
        NSMutableArray<ApolloFTCrestEntry *> *built = [NSMutableArray arrayWithCapacity:catalogue.count];
        for (NSDictionary *raw in catalogue) {
            NSString *name = raw[@"name"], *url = raw[@"url"];
            if (![name isKindOfClass:[NSString class]] || ![url isKindOfClass:[NSString class]]) continue;
            NSArray<NSString *> *tokens = ApolloFTCrestTokens(name, NO);
            if (tokens.count == 0) continue;
            ApolloFTCrestEntry *entry = [ApolloFTCrestEntry new];
            entry.name = name;
            entry.url = url;
            entry.tokens = tokens;
            entry.rawTokens = ApolloFTCrestRawTokens(name);
            [built addObject:entry];
        }
        [cache setObject:built forKey:key];
        sources[key] = [NSValue valueWithPointer:(__bridge void *)catalogue];
        return built;
    }
}

// How a side relates to a catalogue entry, strongest first:
//   Exact    identical tokens, or identical once the spaces are removed —
//            r/CFB names its schools "ohiostate" / "notredame" / "texasam".
//   Forward  every side token is in the entry verbatim: "Marseille" →
//            Olympique_de_Marseille. The entry is the longer name.
//   Prefix   every side token is in the entry verbatim or as a ≥3-letter
//            prefix either way: "Inter Milan" → FC_Internazionale_Milano.
//   Reverse  every entry token is in the side verbatim: "Kansas City Chiefs"
//            → Chiefs (r/nfl names teams by nickname). The side is longer.
//            Ranked last because a namesake can hide in a longer side ("Inter
//            Milan" contains AC_Milan's "Milan"), so it only wins when nothing
//            above it matches.
typedef NS_ENUM(NSInteger, ApolloFTCrestMatch) {
    ApolloFTCrestMatchNone = 0,
    ApolloFTCrestMatchReverse = 1,
    ApolloFTCrestMatchPrefix = 2,
    ApolloFTCrestMatchForward = 3,
    ApolloFTCrestMatchExact = 4,
};

static BOOL ApolloFTCrestTokensContain(NSArray<NSString *> *haystack, NSArray<NSString *> *needles) {
    for (NSString *needle in needles) if (![haystack containsObject:needle]) return NO;
    return YES;
}

static ApolloFTCrestMatch ApolloFTCrestScore(NSArray<NSString *> *side, NSArray<NSString *> *candidate) {
    if ([side isEqualToArray:candidate]) return ApolloFTCrestMatchExact;
    if ([[side componentsJoinedByString:@""] isEqualToString:[candidate componentsJoinedByString:@""]]) {
        return ApolloFTCrestMatchExact;
    }
    if (ApolloFTCrestTokensContain(candidate, side)) return ApolloFTCrestMatchForward;
    BOOL prefix = YES;
    for (NSString *token in side) {
        BOOL matched = NO;
        for (NSString *other in candidate) {
            NSString *shorter = token.length <= other.length ? token : other;
            NSString *longer = token.length <= other.length ? other : token;
            if (shorter.length >= 3 && [longer hasPrefix:shorter]) { matched = YES; break; }
        }
        if (!matched) { prefix = NO; break; }
    }
    if (prefix) return ApolloFTCrestMatchPrefix;
    if (ApolloFTCrestTokensContain(side, candidate)) return ApolloFTCrestMatchReverse;
    return ApolloFTCrestMatchNone;
}

NSString *ApolloFTCrestURLForTeam(NSString *team, NSString *subreddit, NSString *postSubreddit,
                                  NSArray<NSDictionary<NSString *, NSString *> *> *catalogue,
                                  NSString **outName) {
    if (outName) *outName = nil;
    team = ApolloFTCrestFullName(team ?: @"");
    NSArray<NSString *> *side = ApolloFTCrestTokens(team, YES);
    if (side.count == 0 || catalogue.count == 0) return nil;

    // Anything short of an exact match is only trusted when it can't be a
    // namesake: a forward/prefix match needs a specific side (two words, or
    // one long word — "Internazionale", "Leverkusen") and an entry adding at
    // most one word ("Olympique de Marseille" for "Marseille" yes, "Chattanooga
    // Red Wolves" for "Wolves" never); a reverse match needs an entry with a
    // real word in it (≥4 letters, so "ES" or "PN" never match anything) and
    // a side adding at most two ("Kansas City Chiefs" → Chiefs). The keyless
    // catalogue is partial, so a club's real entry can be missing and a
    // namesake must not be picked in its place.
    BOOL specific = side.count >= 2 || side.firstObject.length >= 9;
    // Someone else's list, for a post that needn't be about football at all.
    NSString *postKey = [ApolloFTCrestRawTokens(postSubreddit ?: @"") componentsJoinedByString:@""];
    BOOL namesakeSport = ![postKey isEqualToString:[ApolloFTCrestRawTokens(subreddit ?: @"") componentsJoinedByString:@""]]
        && !ApolloFTCrestIsFootballSubreddit(postKey) && !ApolloFTCrestNicknamedSubreddits()[postKey];
    NSArray<NSString *> *rawSide = ApolloFTCrestRawTokens(team);

    // Rank: score, then fewer extra identity tokens, then the raw name with
    // fillers ("FC Barcelona" → FC_Barcelona, not Barcelona_SC). Anything
    // still tied between different crests is a guess, and a wrong crest is
    // far worse than the letter fallback — treat it as a miss.
    ApolloFTCrestEntry *best = nil;
    BOOL tied = NO;
    NSInteger bestScore = 0, bestRaw = 0;
    NSUInteger bestExtra = NSUIntegerMax;
    for (ApolloFTCrestEntry *entry in ApolloFTCrestIndexForCatalogue(subreddit, catalogue)) {
        ApolloFTCrestMatch score = ApolloFTCrestScore(side, entry.tokens);
        if (score == ApolloFTCrestMatchNone) continue;
        NSUInteger longer = MAX(entry.tokens.count, side.count), shorter = MIN(entry.tokens.count, side.count);
        NSUInteger extra = longer - shorter;
        if (score != ApolloFTCrestMatchExact) {
            if (score == ApolloFTCrestMatchReverse) {
                BOOL entryHasWord = NO;
                for (NSString *token in entry.tokens) if (token.length >= 4) { entryHasWord = YES; break; }
                if (!entryHasWord || extra > 2 || namesakeSport) continue;
            } else if (!specific || extra > 1) {
                continue;
            }
        }
        NSInteger raw = ApolloFTCrestScore(rawSide, entry.rawTokens);
        if (!best || score > bestScore || (score == bestScore && extra < bestExtra)
            || (score == bestScore && extra == bestExtra && raw > bestRaw)) {
            best = entry; bestScore = score; bestExtra = extra; bestRaw = raw; tied = NO;
        } else if (score == bestScore && extra == bestExtra && raw == bestRaw
                   && ![entry.url isEqualToString:best.url]) {
            tied = YES;
        }
    }
    if (!best || tied) return nil;
    if (outName) *outName = best.name;
    return best.url;
}

// =============================================================================
// MARK: - Club colour
// =============================================================================

enum { kFTHueBins = 24 };

void ApolloFTCrestColour(const uint8_t *rgba, size_t pixelCount, CGFloat outRGB[3]) {
    double weight[kFTHueBins] = {0}, sum[kFTHueBins][3] = {{0}};
    double visible = 0, coloured = 0, lightness = 0;
    for (size_t i = 0; i < pixelCount; i++) {
        const uint8_t *p = rgba + i * 4;
        if (p[3] < 128) continue;
        double r = (double)p[0] / p[3], g = (double)p[1] / p[3], b = (double)p[2] / p[3];
        double high = MAX(r, MAX(g, b)), low = MIN(r, MIN(g, b)), span = high - low;
        visible++;
        lightness += (high + low) / 2.0;
        if (high < 0.18 || span < 0.25 * high) continue; // black, white or grey
        coloured++;
        double hue = high == r ? fmod((g - b) / span + 6.0, 6.0) : high == g ? (b - r) / span + 2.0 : (r - g) / span + 4.0;
        double degrees = hue * 60.0;
        double w = pow(span / high, 3) * high; // edges blended with white or black say little
        if (degrees > 32.0 && degrees < 66.0) w *= 0.3; // gold
        int bin = (int)(degrees * kFTHueBins / 360.0) % kFTHueBins;
        weight[bin] += w;
        sum[bin][0] += r * w; sum[bin][1] += g * w; sum[bin][2] += b * w;
    }
    if (visible == 0) { outRGB[0] = outRGB[1] = outRGB[2] = 0.5; return; }
    if (coloured < visible * 0.12) {
        outRGB[0] = outRGB[1] = outRGB[2] = lightness / visible < 0.5 ? 0.11 : 0.90;
        return;
    }
    // A colour straddling two bins must not lose to one that doesn't.
    int best = 0;
    double bestWeight = -1;
    for (int bin = 0; bin < kFTHueBins; bin++) {
        double w = weight[bin] + weight[(bin + 1) % kFTHueBins];
        if (w > bestWeight) { bestWeight = w; best = bin; }
    }
    int next = (best + 1) % kFTHueBins;
    for (int c = 0; c < 3; c++) outRGB[c] = MIN(1.0, (sum[best][c] + sum[next][c]) / bestWeight);
    // An average is duller than what it averages.
    CGFloat high = MAX(outRGB[0], MAX(outRGB[1], outRGB[2]));
    for (int c = 0; c < 3; c++) outRGB[c] = MAX(0.0, high - (high - outRGB[c]) * 1.15);
}
