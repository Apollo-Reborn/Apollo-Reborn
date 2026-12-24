// Host tests for src/ApolloSpoilerReveal.m (#1804). Run tests/run_spoiler_reveal_tests.sh.
//
// Fixtures mirror what the simulator showed for a real comment: Apollo's
// markdown text node gives each spoiler one "Spoiler" attribute run holding a
// boxed MarkdownSpoiler. Hidden, the run is " SPOILER " in the pill's dark
// color; revealed, it is " <hidden text> " in the body color. The box itself is
// opaque to the code under test, so any object stands in for it.

#import <Foundation/Foundation.h>
#import "ApolloSpoilerReveal.h"

static int sFailures = 0;
#define CHECK(cond, ...) do { if (!(cond)) { sFailures++; fprintf(stderr, "FAIL %s:%d: ", __FILE__, __LINE__); fprintf(stderr, __VA_ARGS__); fprintf(stderr, "\n"); } } while (0)

// Fonts and colors only need to compare equal or not, so strings stand in.
static NSString *const kBodyFont = @"body-font";
static NSString *const kBodyColor = @"body-color";
static NSString *const kPillFont = @"pill-font";
static NSString *const kPillColor = @"pill-color";

typedef NS_ENUM(NSInteger, Part) { Body, Hidden, Revealed };

// Builds a rendered body from (kind, text) pairs. Each spoiler gets its own box.
static NSAttributedString *Render(NSArray<NSArray *> *parts, NSString *bodyFont, NSString *bodyColor) {
    NSMutableAttributedString *out = [NSMutableAttributedString new];
    for (NSArray *part in parts) {
        Part kind = [part[0] integerValue];
        NSString *text = part[1];
        NSDictionary *attrs;
        if (kind == Body) {
            attrs = @{@"NSFont": bodyFont, @"NSColor": bodyColor};
        } else if (kind == Hidden) {
            attrs = @{@"NSFont": kPillFont, @"NSColor": kPillColor, ApolloSpoilerAttributeName: [NSObject new]};
            text = @" SPOILER ";
        } else {
            attrs = @{@"NSFont": bodyFont, @"NSColor": bodyColor, ApolloSpoilerAttributeName: [NSObject new]};
            text = [NSString stringWithFormat:@" %@ ", text];
        }
        [out appendAttributedString:[[NSAttributedString alloc] initWithString:text attributes:attrs]];
    }
    return out;
}

static NSArray *B(NSString *t) { return @[@(Body), t]; }
static NSArray *H(NSString *t) { return @[@(Hidden), t]; }
static NSArray *R(NSString *t) { return @[@(Revealed), t]; }

static void TestRunsAndStates(void) {
    NSAttributedString *text = Render(@[B(@"Intro,"), H(@"first"), B(@" middle"), R(@"second")], kBodyFont, kBodyColor);
    NSArray<NSValue *> *runs = ApolloSpoilerRuns(text);
    CHECK(runs.count == 2, "expected 2 spoiler runs, got %lu", (unsigned long)runs.count);
    CHECK(ApolloSpoilerRunIsHidden(text, runs[0].rangeValue), "first run should be hidden");
    CHECK(!ApolloSpoilerRunIsHidden(text, runs[1].rangeValue), "second run should be revealed");
    CHECK(ApolloSpoilerTextHasRevealedRun(text), "text has a revealed run");
    CHECK(!ApolloSpoilerTextHasRevealedRun(Render(@[B(@"x"), H(@"y")], kBodyFont, kBodyColor)), "all hidden");
    CHECK(ApolloSpoilerRuns([[NSAttributedString alloc] initWithString:@"plain"]).count == 0, "no runs in plain text");
}

static void TestRevealsOnlyWhatTheLiveCommentRevealed(void) {
    NSAttributedString *live = Render(@[B(@"In Show A, [anime]"), R(@"the twist"), B(@" Same for Show B [anime]"), H(@"other twist")], kBodyFont, kBodyColor);
    NSAttributedString *copy = Render(@[B(@"In Show A, [anime]"), H(@"the twist"), B(@" Same for Show B [anime]"), H(@"other twist")], kBodyFont, kBodyColor);
    NSAttributedString *result = ApolloSpoilerRevealCopy(copy, @"t1_a", @{@"t1_a": @[live]});
    CHECK(result != nil, "copy should change");
    CHECK([result.string isEqualToString:@"In Show A, [anime] the twist  Same for Show B [anime] SPOILER "],
          "unexpected result: %s", result.string.UTF8String);
    NSArray<NSValue *> *runs = ApolloSpoilerRuns(result);
    CHECK(runs.count == 1, "only the still-hidden spoiler keeps its run, got %lu", (unsigned long)runs.count);
    CHECK(runs.count == 1 && ApolloSpoilerRunIsHidden(result, runs[0].rangeValue), "remaining run stays hidden");
    NSRange twist = [result.string rangeOfString:@"the twist"];
    CHECK([[result attribute:@"NSColor" atIndex:twist.location effectiveRange:NULL] isEqual:kBodyColor], "revealed text uses body color");
}

static void TestCopyAdoptsItsOwnBodyStyle(void) {
    NSAttributedString *live = Render(@[B(@"Before"), R(@"secret"), B(@" after")], kBodyFont, kBodyColor);
    NSAttributedString *copy = Render(@[B(@"Before"), H(@"secret"), B(@" after")], @"share-font", @"share-color");
    NSAttributedString *result = ApolloSpoilerRevealCopy(copy, @"t1_a", @{@"t1_a": @[live]});
    NSRange secret = [result.string rangeOfString:@"secret"];
    CHECK(secret.location != NSNotFound, "secret should be revealed");
    if (secret.location == NSNotFound) return;
    CHECK([[result attribute:@"NSFont" atIndex:secret.location effectiveRange:NULL] isEqual:@"share-font"], "takes the copy's body font");
    CHECK([[result attribute:@"NSColor" atIndex:secret.location effectiveRange:NULL] isEqual:@"share-color"], "takes the copy's body color");
}

static void TestTrailingSpaceDifferenceStillMatches(void) {
    // Select Text keeps a trailing space after a final hidden spoiler that the
    // comment's own text node has trimmed.
    NSMutableAttributedString *live = [Render(@[B(@"Lead"), R(@"end twist")], kBodyFont, kBodyColor) mutableCopy];
    [live deleteCharactersInRange:NSMakeRange(live.length - 1, 1)];
    NSAttributedString *selectText = Render(@[B(@"Lead"), H(@"end twist")], kBodyFont, kBodyColor);
    NSAttributedString *result = ApolloSpoilerRevealCopy(selectText, @"t1_a", @{@"t1_a": @[live]});
    CHECK([result.string containsString:@"end twist"], "final spoiler should be revealed: %s", result.string.UTF8String);
}

static void TestOtherCommentsAreLeftAlone(void) {
    NSAttributedString *live = Render(@[B(@"Comment one"), R(@"twist")], kBodyFont, kBodyColor);
    NSAttributedString *other = Render(@[B(@"Comment two"), H(@"twist")], kBodyFont, kBodyColor);
    CHECK(ApolloSpoilerRevealCopy(other, @"t1_a", @{@"t1_a": @[live]}) == nil, "a different comment body must not change");
    NSAttributedString *moreRuns = Render(@[B(@"Comment one"), H(@"twist"), H(@"extra")], kBodyFont, kBodyColor);
    CHECK(ApolloSpoilerRevealCopy(moreRuns, @"t1_a", @{@"t1_a": @[live]}) == nil, "a different spoiler count must not change");
}

static void TestNothingRevealedMeansNoChange(void) {
    NSAttributedString *live = Render(@[B(@"Same body"), H(@"twist")], kBodyFont, kBodyColor);
    NSAttributedString *copy = Render(@[B(@"Same body"), H(@"twist")], kBodyFont, kBodyColor);
    CHECK(ApolloSpoilerRevealCopy(copy, @"t1_a", @{@"t1_a": @[live]}) == nil, "hidden in the live comment stays hidden in the copy");
    CHECK(ApolloSpoilerRevealCopy(copy, @"t1_a", @{}) == nil, "no revealed texts, no change");
    NSAttributedString *alreadyRevealed = Render(@[B(@"Same body"), R(@"twist")], kBodyFont, kBodyColor);
    CHECK(ApolloSpoilerRevealCopy(alreadyRevealed, @"t1_a", @{@"t1_a": @[alreadyRevealed]}) == nil, "nothing hidden, no change");
}

// The maintainer's repro (PR #1890 review): Alice revealed in comment A, Bob
// still hidden in comment B, same spoiler count and surrounding text. Copying B
// must not pick up Alice, with only A's text on record.
static void TestAnotherCommentsSpoilerIsNeverCopied(void) {
    NSArray<NSArray<NSArray *> *> *leads = @[@[], @[B(@"The winner is")]];
    for (NSArray<NSArray *> *lead in leads) {
        NSMutableArray *revealedA = [lead mutableCopy];
        [revealedA addObject:R(@"Alice")];
        NSMutableArray *hiddenA = [lead mutableCopy];
        [hiddenA addObject:H(@"Alice")];
        NSMutableArray *hiddenB = [lead mutableCopy];
        [hiddenB addObject:H(@"Bob")];
        NSAttributedString *liveA = Render(revealedA, kBodyFont, kBodyColor);
        NSAttributedString *copyA = Render(hiddenA, kBodyFont, kBodyColor);
        NSAttributedString *copyB = Render(hiddenB, kBodyFont, kBodyColor);
        NSDictionary *revealed = @{@"t1_a": @[liveA]};
        const char *label = lead.count ? "with lead text" : "spoiler only";

        CHECK(ApolloSpoilerRevealCopy(copyB, @"t1_b", revealed) == nil,
              "%s: comment B must keep its own spoiler hidden", label);
        CHECK(ApolloSpoilerRevealCopy(copyB, nil, revealed) == nil,
              "%s: a copy with no comment stays hidden", label);
        CHECK(ApolloSpoilerRevealCopy(copyB, @"", revealed) == nil,
              "%s: an empty comment key stays hidden", label);

        NSAttributedString *resultA = ApolloSpoilerRevealCopy(copyA, @"t1_a", revealed);
        CHECK([resultA.string containsString:@"Alice"], "%s: copying A itself reveals Alice: %s",
              label, resultA.string.UTF8String);
        CHECK(![resultA.string containsString:@"SPOILER"], "%s: no pill left in A's copy", label);
    }
}

// Jordan's case (PR #1890 review): comments A and B are both
// "Answer: >!red!<" and only A is revealed. Select Text is tied to the comment
// whose action menu opened it, so B's stays hidden and A's still shows the
// answer; matching by body alone picked A for both.
static void TestSelectTextUsesTheMenusComment(void) {
    NSString *markdown = @"Answer: >!red!<";
    NSAttributedString *liveA = Render(@[B(@"Answer:"), R(@"red")], kBodyFont, kBodyColor);
    NSAttributedString *selectText = Render(@[B(@"Answer:"), H(@"red")], kBodyFont, kBodyColor);
    NSDictionary *revealed = @{@"t1_a": @[liveA]};

    NSString *fromB = ApolloSpoilerCommentForSelectText(markdown, @"t1_b", markdown);
    CHECK([fromB isEqualToString:@"t1_b"], "B's menu ties Select Text to B");
    NSAttributedString *copyB = ApolloSpoilerRevealCopy(selectText, fromB, revealed);
    CHECK(copyB == nil, "Select Text on B stays hidden: %s", copyB.string.UTF8String);

    NSString *fromA = ApolloSpoilerCommentForSelectText(markdown, @"t1_a", markdown);
    NSAttributedString *copyA = ApolloSpoilerRevealCopy(selectText, fromA, revealed);
    CHECK([copyA.string containsString:@"red"] && ![copyA.string containsString:@"SPOILER"],
          "Select Text on A shows the answer: %s", copyA.string.UTF8String);

    // A menu comment whose body isn't the text Select Text shows (the menu
    // was for something else) ties nothing.
    CHECK(ApolloSpoilerCommentForSelectText(markdown, @"t1_a", @"Something else >!x!<") == nil, "other body, no comment");
    CHECK(ApolloSpoilerCommentForSelectText(markdown, nil, markdown) == nil, "no menu comment, no comment");
    CHECK(ApolloSpoilerCommentForSelectText(markdown, @"", markdown) == nil, "empty menu comment, no comment");
    CHECK(ApolloSpoilerCommentForSelectText(nil, @"t1_a", markdown) == nil, "no markdown, no comment");
    CHECK(ApolloSpoilerCommentForSelectText(@"", @"t1_a", @"") == nil, "empty markdown, no comment");
}

// Two text nodes of one comment that look alike (here two spoiler-only
// paragraphs): a spoiler revealed in one must not be recorded, or the other
// would pick it up.
static void TestLookAlikeNodeInTheSameComment(void) {
    NSAttributedString *revealedX = Render(@[R(@"x")], kBodyFont, kBodyColor);
    NSAttributedString *hiddenY = Render(@[H(@"y")], kBodyFont, kBodyColor);
    CHECK(!ApolloSpoilerTextIsUniqueAmong(revealedX, @[hiddenY]),
          "a spoiler-only node is not unique next to another spoiler-only node");
    NSAttributedString *leadX = Render(@[B(@"First:"), R(@"x")], kBodyFont, kBodyColor);
    NSAttributedString *leadY = Render(@[B(@"Second:"), H(@"y")], kBodyFont, kBodyColor);
    CHECK(ApolloSpoilerTextIsUniqueAmong(leadX, @[leadY]), "different text around the spoiler is unique");
    NSAttributedString *twoSpoilers = Render(@[H(@"y"), B(@"and"), H(@"z")], kBodyFont, kBodyColor);
    CHECK(ApolloSpoilerTextIsUniqueAmong(revealedX, @[twoSpoilers]), "a different spoiler count is unique");
    CHECK(ApolloSpoilerTextIsUniqueAmong(revealedX, @[]), "a comment's only node is unique");
}

int main(void) {
    @autoreleasepool {
        TestRunsAndStates();
        TestRevealsOnlyWhatTheLiveCommentRevealed();
        TestCopyAdoptsItsOwnBodyStyle();
        TestTrailingSpaceDifferenceStillMatches();
        TestOtherCommentsAreLeftAlone();
        TestNothingRevealedMeansNoChange();
        TestAnotherCommentsSpoilerIsNeverCopied();
        TestSelectTextUsesTheMenusComment();
        TestLookAlikeNodeInTheSameComment();
    }
    if (sFailures) { fprintf(stderr, "%d failure(s)\n", sFailures); return 1; }
    printf("spoiler reveal tests passed\n");
    return 0;
}
