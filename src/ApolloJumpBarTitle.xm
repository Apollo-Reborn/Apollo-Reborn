// On iPhone Duo the subreddit title remains Apollo's native quick-switcher
// control, without its decorative drop-down triangle. Regular phones keep the
// triangle: it is their only hint that the title can be tapped.

#import <UIKit/UIKit.h>
#import "ApolloCommon.h"

@interface _TtC6Apollo7JumpBar : UIControl
@end

static void ApolloJumpBarRemoveTitleArrow(UIView *jumpBar) {
    // Identify the arrow through its native left-to-title-right constraint instead
    // of reading Swift Optional ivars. The search field and suggestion label
    // have their own constraints and are deliberately left alone.
    UIImageView *arrow = nil;
    UILabel *title = nil;
    for (NSLayoutConstraint *constraint in jumpBar.constraints) {
        if (constraint.firstAttribute == NSLayoutAttributeLeft &&
            constraint.secondAttribute == NSLayoutAttributeRight &&
            [constraint.firstItem isKindOfClass:UIImageView.class] &&
            [constraint.secondItem isKindOfClass:UILabel.class]) {
            arrow = constraint.firstItem;
            title = constraint.secondItem;
            break;
        }
    }
    if (!arrow || arrow.superview != jumpBar || title.superview != jumpBar) return;

    // Apollo offsets the name by five points to center the name + triangle.
    // Recenter the name alone as the control joins the view hierarchy.
    for (NSLayoutConstraint *constraint in jumpBar.constraints) {
        if (constraint.firstItem == title && constraint.secondItem == jumpBar &&
            constraint.firstAttribute == NSLayoutAttributeCenterX &&
            constraint.secondAttribute == NSLayoutAttributeCenterX) {
            constraint.constant = 0.0;
        }
    }

    // Apollo also caps the second line ("Multireddit") at 90% of the control's
    // width. The triangle's space covered the other 10%; without it Liquid
    // Glass fits the control to the text itself, so the cap cut the line to
    // "Multire…". Let it use the full width (a multiplier can't be changed).
    for (NSLayoutConstraint *constraint in jumpBar.constraints) {
        if (constraint.firstAttribute == NSLayoutAttributeWidth &&
            constraint.secondAttribute == NSLayoutAttributeWidth &&
            constraint.secondItem == jumpBar && constraint.multiplier < 1.0 &&
            constraint.relation == NSLayoutRelationLessThanOrEqual &&
            [constraint.firstItem isKindOfClass:UILabel.class]) {
            UILabel *secondLine = constraint.firstItem;
            constraint.active = NO;
            [secondLine.widthAnchor constraintLessThanOrEqualToAnchor:jumpBar.widthAnchor].active = YES;
            break;
        }
    }

    // Detach rather than hide: native quick-switcher state changes toggle the
    // arrow's hidden/alpha properties. Apollo keeps its own reference, so those
    // updates remain safe, but cannot show it or reserve space in the capsule.
    [arrow removeFromSuperview];
}

%hook _TtC6Apollo7JumpBar

- (void)didMoveToWindow {
    %orig;
    // Swift can call the initializer directly, bypassing its Objective-C entry
    // point. UIKit always delivers this lifecycle callback before display.
    if (self.window) ApolloJumpBarRemoveTitleArrow(self);
}

%end

%ctor {
    if (!ApolloDeviceIsDuo()) {
        ApolloLog(@"[JumpBarTitle] not an iPhone Duo; title triangle kept, hook NOT installed");
        return;
    }
    %init;
    ApolloLog(@"[JumpBarTitle] hook installed (Duo: title triangle removed)");
}
