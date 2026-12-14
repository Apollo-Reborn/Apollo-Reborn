#import "ApolloSpoilerReveal.h"

NSString *const ApolloSpoilerAttributeName = @"Spoiler";

// The characters Apollo shows in place of a hidden spoiler (padded with spaces).
static NSString *const kApolloSpoilerHiddenLabel = @"SPOILER";

// Stands in for a whole spoiler run when two renderings are compared.
static NSString *const kApolloSpoilerRunPlaceholder = @"￼";

NSArray<NSValue *> *ApolloSpoilerRuns(NSAttributedString *text) {
    NSMutableArray<NSValue *> *runs = [NSMutableArray array];
    if (![text isKindOfClass:[NSAttributedString class]] || text.length == 0) return runs;
    // Longest-effective-range enumeration (the default) merges the characters
    // that share one MarkdownSpoiler box into one run, even when the revealed
    // text inside it carries more than one color or font.
    [text enumerateAttribute:ApolloSpoilerAttributeName
                     inRange:NSMakeRange(0, text.length)
                     options:0
                  usingBlock:^(id value, NSRange range, __unused BOOL *stop) {
        if (value) [runs addObject:[NSValue valueWithRange:range]];
    }];
    return runs;
}

BOOL ApolloSpoilerRunIsHidden(NSAttributedString *text, NSRange range) {
    if (NSMaxRange(range) > text.length) return NO;
    NSString *characters = [[text.string substringWithRange:range]
        stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    return [characters isEqualToString:kApolloSpoilerHiddenLabel];
}

BOOL ApolloSpoilerTextHasRevealedRun(NSAttributedString *text) {
    for (NSValue *run in ApolloSpoilerRuns(text)) {
        if (!ApolloSpoilerRunIsHidden(text, run.rangeValue)) return YES;
    }
    return NO;
}

// The text with each spoiler run replaced by one placeholder and the ends
// trimmed. Apollo's hidden and revealed runs both carry their own padding
// spaces, and the body cleanup trims a trailing space after a final hidden
// spoiler in some renderings and not others (Select Text keeps it), so this is
// what two renderings of one body have in common.
static NSString *ApolloSpoilerTemplate(NSAttributedString *text, NSArray<NSValue *> *runs) {
    NSMutableString *characters = [text.string mutableCopy];
    for (NSValue *run in runs.reverseObjectEnumerator) {
        [characters replaceCharactersInRange:run.rangeValue withString:kApolloSpoilerRunPlaceholder];
    }
    return [characters stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

// The attributes of the body text next to the spoiler run at `range` (the
// character before it, else the one after), or nil when the run is the whole text.
static NSDictionary<NSAttributedStringKey, id> *ApolloSpoilerBodyAttributes(NSAttributedString *text, NSRange range) {
    if (range.location > 0) {
        return [text attributesAtIndex:range.location - 1 effectiveRange:NULL];
    }
    if (NSMaxRange(range) < text.length) {
        return [text attributesAtIndex:NSMaxRange(range) effectiveRange:NULL];
    }
    return nil;
}

// Restyles `revealed` (copied out of `source`'s run `sourceRange`) for
// `target`'s run `targetRange`: wherever it uses `source`'s body font or color,
// it takes `target`'s instead. Other styling inside the spoiler (bold, links,
// code) is kept.
static void ApolloSpoilerAdoptBodyStyle(NSMutableAttributedString *revealed,
                                        NSAttributedString *source, NSRange sourceRange,
                                        NSAttributedString *target, NSRange targetRange) {
    NSDictionary *sourceBody = ApolloSpoilerBodyAttributes(source, sourceRange);
    NSDictionary *targetBody = ApolloSpoilerBodyAttributes(target, targetRange);
    if (!sourceBody || !targetBody) return;
    // NSFontAttributeName / NSForegroundColorAttributeName, spelled out so this
    // file needs Foundation only (the constants live in UIKit/AppKit).
    for (NSAttributedStringKey key in @[@"NSFont", @"NSColor"]) {
        id from = sourceBody[key];
        id to = targetBody[key];
        if (!from || !to || [from isEqual:to]) continue;
        [revealed enumerateAttribute:key
                             inRange:NSMakeRange(0, revealed.length)
                             options:0
                          usingBlock:^(id value, NSRange range, __unused BOOL *stop) {
            if ([value isEqual:from]) [revealed addAttribute:key value:to range:range];
        }];
    }
}

NSAttributedString *ApolloSpoilerRevealCopy(
    NSAttributedString *copy, NSString *comment,
    NSDictionary<NSString *, NSArray<NSAttributedString *> *> *revealedByComment) {
    if (![copy isKindOfClass:[NSAttributedString class]]) return nil;
    if (![comment isKindOfClass:[NSString class]] || comment.length == 0) return nil;
    if (![revealedByComment isKindOfClass:[NSDictionary class]]) return nil;
    NSArray<NSAttributedString *> *revealedTexts = revealedByComment[comment];
    if (![revealedTexts isKindOfClass:[NSArray class]] || revealedTexts.count == 0) return nil;
    NSArray<NSValue *> *copyRuns = ApolloSpoilerRuns(copy);
    BOOL anyHidden = NO;
    for (NSValue *run in copyRuns) {
        if (ApolloSpoilerRunIsHidden(copy, run.rangeValue)) { anyHidden = YES; break; }
    }
    if (!anyHidden) return nil;
    NSString *copyTemplate = ApolloSpoilerTemplate(copy, copyRuns);

    for (NSAttributedString *source in revealedTexts) {
        if (![source isKindOfClass:[NSAttributedString class]]) continue;
        NSArray<NSValue *> *sourceRuns = ApolloSpoilerRuns(source);
        if (sourceRuns.count != copyRuns.count) continue;
        if (![ApolloSpoilerTemplate(source, sourceRuns) isEqualToString:copyTemplate]) continue;

        NSMutableAttributedString *result = nil;
        // Back to front, so replacing a run never moves the ones still to do.
        for (NSInteger index = (NSInteger)copyRuns.count - 1; index >= 0; index--) {
            NSRange copyRange = copyRuns[(NSUInteger)index].rangeValue;
            NSRange sourceRange = sourceRuns[(NSUInteger)index].rangeValue;
            if (!ApolloSpoilerRunIsHidden(copy, copyRange)) continue;
            if (ApolloSpoilerRunIsHidden(source, sourceRange)) continue;
            NSMutableAttributedString *revealed = [[source attributedSubstringFromRange:sourceRange] mutableCopy];
            [revealed removeAttribute:ApolloSpoilerAttributeName range:NSMakeRange(0, revealed.length)];
            ApolloSpoilerAdoptBodyStyle(revealed, source, sourceRange, copy, copyRange);
            if (!result) result = [copy mutableCopy];
            [result replaceCharactersInRange:copyRange withAttributedString:revealed];
        }
        if (result) return [result copy];
    }
    return nil;
}

BOOL ApolloSpoilerTextIsUniqueAmong(NSAttributedString *text, NSArray<NSAttributedString *> *others) {
    if (![text isKindOfClass:[NSAttributedString class]]) return NO;
    if (![others isKindOfClass:[NSArray class]]) return YES;
    NSArray<NSValue *> *runs = ApolloSpoilerRuns(text);
    NSString *template = ApolloSpoilerTemplate(text, runs);
    for (NSAttributedString *other in others) {
        if (![other isKindOfClass:[NSAttributedString class]]) continue;
        NSArray<NSValue *> *otherRuns = ApolloSpoilerRuns(other);
        if (otherRuns.count != runs.count) continue;
        if ([ApolloSpoilerTemplate(other, otherRuns) isEqualToString:template]) return NO;
    }
    return YES;
}

NSString *ApolloSpoilerCommentForMarkdown(NSString *markdown, NSDictionary<NSString *, NSString *> *bodyByComment) {
    if (![markdown isKindOfClass:[NSString class]] || markdown.length == 0) return nil;
    if (![bodyByComment isKindOfClass:[NSDictionary class]]) return nil;
    __block NSString *match = nil;
    __block BOOL ambiguous = NO;
    [bodyByComment enumerateKeysAndObjectsUsingBlock:^(NSString *comment, NSString *body, BOOL *stop) {
        if (![body isKindOfClass:[NSString class]] || ![body isEqualToString:markdown]) return;
        if (match) { ambiguous = YES; *stop = YES; return; }
        match = comment;
    }];
    return ambiguous ? nil : match;
}
