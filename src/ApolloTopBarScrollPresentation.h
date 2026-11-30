#import <UIKit/UIKit.h>

__BEGIN_DECLS

BOOL ApolloSubredditListIsEditing(UINavigationController *controller);

// Duo's native header policy is independent of the bottom-bar preference.
// Pass the destination navigation controller before pushing/installing a
// controller; nil uses its current navigation controller. Safe to reapply.
void ApolloTopBarApplyNativeScrollPolicy(UIViewController *controller,
    UINavigationController *navigationController);
// YES when Hide Header on Scroll has minimized this Duo header and point (bar
// coordinates) lies between the window's top edge and the bar's bottom edge.
BOOL ApolloTopBarMinimizedHeaderContainsPoint(UINavigationBar *bar, CGPoint point);

// Presentation-only companion to the bottom bar's existing scroll policy.
// The caller supplies bottom-bar state; Duo ignores it in favor of its native
// header policy. This module owns no gesture or timer.
void ApolloTopBarSetScrollHidden(UITabBarController *controller, BOOL hidden,
    BOOL animated, NSString *reason);
// A status-bar jump temporarily keeps its return control visible until the
// next real drag, return action, or navigation away. Does not alter settings.
void ApolloTopBarSetScrollToTopActive(UINavigationController *controller, BOOL active);
// Animate a scroll-hidden header back without first removing its presentation.
void ApolloTopBarRevealNavigationController(UINavigationController *controller, NSString *reason);
void ApolloTopBarRestoreNavigationController(UINavigationController *controller);
void ApolloTopBarRevalidateNavigationController(UINavigationController *controller);
void ApolloTopBarRevalidateHeaderView(UIView *view);

// A view of controller's page, pinned below the header, that hides and shows
// with it. Safe to call again with the same view.
void ApolloTopBarSetHeaderAccessory(UIViewController *controller, UIView *view);
// Duo: match the top page's accessory to its header's minimized state.
void ApolloTopBarSyncHeaderAccessory(UINavigationController *navigation, BOOL animated);

__END_DECLS
