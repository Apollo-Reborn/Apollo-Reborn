#import "ApolloComposerTranslateText.h"

#import <NaturalLanguage/NaturalLanguage.h>

NSString *const ApolloComposerTranslationErrorDomain = @"ApolloComposerTranslation";

// How a placeholder sits in the engine text, and so what whitespace around it
// belongs to us rather than to the translation.
typedef NS_ENUM(NSInteger, ApolloComposerPlaceholderKind) {
    // A span with words on both sides of it: a link, a name, code. Put back as is.
    ApolloComposerPlaceholderStandalone = 0,
    // A marker that opens something (a list or quote prefix, ">!", an opening
    // "**"). Sent as "PLACEHOLDER " so it stays its own word; the space after
    // it is ours and goes on restore.
    ApolloComposerPlaceholderOpens,
    // A marker that closes something ("!<", a closing "**", a link's "(url)"
    // after its "]"). Sent as " PLACEHOLDER"; the space before it is ours.
    ApolloComposerPlaceholderCloses,
};

@interface ApolloComposerTranslationPayload ()
@property (nonatomic, copy, readwrite) NSString *originalText;
@property (nonatomic, copy, readwrite) NSString *engineText;
@property (nonatomic, copy, readwrite) NSDictionary<NSString *, NSString *> *placeholders;
@property (nonatomic, readwrite) BOOL hasTranslatableText;
@property (nonatomic, copy) NSDictionary<NSString *, NSNumber *> *kinds;
@property (nonatomic, copy) NSString *leadingWhitespace;
@property (nonatomic, copy) NSString *trailingWhitespace;
@end

@implementation ApolloComposerTranslationPayload
@end

#pragma mark - Placeholders

// Same shape as ApolloTranslation.xm's link and name placeholders. The trailing
// "TOKEN" keeps 1 from being a prefix of 11.
static NSString *const kApolloComposerPlaceholderPrefix = @"APOLLOTRANSLATIONKEEP";

static NSString *ApolloComposerPlaceholder(NSUInteger index) {
    return [NSString stringWithFormat:@"%@%luTOKEN", kApolloComposerPlaceholderPrefix, (unsigned long)index];
}

static NSRegularExpression *ApolloComposerRegex(NSString *pattern, NSRegularExpressionOptions options) {
    NSError *error = nil;
    NSRegularExpression *regex = [NSRegularExpression regularExpressionWithPattern:pattern options:options error:&error];
    NSCAssert(regex, @"bad pattern %@: %@", pattern, error);
    return regex;
}

@interface ApolloComposerClaim : NSObject
@property (nonatomic) NSRange range;
@property (nonatomic) ApolloComposerPlaceholderKind kind;
@end

@implementation ApolloComposerClaim
@end

static BOOL ApolloComposerRangeIsFree(NSArray<ApolloComposerClaim *> *claims, NSRange range) {
    for (ApolloComposerClaim *claim in claims) {
        if (NSIntersectionRange(claim.range, range).length > 0) return NO;
        // Two zero-gap claims are fine; a claim strictly inside another is not.
        if (range.length == 0 && NSLocationInRange(range.location, claim.range)) return NO;
    }
    return YES;
}

static void ApolloComposerClaimRange(NSMutableArray<ApolloComposerClaim *> *claims, NSRange range,
                                     ApolloComposerPlaceholderKind kind) {
    if (range.location == NSNotFound || range.length == 0) return;
    if (!ApolloComposerRangeIsFree(claims, range)) return;
    ApolloComposerClaim *claim = [ApolloComposerClaim new];
    claim.range = range;
    claim.kind = kind;
    [claims addObject:claim];
}

// Each match's capture group `group` (0 = the whole match) becomes a span.
static void ApolloComposerClaimMatches(NSMutableArray<ApolloComposerClaim *> *claims, NSString *text,
                                       NSRegularExpression *regex, NSUInteger group,
                                       ApolloComposerPlaceholderKind kind) {
    for (NSTextCheckingResult *match in [regex matchesInString:text options:0 range:NSMakeRange(0, text.length)]) {
        if (group >= match.numberOfRanges) continue;
        ApolloComposerClaimRange(claims, [match rangeAtIndex:group], kind);
    }
}

// A bare URL ends before the sentence punctuation that follows it.
static NSRange ApolloComposerTrimURLPunctuation(NSString *text, NSRange range) {
    static NSCharacterSet *trailing;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ trailing = [NSCharacterSet characterSetWithCharactersInString:@".,!?;:"]; });
    while (range.length > 0 && [trailing characterIsMember:[text characterAtIndex:NSMaxRange(range) - 1]]) range.length--;
    return range;
}

// The spans of `text` that must reach the reader unchanged, by priority: a span
// already claimed keeps later patterns out of it (a URL inside code stays code).
static NSArray<ApolloComposerClaim *> *ApolloComposerFindClaims(NSString *text) {
    static NSRegularExpression *fencedCode, *indentedCode, *inlineCode, *image, *linkTarget, *bareURL,
                               *mention, *entity, *rule, *linePrefix, *spoilerOpen, *spoilerClose,
                               *strong, *emphasis;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        // ``` or ~~~ through its closing fence (an empty block, then the nearest
        // close), or to the end when it never closes. The line break after the
        // close stays outside, with the text.
        fencedCode = ApolloComposerRegex(@"^[ \\t]*(```|~~~)[^\\n]*(?:\\n[ \\t]*\\1[ \\t]*$|\\n.*?\\n[ \\t]*\\1[ \\t]*$|\\z|\\n.*\\z)",
                                         NSRegularExpressionAnchorsMatchLines | NSRegularExpressionDotMatchesLineSeparators);
        // Four spaces or a tab at the start of the text or after a blank line (an
        // indented code block can't interrupt a paragraph), through every line
        // that stays indented.
        indentedCode = ApolloComposerRegex(@"(?:\\A|(?<=\\n[ \\t]{0,8}\\n))(?: {4}|\\t)[^\\n]*(?:\\n(?: {4}|\\t)[^\\n]*)*", 0);
        inlineCode = ApolloComposerRegex(@"(`+)[^`\\n]+?\\1", 0);
        // Images, GIFs and emotes: ![gif](giphy|id), ![img](emote|t5_x|1), ![](url).
        image = ApolloComposerRegex(@"!\\[[^\\]\\n]*\\]\\([^)\\n]*\\)", 0);
        // [words](target "title"): the words are translated, the target is kept.
        linkTarget = ApolloComposerRegex(@"\\[[^\\]\\n]+\\](\\([^)\\s]+(?:\\s+\"[^\"\\n]*\")?\\))", 0);
        // A bare link, with any (balanced) parentheses in it: Wikipedia's Foo_(bar).
        bareURL = ApolloComposerRegex(@"(?i)\\b(?:https?://|www\\.)(?:[^\\s<>()\\[\\]{}\"']|\\([^\\s()<>]*\\))+", 0);
        // u/name, /u/name, r/sub, /r/sub; not inside a word or a path.
        mention = ApolloComposerRegex(@"(?<![\\w/])/?[uUrR]/[A-Za-z0-9_-]+", 0);
        entity = ApolloComposerRegex(@"&(?:#[0-9]+|#[xX][0-9a-fA-F]+|[A-Za-z]{2,8});", 0);
        // A horizontal rule line: ---, ***, ___ (spaces allowed between).
        rule = ApolloComposerRegex(@"^[ \\t]*([-*_])(?:[ \\t]*\\1){2,}[ \\t]*$", NSRegularExpressionAnchorsMatchLines);
        // Quote markers (not a spoiler's >!), headings and list markers that open a line.
        linePrefix = ApolloComposerRegex(@"^[ \\t]*(?:>(?!!)[ \\t]?|#{1,6}[ \\t]+|(?:[-*+]|\\d{1,9}[.)])[ \\t]+)+",
                                         NSRegularExpressionAnchorsMatchLines);
        spoilerOpen = ApolloComposerRegex(@">!", 0);
        spoilerClose = ApolloComposerRegex(@"!<", 0);
        // **strong**, __strong__, ~~struck~~ (markers only; the words inside translate).
        strong = ApolloComposerRegex(@"(?<![*_~\\w\\\\])(\\*\\*|__|~~)(?=[^\\s*_~])[^\\n]*?(?<=[^\\s*_~\\\\])(\\1)(?![*_~\\w])", 0);
        // *emphasis*, _emphasis_.
        emphasis = ApolloComposerRegex(@"(?<![*_\\w\\\\])([*_])(?=[^\\s*_])[^\\n*_]*?(?<=[^\\s*_\\\\])(\\1)(?![*_\\w])", 0);
    });

    NSMutableArray<ApolloComposerClaim *> *claims = [NSMutableArray array];
    ApolloComposerClaimMatches(claims, text, fencedCode, 0, ApolloComposerPlaceholderStandalone);
    ApolloComposerClaimMatches(claims, text, indentedCode, 0, ApolloComposerPlaceholderStandalone);
    ApolloComposerClaimMatches(claims, text, inlineCode, 0, ApolloComposerPlaceholderStandalone);
    ApolloComposerClaimMatches(claims, text, image, 0, ApolloComposerPlaceholderStandalone);
    ApolloComposerClaimMatches(claims, text, linkTarget, 1, ApolloComposerPlaceholderCloses);
    for (NSTextCheckingResult *match in [bareURL matchesInString:text options:0 range:NSMakeRange(0, text.length)]) {
        ApolloComposerClaimRange(claims, ApolloComposerTrimURLPunctuation(text, match.range), ApolloComposerPlaceholderStandalone);
    }
    ApolloComposerClaimMatches(claims, text, mention, 0, ApolloComposerPlaceholderStandalone);
    ApolloComposerClaimMatches(claims, text, entity, 0, ApolloComposerPlaceholderStandalone);
    ApolloComposerClaimMatches(claims, text, rule, 0, ApolloComposerPlaceholderStandalone);
    ApolloComposerClaimMatches(claims, text, linePrefix, 0, ApolloComposerPlaceholderOpens);
    ApolloComposerClaimMatches(claims, text, spoilerOpen, 0, ApolloComposerPlaceholderOpens);
    ApolloComposerClaimMatches(claims, text, spoilerClose, 0, ApolloComposerPlaceholderCloses);
    for (NSRegularExpression *pair in @[ strong, emphasis ]) {
        for (NSTextCheckingResult *match in [pair matchesInString:text options:0 range:NSMakeRange(0, text.length)]) {
            NSRange open = [match rangeAtIndex:1];
            NSRange close = [match rangeAtIndex:2];
            // Both markers or neither: a lone one would come back unbalanced.
            if (!ApolloComposerRangeIsFree(claims, open) || !ApolloComposerRangeIsFree(claims, close)) continue;
            ApolloComposerClaimRange(claims, open, ApolloComposerPlaceholderOpens);
            ApolloComposerClaimRange(claims, close, ApolloComposerPlaceholderCloses);
        }
    }
    [claims sortUsingComparator:^NSComparisonResult(ApolloComposerClaim *a, ApolloComposerClaim *b) {
        if (a.range.location < b.range.location) return NSOrderedAscending;
        if (a.range.location > b.range.location) return NSOrderedDescending;
        return NSOrderedSame;
    }];
    return claims;
}

static BOOL ApolloComposerHasLetters(NSString *text) {
    return [text rangeOfCharacterFromSet:NSCharacterSet.letterCharacterSet].location != NSNotFound;
}

static NSString *ApolloComposerRemovingPlaceholders(NSString *text, NSDictionary<NSString *, NSString *> *placeholders) {
    NSMutableString *bare = [text mutableCopy];
    for (NSString *placeholder in placeholders) {
        [bare replaceOccurrencesOfString:placeholder withString:@" " options:0 range:NSMakeRange(0, bare.length)];
    }
    return bare;
}

ApolloComposerTranslationPayload *ApolloComposerTranslationPrepare(NSString *text) {
    ApolloComposerTranslationPayload *payload = [ApolloComposerTranslationPayload new];
    NSString *original = [text isKindOfClass:[NSString class]] ? text : @"";
    payload.originalText = original;

    // Blank lines before the first line and all whitespace after the last stay
    // out of the request. So does the first line's indentation, unless it is
    // four columns or more: that makes the line a code block, which keeps it.
    NSCharacterSet *whitespace = NSCharacterSet.whitespaceAndNewlineCharacterSet;
    NSUInteger start = 0;
    NSUInteger lineStart = 0;
    while (start < original.length && [whitespace characterIsMember:[original characterAtIndex:start]]) {
        if ([NSCharacterSet.newlineCharacterSet characterIsMember:[original characterAtIndex:start]]) lineStart = start + 1;
        start++;
    }
    if (start == original.length) lineStart = original.length;
    NSUInteger indentColumns = 0;
    for (NSUInteger i = lineStart; i < start; i++) indentColumns += [original characterAtIndex:i] == '\t' ? 4 : 1;
    if (indentColumns < 4) lineStart = start;
    NSUInteger end = original.length;
    while (end > lineStart && [whitespace characterIsMember:[original characterAtIndex:end - 1]]) end--;
    payload.leadingWhitespace = [original substringToIndex:lineStart];
    payload.trailingWhitespace = [original substringFromIndex:end];
    NSString *core = [original substringWithRange:NSMakeRange(lineStart, end - lineStart)];

    NSArray<ApolloComposerClaim *> *claims = ApolloComposerFindClaims(core);
    NSMutableString *engineText = [core mutableCopy];
    NSMutableDictionary<NSString *, NSString *> *placeholders = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSString *, NSNumber *> *kinds = [NSMutableDictionary dictionary];
    // Numbered in reading order, replaced back to front so ranges stay valid.
    for (NSInteger i = (NSInteger)claims.count - 1; i >= 0; i--) {
        ApolloComposerClaim *claim = claims[(NSUInteger)i];
        NSString *placeholder = ApolloComposerPlaceholder((NSUInteger)i);
        placeholders[placeholder] = [core substringWithRange:claim.range];
        kinds[placeholder] = @(claim.kind);
        NSString *replacement = placeholder;
        if (claim.kind == ApolloComposerPlaceholderOpens) replacement = [placeholder stringByAppendingString:@" "];
        if (claim.kind == ApolloComposerPlaceholderCloses) replacement = [@" " stringByAppendingString:placeholder];
        [engineText replaceCharactersInRange:claim.range withString:replacement];
    }
    payload.engineText = engineText;
    payload.placeholders = placeholders;
    payload.kinds = kinds;
    payload.hasTranslatableText = ApolloComposerHasLetters(ApolloComposerRemovingPlaceholders(engineText, placeholders));
    return payload;
}

static NSError *ApolloComposerError(ApolloComposerTranslationError code, NSString *message) {
    return [NSError errorWithDomain:ApolloComposerTranslationErrorDomain code:code
                           userInfo:@{NSLocalizedDescriptionKey: message}];
}

static BOOL ApolloComposerIsSpaceOrTab(unichar c) {
    return c == ' ' || c == '\t' || c == 0x00A0 || c == 0x202F || c == 0x3000;
}

NSString *ApolloComposerTranslationFinish(ApolloComposerTranslationPayload *payload, NSString *engineOutput, NSError **error) {
    NSString *output = [engineOutput isKindOfClass:[NSString class]] ? engineOutput : @"";
    NSString *trimmed = [output stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (trimmed.length == 0) {
        if (error) *error = ApolloComposerError(ApolloComposerTranslationErrorEmpty, @"The translation came back empty");
        return nil;
    }

    // The loop below finds each placeholder exactly once, so any more than that
    // is one the engine made up, which would be posted as it is.
    NSUInteger mentions = [[trimmed lowercaseString] componentsSeparatedByString:
                        kApolloComposerPlaceholderPrefix.lowercaseString].count - 1;
    if (mentions > payload.placeholders.count) {
        if (error) *error = ApolloComposerError(ApolloComposerTranslationErrorLostPlaceholder, @"The translation repeated a link or some formatting");
        return nil;
    }

    NSMutableString *restored = [trimmed mutableCopy];
    // Highest number first, so a later placeholder's text can't contain an
    // earlier one's (they never do, but the order costs nothing).
    NSArray<NSString *> *ordered = [payload.placeholders.allKeys sortedArrayUsingComparator:^NSComparisonResult(NSString *a, NSString *b) {
        return [b compare:a options:NSNumericSearch];
    }];
    for (NSString *placeholder in ordered) {
        NSRange found = [restored rangeOfString:placeholder options:NSCaseInsensitiveSearch];
        if (found.location == NSNotFound) {
            if (error) *error = ApolloComposerError(ApolloComposerTranslationErrorLostPlaceholder, @"The translation lost a link or some formatting");
            return nil;
        }
        NSRange again = [restored rangeOfString:placeholder options:NSCaseInsensitiveSearch
                                          range:NSMakeRange(NSMaxRange(found), restored.length - NSMaxRange(found))];
        if (again.location != NSNotFound) {
            if (error) *error = ApolloComposerError(ApolloComposerTranslationErrorLostPlaceholder, @"The translation repeated a link or some formatting");
            return nil;
        }
        ApolloComposerPlaceholderKind kind = (ApolloComposerPlaceholderKind)payload.kinds[placeholder].integerValue;
        NSRange replace = found;
        if (kind == ApolloComposerPlaceholderOpens) {
            while (NSMaxRange(replace) < restored.length &&
                   ApolloComposerIsSpaceOrTab([restored characterAtIndex:NSMaxRange(replace)])) replace.length++;
        } else if (kind == ApolloComposerPlaceholderCloses) {
            while (replace.location > 0 && ApolloComposerIsSpaceOrTab([restored characterAtIndex:replace.location - 1])) {
                replace.location--;
                replace.length++;
            }
        }
        [restored replaceCharactersInRange:replace withString:payload.placeholders[placeholder]];
    }
    return [NSString stringWithFormat:@"%@%@%@", payload.leadingWhitespace ?: @"", restored, payload.trailingWhitespace ?: @""];
}

#pragma mark - Model output

static NSUInteger ApolloComposerLineCount(NSString *text) {
    return [text componentsSeparatedByString:@"\n"].count;
}

// `text` without `mark` at its start (or end). A mark the user's own text has
// there stays, unless the answer has a second one around it.
static NSString *ApolloComposerWithoutEdgeMark(NSString *text, NSString *source, NSString *mark, BOOL atEnd) {
    if (!(atEnd ? [text hasSuffix:mark] : [text hasPrefix:mark])) return text;
    NSString *rest = atEnd ? [text substringToIndex:text.length - mark.length] : [text substringFromIndex:mark.length];
    rest = [rest stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    BOOL usersOwn = atEnd ? [source hasSuffix:mark] && ![rest hasSuffix:mark]
                          : [source hasPrefix:mark] && ![rest hasPrefix:mark];
    return usersOwn ? text : rest;
}

NSString *ApolloComposerTranslationCleanModelOutput(NSString *output, NSString *engineText) {
    NSCharacterSet *whitespace = NSCharacterSet.whitespaceAndNewlineCharacterSet;
    NSString *source = [engineText ?: @"" stringByTrimmingCharactersInSet:whitespace];
    NSString *text = [output ?: @"" stringByTrimmingCharactersInSet:whitespace];

    // The prompt's own """ marks. The model usually hands them back, and not
    // always both, so each end goes on its own.
    text = ApolloComposerWithoutEdgeMark(text, source, @"\"\"\"", NO);
    text = ApolloComposerWithoutEdgeMark(text, source, @"\"\"\"", YES);
    // A code fence around the whole answer. Its first line can name a language.
    if ([text hasPrefix:@"```"] && ![source hasPrefix:@"```"]) {
        NSRange firstBreak = [text rangeOfString:@"\n"];
        if (firstBreak.location != NSNotFound) {
            text = [[text substringFromIndex:NSMaxRange(firstBreak)] stringByTrimmingCharactersInSet:whitespace];
        }
    }
    text = ApolloComposerWithoutEdgeMark(text, source, @"```", YES);
    // Quotes around the whole answer.
    NSArray<NSArray<NSString *> *> *quotes = @[ @[ @"\"", @"\"" ], @[ @"\u201C", @"\u201D" ], @[ @"\u201E", @"\u201C" ],
                                                @[ @"\u00AB", @"\u00BB" ], @[ @"\u300C", @"\u300D" ], @[ @"'", @"'" ] ];
    for (NSArray<NSString *> *pair in quotes) {
        NSString *open = pair[0], *close = pair[1];
        if (text.length > open.length + close.length && [text hasPrefix:open] && [text hasSuffix:close] &&
            ![source hasPrefix:open] && ![source hasSuffix:close]) {
            NSString *inner = [text substringWithRange:NSMakeRange(open.length, text.length - open.length - close.length)];
            // Only when that was one quotation, not two that happen to start and end it.
            if ([inner rangeOfString:close].location == NSNotFound) {
                text = [inner stringByTrimmingCharactersInSet:whitespace];
            }
            break;
        }
    }
    // A "Translation:" line the source didn't have.
    NSArray<NSString *> *lines = [text componentsSeparatedByString:@"\n"];
    NSString *firstLine = [lines.firstObject stringByTrimmingCharactersInSet:whitespace];
    NSString *sourceFirstLine = [[source componentsSeparatedByString:@"\n"].firstObject stringByTrimmingCharactersInSet:whitespace];
    if (lines.count > 1 && firstLine.length > 0 && firstLine.length <= 60 && [firstLine hasSuffix:@":"] &&
        ![sourceFirstLine hasSuffix:@":"] && ApolloComposerLineCount(source) < lines.count &&
        [firstLine rangeOfString:kApolloComposerPlaceholderPrefix options:NSCaseInsensitiveSearch].location == NSNotFound) {
        text = [[[lines subarrayWithRange:NSMakeRange(1, lines.count - 1)] componentsJoinedByString:@"\n"]
                   stringByTrimmingCharactersInSet:whitespace];
    }
    return text;
}

#pragma mark - Languages

NSString *ApolloComposerTranslationBaseLanguageCode(NSString *identifier) {
    if (![identifier isKindOfClass:[NSString class]]) return nil;
    NSString *code = [[identifier stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] lowercaseString];
    NSRange split = [code rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"-_"]];
    if (split.location != NSNotFound) code = [code substringToIndex:split.location];
    if (code.length < 2 || code.length > 3 || [code isEqualToString:@"und"]) return nil;
    if ([code rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"abcdefghijklmnopqrstuvwxyz"].invertedSet].location != NSNotFound) {
        return nil;
    }
    NSDictionary<NSString *, NSString *> *aliases = @{ @"iw": @"he", @"in": @"id", @"ji": @"yi", @"jw": @"jv",
                                                       @"nb": @"no", @"nn": @"no" };
    return aliases[code] ?: code;
}

NSString *ApolloComposerTranslationDetectLanguage(NSString *text, double minimumConfidence, double *confidence) {
    if (confidence) *confidence = 0.0;
    if (![text isKindOfClass:[NSString class]] || text.length == 0) return nil;
    ApolloComposerTranslationPayload *payload = ApolloComposerTranslationPrepare(text);
    NSString *bare = ApolloComposerRemovingPlaceholders(payload.engineText, payload.placeholders);
    NSUInteger letters = 0;
    for (NSUInteger i = 0; i < bare.length && letters < 3; i++) {
        if ([NSCharacterSet.letterCharacterSet characterIsMember:[bare characterAtIndex:i]]) letters++;
    }
    if (letters < 3) return nil;

    NLLanguageRecognizer *recognizer = [NLLanguageRecognizer new];
    [recognizer processString:bare];
    NSDictionary<NLLanguage, NSNumber *> *hypotheses = [recognizer languageHypothesesWithMaximum:1];
    NLLanguage best = hypotheses.allKeys.firstObject;
    double probability = best ? hypotheses[best].doubleValue : 0.0;
    if (!best || probability < minimumConfidence) return nil;
    if (confidence) *confidence = probability;
    return ApolloComposerTranslationBaseLanguageCode(best);
}
