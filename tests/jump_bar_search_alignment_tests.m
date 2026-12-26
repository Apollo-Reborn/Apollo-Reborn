// Issue #1976: in the feed title's subreddit search, the typed text jumped to the
// right edge once there was nothing left to suggest. Puts the search field and
// suggestion label in the states Apollo's JumpBar leaves them in (sub_10062eb60
// for typing, sub_100631470 for deleting a suggestion) and runs the production
// Liquid Glass layout on them.
#import <UIKit/UIKit.h>

// PRODUCTION_JUMP_BAR_SEARCH

static int failures = 0;
static void Check(BOOL passed, NSString *what) {
    printf("%s: %s\n", passed ? "PASS" : "FAIL", what.UTF8String);
    if (!passed) failures++;
}

static const CGFloat kWidth = 200.0, kHeight = 44.0;

typedef struct {
    __unsafe_unretained UIView *bar;
    __unsafe_unretained UITextField *field;
    __unsafe_unretained UILabel *suggestion;
} JumpBar;

static NSMutableArray *sAlive;

static CGFloat TextWidth(NSString *text, UIFont *font) {
    return ceil([text sizeWithAttributes:@{NSFontAttributeName: font}].width);
}

// `suggested` is the rest of the suggested name: nil when Apollo hides the label.
static void SetState(JumpBar jump, NSString *typed, NSString *suggested, NSTextAlignment alignment) {
    jump.field.text = typed;
    jump.field.textAlignment = alignment;
    jump.suggestion.hidden = suggested == nil;
    if (suggested) jump.suggestion.text = suggested;
    CGFloat width = alignment == NSTextAlignmentRight ? TextWidth(typed, jump.field.font) + 1.0 : kWidth;
    jump.field.frame = CGRectMake((kWidth - width) / 2.0, 0, width, kHeight);
}

static JumpBar MakeJumpBar(void) {
    UIView *bar = [[UIView alloc] initWithFrame:CGRectMake(0, 0, kWidth, kHeight)];
    UILabel *suggestion = [[UILabel alloc] initWithFrame:CGRectMake(0, 12, 0, 20)];
    UITextField *field = [UITextField new];
    field.font = suggestion.font = [UIFont systemFontOfSize:17.0];
    field.placeholder = @"Subreddit...";
    [bar addSubview:suggestion];
    [bar addSubview:field];
    [sAlive addObject:bar];
    return (JumpBar){ bar, field, suggestion };
}

// Where the middle of the typed text is drawn, in the bar.
static CGFloat TypedMiddle(JumpBar jump) {
    CGRect frame = jump.field.frame;
    CGFloat half = TextWidth(jump.field.text, jump.field.font) / 2.0;
    if (jump.field.textAlignment == NSTextAlignmentRight) return CGRectGetMaxX(frame) - half;
    if (jump.field.textAlignment == NSTextAlignmentCenter) return CGRectGetMidX(frame);
    return CGRectGetMinX(frame) + half;
}

static BOOL TypedIsCentered(JumpBar jump) {
    return fabs(TypedMiddle(jump) - kWidth / 2.0) <= 1.0;
}

static BOOL PairIsCentered(JumpBar jump) {
    CGFloat left = TypedMiddle(jump) - TextWidth(jump.field.text, jump.field.font) / 2.0;
    return fabs((left + CGRectGetMaxX(jump.suggestion.frame)) / 2.0 - kWidth / 2.0) <= 1.0;
}

int main(void) {
    @autoreleasepool {
        sAlive = [NSMutableArray array];
        JumpBar jump = MakeJumpBar();
        Check(ApolloJumpBarIsSearching(jump.bar), @"the title is in search mode");

        SetState(jump, @"He", @"arthstone", NSTextAlignmentRight);
        ApolloLayoutJumpBarSearchContent(jump.bar);
        Check(PairIsCentered(jump), @"typed text and its suggestion are centered as a pair");
        Check(jump.field.textAlignment == NSTextAlignmentRight, @"the typed text still ends where the suggestion starts");

        // Delete: Apollo hides the label and leaves the field right-aligned.
        SetState(jump, @"He", nil, NSTextAlignmentRight);
        ApolloLayoutJumpBarSearchContent(jump.bar);
        Check(TypedIsCentered(jump), @"deleting the suggestion leaves the typed text centered");
        CGRect settled = jump.field.frame;
        ApolloLayoutJumpBarSearchContent(jump.bar);
        Check(TypedIsCentered(jump) && CGRectEqualToRect(jump.field.frame, settled), @"a second pass moves nothing");

        // The next letter brings a suggestion back.
        SetState(jump, @"Hea", @"rthstone", NSTextAlignmentRight);
        ApolloLayoutJumpBarSearchContent(jump.bar);
        Check(PairIsCentered(jump), @"the next suggestion is centered with the text again");

        // Full name typed: the label stays visible with nothing in it.
        SetState(jump, @"movies", @"", NSTextAlignmentRight);
        ApolloLayoutJumpBarSearchContent(jump.bar);
        Check(TypedIsCentered(jump), @"a name typed in full is centered");

        // Nothing matches: Apollo centers the text itself.
        SetState(jump, @"zzqx", nil, NSTextAlignmentCenter);
        ApolloLayoutJumpBarSearchContent(jump.bar);
        Check(TypedIsCentered(jump), @"text that matches nothing stays centered");
        Check(CGRectGetMinX(jump.field.frame) >= 20.0, @"and keeps its padding in the capsule");

        SetState(jump, @"", nil, NSTextAlignmentCenter);
        ApolloLayoutJumpBarSearchContent(jump.bar);
        Check(fabs(CGRectGetMidX(jump.field.frame) - kWidth / 2.0) <= 1.0, @"the empty field's placeholder is centered");
    }
    return failures ? 1 : 0;
}
