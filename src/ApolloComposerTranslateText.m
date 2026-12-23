#import "ApolloComposerTranslateText.h"

#import <NaturalLanguage/NaturalLanguage.h>

NSString *const ApolloComposerTranslationErrorDomain = @"ApolloComposerTranslation";

// How much of one post or comment the thread language reads.
static const NSUInteger kApolloComposerThreadPieceLength = 200;

// How a placeholder sits in the engine text, and so what whitespace around it
// belongs to us rather than to the translation.
typedef NS_ENUM(NSInteger, ApolloComposerPlaceholderKind) {
    // A span with words on both sides of it: a link, a name, code. Put back as is.
    ApolloComposerPlaceholderStandalone = 0,
    // A marker that opens something (a list or quote prefix, an opening "**").
    // Sent as "PLACEHOLDER " so it stays its own word; the space after
    // it is ours and goes on restore.
    ApolloComposerPlaceholderOpens,
    // A marker that closes something (a closing "**", a link's "(url)" after
    // its "]"). Sent as " PLACEHOLDER"; the space before it is ours.
    ApolloComposerPlaceholderCloses,
};

@interface ApolloComposerTranslationPayload ()
@property (nonatomic, copy, readwrite) NSString *originalText;
@property (nonatomic, copy, readwrite) NSString *engineText;
@property (nonatomic, copy, readwrite) NSArray<NSString *> *engineTexts;
@property (nonatomic, copy, readwrite) NSDictionary<NSString *, NSString *> *placeholders;
@property (nonatomic, readwrite) BOOL hasTranslatableText;
@property (nonatomic, copy) NSDictionary<NSString *, NSNumber *> *kinds;
// Whether engineText itself has words, so whether it is one of engineTexts.
@property (nonatomic) BOOL hasOwnWords;
// @[opening placeholder, closing placeholder] of each bold, italic or struck span.
@property (nonatomic, copy) NSArray<NSArray<NSString *> *> *pairs;
// The placeholders that stand for a spoiler, in reading order, and what is in each.
@property (nonatomic, copy) NSArray<NSString *> *spoilers;
@property (nonatomic, copy) NSDictionary<NSString *, ApolloComposerTranslationPayload *> *spoilerWords;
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
@property (nonatomic) BOOL spoiler;
// An opening marker's closing one.
@property (nonatomic, weak) ApolloComposerClaim *closer;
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

static ApolloComposerClaim *ApolloComposerClaimRange(NSMutableArray<ApolloComposerClaim *> *claims, NSRange range,
                                                     ApolloComposerPlaceholderKind kind) {
    if (range.location == NSNotFound || range.length == 0) return nil;
    if (!ApolloComposerRangeIsFree(claims, range)) return nil;
    ApolloComposerClaim *claim = [ApolloComposerClaim new];
    claim.range = range;
    claim.kind = kind;
    [claims addObject:claim];
    return claim;
}

// A whole spoiler, with any code already claimed inside it. Not when it is
// itself part of some code.
static void ApolloComposerClaimSpoiler(NSMutableArray<ApolloComposerClaim *> *claims, NSRange range) {
    NSMutableArray<ApolloComposerClaim *> *inside = [NSMutableArray array];
    for (ApolloComposerClaim *claim in claims) {
        NSRange shared = NSIntersectionRange(claim.range, range);
        if (shared.length == 0) continue;
        if (!NSEqualRanges(shared, claim.range)) return;
        [inside addObject:claim];
    }
    [claims removeObjectsInArray:inside];
    ApolloComposerClaimRange(claims, range, ApolloComposerPlaceholderStandalone).spoiler = YES;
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

static BOOL ApolloComposerIsSpaceOrTab(unichar c) {
    return c == ' ' || c == '\t' || c == 0x00A0 || c == 0x202F || c == 0x3000;
}

static NSUInteger ApolloComposerIndentColumns(NSString *line) {
    NSUInteger columns = 0;
    for (NSUInteger i = 0; i < line.length; i++) {
        unichar c = [line characterAtIndex:i];
        if (c == '\t') columns += 4 - columns % 4;
        else if (c == ' ') columns++;
        else break;
    }
    return columns;
}

// The list item the line at `location` is part of when it is indented: how far
// in that item's own text starts, or 0 when there is no such item. Four spaces
// under a list item are a second paragraph of it; code needs four more.
static NSUInteger ApolloComposerListItemIndent(NSString *text, NSUInteger location, NSRegularExpression *listItem) {
    NSArray<NSString *> *lines = [[text substringToIndex:location] componentsSeparatedByString:@"\n"];
    BOOL flushParagraph = NO;
    // The last piece is the start of the line itself.
    for (NSUInteger i = lines.count - 1; i > 0; i--) {
        NSString *line = lines[i - 1];
        if ([line stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet].length == 0) {
            // The text above the blank line has no part in a paragraph at the margin.
            if (flushParagraph) return 0;
            continue;
        }
        NSTextCheckingResult *item = [listItem firstMatchInString:line options:0 range:NSMakeRange(0, line.length)];
        if (item) return item.range.length;
        flushParagraph = ApolloComposerIndentColumns(line) == 0;
    }
    return 0;
}

// The spans of `text` that must reach the reader unchanged, by priority: a span
// already claimed keeps later patterns out of it (a URL inside code stays code).
static NSArray<ApolloComposerClaim *> *ApolloComposerFindClaims(NSString *text) {
    static NSRegularExpression *fencedCode, *indentedCode, *inlineCode, *image, *linkTarget, *bareURL,
                               *mention, *entity, *rule, *linePrefix, *listItem, *spoiler, *spoilerMark,
                               *strong, *emphasis;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        // ``` or ~~~ through its closing fence (an empty block, then the nearest
        // close), or to the end when it never closes. The line break after the
        // close stays outside, with the text. ```code``` on one line is inline.
        fencedCode = ApolloComposerRegex(@"^[ \\t]*(```|~~~)(?![^\\n]*```)[^\\n]*(?:\\n[ \\t]*\\1[ \\t]*$|\\n.*?\\n[ \\t]*\\1[ \\t]*$|\\z|\\n.*\\z)",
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
        listItem = ApolloComposerRegex(@"^[ \\t]*(?:[-*+]|\\d{1,9}[.)])[ \\t]+", 0);
        // >!a spoiler!<, up to the end of its paragraph.
        spoiler = ApolloComposerRegex(@">!(?:(?!>!|!<|\\n[ \\t]*\\n).)+!<", NSRegularExpressionDotMatchesLineSeparators);
        spoilerMark = ApolloComposerRegex(@">!|!<", 0);
        // **strong**, __strong__, ~~struck~~ (markers only; the words inside translate).
        strong = ApolloComposerRegex(@"(?<![*_~\\w\\\\])(\\*\\*|__|~~)(?=[^\\s*_~])[^\\n]*?(?<=[^\\s*_~\\\\])(\\1)(?![*_~\\w])", 0);
        // *emphasis*, _emphasis_.
        emphasis = ApolloComposerRegex(@"(?<![*_\\w\\\\])([*_])(?=[^\\s*_])[^\\n*_]*?(?<=[^\\s*_\\\\])(\\1)(?![*_\\w])", 0);
    });

    NSMutableArray<ApolloComposerClaim *> *claims = [NSMutableArray array];
    ApolloComposerClaimMatches(claims, text, fencedCode, 0, ApolloComposerPlaceholderStandalone);
    for (NSTextCheckingResult *match in [indentedCode matchesInString:text options:0 range:NSMakeRange(0, text.length)]) {
        NSUInteger itemIndent = ApolloComposerListItemIndent(text, match.range.location, listItem);
        if (itemIndent == 0 ||
            ApolloComposerIndentColumns([text substringWithRange:match.range]) >= itemIndent + 4) {
            ApolloComposerClaimRange(claims, match.range, ApolloComposerPlaceholderStandalone);
            continue;
        }
        // A list item's second paragraph: its words go out, its indent doesn't.
        NSUInteger line = match.range.location;
        while (line < NSMaxRange(match.range)) {
            NSUInteger words = line;
            while (words < NSMaxRange(match.range) && ApolloComposerIsSpaceOrTab([text characterAtIndex:words])) words++;
            NSRange rest = NSMakeRange(words, NSMaxRange(match.range) - words);
            // A nested item's marker takes its indent along (linePrefix).
            if ([listItem firstMatchInString:text options:NSMatchingAnchored range:NSMakeRange(line, NSMaxRange(match.range) - line)] == nil) {
                ApolloComposerClaimRange(claims, NSMakeRange(line, words - line), ApolloComposerPlaceholderOpens);
            }
            NSRange lineBreak = [text rangeOfString:@"\n" options:0 range:rest];
            if (lineBreak.location == NSNotFound) break;
            line = NSMaxRange(lineBreak);
        }
    }
    ApolloComposerClaimMatches(claims, text, inlineCode, 0, ApolloComposerPlaceholderStandalone);
    for (NSTextCheckingResult *match in [spoiler matchesInString:text options:0 range:NSMakeRange(0, text.length)]) {
        ApolloComposerClaimSpoiler(claims, match.range);
    }
    ApolloComposerClaimMatches(claims, text, image, 0, ApolloComposerPlaceholderStandalone);
    ApolloComposerClaimMatches(claims, text, linkTarget, 1, ApolloComposerPlaceholderCloses);
    for (NSTextCheckingResult *match in [bareURL matchesInString:text options:0 range:NSMakeRange(0, text.length)]) {
        ApolloComposerClaimRange(claims, ApolloComposerTrimURLPunctuation(text, match.range), ApolloComposerPlaceholderStandalone);
    }
    ApolloComposerClaimMatches(claims, text, mention, 0, ApolloComposerPlaceholderStandalone);
    ApolloComposerClaimMatches(claims, text, entity, 0, ApolloComposerPlaceholderStandalone);
    ApolloComposerClaimMatches(claims, text, rule, 0, ApolloComposerPlaceholderStandalone);
    ApolloComposerClaimMatches(claims, text, linePrefix, 0, ApolloComposerPlaceholderOpens);
    // Spoiler marks without a partner. One with a space next to it keeps that space.
    for (NSTextCheckingResult *match in [spoilerMark matchesInString:text options:0 range:NSMakeRange(0, text.length)]) {
        NSRange mark = match.range;
        BOOL opens = [text characterAtIndex:mark.location] == '>';
        NSUInteger neighbor = opens ? NSMaxRange(mark) : mark.location - 1;
        BOOL touchesWord = neighbor < text.length &&
            ![NSCharacterSet.whitespaceAndNewlineCharacterSet characterIsMember:[text characterAtIndex:neighbor]];
        ApolloComposerClaimRange(claims, mark, !touchesWord ? ApolloComposerPlaceholderStandalone
                                               : opens ? ApolloComposerPlaceholderOpens : ApolloComposerPlaceholderCloses);
    }
    for (NSRegularExpression *pair in @[ strong, emphasis ]) {
        for (NSTextCheckingResult *match in [pair matchesInString:text options:0 range:NSMakeRange(0, text.length)]) {
            NSRange open = [match rangeAtIndex:1];
            NSRange close = [match rangeAtIndex:2];
            // Both markers or neither: a lone one would come back unbalanced.
            if (!ApolloComposerRangeIsFree(claims, open) || !ApolloComposerRangeIsFree(claims, close)) continue;
            ApolloComposerClaim *opener = ApolloComposerClaimRange(claims, open, ApolloComposerPlaceholderOpens);
            opener.closer = ApolloComposerClaimRange(claims, close, ApolloComposerPlaceholderCloses);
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
    NSMutableArray<NSArray<NSString *> *> *pairs = [NSMutableArray array];
    NSMutableArray<NSString *> *spoilers = [NSMutableArray array];
    NSMutableDictionary<NSString *, ApolloComposerTranslationPayload *> *spoilerWords = [NSMutableDictionary dictionary];
    // Numbered in reading order, replaced back to front so ranges stay valid.
    for (NSInteger i = (NSInteger)claims.count - 1; i >= 0; i--) {
        ApolloComposerClaim *claim = claims[(NSUInteger)i];
        NSString *placeholder = ApolloComposerPlaceholder((NSUInteger)i);
        placeholders[placeholder] = [core substringWithRange:claim.range];
        kinds[placeholder] = @(claim.kind);
        if (claim.closer) {
            [pairs addObject:@[ placeholder, ApolloComposerPlaceholder([claims indexOfObjectIdenticalTo:claim.closer]) ]];
        }
        if (claim.spoiler) {
            [spoilers insertObject:placeholder atIndex:0];
            spoilerWords[placeholder] = ApolloComposerTranslationPrepare(
                [core substringWithRange:NSMakeRange(claim.range.location + 2, claim.range.length - 4)]);
        }
        NSString *replacement = placeholder;
        if (claim.kind == ApolloComposerPlaceholderOpens) replacement = [placeholder stringByAppendingString:@" "];
        if (claim.kind == ApolloComposerPlaceholderCloses) replacement = [@" " stringByAppendingString:placeholder];
        [engineText replaceCharactersInRange:claim.range withString:replacement];
    }
    payload.engineText = engineText;
    payload.placeholders = placeholders;
    payload.kinds = kinds;
    payload.pairs = pairs;
    payload.spoilers = spoilers;
    payload.spoilerWords = spoilerWords;
    payload.hasOwnWords = ApolloComposerHasLetters(ApolloComposerRemovingPlaceholders(engineText, placeholders));
    NSMutableArray<NSString *> *engineTexts = [NSMutableArray array];
    if (payload.hasOwnWords) [engineTexts addObject:engineText];
    for (NSString *spoiler in spoilers) [engineTexts addObjectsFromArray:spoilerWords[spoiler].engineTexts];
    payload.engineTexts = engineTexts;
    payload.hasTranslatableText = engineTexts.count > 0;
    return payload;
}

static NSError *ApolloComposerError(ApolloComposerTranslationError code, NSString *message) {
    return [NSError errorWithDomain:ApolloComposerTranslationErrorDomain code:code
                           userInfo:@{NSLocalizedDescriptionKey: message}];
}

static NSString *ApolloComposerBroken(NSString *message, NSError **error) {
    if (error) *error = ApolloComposerError(ApolloComposerTranslationErrorLostPlaceholder, message);
    return nil;
}

// Whether a bold, italic or struck span came back as one: opened before it is
// closed, on one line, with words in it.
static BOOL ApolloComposerPairIsWhole(NSString *output, NSString *source, NSArray<NSString *> *pair) {
    NSString *(^between)(NSString *) = ^NSString *(NSString *text) {
        NSRange open = [text rangeOfString:pair[0] options:NSCaseInsensitiveSearch];
        NSRange close = [text rangeOfString:pair[1] options:NSCaseInsensitiveSearch];
        if (open.location == NSNotFound || close.location == NSNotFound || close.location < NSMaxRange(open)) return nil;
        // One of each: the last is also the first.
        NSRange lastOpen = [text rangeOfString:pair[0] options:NSCaseInsensitiveSearch | NSBackwardsSearch];
        NSRange lastClose = [text rangeOfString:pair[1] options:NSCaseInsensitiveSearch | NSBackwardsSearch];
        if (lastOpen.location != open.location || lastClose.location != close.location) return nil;
        return [[text substringWithRange:NSMakeRange(NSMaxRange(open), close.location - NSMaxRange(open))]
            stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    };
    BOOL (^hasWords)(NSString *) = ^BOOL(NSString *text) {
        return [text rangeOfCharacterFromSet:NSCharacterSet.alphanumericCharacterSet].location != NSNotFound;
    };
    NSString *inside = between(output);
    if (inside.length == 0 || [inside rangeOfCharacterFromSet:NSCharacterSet.newlineCharacterSet].location != NSNotFound) return NO;
    return hasWords(inside) || !hasWords(between(source));
}

// An engine can translate part of a placeholder ("KEEP" came back from Apple
// Translate as "BEHALTEN" in German) or put a space in it. Its number still says
// which one it is.
static NSString *ApolloComposerRepairPlaceholders(NSString *output) {
    static NSRegularExpression *translated;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        translated = ApolloComposerRegex(@"APOLLOTRANSLATION(?!KEEP[0-9]+TOKEN)\\p{L}*([0-9]+)(?:\\p{L}+| TOKEN)", NSRegularExpressionCaseInsensitive);
    });
    return [translated stringByReplacingMatchesInString:output options:0 range:NSMakeRange(0, output.length)
        withTemplate:[kApolloComposerPlaceholderPrefix stringByAppendingString:@"$1TOKEN"]];
}

// Takes a bold, italic or struck span's markers out, with the spaces that were
// put next to them. The words stay.
static void ApolloComposerRemovePair(NSMutableString *output, NSArray<NSString *> *pair) {
    for (NSString *marker in pair) {
        BOOL opens = marker == pair[0];
        NSRange found;
        while ((found = [output rangeOfString:marker options:NSCaseInsensitiveSearch]).location != NSNotFound) {
            while (opens && NSMaxRange(found) < output.length &&
                   ApolloComposerIsSpaceOrTab([output characterAtIndex:NSMaxRange(found)])) found.length++;
            while (!opens && found.location > 0 && ApolloComposerIsSpaceOrTab([output characterAtIndex:found.location - 1])) {
                found.location--;
                found.length++;
            }
            [output deleteCharactersInRange:found];
        }
    }
}

// `payload`'s text out of the answers from `next` on.
static NSString *ApolloComposerRestore(ApolloComposerTranslationPayload *payload, NSArray<NSString *> *answers,
                                       NSUInteger *next, NSError **error) {
    NSString *output = payload.engineText;
    if (payload.hasOwnWords) {
        output = *next < answers.count ? answers[*next] : @"";
        (*next)++;
    }
    NSString *trimmed = [output stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (trimmed.length == 0 && payload.hasOwnWords) {
        if (error) *error = ApolloComposerError(ApolloComposerTranslationErrorEmpty, @"The translation came back empty");
        return nil;
    }

    NSMutableDictionary<NSString *, NSString *> *spans = [payload.placeholders mutableCopy];
    // Bold is no reason to go without the translation: where an engine didn't
    // keep it around words, only the markers go. Inner spans come first, so one
    // that only held another's markers goes with them.
    NSMutableString *kept = [ApolloComposerRepairPlaceholders(trimmed) mutableCopy];
    for (NSArray<NSString *> *pair in payload.pairs) {
        if (ApolloComposerPairIsWhole(kept, payload.engineText, pair)) continue;
        ApolloComposerRemovePair(kept, pair);
        [spans removeObjectsForKeys:pair];
    }
    trimmed = kept;

    // The loop below finds each placeholder exactly once, so any more than that
    // is one the engine made up, which would be posted as it is.
    NSUInteger mentions = [[trimmed lowercaseString] componentsSeparatedByString:
                        kApolloComposerPlaceholderPrefix.lowercaseString].count - 1;
    if (mentions > spans.count) {
        return ApolloComposerBroken(@"The translation repeated a link or some formatting", error);
    }

    for (NSString *spoiler in payload.spoilers) {
        NSString *words = ApolloComposerRestore(payload.spoilerWords[spoiler], answers, next, error);
        if (!words) return nil;
        spans[spoiler] = [NSString stringWithFormat:@">!%@!<", words];
    }

    NSMutableString *restored = [trimmed mutableCopy];
    // Highest number first, so a later placeholder's text can't contain an
    // earlier one's (they never do, but the order costs nothing).
    NSArray<NSString *> *ordered = [spans.allKeys sortedArrayUsingComparator:^NSComparisonResult(NSString *a, NSString *b) {
        return [b compare:a options:NSNumericSearch];
    }];
    for (NSString *placeholder in ordered) {
        NSRange found = [trimmed rangeOfString:placeholder options:NSCaseInsensitiveSearch];
        if (found.location == NSNotFound) {
            return ApolloComposerBroken(@"The translation lost a link or some formatting", error);
        }
        NSRange again = [trimmed rangeOfString:placeholder options:NSCaseInsensitiveSearch
                                         range:NSMakeRange(NSMaxRange(found), trimmed.length - NSMaxRange(found))];
        if (again.location != NSNotFound) {
            return ApolloComposerBroken(@"The translation repeated a link or some formatting", error);
        }
    }

    for (NSString *placeholder in ordered) {
        NSRange replace = [restored rangeOfString:placeholder options:NSCaseInsensitiveSearch];
        ApolloComposerPlaceholderKind kind = (ApolloComposerPlaceholderKind)payload.kinds[placeholder].integerValue;
        if (kind == ApolloComposerPlaceholderOpens) {
            while (NSMaxRange(replace) < restored.length &&
                   ApolloComposerIsSpaceOrTab([restored characterAtIndex:NSMaxRange(replace)])) replace.length++;
        } else if (kind == ApolloComposerPlaceholderCloses) {
            while (replace.location > 0 && ApolloComposerIsSpaceOrTab([restored characterAtIndex:replace.location - 1])) {
                replace.location--;
                replace.length++;
            }
            // [words](address): the address has to follow the words' bracket.
            if ([spans[placeholder] hasPrefix:@"("] &&
                (replace.location == 0 || [restored characterAtIndex:replace.location - 1] != ']')) {
                return ApolloComposerBroken(@"The translation broke a link", error);
            }
        }
        [restored replaceCharactersInRange:replace withString:spans[placeholder]];
    }
    return [NSString stringWithFormat:@"%@%@%@", payload.leadingWhitespace ?: @"", restored, payload.trailingWhitespace ?: @""];
}

NSString *ApolloComposerTranslationFinish(ApolloComposerTranslationPayload *payload, NSArray<NSString *> *answers, NSError **error) {
    NSUInteger next = 0;
    return ApolloComposerRestore(payload, answers, &next, error);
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

// A double quotation mark of any script. The prompt's """ comes back as any
// number of these, and a translation can swap one kind for another.
static BOOL ApolloComposerIsQuoteMark(unichar c) {
    switch (c) {
        case '"': case 0x201C: case 0x201D: case 0x201E: case 0x201F: case 0x00AB: case 0x00BB:
        case 0x300C: case 0x300D: case 0x300E: case 0x300F: case 0xFF02:
            return YES;
        default:
            return NO;
    }
}

static BOOL ApolloComposerIsSpace(unichar c) {
    return [NSCharacterSet.whitespaceAndNewlineCharacterSet characterIsMember:c];
}

// How long the run of quote marks (and whitespace among them) at one end of
// `text` is, and how many marks it holds.
static NSUInteger ApolloComposerEdgeQuoteRun(NSString *text, BOOL atEnd, NSUInteger *outMarks) {
    NSUInteger length = text.length, run = 0, marks = 0;
    while (run < length) {
        unichar c = [text characterAtIndex:atEnd ? length - 1 - run : run];
        if (ApolloComposerIsQuoteMark(c)) marks++;
        else if (!ApolloComposerIsSpace(c)) break;
        run++;
    }
    if (outMarks) *outMarks = marks;
    return marks > 0 ? run : 0;
}

static NSUInteger ApolloComposerQuoteMarkCount(NSString *text) {
    NSUInteger marks = 0;
    for (NSUInteger i = 0; i < text.length; i++) {
        if (ApolloComposerIsQuoteMark([text characterAtIndex:i])) marks++;
    }
    return marks;
}

// Whether the mark at `index` ends a quotation (it hangs off the word before
// it) rather than starts one.
static BOOL ApolloComposerQuoteMarkCloses(NSString *text, NSUInteger index) {
    unichar c = [text characterAtIndex:index];
    if (c == 0x300D || c == 0x300F) return YES;
    if (c == 0x300C || c == 0x300E) return NO;
    BOOL spaceBefore = index == 0 || ApolloComposerIsSpace([text characterAtIndex:index - 1]);
    BOOL spaceAfter = index + 1 >= text.length || ApolloComposerIsSpace([text characterAtIndex:index + 1]);
    if (spaceBefore != spaceAfter) return spaceAfter;
    if (c == 0x201D || c == 0x00BB) return YES;
    if (c == 0x201C || c == 0x201E || c == 0x00AB) return NO;
    return !spaceBefore;
}

// The marks to keep from an edge run: the `keep` ones nearest the text, with
// any whitespace between them and it.
static NSString *ApolloComposerKeptEdgeQuotes(NSString *run, NSUInteger keep, BOOL atEnd) {
    if (keep == 0) return @"";
    NSUInteger seen = 0;
    for (NSUInteger step = 0; step < run.length; step++) {
        NSUInteger index = atEnd ? step : run.length - 1 - step;
        if (!ApolloComposerIsQuoteMark([run characterAtIndex:index]) || ++seen < keep) continue;
        return atEnd ? [run substringToIndex:index + 1] : [run substringFromIndex:index];
    }
    return run;
}

// Quote marks at the ends of the answer that the user's text doesn't have
// there: the prompt's """ handed back whole, cut short (""), as a lone ", or a
// quote around the whole answer. A mark stays when the user's text has it at
// that end, or when a quotation in the translation opens or closes on it
// (counted against the marks the user's text has, so a 6" or a quote the
// translation moved to the end keeps its mark).
static NSString *ApolloComposerWithoutStrayEdgeQuotes(NSString *text, NSString *source) {
    NSUInteger lead = 0, trail = 0, sourceLead = 0, sourceTrail = 0;
    NSUInteger leadRun = ApolloComposerEdgeQuoteRun(text, NO, &lead);
    NSUInteger trailRun = ApolloComposerEdgeQuoteRun(text, YES, &trail);
    ApolloComposerEdgeQuoteRun(source, NO, &sourceLead);
    ApolloComposerEdgeQuoteRun(source, YES, &sourceTrail);
    if (lead <= sourceLead && trail <= sourceTrail) return text;
    // Nothing but marks: the user's text had words, so this has none.
    if (leadRun >= text.length) return @"";

    NSString *core = [text substringWithRange:NSMakeRange(leadRun, text.length - leadRun - trailRun)];
    NSUInteger inner = ApolloComposerQuoteMarkCount(core);
    NSUInteger keepLead = MIN(lead, sourceLead), keepTrail = MIN(trail, sourceTrail);
    BOOL spareLead = lead > keepLead, spareTrail = trail > keepTrail;
    NSRange firstInner = [core rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:
                                                        @"\"\u201C\u201D\u201E\u201F\u00AB\u00BB\u300C\u300D\u300E\u300F\uFF02"]];
    NSUInteger lastInner = NSNotFound;
    for (NSUInteger i = core.length; i > 0 && inner > 0; i--) {
        if (ApolloComposerIsQuoteMark([core characterAtIndex:i - 1])) {
            lastInner = i - 1;
            break;
        }
    }

    if ((keepLead + inner + keepTrail) % 2 != ApolloComposerQuoteMarkCount(source) % 2) {
        // A quotation is left open: give it back the mark at the end it needs.
        BOOL toLead = spareLead;
        if (spareLead && spareTrail) {
            BOOL leadTouches = ApolloComposerIsQuoteMark([text characterAtIndex:leadRun - 1]);
            BOOL trailTouches = ApolloComposerIsQuoteMark([text characterAtIndex:text.length - trailRun]);
            toLead = leadTouches != trailTouches ? leadTouches
                                                 : firstInner.location != NSNotFound &&
                                                       ApolloComposerQuoteMarkCloses(core, firstInner.location);
        }
        if (toLead) keepLead++;
        else keepTrail++;
    } else if (spareLead && spareTrail && keepLead == 0 && keepTrail == 0 && inner >= 2 &&
               ApolloComposerQuoteMarkCloses(core, firstInner.location) &&
               !ApolloComposerQuoteMarkCloses(core, lastInner)) {
        // Two quotations, one starting the translation and one ending it:
        // "Sim" e "Não".
        keepLead = keepTrail = 1;
    }

    NSString *leadKept = ApolloComposerKeptEdgeQuotes([text substringToIndex:leadRun], keepLead, NO);
    NSString *trailKept = ApolloComposerKeptEdgeQuotes([text substringFromIndex:text.length - trailRun], keepTrail, YES);
    return [NSString stringWithFormat:@"%@%@%@", leadKept, core, trailKept];
}

NSString *ApolloComposerTranslationCleanModelOutput(NSString *output, NSString *engineText) {
    NSCharacterSet *whitespace = NSCharacterSet.whitespaceAndNewlineCharacterSet;
    NSString *source = [engineText ?: @"" stringByTrimmingCharactersInSet:whitespace];
    NSString *text = [output ?: @"" stringByTrimmingCharactersInSet:whitespace];

    // A code fence around the whole answer. Its first line can name a language.
    if ([text hasPrefix:@"```"] && ![source hasPrefix:@"```"]) {
        NSRange firstBreak = [text rangeOfString:@"\n"];
        if (firstBreak.location != NSNotFound) {
            text = [[text substringFromIndex:NSMaxRange(firstBreak)] stringByTrimmingCharactersInSet:whitespace];
        }
    }
    text = ApolloComposerWithoutEdgeMark(text, source, @"```", YES);
    // The prompt's """ marks, in whatever shape they came back, and quotes
    // around the whole answer.
    text = ApolloComposerWithoutStrayEdgeQuotes(text, source);
    // Single quotes around the whole answer, when that was one quotation.
    if (text.length > 2 && [text hasPrefix:@"'"] && [text hasSuffix:@"'"] && ![source hasPrefix:@"'"] &&
        ![source hasSuffix:@"'"] &&
        [[text substringWithRange:NSMakeRange(1, text.length - 2)] rangeOfString:@"'"].location == NSNotFound) {
        text = [[text substringWithRange:NSMakeRange(1, text.length - 2)] stringByTrimmingCharactersInSet:whitespace];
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
        text = ApolloComposerWithoutStrayEdgeQuotes(text, source);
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

// The language of `text`, as ApolloComposerTranslationDetectLanguage says, and
// how many letters (up to `letterCap`) it has once its placeholders are set aside.
static NSString *ApolloComposerDetectLanguage(NSString *text, double minimumConfidence, double *confidence,
                                              NSUInteger letterCap, NSUInteger *outLetters,
                                              NLLanguageRecognizer *reusable) {
    if (confidence) *confidence = 0.0;
    if (outLetters) *outLetters = 0;
    if (![text isKindOfClass:[NSString class]] || text.length == 0) return nil;
    ApolloComposerTranslationPayload *payload = ApolloComposerTranslationPrepare(text);
    NSMutableArray<NSString *> *words = [NSMutableArray arrayWithObject:
        ApolloComposerRemovingPlaceholders(payload.engineText, payload.placeholders)];
    for (NSString *placeholder in payload.spoilers) {
        ApolloComposerTranslationPayload *spoiler = payload.spoilerWords[placeholder];
        [words addObject:ApolloComposerRemovingPlaceholders(spoiler.engineText, spoiler.placeholders)];
    }
    NSString *bare = [words componentsJoinedByString:@"\n"];
    NSUInteger letters = 0;
    for (NSUInteger i = 0; i < bare.length && letters < MAX(letterCap, 3); i++) {
        if ([NSCharacterSet.letterCharacterSet characterIsMember:[bare characterAtIndex:i]]) letters++;
    }
    if (outLetters) *outLetters = MIN(letters, letterCap);
    if (letters < 3) return nil;

    NLLanguageRecognizer *recognizer = reusable ?: [NLLanguageRecognizer new];
    [recognizer reset];
    [recognizer processString:bare];
    NSDictionary<NLLanguage, NSNumber *> *hypotheses = [recognizer languageHypothesesWithMaximum:1];
    NLLanguage best = hypotheses.allKeys.firstObject;
    double probability = best ? hypotheses[best].doubleValue : 0.0;
    if (!best || probability < minimumConfidence) return nil;
    if (confidence) *confidence = probability;
    return ApolloComposerTranslationBaseLanguageCode(best);
}

NSString *ApolloComposerTranslationDetectLanguage(NSString *text, double minimumConfidence, double *confidence) {
    return ApolloComposerDetectLanguage(text, minimumConfidence, confidence, 3, NULL, nil);
}

NSString *ApolloComposerTranslationSourceLanguage(NSString *detected, NSString *keyboard, NSString *device,
                                                  NSString *target) {
    if (detected.length > 0 && ![detected isEqualToString:target]) return detected;
    if (keyboard.length > 0 && ![keyboard isEqualToString:target]) return keyboard;
    if (device.length > 0 && ![device isEqualToString:target]) return device;
    return nil;
}

NSString *ApolloComposerTranslationThreadLanguage(NSString *title, NSArray<NSString *> *pieces, NSUInteger *outCounted,
                                                 double *outShare) {
    if (outCounted) *outCounted = 0;
    if (outShare) *outShare = 0.0;
    NSMutableDictionary<NSString *, NSNumber *> *weights = [NSMutableDictionary dictionary];
    double total = 0.0;
    NSUInteger counted = 0;
    BOOL hasTitle = [title isKindOfClass:[NSString class]] && title.length > 0;
    NSMutableArray<NSString *> *all = [NSMutableArray array];
    if (hasTitle) [all addObject:title];
    for (NSString *piece in pieces) {
        if ([piece isKindOfClass:[NSString class]] && piece.length > 0) [all addObject:piece];
    }
    // Reading a piece is the recognizer's work, about a millisecond or two on a
    // phone: one recognizer, a short sample of each, and no more reading once
    // the thread is plainly one language.
    NLLanguageRecognizer *recognizer = [NLLanguageRecognizer new];
    NSString *leader = nil;
    for (NSUInteger index = 0; index < all.count; index++) {
        if (leader && weights[leader].doubleValue >= 5.0 && weights[leader].doubleValue >= 0.85 * total) break;
        NSString *piece = all[index];
        NSString *sample = piece;
        if (sample.length > kApolloComposerThreadPieceLength) {
            sample = [sample substringWithRange:[sample rangeOfComposedCharacterSequencesForRange:
                                                            NSMakeRange(0, kApolloComposerThreadPieceLength)]];
        }
        double confidence = 0.0;
        NSUInteger letters = 0;
        NSString *code = ApolloComposerDetectLanguage(sample, 0.6, &confidence, 40, &letters, recognizer);
        if (!code) continue;
        // A one-word comment counts for less than a sentence.
        double weight = confidence * (double)letters / 40.0;
        // A title is short and often mostly names (teams, players, places),
        // which the recognizer can take for any language.
        if (hasTitle && index == 0) weight /= 2.0;
        weights[code] = @(weights[code].doubleValue + weight);
        total += weight;
        counted++;
        if (!leader || weights[code].doubleValue > weights[leader].doubleValue) leader = code;
    }
    NSString *best = nil;
    for (NSString *code in weights) {
        if (!best || weights[code].doubleValue > weights[best].doubleValue) best = code;
    }
    if (outCounted) *outCounted = counted;
    if (!best || total <= 0.0) return nil;
    double share = weights[best].doubleValue / total;
    if (outShare) *outShare = share;
    // At least one sure sentence of it, and most of what was read.
    if (weights[best].doubleValue < 0.6 || share < 0.6) return nil;
    return best;
}
