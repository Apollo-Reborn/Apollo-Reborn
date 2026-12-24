// Issue #1972: on iPhone Duo a multireddit's title read "Multire…". Rebuilds the
// constraints Apollo's JumpBar gives its title (values from the binary, set up
// by sub_10062d5fc), fits the control to its text the way the Liquid Glass title
// does, and runs the production code on it with UIKit's real layout.
#import <UIKit/UIKit.h>

// PRODUCTION_JUMP_BAR_TITLE

static int failures = 0;
static void Check(BOOL passed, NSString *what) {
    printf("%s: %s\n", passed ? "PASS" : "FAIL", what.UTF8String);
    if (!passed) failures++;
}

typedef struct {
    __unsafe_unretained UIView *bar;
    __unsafe_unretained UILabel *name, *second;
    __unsafe_unretained UIImageView *arrow;
} JumpBar;

static NSMutableArray *sAlive;

static NSLayoutConstraint *Pin(id item, NSLayoutAttribute a, NSLayoutRelation relation,
                               id to, NSLayoutAttribute b, CGFloat multiplier, CGFloat constant) {
    return [NSLayoutConstraint constraintWithItem:item attribute:a relatedBy:relation
                                           toItem:to attribute:b multiplier:multiplier constant:constant];
}

static UILabel *Line(NSString *text, UIFont *font) {
    UILabel *label = [UILabel new];
    label.translatesAutoresizingMaskIntoConstraints = NO;
    label.text = text;
    label.font = font;
    return label;
}

static JumpBar MakeJumpBar(NSString *title) {
    UIView *bar = [UIView new];
    bar.translatesAutoresizingMaskIntoConstraints = NO;
    UILabel *name = Line(title, [UIFont boldSystemFontOfSize:15.0]);
    UILabel *second = Line(@"Multireddit", [UIFont systemFontOfSize:12.0]);
    UIImageView *arrow = [UIImageView new];
    arrow.translatesAutoresizingMaskIntoConstraints = NO;
    for (UIView *view in @[name, arrow, second]) [bar addSubview:view];
    [bar addConstraints:@[
        Pin(name, NSLayoutAttributeCenterX, NSLayoutRelationEqual, bar, NSLayoutAttributeCenterX, 1.0, -5.0),
        Pin(name, NSLayoutAttributeCenterY, NSLayoutRelationEqual, bar, NSLayoutAttributeCenterY, 1.0, -9.0),
        Pin(name, NSLayoutAttributeLeading, NSLayoutRelationGreaterThanOrEqual, bar, NSLayoutAttributeLeading, 1.0, 0.0),
        Pin(name, NSLayoutAttributeTrailing, NSLayoutRelationLessThanOrEqual, bar, NSLayoutAttributeTrailing, 1.0, 0.0),
        Pin(arrow, NSLayoutAttributeLeft, NSLayoutRelationEqual, name, NSLayoutAttributeRight, 1.0, 4.0),
        Pin(arrow, NSLayoutAttributeCenterY, NSLayoutRelationEqual, name, NSLayoutAttributeCenterY, 1.0, 1.0),
        Pin(second, NSLayoutAttributeCenterX, NSLayoutRelationEqual, bar, NSLayoutAttributeCenterX, 1.0, 0.0),
        Pin(second, NSLayoutAttributeTop, NSLayoutRelationEqual, name, NSLayoutAttributeBottom, 1.0, 2.0),
        Pin(second, NSLayoutAttributeWidth, NSLayoutRelationLessThanOrEqual, bar, NSLayoutAttributeWidth, 0.9, 0.0),
    ]];
    [bar.heightAnchor constraintEqualToConstant:44.0].active = YES;
    [sAlive addObject:bar];
    return (JumpBar){ bar, name, second, arrow };
}

static void LayOut(JumpBar jump, CGFloat width) {
    [jump.bar.widthAnchor constraintEqualToConstant:width].active = YES;
    [jump.bar setNeedsLayout];
    [jump.bar layoutIfNeeded];
}

static BOOL Fits(UILabel *label) {
    return CGRectGetWidth(label.bounds) >= label.intrinsicContentSize.width - 0.5;
}

int main(void) {
    @autoreleasepool {
        sAlive = [NSMutableArray array];

        // Without the production code, the layout really does cut the line.
        JumpBar stock = MakeJumpBar(@"Apple");
        LayOut(stock, stock.second.intrinsicContentSize.width);
        Check(!Fits(stock.second), @"Apollo's own 90% cap cuts the second line at its text width");

        for (NSString *title in @[@"Apple", @"TV"]) {
            JumpBar jump = MakeJumpBar(title);
            ApolloJumpBarRemoveTitleArrow(jump.bar);
            LayOut(jump, MAX(jump.name.intrinsicContentSize.width, jump.second.intrinsicContentSize.width));
            Check(!jump.arrow.superview, [title stringByAppendingString:@": the triangle is gone"]);
            Check(Fits(jump.second), [title stringByAppendingString:@": Multireddit is not cut"]);
            Check(Fits(jump.name), [title stringByAppendingString:@": the name is not cut"]);
            Check(fabs(CGRectGetMidX(jump.name.frame) - CGRectGetMidX(jump.bar.bounds)) <= 0.5,
                  [title stringByAppendingString:@": the name is centered"]);
        }

        // The line still can't be wider than the title.
        JumpBar narrow = MakeJumpBar(@"TV");
        ApolloJumpBarRemoveTitleArrow(narrow.bar);
        LayOut(narrow, 40.0);
        Check(CGRectGetWidth(narrow.second.bounds) <= 40.5, @"the second line stays inside a narrow title");

        // UIKit moves the title between windows; a second pass changes nothing.
        JumpBar again = MakeJumpBar(@"Apple");
        ApolloJumpBarRemoveTitleArrow(again.bar);
        NSArray *settled = again.bar.constraints;
        ApolloJumpBarRemoveTitleArrow(again.bar);
        Check([again.bar.constraints isEqualToArray:settled], @"running it twice changes nothing more");

        // Only the second line's cap goes: the search field shown while typing keeps its own.
        JumpBar typing = MakeJumpBar(@"Apple");
        UITextField *field = [UITextField new];
        field.translatesAutoresizingMaskIntoConstraints = NO;
        [typing.bar addSubview:field];
        NSLayoutConstraint *fieldCap = Pin(field, NSLayoutAttributeWidth, NSLayoutRelationLessThanOrEqual,
                                           typing.bar, NSLayoutAttributeWidth, 0.9, 0.0);
        fieldCap.active = YES;
        ApolloJumpBarRemoveTitleArrow(typing.bar);
        Check(fieldCap.active, @"the search field's width cap is left alone");

        // With no triangle to remove, the title isn't Apollo's: leave its cap alone.
        JumpBar other = MakeJumpBar(@"Apple");
        [other.arrow removeFromSuperview];
        NSArray *untouched = other.bar.constraints;
        ApolloJumpBarRemoveTitleArrow(other.bar);
        Check([other.bar.constraints isEqualToArray:untouched], @"a title without the triangle is left alone");
    }
    return failures ? 1 : 0;
}
