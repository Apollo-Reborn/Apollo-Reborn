// Loading spinners sit in the middle of the safe area, across.
//
// Apollo centers its loading spinners on the whole list. Where the safe area is
// uneven side to side, that's off center: on the Duo's cover the rail takes
// 84pt on the right, so the spinner sat 42pt right of the list's middle.
//
//   - Feeds and profile lists show an AutoThemedSpinner over the list while
//     the first page loads, in a 250x200 box in its middle or across the whole
//     list. An AutoThemedSpinner centered on its list draws half the list's
//     left/right safe area difference over. Other spinners keep their place.
//   - The Inbox, the subreddit list, Search and the other screens built on
//     ApolloTableViewController keep a small spinner centered on their view.
//     It moves to the middle of the view's safe area.
//
// Up and down stays where Apollo puts it. Where the safe area is even side to
// side (iPhones, iPads), neither moves.

#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>

#import "ApolloClasses.h"
#import "ApolloCommon.h"
#import "ApolloSwiftRuntime.h"

// The list a spinner draws over: the nearest scroll view above it.
static UIScrollView *ApolloSpinnerList(UIView *spinner) {
    for (UIView *view = spinner.superview; view; view = view.superview) {
        if ([view isKindOfClass:[UIScrollView class]]) return (UIScrollView *)view;
    }
    return nil;
}

// Moves the drawing, not the view: Apollo sets the spinner's frame, and a
// sublayer transform doesn't feed layout.
static void ApolloSpinnerCenterDrawing(UIActivityIndicatorView *spinner) {
    if (!ApolloClassAutoThemedSpinner || ![spinner isKindOfClass:ApolloClassAutoThemedSpinner]) return;
    CGFloat dx = 0;
    UIScrollView *list = spinner.window ? ApolloSpinnerList(spinner) : nil;
    if (list) {
        // The spinner's own safe area is no help: a box in the middle of the
        // list never reaches the rail.
        CGPoint center = [spinner.superview convertPoint:spinner.center toView:list];
        if (fabs(center.x - CGRectGetMidX(list.bounds)) < 1) {
            UIEdgeInsets safe = list.safeAreaInsets;
            dx = (safe.left - safe.right) / 2;
        }
    }
    CATransform3D transform = spinner.layer.sublayerTransform;
    BOOL moved = !CATransform3DIsIdentity(transform);
    if (dx == 0 && !moved) return;
    if (moved && transform.m41 == dx) return;
    spinner.layer.sublayerTransform = dx == 0 ? CATransform3DIdentity : CATransform3DMakeTranslation(dx, 0, 0);
    if (dx != 0) {
        ApolloLog(@"[SpinnerSafeArea] spinner %@ drawn %.1fpt across (list %.0fpt wide, safe left %.0f right %.0f)",
                  NSStringFromCGRect(spinner.frame), dx, CGRectGetWidth(list.bounds),
                  list.safeAreaInsets.left, list.safeAreaInsets.right);
    }
}

// Hooked on UIActivityIndicatorView, not AutoThemedSpinner: a sim build's hook
// on the subclass would freeze the inherited methods other modules hook.
%hook UIActivityIndicatorView
- (void)layoutSubviews {
    %orig;
    ApolloSpinnerCenterDrawing(self);
}

- (void)safeAreaInsetsDidChange {
    %orig;
    ApolloSpinnerCenterDrawing(self);
}

- (void)didMoveToWindow {
    %orig;
    ApolloSpinnerCenterDrawing(self);
}

// A fold or rotation moves the box without resizing it, which skips
// layoutSubviews.
- (void)setCenter:(CGPoint)center {
    %orig;
    ApolloSpinnerCenterDrawing(self);
}

- (void)setFrame:(CGRect)frame {
    %orig;
    ApolloSpinnerCenterDrawing(self);
}
%end

%hook _TtC6Apollo25ApolloTableViewController
- (void)viewDidLayoutSubviews {
    %orig;
    UIViewController *controller = (UIViewController *)self;
    UIView *view = controller.view;
    UIView *spinner = ApolloObjectIvar(controller, "spinner");
    if (![spinner isKindOfClass:[UIActivityIndicatorView class]] || spinner.superview != view) return;
    UIEdgeInsets safe = view.safeAreaInsets;
    CGFloat x = (CGRectGetWidth(view.bounds) + safe.left - safe.right) / 2;
    if (spinner.center.x != x) spinner.center = CGPointMake(x, spinner.center.y);
}
%end

%ctor {
    // Either class missing: those spinners stay where Apollo puts them.
    %init;
    ApolloLog(@"[SpinnerSafeArea] hooks installed: emptyViewSpinner=%d listController=%d",
              ApolloClassAutoThemedSpinner != Nil, ApolloClassApolloTableViewController != Nil);
}
