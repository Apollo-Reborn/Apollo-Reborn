#import "localization/ApolloUICatalog.h"

// Longer than any label, footer or alert in the app: a comment or an article is
// never worth the lookup.
static const NSUInteger kApolloUITextMaxLength = 1600;
// A template with fewer letters of its own around its placeholders takes only a
// single name, so "by {0}" can't swallow somebody's sentence.
static const NSUInteger kApolloTemplateMinLetters = 4;
static const NSUInteger kApolloCaptureMaxLength = 140;

#pragma mark - Small helpers

static BOOL ApolloIsASCIILetter(unichar c) {
    return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z');
}

static BOOL ApolloHasASCIILetter(NSString *text) {
    NSUInteger length = text.length;
    for (NSUInteger i = 0; i < length; i++) {
        if (ApolloIsASCIILetter([text characterAtIndex:i])) return YES;
    }
    return NO;
}

static NSUInteger ApolloASCIILetterCount(NSString *text) {
    NSUInteger count = 0;
    for (NSUInteger i = 0; i < text.length; i++) count += ApolloIsASCIILetter([text characterAtIndex:i]);
    return count;
}

static BOOL ApolloIsShouting(NSString *text) {
    NSUInteger upper = 0;
    for (NSUInteger i = 0; i < text.length; i++) {
        unichar c = [text characterAtIndex:i];
        if (c >= 'a' && c <= 'z') return NO;
        if (c >= 'A' && c <= 'Z') upper++;
    }
    return upper >= 2;
}

static NSArray<NSString *> *ApolloWords(NSString *text) {
    NSMutableArray<NSString *> *words = [NSMutableArray array];
    NSUInteger length = text.length, start = NSNotFound;
    for (NSUInteger i = 0; i <= length; i++) {
        BOOL letter = i < length && ApolloIsASCIILetter([text characterAtIndex:i]);
        if (letter && start == NSNotFound) start = i;
        if (!letter && start != NSNotFound) {
            [words addObject:[text substringWithRange:NSMakeRange(start, i - start)].lowercaseString];
            start = NSNotFound;
        }
    }
    return words;
}

// "12", "1,204", "2.1K", "97%", "-3", "1 204": what the app prints as a count.
static BOOL ApolloLooksLikeNumber(NSString *text) {
    static NSRegularExpression *regex;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        regex = [NSRegularExpression regularExpressionWithPattern:@"^[-+−–]?\\d[\\d.,'\\u2019\\s\\u00A0\\u202F]*[KkMmBb]?$" options:0 error:NULL];
    });
    return [regex numberOfMatchesInString:text options:0 range:NSMakeRange(0, text.length)] == 1;
}

// A username or a subreddit, with the icons shown before it.
static BOOL ApolloLooksLikeName(NSString *text) {
    static NSRegularExpression *regex;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        regex = [NSRegularExpression regularExpressionWithPattern:@"^(\\uFFFC\\s*)*(/?[urm]/)?[\\w-]{2,40}$" options:0 error:NULL];
    });
    return [regex numberOfMatchesInString:text options:0 range:NSMakeRange(0, text.length)] == 1;
}

NSString *ApolloPluralCategory(NSString *language, NSString *number) {
    NSString *base = [language componentsSeparatedByString:@"-"].firstObject.lowercaseString;
    NSMutableString *digits = [NSMutableString string];
    BOOL shortened = NO, fraction = NO;
    for (NSUInteger i = 0; i < number.length; i++) {
        unichar c = [number characterAtIndex:i];
        if (c >= '0' && c <= '9') [digits appendFormat:@"%C", c];
        else if (c == 'K' || c == 'k' || c == 'M' || c == 'm' || c == 'B' || c == 'b') shortened = YES;
        else if (c == '.' && i + 1 < number.length && number.length - i - 1 != 3) fraction = YES;
    }
    static NSSet *slavicEast, *none, *zeroIsOne;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        slavicEast = [NSSet setWithArray:@[ @"ru", @"uk", @"be" ]];
        none = [NSSet setWithArray:@[ @"zh", @"ja", @"ko", @"vi", @"th", @"id", @"ms" ]];
        zeroIsOne = [NSSet setWithArray:@[ @"fr", @"pt", @"hi" ]];
    });
    if ([none containsObject:base] || digits.length == 0) return @"other";
    BOOL slavic = [slavicEast containsObject:base];
    if (shortened) return slavic || [base isEqualToString:@"pl"] ? @"many" : @"other";
    if (fraction) return @"other";
    long long n = digits.longLongValue;
    long long mod10 = n % 10, mod100 = n % 100;
    BOOL few = mod10 >= 2 && mod10 <= 4 && !(mod100 >= 12 && mod100 <= 14);
    if (slavic) {
        if (mod10 == 1 && mod100 != 11) return @"one";
        return few ? @"few" : @"many";
    }
    if ([base isEqualToString:@"pl"]) {
        if (n == 1) return @"one";
        return few ? @"few" : @"many";
    }
    if ([base isEqualToString:@"cs"] || [base isEqualToString:@"sk"]) {
        return n == 1 ? @"one" : (n >= 2 && n <= 4 ? @"few" : @"other");
    }
    if ([base isEqualToString:@"hr"] || [base isEqualToString:@"sr"] || [base isEqualToString:@"bs"]) {
        if (mod10 == 1 && mod100 != 11) return @"one";
        return few ? @"few" : @"other";
    }
    if ([base isEqualToString:@"ro"]) {
        return n == 1 ? @"one" : (n == 0 || (mod100 >= 1 && mod100 <= 19) ? @"few" : @"other");
    }
    if ([base isEqualToString:@"ar"]) {
        if (n <= 2) return @[ @"zero", @"one", @"two" ][(NSUInteger)n];
        return mod100 >= 3 && mod100 <= 10 ? @"few" : (mod100 >= 11 ? @"many" : @"other");
    }
    if ([base isEqualToString:@"he"]) return n == 1 ? @"one" : (n == 2 ? @"two" : @"other");
    if ([zeroIsOne containsObject:base]) return n <= 1 ? @"one" : @"other";
    return n == 1 ? @"one" : @"other";
}

#pragma mark - Placeholders

static NSRegularExpression *ApolloPlaceholderRegex(void) {
    static NSRegularExpression *regex;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        regex = [NSRegularExpression regularExpressionWithPattern:@"\\{(#?\\d+)\\}" options:0 error:NULL];
    });
    return regex;
}

// The text cut at its placeholders: literals.count == names.count + 1.
static void ApolloSplitAtPlaceholders(NSString *text, NSMutableArray<NSString *> *literals, NSMutableArray<NSString *> *names) {
    __block NSUInteger cursor = 0;
    [ApolloPlaceholderRegex() enumerateMatchesInString:text options:0 range:NSMakeRange(0, text.length)
                                            usingBlock:^(NSTextCheckingResult *match, __unused NSMatchingFlags flags, __unused BOOL *stop) {
        [literals addObject:[text substringWithRange:NSMakeRange(cursor, match.range.location - cursor)]];
        [names addObject:[text substringWithRange:[match rangeAtIndex:1]]];
        cursor = NSMaxRange(match.range);
    }];
    [literals addObject:[text substringFromIndex:cursor]];
}

static NSCountedSet<NSString *> *ApolloPlaceholderNames(NSString *text) {
    NSMutableArray *literals = [NSMutableArray array], *names = [NSMutableArray array];
    ApolloSplitAtPlaceholders(text, literals, names);
    return [NSCountedSet setWithArray:names];
}

BOOL ApolloUITranslationIsUsable(NSString *key, id translation) {
    NSArray *forms = [translation isKindOfClass:NSDictionary.class] ? [translation allValues] : (translation ? @[ translation ] : @[]);
    if (forms.count == 0) return NO;
    NSSet *wanted = [NSSet setWithSet:ApolloPlaceholderNames(key)];
    for (id form in forms) {
        if (![form isKindOfClass:NSString.class] || [form length] == 0) return NO;
        NSSet *used = [NSSet setWithSet:ApolloPlaceholderNames(form)];
        if ([used isEqualToSet:wanted]) continue;
        // One plural form may spell its number out ("één reactie").
        NSMutableSet *missing = [wanted mutableCopy];
        [missing minusSet:used];
        BOOL onlyNumbers = [translation isKindOfClass:NSDictionary.class] && [used isSubsetOfSet:wanted];
        for (NSString *name in missing) onlyNumbers = onlyNumbers && [name hasPrefix:@"#"];
        if (!onlyNumbers) return NO;
    }
    return YES;
}

// "·  Tap to summarize" is written with its dot but matched without it, because
// a list is split at its dots first.
static NSString *ApolloWithoutOuterDots(NSString *text) {
    static NSCharacterSet *dots;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        dots = [NSCharacterSet characterSetWithCharactersInString:@" \u00A0\u00B7"];
    });
    return [text stringByTrimmingCharactersInSet:dots];
}

@interface ApolloUITemplate : NSObject {
@public
    NSArray<NSString *> *_literals;
    NSArray<NSString *> *_names;
    id _translation;
    NSUInteger _weight; // letters outside the placeholders
    BOOL _onlyNames;
}
@end
@implementation ApolloUITemplate
@end

// A piece of a finished translation: its text, and where its styling comes from.
@interface ApolloUIPiece : NSObject {
@public
    NSString *_text;
    NSRange _source; // range in the original this piece stands for
    BOOL _captured;  // a name, a number or a picture taken over as it was
    BOOL _placed;    // stands for exactly its source range, so a link there stays on it
}
@end
@implementation ApolloUIPiece
@end

static ApolloUIPiece *ApolloMakePiece(NSString *text, NSRange source, BOOL captured) {
    ApolloUIPiece *piece = [ApolloUIPiece new];
    piece->_text = text;
    piece->_source = source;
    piece->_captured = piece->_placed = captured;
    return piece;
}

static NSString *ApolloJoinPieces(NSArray<ApolloUIPiece *> *pieces) {
    NSMutableString *text = [NSMutableString string];
    for (ApolloUIPiece *piece in pieces) [text appendString:piece->_text];
    return text;
}

#pragma mark - Catalog

@implementation ApolloUICatalog {
    NSDictionary<NSString *, id> *_exact;
    NSDictionary<NSString *, NSString *> *_shoutedKeys; // "MARK READ" -> "Mark Read"
    NSDictionary<NSString *, NSString *> *_titledKeys;  // "Nsfw Media" -> "NSFW Media": iOS recases section titles
    NSDictionary<NSString *, NSArray<ApolloUITemplate *> *> *_templatesByWord;
    NSSet<NSString *> *_final;                          // the app's words that stay as they are, see init
    NSCache<NSString *, id> *_results;
    NSLocale *_locale;
}

- (instancetype)initWithLanguage:(NSString *)language translations:(NSDictionary<NSString *, id> *)translations {
    if ((self = [super init])) {
        _language = [language copy];
        _locale = [NSLocale localeWithLocaleIdentifier:language];
        _results = [NSCache new];
        _results.countLimit = 6000;
        NSMutableDictionary<NSString *, id> *exact = [NSMutableDictionary dictionaryWithCapacity:translations.count];
        NSMutableDictionary<NSString *, NSString *> *shouted = [NSMutableDictionary dictionaryWithCapacity:translations.count];
        NSMutableDictionary<NSString *, NSString *> *titled = [NSMutableDictionary dictionary];
        NSMutableArray<ApolloUITemplate *> *templates = [NSMutableArray array];
        [translations enumerateKeysAndObjectsUsingBlock:^(NSString *key, id translation, __unused BOOL *stop) {
            if (![key isKindOfClass:NSString.class] || !ApolloUITranslationIsUsable(key, translation)) return;
            if ([key rangeOfString:@"{"].location == NSNotFound) {
                if (![translation isKindOfClass:NSString.class]) return;
                exact[key] = translation;
                shouted[key.uppercaseString] = key;
                NSString *title = key.length <= 60 ? key.capitalizedString : nil;
                if (title && (!titled[title] || !ApolloIsShouting(key))) titled[title] = key;
                return;
            }
            NSMutableArray<NSString *> *literals = [NSMutableArray array], *names = [NSMutableArray array];
            ApolloSplitAtPlaceholders(key, literals, names);
            if (names.count == 0) {
                if ([translation isKindOfClass:NSString.class]) exact[key] = translation;
                return;
            }
            ApolloUITemplate *template = [ApolloUITemplate new];
            template->_literals = literals;
            template->_names = names;
            template->_translation = translation;
            for (NSString *literal in literals) template->_weight += ApolloASCIILetterCount(literal);
            BOOL onlyNumbers = YES;
            for (NSString *name in names) onlyNumbers = onlyNumbers && [name hasPrefix:@"#"];
            // "by {0}" has few words of its own, so only a single name fits it.
            template->_onlyNames = !onlyNumbers && template->_weight < kApolloTemplateMinLetters;
            if (template->_weight >= 1 && !(template->_onlyNames && names.count > 1)) [templates addObject:template];
        }];
        for (NSString *key in exact.allKeys) {
            NSString *core = ApolloWithoutOuterDots(key);
            if (core.length == key.length || core.length == 0 || exact[core]) continue;
            exact[core] = ApolloWithoutOuterDots(exact[key]);
        }
        // iOS hands a tab's or a button's title on to its label, which looks it up
        // again. A translation that is an English text itself has to survive that:
        // "Posts" is "Post" in Italian, and "Post" would become "Publish".
        NSMutableSet<NSString *> *final = [NSMutableSet set];
        [exact enumerateKeysAndObjectsUsingBlock:^(NSString *key, NSString *translation, __unused BOOL *stop) {
            if (exact[translation] && ![translation isEqualToString:key]) [final addObject:translation];
        }];
        [exact removeObjectsForKeys:final.allObjects];
        _final = final;
        _exact = exact;
        _shoutedKeys = shouted;
        _titledKeys = titled;
        _count = exact.count + templates.count;
        _templatesByWord = [self indexTemplates:templates];
    }
    return self;
}

// Each template is filed under its rarest word, so a string is only compared
// with the few templates that share a word with it.
- (NSDictionary *)indexTemplates:(NSArray<ApolloUITemplate *> *)templates {
    NSMutableArray<NSArray<NSString *> *> *wordsOf = [NSMutableArray arrayWithCapacity:templates.count];
    NSCountedSet<NSString *> *frequency = [NSCountedSet set];
    for (ApolloUITemplate *template in templates) {
        NSMutableSet<NSString *> *words = [NSMutableSet set];
        for (NSUInteger i = 0; i < template->_literals.count; i++) {
            NSString *literal = template->_literals[i];
            NSMutableArray<NSString *> *own = [ApolloWords(literal) mutableCopy];
            // A word that touches a placeholder may be part of a longer one ("{0}s").
            if (i > 0 && own.count && ApolloIsASCIILetter([literal characterAtIndex:0])
                && ![template->_names[i - 1] hasPrefix:@"#"]) [own removeObjectAtIndex:0];
            if (i + 1 < template->_literals.count && own.count
                && ApolloIsASCIILetter([literal characterAtIndex:literal.length - 1])) [own removeLastObject];
            [words addObjectsFromArray:own];
        }
        [wordsOf addObject:words.allObjects];
        for (NSString *word in words) [frequency addObject:word];
    }
    NSMutableDictionary<NSString *, NSMutableArray<ApolloUITemplate *> *> *index = [NSMutableDictionary dictionary];
    [templates enumerateObjectsUsingBlock:^(ApolloUITemplate *template, NSUInteger i, __unused BOOL *stop) {
        NSString *best = nil;
        for (NSString *word in wordsOf[i]) {
            if (!best) { best = word; continue; }
            NSUInteger a = [frequency countForObject:word], b = [frequency countForObject:best];
            if (a < b || (a == b && (word.length > best.length || (word.length == best.length && [word compare:best] == NSOrderedAscending)))) best = word;
        }
        if (!best) return;
        if (!index[best]) index[best] = [NSMutableArray array];
        [index[best] addObject:template];
    }];
    for (NSMutableArray *bucket in index.allValues) {
        [bucket sortUsingComparator:^NSComparisonResult(ApolloUITemplate *a, ApolloUITemplate *b) {
            return a->_weight == b->_weight ? NSOrderedSame : (a->_weight > b->_weight ? NSOrderedAscending : NSOrderedDescending);
        }];
    }
    return index;
}

#pragma mark Matching

- (NSString *)exactTranslation:(NSString *)text {
    NSString *found = _exact[text];
    if (found) return found;
    if (ApolloIsShouting(text)) {
        NSString *key = _shoutedKeys[text];
        if (key) return [_exact[key] uppercaseStringWithLocale:_locale];
    }
    NSString *key = _titledKeys[text];
    if (!key) return nil;
    // Known only in capitals, shown without them: "APOLLO REBORN" for "Apollo Reborn".
    NSString *translation = _exact[key];
    BOOL capitals = ApolloIsShouting(key) && [translation isEqualToString:[translation uppercaseStringWithLocale:_locale]];
    return capitals ? [translation capitalizedStringWithLocale:_locale] : translation;
}

- (NSArray<NSValue *> *)capturesOfTemplate:(ApolloUITemplate *)template inText:(NSString *)text {
    NSArray<NSString *> *literals = template->_literals;
    NSString *first = literals.firstObject, *last = literals.lastObject;
    // hasPrefix: and hasSuffix: say NO to an empty string.
    if (text.length < first.length + last.length || (first.length && ![text hasPrefix:first])
        || (last.length && ![text hasSuffix:last])) return nil;
    NSUInteger cursor = first.length, end = text.length - last.length;
    NSMutableArray<NSValue *> *captures = [NSMutableArray arrayWithCapacity:template->_names.count];
    for (NSUInteger i = 0; i < template->_names.count; i++) {
        NSUInteger stop = end;
        NSString *next = literals[i + 1];
        if (i + 1 < template->_names.count) {
            if (next.length == 0 || cursor >= end) return nil;
            NSRange found = [text rangeOfString:next options:NSLiteralSearch range:NSMakeRange(cursor, end - cursor)];
            if (found.location == NSNotFound) return nil;
            stop = found.location;
        }
        if (stop <= cursor) return nil;
        NSRange range = NSMakeRange(cursor, stop - cursor);
        NSString *value = [text substringWithRange:range];
        if ([template->_names[i] hasPrefix:@"#"]) {
            if (!ApolloLooksLikeNumber(value)) return nil;
        } else if (template->_onlyNames && !ApolloLooksLikeName(value)) {
            return nil;
        } else if (value.length > kApolloCaptureMaxLength || [value rangeOfString:@"\n"].location != NSNotFound) {
            return nil;
        }
        [captures addObject:[NSValue valueWithRange:range]];
        cursor = stop + next.length;
    }
    return captures;
}

- (NSArray<ApolloUIPiece *> *)templatePiecesForText:(NSString *)text {
    if (_templatesByWord.count == 0) return nil;
    ApolloUITemplate *best = nil;
    NSArray<NSValue *> *bestCaptures = nil;
    NSMutableSet<NSString *> *tried = [NSMutableSet set];
    for (NSString *word in ApolloWords(text)) {
        if ([tried containsObject:word]) continue;
        [tried addObject:word];
        for (ApolloUITemplate *template in _templatesByWord[word]) {
            if (best && template->_weight <= best->_weight) break;
            NSArray<NSValue *> *captures = [self capturesOfTemplate:template inText:text];
            if (!captures) continue;
            best = template;
            bestCaptures = captures;
            break;
        }
    }
    if (!best) return nil;

    NSString *format = best->_translation;
    if ([best->_translation isKindOfClass:NSDictionary.class]) {
        NSDictionary<NSString *, NSString *> *forms = best->_translation;
        NSString *category = @"other";
        for (NSUInteger i = 0; i < best->_names.count; i++) {
            if (![best->_names[i] hasPrefix:@"#"]) continue;
            category = ApolloPluralCategory(_language, [text substringWithRange:bestCaptures[i].rangeValue]);
            break;
        }
        format = forms[category] ?: forms[@"other"] ?: forms[@"many"] ?: forms.allValues.firstObject;
    }
    NSMutableArray<NSString *> *literals = [NSMutableArray array], *names = [NSMutableArray array];
    ApolloSplitAtPlaceholders(format, literals, names);
    NSUInteger anchor = 0; // the app's own words take the styling of the original's
    NSRange firstCapture = bestCaptures.firstObject.rangeValue;
    if (firstCapture.location == 0) anchor = MIN(NSMaxRange(firstCapture), text.length - 1);
    NSMutableArray<ApolloUIPiece *> *pieces = [NSMutableArray array];
    for (NSUInteger i = 0; i < literals.count; i++) {
        if (literals[i].length) [pieces addObject:ApolloMakePiece(literals[i], NSMakeRange(anchor, 1), NO)];
        if (i >= names.count) break;
        NSUInteger index = [best->_names indexOfObject:names[i]];
        if (index == NSNotFound) return nil;
        NSRange range = bestCaptures[index].rangeValue;
        NSString *value = [text substringWithRange:range];
        // "Sort by {0}" with Hot: the value is one of the app's own words too.
        NSString *known = [names[i] hasPrefix:@"#"] ? nil : [self exactTranslation:value];
        ApolloUIPiece *piece = ApolloMakePiece(known ?: value, range, known == nil);
        piece->_placed = YES;
        [pieces addObject:piece];
    }
    return pieces;
}

static NSArray<ApolloUIPiece *> *ApolloShiftPieces(NSArray<ApolloUIPiece *> *pieces, NSUInteger offset) {
    for (ApolloUIPiece *piece in pieces) piece->_source.location += offset;
    return pieces;
}

// Spaces, pictures and a menu's arrow around a phrase.
static NSCharacterSet *ApolloEdgeCharacters(void) {
    static NSCharacterSet *edges;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSMutableCharacterSet *set = [NSCharacterSet.whitespaceAndNewlineCharacterSet mutableCopy];
        [set addCharactersInString:@"\uFFFC\u25BE"];
        edges = [set copy];
    });
    return edges;
}

// One phrase: the whole text, with its edges and a closing "…" or ":" put back.
- (NSArray<ApolloUIPiece *> *)phrasePiecesForText:(NSString *)text {
    NSString *exact = [self exactTranslation:text];
    if (exact) return @[ ApolloMakePiece(exact, NSMakeRange(0, text.length), NO) ];

    NSCharacterSet *edges = ApolloEdgeCharacters();
    NSUInteger start = 0, end = text.length;
    while (start < end && [edges characterIsMember:[text characterAtIndex:start]]) start++;
    while (end > start && [edges characterIsMember:[text characterAtIndex:end - 1]]) end--;
    if (end == start) return nil;
    if (start > 0 || end < text.length) {
        NSArray *inner = [self phrasePiecesForText:[text substringWithRange:NSMakeRange(start, end - start)]];
        if (!inner) return nil;
        NSMutableArray *pieces = [NSMutableArray array];
        if (start) [pieces addObject:ApolloMakePiece([text substringToIndex:start], NSMakeRange(0, start), YES)];
        [pieces addObjectsFromArray:ApolloShiftPieces(inner, start)];
        if (end < text.length) [pieces addObject:ApolloMakePiece([text substringFromIndex:end], NSMakeRange(end, text.length - end), YES)];
        return pieces;
    }

    NSArray *pieces = [self templatePiecesForText:text];
    if (pieces) return pieces;

    unichar last = [text characterAtIndex:text.length - 1];
    if (text.length > 2 && (last == 0x2026 || last == ':' || last == 0x203A)) {
        NSUInteger core = text.length - 1;
        NSString *found = [self exactTranslation:[text substringToIndex:core]];
        if (found) return @[ ApolloMakePiece(found, NSMakeRange(0, core), NO), ApolloMakePiece([text substringFromIndex:core], NSMakeRange(core, 1), YES) ];
    }
    return nil;
}

// "General → Posts" or "12 comments · 3h": parts of which at least one is known.
- (NSArray<ApolloUIPiece *> *)listPiecesForText:(NSString *)text {
    for (NSString *separator in @[ @" → ", @" › ", @" · ", @" • ", @" | " ]) {
        if ([text rangeOfString:separator].location == NSNotFound) continue;
        NSMutableArray *pieces = [NSMutableArray array];
        NSUInteger cursor = 0;
        BOOL known = NO;
        NSArray<NSString *> *parts = [text componentsSeparatedByString:separator];
        for (NSUInteger i = 0; i < parts.count; i++) {
            NSArray *inner = parts[i].length ? [self piecesForText:parts[i]] : nil;
            known = known || inner != nil;
            if (inner) [pieces addObjectsFromArray:ApolloShiftPieces(inner, cursor)];
            else if (parts[i].length) [pieces addObject:ApolloMakePiece(parts[i], NSMakeRange(cursor, parts[i].length), YES)];
            cursor += parts[i].length;
            if (i + 1 < parts.count) {
                [pieces addObject:ApolloMakePiece(separator, NSMakeRange(cursor, separator.length), YES)];
                cursor += separator.length;
            }
        }
        return known ? pieces : nil;
    }
    return nil;
}

// Footers and alerts glue sentences and paragraphs together. Every one of them
// has to be known, so the result is never half translated.
- (NSArray<ApolloUIPiece *> *)paragraphPiecesForText:(NSString *)text {
    if ([text rangeOfString:@"\n"].location == NSNotFound) return nil;
    NSMutableArray *pieces = [NSMutableArray array];
    NSUInteger cursor = 0;
    BOOL known = NO;
    NSArray<NSString *> *lines = [text componentsSeparatedByString:@"\n"];
    for (NSUInteger i = 0; i < lines.count; i++) {
        NSString *line = lines[i];
        if (line.length) {
            NSArray *inner = [self phrasePiecesForText:line] ?: [self sentencePiecesForText:line] ?: [self listPiecesForText:line];
            if (inner) {
                known = YES;
                [pieces addObjectsFromArray:ApolloShiftPieces(inner, cursor)];
            } else if (ApolloHasASCIILetter(line)) {
                return nil;
            } else {
                [pieces addObject:ApolloMakePiece(line, NSMakeRange(cursor, line.length), YES)];
            }
        }
        cursor += line.length;
        if (i + 1 < lines.count) [pieces addObject:ApolloMakePiece(@"\n", NSMakeRange(cursor++, 1), YES)];
    }
    return known ? pieces : nil;
}

- (NSArray<ApolloUIPiece *> *)sentencePiecesForText:(NSString *)text {
    if (text.length < 24) return nil;
    NSMutableArray<NSNumber *> *starts = [NSMutableArray arrayWithObject:@0];
    for (NSUInteger i = 1; i + 1 < text.length; i++) {
        unichar c = [text characterAtIndex:i - 1];
        if ([text characterAtIndex:i] == ' ' && (c == '.' || c == '!' || c == '?' || c == ')' || c == 0x201D || c == 0x2026)) [starts addObject:@(i + 1)];
    }
    if (starts.count < 2 || starts.count > 16) return nil;
    [starts addObject:@(text.length + 1)];
    NSMutableArray *pieces = [NSMutableArray array];
    NSUInteger from = 0;
    while (from + 1 < starts.count) {
        NSArray *found = nil;
        NSUInteger begin = starts[from].unsignedIntegerValue, to = starts.count - 1;
        for (; to > from; to--) {
            NSUInteger end = starts[to].unsignedIntegerValue - 1;
            if (end <= begin || (from == 0 && to == starts.count - 1)) continue;
            found = [self phrasePiecesForText:[text substringWithRange:NSMakeRange(begin, end - begin)]];
            if (found) break;
        }
        if (!found) return nil;
        if (begin > 0) [pieces addObject:ApolloMakePiece(@" ", NSMakeRange(begin - 1, 1), YES)];
        [pieces addObjectsFromArray:ApolloShiftPieces(found, begin)];
        from = to;
    }
    return pieces;
}

- (NSArray<ApolloUIPiece *> *)piecesForText:(NSString *)text {
    return [self phrasePiecesForText:text]
        ?: [self paragraphPiecesForText:text]
        ?: [self listPiecesForText:text]
        ?: [self sentencePiecesForText:text];
}

- (BOOL)isWorthMatching:(NSString *)text {
    return text.length > 1 && text.length <= kApolloUITextMaxLength && ApolloHasASCIILetter(text);
}

- (NSString *)translationForText:(NSString *)text {
    if (![self isWorthMatching:text]) return nil;
    id cached = [_results objectForKey:text];
    if (cached) return cached == NSNull.null ? nil : cached;
    NSArray<ApolloUIPiece *> *pieces = [self piecesForText:text];
    NSString *result = pieces ? ApolloJoinPieces(pieces) : nil;
    if ([result isEqualToString:text]) result = nil;
    [_results setObject:result ?: NSNull.null forKey:[text copy]];
    return result;
}

#pragma mark Spoken text

// "Photo, Link, Bold" after "Toolbar preview: ". nil unless every one of them is the app's.
- (NSString *)spokenNames:(NSString *)text {
    NSMutableArray<NSString *> *names = [NSMutableArray array];
    for (NSString *name in [text componentsSeparatedByString:@", "]) {
        NSString *known = [self exactTranslation:name] ?: [_final member:name];
        if (!known) return nil;
        [names addObject:known];
    }
    return [names componentsJoinedByString:@", "];
}

// "a, b, c" with every part translated that can be. nil when the first part isn't the app's.
- (NSString *)spokenList:(NSString *)text separator:(NSString *)separator until:(BOOL (^)(NSString *part))isLast {
    NSMutableArray<NSString *> *parts = [[text componentsSeparatedByString:separator] mutableCopy];
    for (NSUInteger i = 0; i < parts.count; i++) {
        NSString *part = parts[i], *translated = [self translationForText:part];
        if (!translated && i > 0) {
            // Some are added with their comma: ", collapsed".
            translated = [self translationForText:[separator stringByAppendingString:part]];
            translated = [translated stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@" ,、，"]];
        }
        if (!translated && i > 0 && [separator isEqualToString:@": "]) translated = [self spokenNames:part];
        if (!translated && isLast) break; // someone's own words from here on
        if (!translated && i == 0) return nil;
        if (translated) parts[i] = translated;
        if (isLast && isLast(part)) break;
    }
    return [parts componentsJoinedByString:separator];
}

// "<title>, Flair: x.Image post.r/pics,103 points, 40 comments, posted 1 hour ago, upvoted"
- (NSString *)spokenPost:(NSString *)text {
    NSRange posted = [text rangeOfString:@", posted " options:NSBackwardsSearch];
    if (posted.location == NSNotFound || [text rangeOfString:@" ago" options:0 range:NSMakeRange(posted.location, text.length - posted.location)].location == NSNotFound) return nil;
    NSRange dot = [text rangeOfString:@"." options:NSBackwardsSearch range:NSMakeRange(0, posted.location)];
    if (dot.location == NSNotFound) return nil;
    NSMutableArray<NSString *> *facts = [NSMutableArray array];
    for (NSString *part in [[text substringFromIndex:dot.location + 1] componentsSeparatedByString:@","]) {
        NSString *fact = [part stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        if (fact.length) [facts addObject:[self translationForText:fact] ?: fact];
    }

    // Between the title's full stop and this one: "Spoiler Crosspost Image post."
    NSRange before = [text rangeOfString:@"." options:NSBackwardsSearch range:NSMakeRange(0, dot.location)];
    NSUInteger start = before.location == NSNotFound ? 0 : before.location + 1;
    NSString *kind = [text substringWithRange:NSMakeRange(start, dot.location + 1 - start)];
    NSMutableArray<NSString *> *kinds = [NSMutableArray array];
    for (NSString *flag in @[ @"Not safe for work and spoiler", @"Not safe for work", @"Spoiler", @"Crosspost" ]) {
        if (![kind hasPrefix:[flag stringByAppendingString:@" "]]) continue;
        [kinds addObject:[self translationForText:flag] ?: flag];
        kind = [kind substringFromIndex:flag.length + 1];
    }
    NSString *translated = [self translationForText:kind];
    NSString *title = [text substringToIndex:translated ? start : dot.location + 1];
    if (translated) title = [NSString stringWithFormat:@"%@ %@", title, [[kinds arrayByAddingObject:translated] componentsJoinedByString:@", "]];
    return [NSString stringWithFormat:@"%@ %@", title, [facts componentsJoinedByString:@", "]];
}

- (NSString *)spokenTranslationForText:(NSString *)text {
    if (text.length < 2) return nil;
    // "Comment by someone, Top level comment, 40 points, commented 50m ago, <what they wrote>"
    if ([text hasPrefix:@"Comment by "]) {
        return [self spokenList:text separator:@", " until:^BOOL(NSString *part) { return [part hasPrefix:@"commented "]; }];
    }
    NSString *whole = [self translationForText:text] ?: [self spokenPost:text];
    if (whole) return whole;
    for (NSString *separator in @[ @", ", @": " ]) {
        if ([text rangeOfString:separator].location == NSNotFound) continue;
        NSString *list = [self spokenList:text separator:separator until:nil];
        if (list) return list;
    }
    return nil;
}

// A picture or a link inside the text must end up in the translation: YES when each
// one is a piece of its own. Otherwise only the runs around it are matched.
static BOOL ApolloPiecesKeepPlaces(NSArray<ApolloUIPiece *> *pieces, NSAttributedString *text) {
    BOOL (^isPlaced)(NSRange) = ^BOOL(NSRange range) {
        for (ApolloUIPiece *piece in pieces) {
            if (piece->_placed && piece->_source.location <= range.location && NSMaxRange(piece->_source) >= NSMaxRange(range)) return YES;
        }
        return NO;
    };
    NSUInteger length = text.length;
    for (NSUInteger i = 0; i < length; i++) {
        if ([text.string characterAtIndex:i] == 0xFFFC && !isPlaced(NSMakeRange(i, 1))) return NO;
    }
    __block BOOL kept = YES;
    [text enumerateAttribute:@"NSLink" inRange:NSMakeRange(0, length) options:0 usingBlock:^(id link, NSRange range, BOOL *stop) {
        if (!link || range.length == length || isPlaced(range)) return;
        kept = NO;
        *stop = YES;
    }];
    return kept;
}

- (NSAttributedString *)translationForAttributedText:(NSAttributedString *)text {
    NSString *plain = text.string;
    if (![self isWorthMatching:plain]) return nil;
    NSRange run = NSMakeRange(0, 0);
    NSDictionary *attributes = [text attributesAtIndex:0 longestEffectiveRange:&run inRange:NSMakeRange(0, text.length)];
    if (run.length == text.length) {
        NSString *translated = [self translationForText:plain];
        return translated ? [[NSAttributedString alloc] initWithString:translated attributes:attributes] : nil;
    }
    NSArray<ApolloUIPiece *> *pieces = [self translationForText:plain] ? [self piecesForText:plain] : nil;
    if (pieces && ApolloPiecesKeepPlaces(pieces, text)) {
        NSMutableAttributedString *result = [NSMutableAttributedString new];
        for (ApolloUIPiece *piece in pieces) {
            if (piece->_captured && NSMaxRange(piece->_source) <= text.length) {
                [result appendAttributedString:[text attributedSubstringFromRange:piece->_source]];
                continue;
            }
            NSDictionary *style = [text attributesAtIndex:MIN(piece->_source.location, text.length - 1) effectiveRange:NULL];
            [result appendAttributedString:[[NSAttributedString alloc] initWithString:piece->_text attributes:style]];
        }
        return result;
    }
    NSMutableAttributedString *result = [NSMutableAttributedString new];
    __block BOOL changed = NO;
    [text enumerateAttributesInRange:NSMakeRange(0, text.length) options:0
                          usingBlock:^(NSDictionary *style, NSRange range, __unused BOOL *stop) {
        NSString *translated = [self translationForText:[plain substringWithRange:range]];
        changed = changed || translated != nil;
        [result appendAttributedString:translated ? [[NSAttributedString alloc] initWithString:translated attributes:style]
                                                  : [text attributedSubstringFromRange:range]];
    }];
    return changed ? result : nil;
}

@end
