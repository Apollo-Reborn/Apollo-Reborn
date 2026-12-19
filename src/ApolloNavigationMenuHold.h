#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN
__BEGIN_DECLS

// Press, slide and lift on the navigation buttons that open a Liquid Glass menu
// (•••, Sort, Moderator, …), like UIKit's own menu buttons (issue #1871).
//
// Apollo opens those menus on touch up, when no finger is left to slide. Here a
// short hold runs the button's normal action while the finger is still down.
// UIKit moves the live touch into any menu it presents, so the rest (highlight,
// submenus, picking the row under the finger) is its own, and the same press can
// no longer count as a tap. A tap works exactly as before.
//
// Safe to call repeatedly for the same views.

// A tap and a hold end in the same open menu, so the hold can be brief. It still
// outlasts a slow tap, which must not slide onto the first row (Upvote in a post).
static const NSTimeInterval ApolloNavigationMenuHoldDuration = 0.25;
// UIKit's menu buttons let the finger start sliding right away.
static const CGFloat ApolloNavigationMenuHoldAllowableMovement = 60.0;

// Apollo's own 0.25 s hold on the whole navigation bar (longPressedNavigationBar:,
// which switches light and dark). It would win a press on a menu button and cancel
// ours, so ours has to fail first. It still gets every hold elsewhere on the bar.
BOOL ApolloIsNavigationBarHold(UIGestureRecognizer *gesture);

// The menu buttons inside a navigation item's custom view.
void ApolloNavigationMenuHoldPrepareContent(UIView *_Nullable content);

// One of UIKit's own bar buttons, showing `item`.
void ApolloNavigationMenuHoldPrepareBarButton(UIControl *button, UIBarButtonItem *item);

// A collapsed action pill, which takes the touches for its •••. `menuButton`
// returns that button while the pill is collapsed, else nil.
void ApolloNavigationMenuHoldPreparePill(UIControl *pill, UIButton *_Nullable (^menuButton)(void));

__END_DECLS
NS_ASSUME_NONNULL_END
