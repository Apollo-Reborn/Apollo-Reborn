#import "ApolloDuoSplitView.h"
#import "ipad/ApolloPaneChrome.h"
#import <Foundation/Foundation.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#import <objc/message.h>

#import "ApolloCommon.h"
#import "ApolloAccountSwitcherViewController.h"
#import "ApolloDeviceGeometry.h"
#import "ApolloSwiftRuntime.h"
#import "ApolloState.h"
#import "ApolloNavigationTitleGeometry.h"
#import "ApolloNavigationActions.h"
#import "ApolloNavigationTitlePresentation.h"
#import "ApolloFindInCommentsGlass.h"
#import "ApolloDuoRail.h"
#import "ApolloDuoNavigationGestures.h"
#import "ApolloFrameRate.h"
#import "ApolloForwardSwipeCancellation.h"
#import "ApolloClasses.h"
#import "ApolloSubredditSwitcherSheet.h"
#import "ApolloTabBarStyle.h"
#import "ApolloHolidayTabIcons.h"

/// Helpers for the Posts and account tab long-press shortcuts in Liquid Glass.
static char kApolloTabButtonSetupKey;
static char kApolloFloatingTabItemViewSetupKey;
static char kApolloTabBarApplyingAdaptiveAppearanceKey;
static char kApolloTabBarHasScrubbedAppearanceKey;
static NSUInteger sApolloAccountRailPressGeneration;
static CGPoint sApolloAccountRailPressOrigin;
static __weak UITouch *sApolloAccountRailPressTouch;
static __weak UITabBarController *sApolloAccountRailTabController;
static __weak UIViewController *sApolloAccountRailPreviousTab;
static BOOL sApolloAccountRailSuppressesSelection;

static void ApolloCancelLiquidLensGesture(UITabBar *tabBar);

static void ApolloFinishAccountRailLongPress(void) {
    if (!sApolloAccountRailSuppressesSelection) return;
    UITabBarController *tabs = sApolloAccountRailTabController;
    UIViewController *previous = sApolloAccountRailPreviousTab;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (tabs && previous && [tabs.viewControllers containsObject:previous]) {
            tabs.selectedViewController = previous;
        }
        sApolloAccountRailSuppressesSelection = NO;
        sApolloAccountRailTabController = nil;
        sApolloAccountRailPreviousTab = nil;
    });
}

static NSDictionary *ApolloTitleTextAttributesWithoutForegroundColor(NSDictionary *attributes) {
    if (!attributes[NSForegroundColorAttributeName]) {
        return attributes;
    }

    NSMutableDictionary *cleaned = [attributes mutableCopy];
    [cleaned removeObjectForKey:NSForegroundColorAttributeName];
    return cleaned;
}

static BOOL ApolloScrubTabBarItemStateAppearance(UITabBarItemStateAppearance *stateAppearance) {
    if (!stateAppearance) return NO;

    BOOL changed = NO;
    // Tint Tab Bar Icons owns its normal-state icon color (ApolloTabBarStyle.xm).
    if (stateAppearance.iconColor != nil && !ApolloTabBarIconTintOwnsColor(stateAppearance.iconColor)) {
        stateAppearance.iconColor = nil;
        changed = YES;
    }

    NSDictionary *oldAttributes = stateAppearance.titleTextAttributes;
    NSDictionary *newAttributes = ApolloTitleTextAttributesWithoutForegroundColor(oldAttributes);
    if (newAttributes != oldAttributes) {
        stateAppearance.titleTextAttributes = newAttributes;
        changed = YES;
    }

    return changed;
}

static BOOL ApolloScrubTabBarItemAppearance(UITabBarItemAppearance *itemAppearance) {
    if (!itemAppearance) return NO;

    BOOL changed = NO;
    changed |= ApolloScrubTabBarItemStateAppearance(itemAppearance.normal);
    changed |= ApolloScrubTabBarItemStateAppearance(itemAppearance.selected);
    changed |= ApolloScrubTabBarItemStateAppearance(itemAppearance.disabled);
    changed |= ApolloScrubTabBarItemStateAppearance(itemAppearance.focused);
    return changed;
}

static UITabBarAppearance *ApolloAdaptiveTabBarAppearance(UITabBarAppearance *appearance, BOOL *changedOut) {
    BOOL changed = NO;
    if (!appearance) {
        if (changedOut) {
            *changedOut = NO;
        }
        return nil;
    }

    UITabBarAppearance *workingAppearance = [appearance copy];

    changed |= ApolloScrubTabBarItemAppearance(workingAppearance.stackedLayoutAppearance);
    changed |= ApolloScrubTabBarItemAppearance(workingAppearance.inlineLayoutAppearance);
    changed |= ApolloScrubTabBarItemAppearance(workingAppearance.compactInlineLayoutAppearance);

    if (changedOut) {
        *changedOut = changed;
    }
    return workingAppearance;
}

static UIImage *ApolloTemplateTabBarImage(UIImage *image) {
    if (![image isKindOfClass:[UIImage class]]) return image;
    if (image.renderingMode == UIImageRenderingModeAlwaysTemplate) return image;
    return [image imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
}

// Full-color icons that must not be templated: the profile avatar and Holiday Tab Icons.
static BOOL ApolloTabBarItemUsesProfileAvatarIcon(UITabBarItem *item) {
    return [objc_getAssociatedObject(item, @selector(apollo_profileTabAvatarIconActive)) boolValue] ||
           ApolloHolidayTabIconsShowOnItem(item);
}

static void ApolloApplyAdaptiveTabBarAppearance(UITabBar *tabBar, NSString *reason) {
    if (!IsLiquidGlass() || !tabBar) return;

    NSNumber *isApplying = objc_getAssociatedObject(tabBar, &kApolloTabBarApplyingAdaptiveAppearanceKey);
    if ([isApplying boolValue]) return;

    objc_setAssociatedObject(tabBar, &kApolloTabBarApplyingAdaptiveAppearanceKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    // Preserve `tintColor` — Apollo sets it to the user's theme accent,
    // which drives the selected icon/label once images are templated below.
    // Unselected items stay adaptive via nil `unselectedItemTintColor` +
    // the appearance scrub further down.
    BOOL changed = NO;
    if (tabBar.unselectedItemTintColor != nil) {
        tabBar.unselectedItemTintColor = nil;
        changed = YES;
    }

    for (UITabBarItem *item in tabBar.items) {
        if (ApolloTabBarItemUsesProfileAvatarIcon(item)) continue;

        UIImage *image = ApolloTemplateTabBarImage(item.image);
        if (image != item.image) {
            item.image = image;
            changed = YES;
        }

        UIImage *selectedImage = ApolloTemplateTabBarImage(item.selectedImage);
        if (selectedImage != item.selectedImage) {
            item.selectedImage = selectedImage;
            changed = YES;
        }
    }

    // Only scrub the *appearance objects* once per bar. UIKit internally
    // writes adaptive glyph colors into the appearance during layoutSubviews;
    // if we kept reading + rewriting it we'd undo the system's adaptive
    // decision and freeze the glyphs at a static color. Apollo's hardcoded
    // colors come in through -setStandardAppearance:/-setScrollEdgeAppearance:
    // which we intercept separately, so a single scrub on first attach is
    // enough.
    NSNumber *hasScrubbed = objc_getAssociatedObject(tabBar, &kApolloTabBarHasScrubbedAppearanceKey);
    if (![hasScrubbed boolValue]) {
        objc_setAssociatedObject(tabBar, &kApolloTabBarHasScrubbedAppearanceKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

        BOOL standardChanged = NO;
        UITabBarAppearance *standardAppearance = ApolloAdaptiveTabBarAppearance(tabBar.standardAppearance, &standardChanged);
        if (standardChanged) {
            tabBar.standardAppearance = standardAppearance;
            changed = YES;
        }

        SEL scrollEdgeSelector = @selector(scrollEdgeAppearance);
        SEL setScrollEdgeSelector = @selector(setScrollEdgeAppearance:);
        if ([tabBar respondsToSelector:scrollEdgeSelector] &&
            [tabBar respondsToSelector:setScrollEdgeSelector]) {
            UITabBarAppearance *scrollEdgeAppearance =
                ((id (*)(id, SEL))objc_msgSend)(tabBar, scrollEdgeSelector);
            BOOL scrollEdgeChanged = NO;
            UITabBarAppearance *adaptiveScrollEdgeAppearance = ApolloAdaptiveTabBarAppearance(scrollEdgeAppearance, &scrollEdgeChanged);
            if (scrollEdgeChanged) {
                ((void (*)(id, SEL, id))objc_msgSend)(tabBar, setScrollEdgeSelector,
                                                      adaptiveScrollEdgeAppearance);
                changed = YES;
            }
        }
    }

    if (changed) {
        ApolloLog(@"[LiquidGlassTabBar] Applied adaptive tab bar tint (%@)", reason ?: @"unknown");
    }

    objc_setAssociatedObject(tabBar, &kApolloTabBarApplyingAdaptiveAppearanceKey, @NO, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

// Walks up the view hierarchy to find the containing UITabBar
static UITabBar *FindAncestorTabBar(UIView *view) {
    while (view && ![view isKindOfClass:[UITabBar class]]) {
        view = view.superview;
    }
    return (UITabBar *)view;
}

static id ApolloSendObjectReturningSelector(id target, SEL selector) {
    if (!target || !selector || ![target respondsToSelector:selector]) return nil;
    id (*send)(id, SEL) = (id (*)(id, SEL))objc_msgSend;
    return send(target, selector);
}

static UITabBarItem *ApolloLinkedTabBarItemForObject(id object) {
    if ([object isKindOfClass:[UITabBarItem class]]) {
        return (UITabBarItem *)object;
    }

    id linkedItem = ApolloSendObjectReturningSelector(object, @selector(_linkedTabBarItem));
    if ([linkedItem isKindOfClass:[UITabBarItem class]]) {
        return (UITabBarItem *)linkedItem;
    }

    return nil;
}

static UITabBarItem *ApolloTabBarItemForTabView(UIView *view) {
    if (!view) return nil;

    id item = ApolloSendObjectReturningSelector(view, @selector(item));
    return ApolloLinkedTabBarItemForObject(item);
}

static UITabBarItem *ApolloTabBarItemForButtonInTabBar(UIView *button, UITabBar *tabBar) {
    if (!button || !tabBar) return nil;

    SEL tabBarButtonSelector = @selector(_tabBarButton);
    for (UITabBarItem *item in tabBar.items) {
        id tabBarButton = ApolloSendObjectReturningSelector(item, tabBarButtonSelector);
        if (tabBarButton == button) {
            return item;
        }

        id itemView = ApolloObjectIvar(item, "_view");
        if (itemView == button) {
            return item;
        }
    }

    return nil;
}

static UITabBar *ApolloTabBarForTabObject(id tabObject) {
    id tabBarController = ApolloSendObjectReturningSelector(tabObject, @selector(tabBarController));
    if ([tabBarController isKindOfClass:[UITabBarController class]]) {
        return [(UITabBarController *)tabBarController tabBar];
    }
    return nil;
}

static UITabBar *ApolloTabBarForTabView(UIView *view) {
    UITabBar *tabBar = FindAncestorTabBar(view);
    if (!tabBar) {
        id tabObject = ApolloSendObjectReturningSelector(view, @selector(item));
        tabBar = ApolloTabBarForTabObject(tabObject);
    }
    return tabBar;
}

// Native floating bars can expose a visual copy without an item pointer.
// Retain Duo's accessible Account identity for those copies; vertical rail
// hit testing remains owned by the window touch observer below.
static NSInteger ApolloTabShortcutIndexForView(UIView *view) {
    UITabBar *tabBar = ApolloTabBarForTabView(view);
    UITabBarItem *item = ApolloTabBarItemForButtonInTabBar(view, tabBar)
        ?: ApolloTabBarItemForTabView(view);
    NSArray<UITabBarItem *> *items = tabBar.items;
    if (item && item == items.firstObject) return 0;
    if (item && items.count > 2 && item == items[2]) return 2;
    NSString *accessibilityName = [(view.accessibilityLabel.lowercaseString ?: @"")
        stringByAppendingFormat:@" %@", view.accessibilityIdentifier.lowercaseString ?: @""];
    if ([accessibilityName containsString:@"account"] || [accessibilityName containsString:@"profile"]) return 2;
    return NSNotFound;
}

// The Account tab's ProfileViewController, whose accounts bar button presents
// Apollo's account manager. sourceWindow is the scene the user is in; the
// app-wide key window / first visible window is only a fallback.
static UIViewController *ApolloProfileViewControllerForWindow(UIWindow *sourceWindow,
                                                              UITabBarController **outTabBarController) {
    UIWindow *lastKeyWindow = sourceWindow ?: ApolloKeyWindow();
    if (!lastKeyWindow) {
        for (UIWindow *window in ApolloAllWindows()) {
            if (!window.hidden && window.alpha > 0.01) {
                lastKeyWindow = window;
                break;
            }
        }
    }

    if (!lastKeyWindow) {
        return nil;
    }

    Class profileVCClass = ApolloClassProfileViewController;
    UIViewController *rootVC = lastKeyWindow.rootViewController;

    UITabBarController *tabBarController = nil;
    // The source window's own scene first: with two iPad windows the app-wide
    // lookup can answer with the other window's tabs, and Accounts would
    // open there.
    id mainTabs = ApolloMainTabBarControllerForScene(lastKeyWindow.windowScene);
    if ([mainTabs isKindOfClass:[UITabBarController class]]) {
        tabBarController = (UITabBarController *)mainTabs;
    }
    if (!tabBarController && [rootVC isKindOfClass:[UITabBarController class]]) {
        tabBarController = (UITabBarController *)rootVC;
    } else if (!tabBarController && [rootVC.presentedViewController isKindOfClass:[UITabBarController class]]) {
        tabBarController = (UITabBarController *)rootVC.presentedViewController;
    }

    UIViewController *profileVC = nil;
    if (tabBarController) {
        for (UIViewController *vc in tabBarController.viewControllers) {
            // Every column: with the iPad pane layout the profile screen can sit
            // in either the primary or the detail stack.
            for (UINavigationController *navController in ApolloAllNavigationControllersForTabChild(vc)) {
                // Unfolding a Duo moves the native root out of the outer stack.
                // Read the retained root directly: an inactive split host may
                // not have loaded its child controllers yet. This must not
                // select Account or load its view just to open the switcher.
                UIViewController *root = ApolloDuoSplitRootController(navController);
                if ([root isMemberOfClass:profileVCClass]) {
                    profileVC = root;
                    break;
                }
                // Search through the entire navigation stack, not just topViewController
                for (UIViewController *stackVC in navController.viewControllers) {
                    if ([stackVC isMemberOfClass:profileVCClass]) {
                        profileVC = stackVC;
                        break;
                    }
                }
                if (profileVC) break;
            }
            if (profileVC) break;
            if ([vc isMemberOfClass:profileVCClass]) {
                profileVC = vc;
                break;
            }
        }
    }
    if (outTabBarController) *outTabBarController = tabBarController;
    return profileVC;
}

// Opens Apollo's account switcher by invoking ProfileViewController's bar button action.
// sourceWindow is the window of the long-pressed tab button (the scene the user is in).
static void OpenAccountManager(UIWindow *sourceWindow) {
    static CFTimeInterval lastOpen = 0;
    CFTimeInterval now = CACurrentMediaTime();
    if (now - lastOpen < 0.75) {
        return;
    }
    lastOpen = now;

    UITabBarController *tabBarController = nil;
    UIViewController *profileVC = ApolloProfileViewControllerForWindow(sourceWindow, &tabBarController);
    if (profileVC && [profileVC respondsToSelector:@selector(accountsBarButtonItemTappedWithSender:)]) {
        // A long press begins on the Profile tab button but should only open
        // the switcher. Preserve the tab that was visible before UIKit's
        // continuous-selection recognizer handles the eventual finger-up.
        sApolloAccountRailTabController = tabBarController;
        sApolloAccountRailPreviousTab = tabBarController.selectedViewController;
        sApolloAccountRailSuppressesSelection = sApolloAccountRailPreviousTab != nil;
        [profileVC performSelector:@selector(accountsBarButtonItemTappedWithSender:) withObject:nil];
        UIImpactFeedbackGenerator *feedback = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium];
        [feedback impactOccurred];
    } else {
        ApolloLog(@"[LiquidGlassTabBar] Unable to find ProfileViewController for account manager");
    }
}

BOOL ApolloOpenAccountManager(UIWindow *sourceWindow) {
    // Same bar button as the tab long press, without the long press's tab
    // selection guard: the caller here is a button, not a held tab.
    UIViewController *profileVC = ApolloProfileViewControllerForWindow(sourceWindow, NULL);
    if (![profileVC respondsToSelector:@selector(accountsBarButtonItemTappedWithSender:)]) {
        ApolloLog(@"[AccountSwitcher] Unable to find ProfileViewController to open Accounts");
        return NO;
    }
    [profileVC performSelector:@selector(accountsBarButtonItemTappedWithSender:) withObject:nil];
    return YES;
}

// Horizontal Posts/Account buttons own recognizers; the vertical rail uses the
// touch observer below. Reject before recognition so the unused recognizer
// cannot cancel the rail touch before its hold timer fires.
@interface ApolloTabShortcutGestureDelegate : NSObject <UIGestureRecognizerDelegate>
@end

@implementation ApolloTabShortcutGestureDelegate
- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)recognizer {
    if (!IsLiquidGlass() || ApolloDuoRailHasVisibleSideBar()) return NO;
    return ApolloTabShortcutIndexForView(recognizer.view) != NSNotFound;
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)recognizer
        shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)other {
    // UIKit's Liquid Lens begins before our hold. Let both recognize until
    // the Account handler cancels the lens and opens the switcher.
    return YES;
}
@end

static void ApolloInstallTabShortcutLongPress(UIView *view, const void *setupKey) {
    if (!IsLiquidGlass() || !view.window) return;
    if (objc_getAssociatedObject(view, setupKey)) return;
    objc_setAssociatedObject(view, setupKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    UILongPressGestureRecognizer *longPress = [[UILongPressGestureRecognizer alloc]
        initWithTarget:view action:@selector(apollo_tabButtonLongPressed:)];
    longPress.minimumPressDuration = 0.5;
    static ApolloTabShortcutGestureDelegate *delegate;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ delegate = [ApolloTabShortcutGestureDelegate new]; });
    longPress.delegate = delegate;
    [view addGestureRecognizer:longPress];
}

// UIKit hosts the Duo rail outside the legacy tab button's touch hierarchy.
// Observe that rail's touches directly; adding recognizers to the window or
// root view also consumes unrelated holds in posts, text, and context menus.
static void ApolloCollectVerticalTabButtonFrames(UIView *view, UIWindow *window,
                                                 NSMutableArray<NSValue *> *frames) {
    if (view.hidden || view.alpha <= 0.01) return;
    if ([NSStringFromClass(view.class) isEqualToString:@"_UITabButton"]
        && CGRectGetHeight(view.bounds) > CGRectGetWidth(view.bounds)) {
        CGRect frame = [view convertRect:view.bounds toView:window];
        if (CGRectIntersectsRect(frame, window.bounds)) {
            [frames addObject:[NSValue valueWithCGRect:frame]];
        }
        return;
    }
    for (UIView *subview in view.subviews) {
        ApolloCollectVerticalTabButtonFrames(subview, window, frames);
    }
}

// Index of the rail's Posts (0) or Account (2) button under point, else NSNotFound.
static NSInteger ApolloWindowRailShortcutIndexAtPoint(UIWindow *window, CGPoint point) {
    if (!window || !ApolloDuoRailHasVisibleSideBar()
        || point.x < CGRectGetWidth(window.bounds) * 0.75) return NSNotFound;
    UITabBarController *tabs = (id)ApolloMainTabBarController();
    if (![tabs isKindOfClass:UITabBarController.class]
        || tabs.viewIfLoaded.window != window || tabs.presentedViewController) return NSNotFound;

    NSMutableArray<NSValue *> *rawFrames = [NSMutableArray array];
    ApolloCollectVerticalTabButtonFrames(window, window, rawFrames);
    [rawFrames sortUsingComparator:^NSComparisonResult(NSValue *left, NSValue *right) {
        CGFloat a = CGRectGetMidY(left.CGRectValue), b = CGRectGetMidY(right.CGRectValue);
        return a < b ? NSOrderedAscending : (a > b ? NSOrderedDescending : NSOrderedSame);
    }];
    NSMutableArray<NSValue *> *frames = [NSMutableArray array];
    for (NSValue *candidate in rawFrames) {
        CGRect frame = candidate.CGRectValue;
        CGRect previous = frames.lastObject.CGRectValue;
        if (frames.count && fabs(CGRectGetMidY(frame) - CGRectGetMidY(previous)) <= 3.0) {
            frames[frames.count - 1] = [NSValue valueWithCGRect:CGRectUnion(previous, frame)];
        } else {
            [frames addObject:candidate];
        }
    }
    // Normal and selected-content copies share a center. Require the touch to
    // be inside the button, not merely at its Y position in the feed.
    if (frames.count != 5) return NSNotFound;
    if (CGRectContainsPoint(frames[0].CGRectValue, point)) return 0;
    if (CGRectContainsPoint(frames[2].CGRectValue, point)) return 2;
    return NSNotFound;
}

static void ApolloHandleTabShortcutLongPress(UIView *view, UILongPressGestureRecognizer *recognizer) {
    if (recognizer.state == UIGestureRecognizerStateEnded
        || recognizer.state == UIGestureRecognizerStateCancelled
        || recognizer.state == UIGestureRecognizerStateFailed) {
        ApolloFinishAccountRailLongPress();
        return;
    }
    if (recognizer.state != UIGestureRecognizerStateBegan) {
        return;
    }

    // The vertical rail is handled by sendEvent: below, including finger-up.
    if (ApolloDuoRailHasVisibleSideBar()) return;
    UITabBar *tabBar = ApolloTabBarForTabView(view);
    NSInteger shortcutIndex = ApolloTabShortcutIndexForView(view);
    if (shortcutIndex == 0) {
        ApolloCancelLiquidLensGesture(tabBar);
        if (ApolloPresentPostsTabSubredditSheet(view.window)) {
            UIImpactFeedbackGenerator *feedback = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium];
            [feedback impactOccurred];
        }
    } else if (shortcutIndex == 2) {
        ApolloCancelLiquidLensGesture(tabBar);
        OpenAccountManager(view.window);
    }
}

static UIGestureRecognizer *ApolloFindLiquidLensGesture(UITabBar *tabBar) {
    for (UIGestureRecognizer *gesture in tabBar.gestureRecognizers) {
        if ([gesture isKindOfClass:ApolloClassUIContinuousSelectionGestureRecognizer]) {
            return gesture;
        }
    }
    return nil;
}

// Cancel Liquid Lens gesture recognizer to prevent it interfering with our long-press gesture
static void ApolloCancelLiquidLensGesture(UITabBar *tabBar) {
    UIGestureRecognizer *liquidLens = ApolloFindLiquidLensGesture(tabBar);
    if (!liquidLens) return;
    liquidLens.enabled = NO;
    liquidLens.enabled = YES;
}

// Opt-in (sTabBarSwipeNavigation): Liquid Glass's Liquid Lens and Apollo's
// tab bar swipe both start on a drag along the bar; the lens waits for
// Apollo's pan to fail. That can't be undone, so the setting needs a relaunch.
// On the Duo the lens sits on a platter outside the UITabBar (the side rail),
// so the pan moves to whichever view hosts the visible lens.
static char kApolloTabBarSwipeLensWiredKey;

// Apollo reads its pan along x (rightward is Back). On a vertical bar it reads
// y instead: down is Back, up is Forward.
@interface ApolloTabBarSwipePanGestureRecognizer : UIPanGestureRecognizer
@end

@implementation ApolloTabBarSwipePanGestureRecognizer
static BOOL ApolloTabBarSwipeAlongY(UIGestureRecognizer *pan) {
    CGRect bounds = pan.view.bounds;
    return CGRectGetHeight(bounds) > CGRectGetWidth(bounds);
}
- (CGPoint)translationInView:(UIView *)view {
    CGPoint translation = [super translationInView:view];
    return ApolloTabBarSwipeAlongY(self) ? CGPointMake(translation.y, translation.x) : translation;
}
- (CGPoint)velocityInView:(UIView *)view {
    CGPoint velocity = [super velocityInView:view];
    return ApolloTabBarSwipeAlongY(self) ? CGPointMake(velocity.y, velocity.x) : velocity;
}
@end

// The Duo's floating bars, a few levels under the tab bar controller's view.
static UIView *ApolloFindFloatingBarContainer(UIView *view, NSUInteger depth) {
    for (UIView *subview in view.subviews) {
        if (strstr(class_getName(subview.class), "FloatingBarContainer")) return subview;
        UIView *found = depth > 1 ? ApolloFindFloatingBarContainer(subview, depth - 1) : nil;
        if (found) return found;
    }
    return nil;
}

static void ApolloCollectLiquidLensGestures(UIView *view, NSMutableArray<UIGestureRecognizer *> *lenses) {
    for (UIGestureRecognizer *gesture in view.gestureRecognizers) {
        if ([gesture isKindOfClass:ApolloClassUIContinuousSelectionGestureRecognizer]) [lenses addObject:gesture];
    }
    for (UIView *subview in view.subviews) ApolloCollectLiquidLensGestures(subview, lenses);
}

static void ApolloPrioritizeSwipeNavigationOverLiquidLens(UITabBarController *tabBarController) {
    if (!IsLiquidGlass() || !sTabBarSwipeNavigation || !tabBarController.isViewLoaded
        || !ApolloClassUIContinuousSelectionGestureRecognizer) return;

    UIPanGestureRecognizer *panGesture = ApolloObjectIvar(tabBarController, "tabBarPanGestureRecognizer");
    if (![panGesture isKindOfClass:[UIPanGestureRecognizer class]]) return;

    // Steady state: the pan already sits beside a lens that waits for it.
    UIView *current = panGesture.view;
    if (current.window && !current.hidden) {
        for (UIGestureRecognizer *gesture in current.gestureRecognizers) {
            if ([gesture isKindOfClass:ApolloClassUIContinuousSelectionGestureRecognizer]
                && objc_getAssociatedObject(gesture, &kApolloTabBarSwipeLensWiredKey)) return;
        }
    }

    UITabBar *tabBar = tabBarController.tabBar;
    NSMutableArray<UIGestureRecognizer *> *lenses = [NSMutableArray array];
    UIGestureRecognizer *barLens = ApolloFindLiquidLensGesture(tabBar);
    if (barLens) [lenses addObject:barLens];
    BOOL duo = ApolloDeviceIsDuo();
    UIView *floatingBars = duo ? ApolloFindFloatingBarContainer(tabBarController.view, 3) : nil;
    if (floatingBars) ApolloCollectLiquidLensGestures(floatingBars, lenses);
    if (lenses.count == 0) return; // not laid out yet

    UIGestureRecognizer *visibleLens = nil;
    for (UIGestureRecognizer *lens in lenses) {
        UIView *view = lens.view;
        if (view.window && !view.hidden && !CGRectIsEmpty(view.bounds)) {
            visibleLens = lens;
            break;
        }
    }
    UIView *host = !visibleLens || [visibleLens.view isDescendantOfView:tabBar] ? tabBar : visibleLens.view;
    // Moving a pan mid-swipe resets it without a Cancelled; the next layout moves it.
    UIGestureRecognizerState panState = panGesture.state;
    BOOL swiping = panState == UIGestureRecognizerStateBegan || panState == UIGestureRecognizerStateChanged;
    if (duo && !swiping && panGesture.view != host) {
        [host addGestureRecognizer:panGesture];
        ApolloLog(@"[LiquidGlassTabBar] Swipe-nav pan moved to %@ (%.0fx%.0f)", NSStringFromClass(host.class),
                  CGRectGetWidth(host.bounds), CGRectGetHeight(host.bounds));
    }
    if (duo && object_getClass(panGesture) == UIPanGestureRecognizer.class) {
        object_setClass(panGesture, ApolloTabBarSwipePanGestureRecognizer.class);
    }

    for (UIGestureRecognizer *lens in lenses) {
        if (objc_getAssociatedObject(lens, &kApolloTabBarSwipeLensWiredKey)) continue;
        [lens requireGestureRecognizerToFail:panGesture];
        objc_setAssociatedObject(lens, &kApolloTabBarSwipeLensWiredKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        ApolloLog(@"[LiquidGlassTabBar] Wired Liquid Lens on %@ to require Apollo's swipe-nav pan to fail first (opt-in)",
                  NSStringFromClass(lens.view.class));
    }
}

// UIKit moves the lens after the tab bar controller's layout, so look again
// on the next turn and once things settle.
static char kApolloTabBarSwipeCheckPendingKey;

void ApolloTabBarSwipeScheduleLensCheck(UITabBarController *tabBarController) {
    // Only the Duo's lens moves.
    if (!IsLiquidGlass() || !sTabBarSwipeNavigation || !ApolloDeviceIsDuo()
        || !ApolloObjectIvar(tabBarController, "tabBarPanGestureRecognizer")) return;
    ApolloPrioritizeSwipeNavigationOverLiquidLens(tabBarController);
    if (objc_getAssociatedObject(tabBarController, &kApolloTabBarSwipeCheckPendingKey)) return;
    objc_setAssociatedObject(tabBarController, &kApolloTabBarSwipeCheckPendingKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    __weak UITabBarController *weakTabs = tabBarController;
    dispatch_async(dispatch_get_main_queue(), ^{
        ApolloPrioritizeSwipeNavigationOverLiquidLens(weakTabs);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.4 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            UITabBarController *tabs = weakTabs;
            if (!tabs) return;
            objc_setAssociatedObject(tabs, &kApolloTabBarSwipeCheckPendingKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            ApolloPrioritizeSwipeNavigationOverLiquidLens(tabs);
        });
    });
}

@interface _UITabButton : UIView
@property (nonatomic, getter=isHighlighted) BOOL highlighted;
@end

@interface _UIFloatingTabBarItemView : UIView
@end

@interface _UIBarBackground : UIView
@end

@interface _UITAMICAdaptorView : UIView
@end

static void ApolloInsetLiquidGlassTabBadges(UIView *tabButton) {
    if (!IsLiquidGlass() || !tabButton.window) return;

    Class badgeClass = ApolloClassUIBarBadgeView;
    if (!badgeClass) return;

    // iOS 26 renders both a normal and selected-content copy of each tab item.
    // The selected copy is scaled to 116% inside a clipping glass platter, so
    // UIKit's legacy badge origin (y=2) loses roughly four pixels at the top.
    // _UITabButton owns these child frames; correct them after its layout pass
    // with an absolute, idempotent inset rather than allowing repeated drift.
    for (UIView *subview in tabButton.subviews) {
        if (![subview isKindOfClass:badgeClass]) continue;
        CGRect frame = subview.frame;
        if (frame.origin.y >= 6.0) continue;
        frame.origin.y = 6.0;
        subview.frame = frame;
    }
}

%hook UITabBarItem

- (void)setImage:(UIImage *)image {
    if (IsLiquidGlass() && !ApolloTabBarItemUsesProfileAvatarIcon(self)) {
        image = ApolloTemplateTabBarImage(image);
    }
    %orig(image);
}

- (void)setSelectedImage:(UIImage *)selectedImage {
    if (IsLiquidGlass() && !ApolloTabBarItemUsesProfileAvatarIcon(self)) {
        selectedImage = ApolloTemplateTabBarImage(selectedImage);
    }
    %orig(selectedImage);
}

%end

%hook UITabBar

- (void)tintColorDidChange {
    %orig;
    // A popup dims inherited tint independently of the press highlight. Keep
    // the selected tab's accent when the Glass lens returns to it; the popup
    // backdrop still dims the screen and normal pressed feedback is untouched.
    if (IsLiquidGlass() && self.tintAdjustmentMode == UIViewTintAdjustmentModeDimmed) {
        self.tintAdjustmentMode = UIViewTintAdjustmentModeNormal;
    }
}

- (void)didMoveToWindow {
    %orig;
    ApolloApplyAdaptiveTabBarAppearance(self, @"didMoveToWindow");
}

- (void)setItems:(NSArray<UITabBarItem *> *)items animated:(BOOL)animated {
    %orig(items, animated);
    ApolloApplyAdaptiveTabBarAppearance(self, @"setItems:animated:");
}

- (void)setUnselectedItemTintColor:(UIColor *)unselectedItemTintColor {
    if (IsLiquidGlass()) {
        unselectedItemTintColor = nil;
    }
    %orig(unselectedItemTintColor);
}

- (void)setStandardAppearance:(UITabBarAppearance *)standardAppearance {
    if (IsLiquidGlass()) {
        BOOL ignored = NO;
        standardAppearance = ApolloAdaptiveTabBarAppearance(standardAppearance, &ignored);
        // Explicit setter (Apollo / theme switch) supersedes our prior scrub.
        // Clear the once-flag so the next didMoveToWindow / setItems pass can
        // re-evaluate the new appearance object exactly once.
        objc_setAssociatedObject(self, &kApolloTabBarHasScrubbedAppearanceKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    %orig(standardAppearance);
}

- (void)setScrollEdgeAppearance:(UITabBarAppearance *)scrollEdgeAppearance {
    if (IsLiquidGlass()) {
        BOOL ignored = NO;
        scrollEdgeAppearance = ApolloAdaptiveTabBarAppearance(scrollEdgeAppearance, &ignored);
        objc_setAssociatedObject(self, &kApolloTabBarHasScrubbedAppearanceKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    %orig(scrollEdgeAppearance);
}

%end

%hook UIApplication

- (void)sendEvent:(UIEvent *)event {
    %orig(event);
    if (!IsLiquidGlass() || event.type != UIEventTypeTouches) return;

    NSSet<UITouch *> *touches = event.allTouches;
    UITouch *trackedTouch = sApolloAccountRailPressTouch;
    UITouch *touch = trackedTouch && [touches containsObject:trackedTouch]
        ? trackedTouch : touches.anyObject;
    if (touches.count > 1) ++sApolloAccountRailPressGeneration;
    UIWindow *window = touch.window;
    if (!touch || !window) return;

    CGPoint point = [touch locationInView:window];
    switch (touch.phase) {
        case UITouchPhaseBegan: {
            NSInteger shortcutIndex = touches.count == 1
                ? ApolloWindowRailShortcutIndexAtPoint(window, point) : NSNotFound;
            if (shortcutIndex == NSNotFound) return;
            NSUInteger generation = ++sApolloAccountRailPressGeneration;
            sApolloAccountRailPressTouch = touch;
            sApolloAccountRailPressOrigin = point;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                UITouch *currentTouch = sApolloAccountRailPressTouch;
                if (generation != sApolloAccountRailPressGeneration || currentTouch != touch) return;
                UITouchPhase phase = currentTouch.phase;
                if (phase == UITouchPhaseEnded || phase == UITouchPhaseCancelled) return;
                CGPoint current = [currentTouch locationInView:window];
                if (hypot(current.x - sApolloAccountRailPressOrigin.x,
                          current.y - sApolloAccountRailPressOrigin.y) > 12.0) return;
                if (shortcutIndex == 0) {
                    os_log_debug(ApolloFixLog(), "[ApolloFix] [LiquidGlassTabBar] Posts touch hold opening subreddit switcher");
                    if (ApolloPresentPostsTabSubredditSheet(window)) {
                        ApolloPostsTabHoldConsumesTap = YES;
                        [[[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium] impactOccurred];
                    }
                    return;
                }
                os_log_debug(ApolloFixLog(), "[ApolloFix] [LiquidGlassTabBar] Profile touch hold opening account switcher");
                OpenAccountManager(window);
            });
            break;
        }
        case UITouchPhaseMoved:
            if (touch == sApolloAccountRailPressTouch
                && hypot(point.x - sApolloAccountRailPressOrigin.x,
                         point.y - sApolloAccountRailPressOrigin.y) > 12.0) {
                ++sApolloAccountRailPressGeneration;
                // Keep tracking until finger-up so a hold that already opened
                // Accounts always clears its temporary selection guard.
            }
            break;
        case UITouchPhaseEnded:
        case UITouchPhaseCancelled:
            if (touch == sApolloAccountRailPressTouch) {
                ++sApolloAccountRailPressGeneration;
                sApolloAccountRailPressTouch = nil;
                ApolloFinishAccountRailLongPress();
                // The tab's tap from this lift may arrive after this event.
                if (ApolloPostsTabHoldConsumesTap) {
                    dispatch_async(dispatch_get_main_queue(), ^{ ApolloPostsTabHoldConsumesTap = NO; });
                }
            }
            break;
        default:
            break;
    }
}

%end

%hook UITabBarController

- (void)setSelectedViewController:(UIViewController *)selectedViewController {
    if (sApolloAccountRailSuppressesSelection && self == sApolloAccountRailTabController
        && self.viewControllers.count > 2 && selectedViewController == self.viewControllers[2]
        && selectedViewController != sApolloAccountRailPreviousTab) {
        os_log_debug(ApolloFixLog(), "[ApolloFix] [LiquidGlassTabBar] Ignored Profile selection after account long press");
        return;
    }
    %orig(selectedViewController);
}

- (void)setSelectedIndex:(NSUInteger)selectedIndex {
    UIViewController *candidate = selectedIndex < self.viewControllers.count
        ? self.viewControllers[selectedIndex] : nil;
    if (sApolloAccountRailSuppressesSelection && self == sApolloAccountRailTabController
        && selectedIndex == 2 && candidate != sApolloAccountRailPreviousTab) {
        os_log_debug(ApolloFixLog(), "[ApolloFix] [LiquidGlassTabBar] Ignored Profile index after account long press");
        return;
    }
    %orig(selectedIndex);
}

- (void)viewDidLoad {
    %orig;
    ApolloApplyAdaptiveTabBarAppearance(self.tabBar, @"tabBarController viewDidLoad");
    ApolloPrioritizeSwipeNavigationOverLiquidLens(self);
}

- (void)viewWillAppear:(BOOL)animated {
    %orig(animated);
    ApolloApplyAdaptiveTabBarAppearance(self.tabBar, @"tabBarController viewWillAppear:");
    ApolloPrioritizeSwipeNavigationOverLiquidLens(self);
}

%end

%hook _TtC6Apollo22ApolloTabBarController

- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)recognizer {
    // Decide here: a recognized pan holds Liquid Lens up. No swipe while the
    // Duo changes pose; with the setting off, the rail keeps its native drag.
    if (recognizer == ApolloObjectIvar(self, "tabBarPanGestureRecognizer")
        && (ApolloDuoSplitIsResizing() || (!sTabBarSwipeNavigation && !ApolloDuoAllowsTabBarScrollHiding()))) {
        return NO;
    }
    return %orig(recognizer);
}

// With the Duo's columns the split's pane drags run the swipe; Apollo's
// handler would navigate the tab's whole stack.
- (void)tabBarPanned:(UIPanGestureRecognizer *)pan {
    ApolloFullFrameRateFollowGesture(pan, 0.5);
    UIViewController *selected = ((UITabBarController *)self).selectedViewController;
    UINavigationController *outer = [selected isKindOfClass:UINavigationController.class] ? (id)selected : nil;
    if (ApolloDuoTabBarSwipePanned(outer, pan)) return;
    // A released forward peek keeps Apollo's forward pages.
    if (pan.state == UIGestureRecognizerStateBegan) ApolloForwardSwipeNoteSource(outer);
    ApolloDuoRunTabBarPanHandler(outer, pan, ^{ %orig(pan); });
}

%end

%hook _UITabButton

- (void)layoutSubviews {
    %orig;
    ApolloInsetLiquidGlassTabBadges(self);
}

- (void)didMoveToWindow {
    %orig;

    ApolloInstallTabShortcutLongPress(self, &kApolloTabButtonSetupKey);

    // Toggle 'highlighted' to trigger Liquid Glass tab bar to re-layout labels correctly
    BOOL wasHighlighted = self.highlighted;
    self.highlighted = YES;
    self.highlighted = wasHighlighted;
}

%new
- (void)apollo_tabButtonLongPressed:(UILongPressGestureRecognizer *)recognizer {
    ApolloHandleTabShortcutLongPress(self, recognizer);
}


%end

%hook _UIFloatingTabBarItemView

- (void)didMoveToWindow {
    %orig;
    ApolloInstallTabShortcutLongPress(self, &kApolloFloatingTabItemViewSetupKey);
}

%new
- (void)apollo_tabButtonLongPressed:(UILongPressGestureRecognizer *)recognizer {
    ApolloHandleTabShortcutLongPress(self, recognizer);
}


%end

// Fix opaque navigation bar background in dark mode on iOS 26 Liquid Glass
%hook _UIBarBackground

- (void)didAddSubview:(UIView *)subview {
    %orig;
    if (!IsLiquidGlass()) return;

    if ([subview isKindOfClass:[UIImageView class]]) {
        subview.hidden = YES;
    }
}

%end

// Fix nav bar button height misalignment on iOS 26 Liquid Glass
// UIButtons inside _UITAMICAdaptorView can be taller than their parent
%hook _UITAMICAdaptorView

- (void)layoutSubviews {
    %orig;
    if (!IsLiquidGlass()) return;

    // Find the direct UIView child and fix UIButton heights within it
    for (UIView *child in self.subviews) {
        if (![child isMemberOfClass:UIView.class]) continue;

        CGFloat parentHeight = child.bounds.size.height;
        for (UIView *subview in child.subviews) {
            if (![subview isKindOfClass:[UIButton class]]) continue;

            // Fix button height to match parent
            if (subview.bounds.size.height != parentHeight) {
                CGRect frame = subview.frame;
                frame.size.height = parentHeight;
                subview.frame = frame;
            }
        }
    }
}

%end

@interface ASTableView : UITableView
@end

static char kASTableViewHasSearchToolbarKey;

%hook ASTableView

// Prevent opaque view from being added when search bar folds into nav bar w/ Liquid Glass
- (void)addSubview:(UIView *)subview {
    if (!IsLiquidGlass()) {
        %orig;
        return;
    }

    NSString *className = NSStringFromClass([subview class]);

    // Track if table view contains a search toolbar
    if ([className containsString:@"ApolloSearchToolbar"]) {
        objc_setAssociatedObject(self, &kASTableViewHasSearchToolbarKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        %orig;

        // Retroactively remove target UIView if already added
        for (UIView *existingSubview in [self.subviews copy]) {
            if ([existingSubview isMemberOfClass:UIView.class]) {
                [existingSubview removeFromSuperview];
            }
        }
        return;
    }

    // Prevent target UIView from being added if search toolbar is present
    if ([subview isMemberOfClass:UIView.class]) {
        NSNumber *hasToolbar = objc_getAssociatedObject(self, &kASTableViewHasSearchToolbarKey);
        if ([hasToolbar boolValue]) {
            ApolloLog(@"[ASTableView addSubview] Blocking opaque UIView from being added");
            return; // Don't call %orig - prevent the view from being added
        }
    }

    %orig;
}

%end

// MARK: - MessagesCollectionView scroll edge effect fix
// iOS 26 scroll edge effects (gradient blur behind the nav bar) render incorrectly on
// inverted collection views (scaleY=-1 transform used for chat-style bottom-anchored
// scrolling). The effect views inherit the parent transform, causing the blur gradient
// to cover the full screen instead of just the nav bar edge.
// 
// Related: https://github.com/facebook/react-native/issues/54181
//
// Fix: counter-invert the _UITouchPassthroughView that hosts the ScrollEdgeEffectViews,
// cancelling out the parent transform so the gradient blur renders correctly.

@interface _TtC6Apollo22MessagesCollectionView : UICollectionView
@end

static void FixScrollEdgeEffectInversion(UIScrollView *scrollView) {
    // Only counter-invert when the collection ITSELF is inverted (scaleY=-1). When
    // it isn't (e.g. modmail / DM conversations in Apollo 3.3.0, where the collection
    // is upright), flipping the effect host pushes the *top* scroll-edge blur down to
    // the bottom, leaving the nav-bar edge unmasked — chat content then bleeds up
    // through the (image-less, Liquid Glass) nav bar background. See issue #525.
    BOOL collectionInverted = scrollView.transform.d < 0;

    for (UIView *subview in scrollView.subviews) {
        if (![NSStringFromClass([subview class]) containsString:@"TouchPassthroughView"]) continue;

        BOOL hasEffectChild = NO;
        for (UIView *child in subview.subviews) {
            if ([NSStringFromClass([child class]) containsString:@"ScrollEdgeEffect"]) {
                hasEffectChild = YES;
                break;
            }
        }
        if (!hasEffectChild) continue;

        CGAffineTransform current = subview.transform;
        if (collectionInverted) {
            // Inverted collection: counter-invert the effect container so the blur
            // gradient renders the right way up at the nav-bar edge.
            if (current.d > 0) {
                subview.transform = CGAffineTransformMakeScale(1, -1);
            }
        } else {
            // Upright collection: the effect host must stay upright. Undo any flip a
            // prior pass applied so the top scroll-edge blur masks content correctly.
            if (current.d < 0) {
                subview.transform = CGAffineTransformIdentity;
            }
        }
    }
}

// MARK: - ApolloNavigationController fixes for Liquid Glass

@interface _TtC6Apollo26ApolloNavigationController : UINavigationController
@end

// Hide the translucent grey statusBarBackgroundView Apollo overlays on the window when
// "Hide Bars on Scroll" is enabled. Pre-26 it blended with the opaque nav bar; on Liquid
// Glass it shows through as a visible strip at the top of the screen.
static void HideApolloStatusBarBackgroundView(UINavigationController *navController) {
    if (!IsLiquidGlass() || !navController) return;

    UIView *bgView = ApolloObjectIvar(navController, "statusBarBackgroundView");
    if ([bgView isKindOfClass:[UIView class]] && !bgView.hidden) {
        bgView.hidden = YES;
        ApolloLog(@"[ApolloNavigationController] Hid statusBarBackgroundView for Liquid Glass");
    }
}

%hook _TtC6Apollo26ApolloNavigationController

- (void)viewDidAppear:(BOOL)animated {
    %orig;
    HideApolloStatusBarBackgroundView(self);
}

// Fix the first list row sitting under the translucent nav bar after hidesBarsOnSwipe
// re-reveals it. Apollo's gesture handler applies a negative contentInset.top while the
// bar is hidden but never resets it on reveal, leaving adjustedContentInset.top too small.
// Pre-26 the opaque bar masked this; Liquid Glass exposes it.
- (void)barHideOnSwipeGesturePanned:(UIPanGestureRecognizer *)gr {
    %orig;
    if (!IsLiquidGlass()) return;
    if (gr.state != UIGestureRecognizerStateEnded) return;

    // Only act when bar has settled fully on-screen — leave Apollo's negative inset alone
    // while the bar is hidden (origin.y < 0).
    if (self.navigationBar.frame.origin.y < 0) return;

    Class apolloTblCls = ApolloClassApolloTableViewController;
    if (!apolloTblCls) return;

    UIViewController *topVC = self.topViewController;
    if (![topVC isKindOfClass:apolloTblCls]) return;

    UIScrollView *tv = ApolloObjectIvar(topVC, "tableView");
    if (![tv isKindOfClass:[UIScrollView class]]) return;

    UIEdgeInsets ci = tv.contentInset;
    if (ci.top >= 0) return;

    CGFloat oldTop = ci.top;
    ci.top = 0;
    tv.contentInset = ci;
    ApolloLog(@"[ApolloNavigationController] Reset stale contentInset.top %g→0 after bar reveal (Liquid Glass)", oldTop);
}

%end

%hook _TtC6Apollo22MessagesCollectionView

- (void)didMoveToWindow {
    %orig;
    if (!IsLiquidGlass() || !self.window) return;

    FixScrollEdgeEffectInversion(self);
    ApolloLog(@"[MessagesCollectionView] Counter-inverted scroll edge effect for Liquid Glass");
}

- (void)layoutSubviews {
    %orig;
    if (!IsLiquidGlass()) return;

    FixScrollEdgeEffectInversion(self);
}

%end

// MARK: - Re-center title widget pushed off-center by Liquid Glass bar items
//
// On iOS 26 Liquid Glass, UIKit places the inline title with three different
// rules depending on how it measures (observed on-device/sim, issues #178/#200):
//   1. fits at the bar's absolute midpoint -> bar-centered ("4 Comments"),
//   2. too wide for the midpoint -> leading-aligned against the back pill
//      ("273 Comments"),
//   3. greedy title views (JumpBar/Home) -> wrapper fills the whole gap and the
//      content centers in it -> gap-centered.
// So the perceived position hops around per screen, and it shifts again when
// the translation globe widens the trailing pill. The old fix pulled the title
// toward the absolute bar midpoint, which overlapped the trailing pill on long
// titles (#178) and was therefore disabled entirely while bulk translation was
// on (#200) — bringing the inconsistency right back.
//
// Center the drawn content, including glass padding, rather than its wrapper.
// Fit against the collapsed pill; expansion keeps that width and shifts only
// overlapping titles left with the pill's spring. Measure visible siblings in
// the title's vertical band, then remeasure after navigation transitions.

static const CGFloat kApolloTitleCapsuleHorizontalPadding = 14.0;
static const CGFloat kApolloTitleButtonSpacing = 8.0;

@interface _UINavigationBarTitleControl : UIControl
@end

@interface _UINavigationBarPlatterView : UIView
@end

// Walks the responder chain (not the view hierarchy — the title control's
// superview chain terminates at the nav controller's own view, not the
// child view controller it's currently displaying) to find the visible
// screen this title belongs to.
static UIViewController *ApolloOwningTopViewController(UIView *view) {
    UIResponder *responder = view;
    while (responder) {
        if ([responder isKindOfClass:[UINavigationController class]]) {
            return ((UINavigationController *)responder).topViewController;
        }
        responder = responder.nextResponder;
    }
    return nil;
}

// Apollo's JumpBar is a custom, bare titleView. Give it a genuine Regular
// Liquid Glass capsule and let UIKit's glass renderer provide the native
// contrast treatment. No background sampling or forced foreground colors are
// used here.
static char kApolloNavigationTitleGlassControllerKey;

static UIView *ApolloFindJumpBar(UIView *root) {
    if (!root) return nil;
    if ([root isMemberOfClass:ApolloClassJumpBar]) return root;
    for (UIView *subview in root.subviews) {
        UIView *match = ApolloFindJumpBar(subview);
        if (match) return match;
    }
    return nil;
}

// Use the view tree: Swift Optional/weak ivar storage is unsafe to read as an
// object and caused the iPad crash in #893.
static UITextField *ApolloVisibleTitleSearchField(UIView *root) {
    if (!root || root.hidden || root.alpha < 0.01) return nil;
    if ([root isKindOfClass:UITextField.class]) return (UITextField *)root;
    for (UIView *child in root.subviews) {
        UITextField *field = ApolloVisibleTitleSearchField(child);
        if (field) return field;
    }
    return nil;
}

// Whether the JumpBar is in "type a subreddit name" mode. Apollo swaps the name
// label and disclosure arrow out for searchTextField, but it does NOT clear the
// label's text — it only hides it — so anything measuring that label has to
// check this first or it sizes the bar to invisible content.
static BOOL ApolloJumpBarIsSearching(UIView *jumpBar) {
    return ApolloVisibleTitleSearchField(jumpBar) != nil;
}

// Apollo sizes this non-autoresizing editor from the old title width. Refit
// the native field and suffix to the final capsule without calling
// searchTextFieldChanged:, which would also query the search delegate.
static void ApolloLayoutJumpBarSearchContent(UIView *jumpBar) {
    UITextField *field = ApolloVisibleTitleSearchField(jumpBar);
    if (!field || field.superview != jumpBar) return;
    CGRect bounds = jumpBar.bounds;
    // The glass has an 8pt outer inset; give text another 12pt of breathing room.
    CGFloat inset = MIN(20.0, CGRectGetWidth(bounds) / 2.0);
    CGRect content = CGRectInset(bounds, inset, 0);
    CGFloat available = MAX(0.0, CGRectGetWidth(content));
    UIFont *font = field.font ?: [UIFont systemFontOfSize:17.0];
    NSDictionary *attributes = @{NSFontAttributeName:font};
    UILabel *suffix = nil;
    for (UIView *child in jumpBar.subviews) {
        if ([child isKindOfClass:UILabel.class] && !child.hidden && child.alpha > 0.01 &&
            ((UILabel *)child).text.length > 0) {
            suffix = (UILabel *)child;
            break;
        }
    }

    CGRect frame = content;
    if (field.text.length == 0) {
        CGFloat width = [(field.placeholder ?: @"") sizeWithAttributes:attributes].width + 1.0;
        frame.size.width = MIN(available, ceil(width));
        frame.origin.x = CGRectGetMidX(content) - frame.size.width / 2.0;
    } else if (suffix && field.textAlignment == NSTextAlignmentRight) {
        // Center the right-aligned prefix and separate suffix label as a pair.
        CGFloat typedWidth = MIN(available, ceil([field.text sizeWithAttributes:attributes].width));
        CGFloat gap = MIN(1.0, MAX(0.0, available - typedWidth));
        CGFloat suffixWidth = MIN(MAX(0.0, suffix.intrinsicContentSize.width),
                                  MAX(0.0, available - typedWidth - gap));
        CGFloat total = typedWidth + gap + suffixWidth;
        frame.origin.x = CGRectGetMidX(content) - total / 2.0;
        frame.size.width = typedWidth;
        CGRect suffixFrame = suffix.frame;
        suffixFrame.origin.x = CGRectGetMaxX(frame) + gap;
        suffixFrame.size.width = suffixWidth;
        if (!CGRectEqualToRect(suffix.frame, suffixFrame)) suffix.frame = suffixFrame;
    } else if (field.textAlignment == NSTextAlignmentRight) {
        // Deleting a suggestion, or typing a name in full, leaves nothing to
        // suggest, but Apollo keeps the field right-aligned and only fits its
        // frame to the text. In our full-width field that pushes the text to
        // the far edge (#1976), so center it as Apollo does when nothing
        // matches. Its next suggestion sets right alignment again.
        field.textAlignment = NSTextAlignmentCenter;
    }
    // With no suggestion the text is centered in a full-width field. Keep its
    // editing/caret area padded.
    if (!CGRectEqualToRect(field.frame, frame)) field.frame = frame;
}

static BOOL ApolloViewIsProfileNavTitleView(UIView *view) {
    return [view isMemberOfClass:ApolloClassApolloProfileNavTitleView];
}

static void ApolloCollectNavigationTitleContent(UIView *root,
                                                UIView *excluded,
                                                NSMutableArray<UIView *> *content,
                                                BOOL includeTransparent) {
    for (UIView *subview in root.subviews) {
        BOOL childIncludesTransparent = includeTransparent || ApolloViewIsProfileNavTitleView(subview);
        if (subview == excluded || subview.hidden ||
            (!childIncludesTransparent && subview.alpha < 0.01)) continue;

        // A segmented title is one content surface. Measuring its transient
        // selection images/labels makes the capsule jump while it animates.
        if ([subview isKindOfClass:UISegmentedControl.class]) {
            [content addObject:subview];
            continue;
        }
        if ([subview isKindOfClass:UILabel.class] ||
            [subview isKindOfClass:UIImageView.class] ||
            [subview isKindOfClass:UITextField.class]) {
            [content addObject:subview];
        }
        ApolloCollectNavigationTitleContent(subview, excluded, content,
                                            childIncludesTransparent);
    }
}

static UILabel *ApolloProfileNavigationTitleLabel(UIView *root) {
    if (ApolloViewIsProfileNavTitleView(root)) {
        for (UIView *subview in root.subviews) {
            if ([subview isKindOfClass:UILabel.class]) return (UILabel *)subview;
        }
    }
    for (UIView *subview in root.subviews) {
        UILabel *label = ApolloProfileNavigationTitleLabel(subview);
        if (label) return label;
    }
    return nil;
}

@class ApolloNavigationTitleGlassController;
static BOOL ApolloRecenterTitleControl(ApolloNavigationTitleGlassController *controller);

@interface ApolloNavigationTitleGlassController : NSObject
@property (nonatomic, weak) UIView *titleControl;
@property (nonatomic, weak) UIView *glassHostView;
@property (nonatomic, strong) UIVisualEffectView *glassView;
@property (nonatomic) BOOL refreshScheduled;
@property (nonatomic) BOOL observationValid;
@property (nonatomic) BOOL preservesNativeSearchLayout;
@property (nonatomic, strong) NSLayoutConstraint *fittedWidthConstraint;
@property (nonatomic) CGFloat appliedTranslationX;
@property (nonatomic) CGFloat appliedTranslationY;
@property (nonatomic) CGAffineTransform lastAppliedTransform;
@property (nonatomic, strong) CALayer *overflowMask;
@property (nonatomic, strong) CALayer *previousMask;
@property (nonatomic) CGRect overflowClipRect;
@property (nonatomic, weak) id<UIViewControllerTransitionCoordinator> pendingTransition;
@property (nonatomic, weak) id<UIViewControllerTransitionCoordinator> completedTransition;
// The push or pop whose end refits the title against the settled edges.
@property (nonatomic, weak) id<UIViewControllerTransitionCoordinator> settlingTransition;
// Set by ApolloNavigationTitleGlassRefreshNavigationBar: the next capsule install fades in
// instead of appearing, because it lands right as an interactive transition settles.
@property (nonatomic) BOOL fadeNextInstall;
@property (nonatomic) BOOL loggedEmptyContent;   // one diagnostic per controller for the no-content case
@property (nonatomic) NSUInteger missingContentRetries;  // bounded re-checks while a title has no content yet
@property (nonatomic) NSUInteger observedTitleTreeFingerprint;
@property (nonatomic) CGRect observedTitleFrame;
@property (nonatomic) CGRect observedTitleBounds;
@property (nonatomic) NSUInteger observedTitleSubviewCount;
@property (nonatomic, weak) UIView *observedJumpBar;
@property (nonatomic) CGRect observedJumpBarBounds;
@property (nonatomic) NSUInteger observedJumpBarSubviewCount;
@property (nonatomic) BOOL observedSearching;
@property (nonatomic) BOOL actionsMotionCaptured;
@property (nonatomic) CGPoint actionsMotionStart;
// Read-only frame fold over the whole bar subtree: the recenter's output
// depends on SIBLING bar-item geometry (left/right content limits), so a
// trailing pill appearing/disappearing must break the "unchanged" gate even
// when the title's own geometry is untouched. Also catches descendant label
// relayouts (Dynamic Type) inside an unchanged JumpBar frame.
@property (nonatomic) NSUInteger observedBarFingerprint;
@property (nonatomic) NSUInteger observedContentMetric;
- (instancetype)initWithTitleControl:(UIView *)titleControl;
- (void)scheduleTargetRefresh;
- (void)scheduleTargetRefreshIfNeeded;
- (void)invalidate;
- (void)resetContentPlacementPreservingActionsMotion:(BOOL)preserve;
- (NSArray<UIView *> *)titleContentViews;
- (CGRect)contentFrameInView:(UIView *)view;
- (CGFloat)naturalContentWidth;
- (void)applyOverflowClip:(CGRect)rect;
@end

@implementation ApolloNavigationTitleGlassController

- (instancetype)initWithTitleControl:(UIView *)titleControl {
    self = [super init];
    if (!self) return nil;

    _titleControl = titleControl;
    return self;
}

- (void)dealloc {
    [self invalidate];
}

- (void)invalidate {
    [self resetContentPlacementPreservingActionsMotion:NO];
    self.fittedWidthConstraint.active = NO;
    self.fittedWidthConstraint = nil;
    [self.glassView removeFromSuperview];
    self.glassView = nil;
    self.glassHostView = nil;
}

- (void)resetContentPlacementPreservingActionsMotion:(BOOL)preserve {
    [self applyOverflowClip:CGRectNull];
    if (!preserve) {
        [self.titleControl.layer removeAnimationForKey:@"ApolloNavigationTitleActionsShiftX"];
        [self.titleControl.layer removeAnimationForKey:@"ApolloNavigationTitleActionsShiftY"];
        self.actionsMotionCaptured = NO;
    }
    // Remove only our correction when reusing a title control; preserve any
    // transform UIKit replaced during the navigation transition.
    UIView *titleControl = self.titleControl;
    CGAffineTransform transform = titleControl.transform;
    if (CGAffineTransformEqualToTransform(transform, self.lastAppliedTransform)) {
        transform.tx -= self.appliedTranslationX;
        transform.ty -= self.appliedTranslationY;
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        titleControl.transform = transform;
        [CATransaction commit];
    }
    self.appliedTranslationX = 0;
    self.appliedTranslationY = 0;
    self.lastAppliedTransform = titleControl.transform;
    self.observationValid = NO;
}

- (void)applyOverflowClip:(CGRect)rect {
    UIView *title = self.titleControl;
    if (CGRectIsNull(rect)) {
        if (self.overflowMask && title.layer.mask == self.overflowMask) {
            title.layer.mask = self.previousMask;
        }
        self.overflowMask = nil;
        self.previousMask = nil;
        self.overflowClipRect = CGRectNull;
        return;
    }
    // Clip custom content that ignores the fitted width. An exhausted gap gets
    // an empty mask so neither the content nor its capsule can overhang.
    if (!self.overflowMask) {
        self.previousMask = title.layer.mask;
        self.overflowMask = [CALayer layer];
        self.overflowMask.backgroundColor = UIColor.whiteColor.CGColor;
    }
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.overflowMask.frame = rect;
    title.layer.mask = self.overflowMask;
    [CATransaction commit];
    self.overflowClipRect = rect;
}

- (NSArray<UIView *> *)titleContentViews {
    NSMutableArray<UIView *> *views = [NSMutableArray array];
    ApolloCollectNavigationTitleContent(self.titleControl, self.glassView, views, NO);
    return views;
}

- (CGRect)contentFrameInView:(UIView *)coordinateView {
    UIView *jumpBar = ApolloFindJumpBar(self.titleControl);
    if (jumpBar && ApolloJumpBarIsSearching(jumpBar)) {
        // Center the search FIELD, not just the characters currently typed.
        return [jumpBar convertRect:CGRectInset(jumpBar.bounds, 8.0, 0) toView:coordinateView];
    }
    CGRect result = CGRectNull;
    UILabel *profileLabel = ApolloProfileNavigationTitleLabel(self.titleControl);
    for (UIView *view in [self titleContentViews]) {
        if (view.hidden || (view != profileLabel && view.alpha < 0.01) ||
            CGRectIsEmpty(view.bounds)) continue;
        CGRect rect = [view convertRect:view.bounds toView:coordinateView];
        result = CGRectIsNull(result) ? rect : CGRectUnion(result, rect);
    }
    return result;
}

- (CGFloat)naturalContentWidth {
    // Alpha-only fades do not change natural size; hidden children are absent.
    NSMutableArray<UIView *> *views = [NSMutableArray array];
    ApolloCollectNavigationTitleContent(self.titleControl, self.glassView, views, YES);
    CGFloat textWidth = 0;
    CGFloat decorationWidth = 0;
    NSUInteger decorationCount = 0;
    for (UIView *view in views) {
        if ([view isKindOfClass:UILabel.class]) {
            // Stacked title lines use the widest intrinsic line, not their sum.
            CGFloat width = ((UILabel *)view).intrinsicContentSize.width;
            if (isfinite(width) && width > 0) textWidth = MAX(textWidth, width);
        } else if ([view isKindOfClass:UITextField.class] || [view isKindOfClass:UISegmentedControl.class]) {
            // Composite titles publish one intrinsic size; do not measure the
            // transient selector labels or images individually.
            CGFloat width = view.intrinsicContentSize.width;
            if (isfinite(width) && width > 0) textWidth = MAX(textWidth, width);
        } else if ([view isKindOfClass:UIImageView.class]) {
            UIImageView *imageView = (UIImageView *)view;
            // Ignore empty placeholders; intrinsic size survives squeezed frames.
            if (!imageView.image && !imageView.highlightedImage) continue;
            CGFloat width = imageView.intrinsicContentSize.width;
            if (!isfinite(width) || width <= 0) {
                width = (imageView.image ?: imageView.highlightedImage).size.width;
            }
            if (isfinite(width) && width > 0) {
                decorationWidth += width;
                decorationCount++;
            }
        }
    }
    // Use the native 6pt chevron gap. Post-truncation frames would feed the
    // previous fitting result back into the next natural-width calculation.
    NSUInteger spacingCount = decorationCount > 0
        ? decorationCount - (textWidth > 0 ? 0 : 1) : 0;
    CGFloat width = textWidth + decorationWidth + 6.0 * spacingCount;

    // Measure this control's custom view, not the possibly incoming screen's.
    // Composite controls supply their own intrinsic width; the caller caps it.
    SEL titleViewSelector = @selector(titleView);
    UIView *custom = [self.titleControl respondsToSelector:titleViewSelector]
        ? ((id (*)(id, SEL))objc_msgSend)(self.titleControl, titleViewSelector) : nil;
    if ([custom isKindOfClass:UIView.class] && !custom.hidden &&
        [custom isDescendantOfView:self.titleControl]) {
        CGFloat customWidth = custom.intrinsicContentSize.width;
        if (isfinite(customWidth) && customWidth > 0) width = MAX(width, customWidth);
    }
    return isfinite(width) && width > 0 ? width : 0;
}

- (UIVisualEffectView *)newRegularGlassView {
    Class glassEffectClass = ApolloClassUIGlassEffect;
    SEL effectSelector = @selector(effectWithStyle:);
    if (!glassEffectClass || ![glassEffectClass respondsToSelector:effectSelector]) return nil;

    UIVisualEffect *effect = ((id (*)(id, SEL, NSInteger))objc_msgSend)(
        glassEffectClass, effectSelector, 0 /* UIGlassEffectStyleRegular */);
    if (![effect isKindOfClass:UIVisualEffect.class]) return nil;

    UIVisualEffectView *glassView = [[UIVisualEffectView alloc] initWithEffect:effect];
    glassView.userInteractionEnabled = NO;
    glassView.clipsToBounds = YES;

    Class cornerClass = ApolloClassUICornerConfiguration;
    SEL capsuleSelector = @selector(capsuleConfiguration);
    SEL setCornerSelector = @selector(setCornerConfiguration:);
    if (cornerClass && [cornerClass respondsToSelector:capsuleSelector] &&
        [glassView respondsToSelector:setCornerSelector]) {
        id capsule = ((id (*)(id, SEL))objc_msgSend)(cornerClass, capsuleSelector);
        ((void (*)(id, SEL, id))objc_msgSend)(glassView, setCornerSelector, capsule);
    }
    return glassView;
}

- (CGRect)glassFrameForHostView:(UIView *)hostView candidateViews:(NSArray<UIView *> *)candidateViews {
    const CGFloat kVerticalPadding = 8.0;
    CGRect frame;

    if (ApolloJumpBarIsSearching(hostView)) {
        // Search mode: Apollo re-sizes searchTextField to fit the text on every
        // keystroke, so a capsule hugging it grew and shrank under the caret,
        // and any capsule narrower than the text let the text spill out of it.
        // Pin it to the whole bar instead — which is what it now is: a search
        // field spanning the gap between the leading and trailing bar buttons.
        CGRect bounds = hostView.bounds;
        if (CGRectGetWidth(bounds) <= 0 || CGRectGetHeight(bounds) <= 0) return CGRectNull;
        UITextField *field = ApolloVisibleTitleSearchField(hostView);
        CGFloat lineHeight = 0;
        if ([field isKindOfClass:UITextField.class]) {
            lineHeight = ceil(((UITextField *)field).font.lineHeight);
        }
        if (lineHeight <= 0) lineHeight = 20.0;
        // Same height the content path below produces, so opening search
        // changes the capsule's width without also resizing its height.
        CGFloat height = MIN(CGRectGetHeight(bounds), lineHeight + kVerticalPadding * 2.0);
        const CGFloat kSearchSideInset = 8.0;
        frame = CGRectMake(kSearchSideInset,
                           (CGRectGetHeight(bounds) - height) / 2.0,
                           MAX(0.0, CGRectGetWidth(bounds) - kSearchSideInset * 2.0),
                           height);
        if (CGRectIsEmpty(frame)) return CGRectNull;
    } else {
        CGRect contentFrame = CGRectNull;
        UILabel *profileTitleLabel = ApolloProfileNavigationTitleLabel(self.titleControl);
        for (UIView *view in candidateViews) {
            if (![view isKindOfClass:UIView.class] || view.hidden ||
                (view != profileTitleLabel && view.alpha < 0.01) ||
                CGRectIsEmpty(view.bounds)) continue;
            CGRect viewFrame = [view convertRect:view.bounds toView:hostView];
            contentFrame = CGRectIsNull(contentFrame) ? viewFrame : CGRectUnion(contentFrame, viewFrame);
        }

        if (CGRectIsNull(contentFrame) || CGRectIsEmpty(contentFrame)) return CGRectNull;

        // UINavigationBar title controls are often only as wide as their label.
        // Permit overhang so the capsule retains real padding instead of
        // collapsing to a plain title label's intrinsic width and height.
        // Two title lines already fill most of the 44pt navigation row. Keep
        // their glass padding inside it, including Apollo's push/pop clip.
        CGFloat verticalPadding = MIN(kVerticalPadding,
            MAX(0.0, (44.0 - CGRectGetHeight(contentFrame)) / 2.0));
        frame = CGRectInset(contentFrame, -kApolloTitleCapsuleHorizontalPadding, -verticalPadding);
        if (ApolloNavigationTitlePresentationOwnsControl(hostView)) {
            // Fractional label baselines must not move a full-height capsule
            // above the navigation row while UIKit clips the incoming title.
            frame.origin.y = CGRectGetMidY(hostView.bounds) - CGRectGetHeight(frame) / 2.0;
        }
    }

    CGFloat scale = hostView.traitCollection.displayScale;
    if (scale <= 0.0) scale = 2.0;
    frame.origin.x = round(frame.origin.x * scale) / scale;
    frame.origin.y = round(frame.origin.y * scale) / scale;
    frame.size.width = round(frame.size.width * scale) / scale;
    frame.size.height = round(frame.size.height * scale) / scale;
    return frame;
}

- (void)updateGlassForHostView:(UIView *)hostView candidateViews:(NSArray<UIView *> *)candidateViews {
    // Native segmented controls already supply their own capsule material.
    // Keep shared title placement, but do not put a second glass pill behind it.
    if (candidateViews.count == 1 && [candidateViews.firstObject isKindOfClass:UISegmentedControl.class]) {
        [self.glassView removeFromSuperview];
        self.glassView = nil;
        self.glassHostView = nil;
        return;
    }
    // The capsule exists for title contrast, so it follows the header's
    // material: Hard paints a real band behind the title (a capsule on top
    // double-stacks into a button look — #836), while Soft's subtle clarity
    // treatment and Blur's diffusion leave the title needing its own backing.
    // Resolved style, not raw mode: Automatic must track what the OS renders.
    if (ApolloResolvedScrollEdgeEffectStyle() == ApolloScrollEdgeEffectStyleHard) {
        if (self.glassView) ApolloLog(@"[NavigationTitleGlass] removed capsule (hard edge style)");
        [self.glassView removeFromSuperview];
        self.glassView = nil;
        self.glassHostView = nil;
        return;
    }

    CGRect targetFrame = [self glassFrameForHostView:hostView candidateViews:candidateViews];
    if (CGRectIsNull(targetFrame) || CGRectIsEmpty(targetFrame)) {
        if (self.glassView || !self.loggedEmptyContent) {
            self.loggedEmptyContent = YES;
            NSMutableArray<NSString *> *desc = [NSMutableArray array];
            for (UIView *v in candidateViews) {
                [desc addObject:[NSString stringWithFormat:@"%@%@ a=%.2f h=%d", NSStringFromClass(v.class),
                                 NSStringFromCGRect(v.bounds), v.alpha, (int)v.hidden]];
            }
            ApolloLog(@"[NavigationTitleGlass] %@ capsule: no visible title content (host %@, %lu candidates: %@; title subviews %@)",
                      self.glassView ? @"removed" : @"no", NSStringFromClass(hostView.class),
                      (unsigned long)candidateViews.count, [desc componentsJoinedByString:@" | "],
                      [[self.titleControl.subviews valueForKey:@"class"] componentsJoinedByString:@","]);
        }
        [self.glassView removeFromSuperview];
        self.glassView = nil;
        self.glassHostView = nil;
        // A plain title with nothing to measure is usually a title that is not
        // built yet: Apollo's DualLabelTitleButton ("480 Comments / 2 New")
        // creates its label lazily, after the title control's own layout pass
        // has already run, and nothing lays the title control out again on its
        // account — so without a re-check the capsule is skipped (fresh push) or
        // dropped (a refresh that turns the title two-line) for good. Look again
        // a few times; JumpBar titles measure their own ivars and are left alone.
        if (hostView == self.titleControl) [self scheduleRetryAfterMissingContent];
        return;
    }
    self.missingContentRetries = 0;

    if (self.glassHostView != hostView) {
        [self.glassView removeFromSuperview];
        self.glassView = nil;
        self.glassHostView = hostView;
    }
    if (!self.glassView) {
        // A title control that first shows up mid push/pop is the incoming item's, cross-fading
        // at partial alpha and not yet at its settled position. A capsule installed now reads
        // as a translucent bubble floating beside the current title (cancelled swipe on the
        // feed). Skip it; the transition's completion refreshes the bar and installs it then.
        // Our owned title is not a cross-fade copy; install its capsule immediately.
        BOOL ownsTitle = ApolloNavigationTitlePresentationOwnsControl(self.titleControl);
        if (!ownsTitle && ApolloNavTransitionInFlight()) {
            ApolloLog(@"[NavigationTitleGlass] capsule install deferred (navigation transition in flight)");
            return;
        }
        self.glassView = [self newRegularGlassView];
        if (!self.glassView) return;
        self.glassView.frame = targetFrame;
        UILabel *profileTitleLabel = ApolloProfileNavigationTitleLabel(self.titleControl);
        CGFloat targetAlpha = profileTitleLabel ? profileTitleLabel.alpha : 1.0;
        self.glassView.alpha = targetAlpha;
        [hostView insertSubview:self.glassView atIndex:0];
        BOOL fadeInstall = self.fadeNextInstall && !ownsTitle && !UIAccessibilityIsReduceMotionEnabled();
        self.fadeNextInstall = NO;
        if (fadeInstall) {
            UIVisualEffectView *installed = self.glassView;
            installed.alpha = 0.0;
            [UIView animateWithDuration:0.2 delay:0.0 options:UIViewAnimationOptionBeginFromCurrentState
                             animations:^{ installed.alpha = targetAlpha; } completion:nil];
        }
        ApolloLog(@"[NavigationTitleGlass] installed %@ capsule frame=%@",
                  NSStringFromClass(hostView.class), NSStringFromCGRect(self.glassView.frame));
        return;
    }

    // UIKit can rebuild the children without replacing this controller.
    // Reattach the capsule before treating its unchanged frame as settled.
    if (self.glassView.superview != hostView) {
        [hostView insertSubview:self.glassView atIndex:0];
    } else if (hostView.subviews.firstObject != self.glassView) {
        [hostView sendSubviewToBack:self.glassView];
    }
    UILabel *profileTitleLabel = ApolloProfileNavigationTitleLabel(self.titleControl);
    self.glassView.alpha = profileTitleLabel ? profileTitleLabel.alpha : 1.0;
    if (CGRectEqualToRect(self.glassView.frame, targetFrame)) return;
    // UIKit animates the parent; a separate capsule animation would lag behind.
    self.glassView.frame = targetFrame;
}

// Bound the frame scan and reuse one ownership snapshot to avoid rediscovery
// for every descendant when deciding whether fitting needs to run.
static void ApolloFoldBarContentFingerprint(UIView *view, NSArray<UIView *> *managedRoots, NSUInteger depth,
                                            NSUInteger *count, NSUInteger *hash) {
    if (depth > 8 || *count > 120) return;
    for (UIView *child in view.subviews) {
        if (ApolloNavigationActionsViewIsInManagedRoots(child, managedRoots) ||
            [child isKindOfClass:UIVisualEffectView.class]) continue;
        if (child.hidden || child.alpha < 0.01) continue;
        (*count)++;
        CGRect f = child.frame;
        NSUInteger h = ((NSUInteger)lround(f.origin.x * 2.0) & 0xFFF)
                     | (((NSUInteger)lround(f.origin.y * 2.0) & 0xFFF) << 12)
                     | (((NSUInteger)lround(f.size.width * 2.0) & 0xFFF) << 24)
                     | (((NSUInteger)lround(f.size.height * 2.0) & 0xFFF) << 36);
        *hash = (*hash * 1099511628211ULL) ^ h;
        ApolloFoldBarContentFingerprint(child, managedRoots, depth + 1, count, hash);
    }
}

// The title control's own subtree (frames + visibility). The bar-wide fold
// below stops at depth 8, and on iOS 26 a hosted two-line title — Apollo's
// DualLabelTitleButton ("479 Comments / 1 New") inside UIKit's hosted-view
// wrapper — keeps its label at depth 9: the label is created lazily after the
// title swap, so a capsule skipped or removed while it was still missing never
// came back (nothing the bar fold could see ever changed). Folding from the
// title control itself puts that label well inside the cap.
static NSUInteger ApolloTitleControlTreeFingerprint(UIView *titleControl) {
    if (!titleControl) return 0;
    NSUInteger hash = 1469598103934665603ULL;
    NSUInteger count = 0;
    // The title's own subtree hosts no action roots, so nothing to exclude.
    ApolloFoldBarContentFingerprint(titleControl, @[], 0, &count, &hash);
    return hash ^ (count << 1);
}

static NSUInteger ApolloNavigationBarContentFingerprint(UIView *titleControl) {
    UINavigationBar *bar = nil;
    for (UIView *v = titleControl.superview; v != nil; v = v.superview) {
        if ([v isKindOfClass:[UINavigationBar class]]) { bar = (UINavigationBar *)v; break; }
    }
    if (!bar) return 0;
    NSUInteger hash = 1469598103934665603ULL;
    NSUInteger count = 0;
    NSArray<UIView *> *managedRoots = ApolloNavigationActionsManagedRoots(bar);
    ApolloFoldBarContentFingerprint(bar, managedRoots, 0, &count, &hash);
    // Exclude action contents but track their final edge for collision updates.
    CGRect expanded = ApolloNavigationActionsExpandedFrame(bar);
    if (!CGRectIsNull(expanded) && !CGRectIsEmpty(expanded)) {
        hash = (hash * 1099511628211ULL) ^ (NSUInteger)lround(CGRectGetMinX(expanded) * 2.0);
    }
    return hash ^ (count << 1);
}

// Detect content changes inside unchanged wrappers without logging title text.
// Like natural fitting, ignore alpha fades but track hidden/unhidden changes.
static NSUInteger ApolloNavigationTitleContentMetricExcludingView(UIView *view, UIView *excluded) {
    if (!view || view == excluded) return 0;
    if (view.hidden) return 0x9E3779B9;
    CGSize intrinsic = view.intrinsicContentSize;
    NSUInteger metric = [@(isfinite(intrinsic.width) ? intrinsic.width : 0) hash];
    metric = metric * 31 + [@(isfinite(intrinsic.height) ? intrinsic.height : 0) hash];
    if ([view isKindOfClass:UILabel.class]) {
        UILabel *label = (UILabel *)view;
        metric = metric * 31 + label.text.hash;
        metric = metric * 31 + label.font.hash;
        metric = metric * 31 + label.attributedText.hash;
    } else if ([view isKindOfClass:UITextField.class]) {
        UITextField *field = (UITextField *)view;
        metric = metric * 31 + field.text.hash;
        metric = metric * 31 + field.font.hash;
        metric = metric * 31 + field.attributedText.hash;
        metric = metric * 31 + field.placeholder.hash;
    } else if ([view isKindOfClass:UIImageView.class]) {
        UIImageView *imageView = (UIImageView *)view;
        metric = metric * 31 + imageView.image.hash;
        metric = metric * 31 + imageView.highlightedImage.hash;
    }
    for (UIView *child in view.subviews) {
        if (child == excluded) continue;
        metric = metric * 31 + ApolloNavigationTitleContentMetricExcludingView(child, excluded);
    }
    return metric;
}

static NSUInteger ApolloNavigationTitleContentMetric(UIView *view) {
    ApolloNavigationTitleGlassController *controller =
        objc_getAssociatedObject(view, &kApolloNavigationTitleGlassControllerKey);
    return ApolloNavigationTitleContentMetricExcludingView(view, controller.glassView);
}

// Preserve native UISearchBar sizing. JumpBar's inline editor still uses our
// centered capsule, unlike the Search tab's full-width input.
BOOL ApolloNavigationTitleContainsNativeSearchSurface(UIView *view) {
    // A native input temporarily hidden during a transition is still an input;
    // never install a title-width constraint merely because UIKit faded it out.
    if (!view) return NO;
    if ([view isMemberOfClass:ApolloClassJumpBar]) return NO;
    if ([view isKindOfClass:UISearchBar.class]) return YES;
    for (UIView *child in view.subviews) {
        if (ApolloNavigationTitleContainsNativeSearchSurface(child)) return YES;
    }
    return NO;
}

- (void)refreshTargets {
    // Fitting a suppressed native source would create a preferred-size loop
    // with the owned title that replaced it.
    if (ApolloNavigationTitlePresentationSuppressesControl(self.titleControl)) {
        [self invalidate];
        if (objc_getAssociatedObject(self.titleControl, &kApolloNavigationTitleGlassControllerKey) == self) {
            objc_setAssociatedObject(self.titleControl, &kApolloNavigationTitleGlassControllerKey,
                                     nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        return;
    }
    UIView *jumpBar = ApolloFindJumpBar(self.titleControl);
    BOOL plainPaneTitle = !jumpBar && ApolloPaneUsesUnifiedChrome(self.titleControl);
    UIView *hostView = jumpBar ?: self.titleControl;

    if (ApolloNavigationTitleContainsNativeSearchSurface(self.titleControl)) {
        if (!self.preservesNativeSearchLayout) {
            // Clear the preceding title's layout once, without a cleanup loop.
            self.preservesNativeSearchLayout = YES;
            [self invalidate];
        }
        // Cache observations so unchanged search layouts do not queue cleanup.
        self.observedTitleFrame = self.titleControl.frame;
        self.observedTitleBounds = self.titleControl.bounds;
        self.observedTitleSubviewCount = self.titleControl.subviews.count;
        self.observedJumpBar = jumpBar;
        self.observedJumpBarBounds = jumpBar.bounds;
        self.observedJumpBarSubviewCount = jumpBar.subviews.count;
        self.observedSearching = ApolloJumpBarIsSearching(jumpBar);
        self.observedBarFingerprint = ApolloNavigationBarContentFingerprint(self.titleControl);
        self.observedContentMetric = ApolloNavigationTitleContentMetric(self.titleControl);
        self.observationValid = YES;
        return;
    }
    self.preservesNativeSearchLayout = NO;

    BOOL navigating = ApolloOwningTopViewController(self.titleControl).transitionCoordinator.isAnimated;
    BOOL animateSearch = jumpBar && jumpBar == self.observedJumpBar && self.observationValid &&
        ApolloJumpBarIsSearching(jumpBar) != self.observedSearching &&
        !navigating && !UIAccessibilityIsReduceMotionEnabled();
    UIVisualEffectView *oldGlass = self.glassView;
    CGRect oldBounds = oldGlass.bounds;
    CGRect displayedBounds = oldGlass.layer.presentationLayer
        ? oldGlass.layer.presentationLayer.bounds : oldBounds;

    // Constrain/transform outside layoutSubviews to avoid a layout loop. Cache
    // observations only after recentering succeeds, so skipped work retries.
    BOOL recenterSettled = ApolloRecenterTitleControl(self);
    if (recenterSettled && jumpBar) ApolloLayoutJumpBarSearchContent(jumpBar);
    if (plainPaneTitle) {
        // A plain pane title still needs safe-area fitting; suppress only its
        // decorative capsule, not the geometry work that keeps it visible.
        [self.glassView removeFromSuperview];
        self.glassView = nil;
    } else {
        [self updateGlassForHostView:hostView candidateViews:[self titleContentViews]];
    }
    if (animateSearch && oldGlass && self.glassView == oldGlass &&
        !CGRectEqualToRect(oldBounds, oldGlass.bounds)) {
        // The host already keeps the capsule centered. Animate only its size;
        // rebasing its position adds the host's movement a second time.
        CABasicAnimation *resize = [CABasicAnimation animationWithKeyPath:@"bounds"];
        displayedBounds.origin = oldGlass.bounds.origin;
        resize.fromValue = [NSValue valueWithCGRect:displayedBounds];
        resize.toValue = [NSValue valueWithCGRect:oldGlass.bounds];
        resize.duration = 0.25;
        resize.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
        [oldGlass.layer addAnimation:resize forKey:@"bounds"];
    }

    self.observedTitleFrame = self.titleControl.frame;
    self.observedTitleBounds = self.titleControl.bounds;
    self.observedTitleSubviewCount = self.titleControl.subviews.count;
    self.observedJumpBar = jumpBar;
    self.observedJumpBarBounds = jumpBar.bounds;
    self.observedJumpBarSubviewCount = jumpBar.subviews.count;
    self.observedSearching = ApolloJumpBarIsSearching(jumpBar);
    self.observedBarFingerprint = ApolloNavigationBarContentFingerprint(self.titleControl);
    self.observedTitleTreeFingerprint = ApolloTitleControlTreeFingerprint(self.titleControl);
    self.observedContentMetric = ApolloNavigationTitleContentMetric(self.titleControl);
    // A bailed recenter leaves the gate open so the next layout pass retries.
    self.observationValid = recenterSettled;
}

- (void)scheduleRetryAfterMissingContent {
    static const NSTimeInterval kRetryDelays[] = {0.05, 0.15, 0.4, 1.0};
    NSUInteger attempt = self.missingContentRetries;
    if (attempt >= sizeof(kRetryDelays) / sizeof(kRetryDelays[0])) return;
    self.missingContentRetries = attempt + 1;
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kRetryDelays[attempt] * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        ApolloNavigationTitleGlassController *strongSelf = weakSelf;
        if (!strongSelf || !strongSelf.titleControl.window) return;
        [strongSelf scheduleTargetRefresh];
    });
}

- (void)scheduleTargetRefresh {
    if (self.refreshScheduled) return;
    self.refreshScheduled = YES;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        ApolloNavigationTitleGlassController *strongSelf = weakSelf;
        if (!strongSelf) return;
        strongSelf.refreshScheduled = NO;
        [strongSelf refreshTargets];
    });
}

- (void)scheduleTargetRefreshIfNeeded {
    UIView *titleControl = self.titleControl;
    if (!titleControl || self.refreshScheduled) return;
    if (ApolloNavigationTitlePresentationSuppressesControl(titleControl)) {
        if (self.fittedWidthConstraint || self.glassView) [self scheduleTargetRefresh];
        return;
    }
    UIView *jumpBar = ApolloFindJumpBar(titleControl);
    BOOL unchanged = self.observationValid &&
        (!self.glassView || (self.glassHostView && self.glassView.superview == self.glassHostView)) &&
        self.preservesNativeSearchLayout == ApolloNavigationTitleContainsNativeSearchSurface(titleControl) &&
        CGRectEqualToRect(self.observedTitleFrame, titleControl.frame) &&
        CGRectEqualToRect(self.observedTitleBounds, titleControl.bounds) &&
        self.observedTitleSubviewCount == titleControl.subviews.count &&
        self.observedJumpBar == jumpBar &&
        CGRectEqualToRect(self.observedJumpBarBounds, jumpBar.bounds) &&
        self.observedJumpBarSubviewCount == jumpBar.subviews.count &&
        self.observedSearching == ApolloJumpBarIsSearching(jumpBar) &&
        self.observedBarFingerprint == ApolloNavigationBarContentFingerprint(titleControl) &&
        self.observedTitleTreeFingerprint == ApolloTitleControlTreeFingerprint(titleControl) &&
        self.observedContentMetric == ApolloNavigationTitleContentMetric(titleControl);
    if (!unchanged) [self scheduleTargetRefresh];
}

@end

static void ApolloAnimateTitleActionsTranslation(UIView *titleControl, CGPoint start,
                                                CASpringAnimation *spring) {
    CALayer *layer = titleControl.layer;
    [layer removeAnimationForKey:@"ApolloNavigationTitleActionsShiftX"];
    [layer removeAnimationForKey:@"ApolloNavigationTitleActionsShiftY"];
    if (!spring || UIAccessibilityIsReduceMotionEnabled()) return;
    CGPoint end = CGPointMake(layer.transform.m41, layer.transform.m42);
    CGFloat distances[] = {start.x - end.x, start.y - end.y};
    NSArray *paths = @[@"transform.translation.x", @"transform.translation.y"];
    NSArray *keys = @[@"ApolloNavigationTitleActionsShiftX", @"ApolloNavigationTitleActionsShiftY"];
    for (NSUInteger axis = 0; axis < 2; axis++) {
        if (!isfinite(distances[axis]) || fabs(distances[axis]) < 0.1) continue;
        // Retarget with the committed spring's physics, not its playback state.
        CASpringAnimation *motion = [CASpringAnimation animationWithKeyPath:paths[axis]];
        motion.mass = spring.mass;
        motion.stiffness = spring.stiffness;
        motion.damping = spring.damping;
        motion.initialVelocity = spring.initialVelocity;
        motion.duration = spring.duration;
        motion.fromValue = @(distances[axis]);
        motion.toValue = @0;
        motion.additive = YES;
        motion.beginTime = 0;
        [layer addAnimation:motion forKey:keys[axis]];
    }
}

void ApolloNavigationTitleGlassRefreshContent(UIView *titleControl, BOOL sameItem) {
    if (!IsLiquidGlass() || !titleControl.window ||
        !ApolloNavigationTitlePresentationOwnsControl(titleControl)) return;
    ApolloNavigationTitleGlassController *controller =
        objc_getAssociatedObject(titleControl, &kApolloNavigationTitleGlassControllerKey);
    if (!controller) {
        controller = [[ApolloNavigationTitleGlassController alloc] initWithTitleControl:titleControl];
        objc_setAssociatedObject(titleControl, &kApolloNavigationTitleGlassControllerKey,
                                 controller, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    // Same-page title updates retain the pill spring; page changes discard it.
    CALayer *layer = titleControl.layer;
    CASpringAnimation *motion = sameItem ?
        (id)[layer animationForKey:@"ApolloNavigationTitleActionsShiftX"] : nil;
    CATransform3D previousTarget = layer.transform;
    CATransform3D displayed = (layer.presentationLayer ?: layer).transform;
    CGPoint start = CGPointMake(displayed.m41, displayed.m42);
    [controller resetContentPlacementPreservingActionsMotion:sameItem];
    UIView *bar = titleControl.superview;
    while (bar && ![bar isKindOfClass:UINavigationBar.class]) bar = bar.superview;
    // Outside layoutSubviews, resolve placement before measuring the new title.
    [bar setNeedsLayout];
    [bar layoutIfNeeded];
    [controller refreshTargets];
    // Keep the spring's clock/velocity unless fitting changed its endpoint.
    CATransform3D target = layer.transform;
    if ([motion isKindOfClass:CASpringAnimation.class] &&
        (fabs(previousTarget.m41 - target.m41) > 0.1 || fabs(previousTarget.m42 - target.m42) > 0.1)) {
        ApolloAnimateTitleActionsTranslation(titleControl, start, motion);
    }
}

static NSArray<ApolloNavigationTitleGlassController *> *ApolloActionTitleControllers(UINavigationBar *bar) {
    NSMutableArray *result = [NSMutableArray array];
    if (!IsLiquidGlass() || !bar.window) return result;
    NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithObject:bar];
    for (NSUInteger i = 0; i < queue.count; i++) {
        UIView *view = queue[i];
        if (ApolloNavigationTitlePresentationOwnsControl(view)) {
            id controller = objc_getAssociatedObject(view, &kApolloNavigationTitleGlassControllerKey);
            if (controller) [result addObject:controller];
            continue;
        }
        [queue addObjectsFromArray:view.subviews];
    }
    return result;
}

void ApolloNavigationTitleActionsWillChange(UINavigationBar *bar) {
    for (ApolloNavigationTitleGlassController *controller in ApolloActionTitleControllers(bar)) {
        CALayer *layer = controller.titleControl.layer;
        CATransform3D displayed = (layer.presentationLayer ?: layer).transform;
        controller.actionsMotionStart = CGPointMake(displayed.m41, displayed.m42);
        controller.actionsMotionCaptured = YES;
    }
}

void ApolloNavigationTitleActionsDidChange(UINavigationBar *bar, CASpringAnimation *spring) {
    for (ApolloNavigationTitleGlassController *controller in ApolloActionTitleControllers(bar)) {
        // Animate from the pre-layout visible position to the final model
        // position, without per-frame constraint or frame writes.
        BOOL captured = controller.actionsMotionCaptured;
        CGPoint start = controller.actionsMotionStart;
        controller.actionsMotionCaptured = NO;
        [UIView performWithoutAnimation:^{
            [bar layoutIfNeeded];
            [controller refreshTargets];
        }];
        ApolloAnimateTitleActionsTranslation(controller.titleControl, start, captured ? spring : nil);
    }
}

static void ApolloUpdateNavigationTitleGlass(UIView *titleControl) {
    if (!IsLiquidGlass() || !titleControl.window) return;
    if (ApolloNavigationTitlePresentationSuppressesControl(titleControl)) {
        ApolloNavigationTitleGlassController *source =
            objc_getAssociatedObject(titleControl, &kApolloNavigationTitleGlassControllerKey);
        [source scheduleTargetRefresh];
        return;
    }

    ApolloNavigationTitleGlassController *controller =
        objc_getAssociatedObject(titleControl, &kApolloNavigationTitleGlassControllerKey);
    if (!controller) {
        controller = [[ApolloNavigationTitleGlassController alloc] initWithTitleControl:titleControl];
        objc_setAssociatedObject(titleControl, &kApolloNavigationTitleGlassControllerKey,
                                 controller, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    [controller scheduleTargetRefresh];
}

void ApolloNavigationTitleGlassRefreshNavigationBar(UINavigationBar *bar) {
    if (!IsLiquidGlass() || !bar) return;
    NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithObject:(UIView *)bar];
    for (NSUInteger index = 0; index < queue.count && index < 400; index++) {
        UIView *view = queue[index];
        if ([view isMemberOfClass:ApolloClassUINavigationBarTitleControl]) {
            ApolloUpdateNavigationTitleGlass(view);
            ApolloNavigationTitleGlassController *controller =
                objc_getAssociatedObject(view, &kApolloNavigationTitleGlassControllerKey);
            if (controller && !controller.glassView &&
                !ApolloNavigationTitlePresentationOwnsControl(view) &&
                !ApolloNavigationTitlePresentationSuppressesControl(view)) {
                controller.fadeNextInstall = YES;
            }
            continue;
        }
        for (UIView *child in view.subviews) [queue addObject:child];
    }
}

void ApolloNavigationTitleGlassSetContentAlpha(UIView *contentView, CGFloat alpha) {
    if (!IsLiquidGlass() || !contentView) return;
    UIView *titleControl = contentView;
    while (titleControl &&
           ![titleControl isMemberOfClass:ApolloClassUINavigationBarTitleControl]) {
        titleControl = titleControl.superview;
    }
    if (!titleControl) return;

    ApolloNavigationTitleGlassController *controller =
        objc_getAssociatedObject(titleControl, &kApolloNavigationTitleGlassControllerKey);
    if (!controller) {
        ApolloUpdateNavigationTitleGlass(titleControl);
    } else if (!controller.glassView) {
        [controller scheduleTargetRefresh];
    } else {
        controller.glassView.alpha = alpha;
        [controller scheduleTargetRefreshIfNeeded];
    }
}

// Locate the floating iPad tab pill so the page title can sit on its own
// centered row while Back and the action buttons keep their native positions.
// Read the selection container, not _UIFloatingTabBar (which spans the screen).
static char kApolloIPadTitleContentInset;

CGRect ApolloIPadFloatingTabsFrame(UINavigationBar *bar, UIViewController *top) {
    UINavigationController *nav = top.navigationController;
    UITabBarController *tabs = nav.tabBarController;
    if (UIDevice.currentDevice.userInterfaceIdiom != UIUserInterfaceIdiomPad ||
        !IsLiquidGlass() || sIPadTabBarBottom || !tabs || nav.parentViewController != tabs ||
        nav.traitCollection.horizontalSizeClass != UIUserInterfaceSizeClassRegular) return CGRectNull;
    NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithObject:tabs.view];
    for (NSUInteger index = 0; index < queue.count; index++) {
        UIView *view = queue[index];
        if (view.hidden || view.alpha < 0.01) continue;
        if ([view isMemberOfClass:ApolloClassUIFloatingTabBarSelectionContainerView]) {
            if (view.window == bar.window && !CGRectIsEmpty(view.bounds)) {
                return [view convertRect:view.bounds toView:bar];
            }
        }
        // The tab host is a sibling of the navigation controller. Its content
        // subtree cannot contain the floating tabs and can be large.
        if (view == nav.view) continue;
        [queue addObjectsFromArray:view.subviews];
    }
    return CGRectNull;
}

// Mid-push UIKit morphs the incoming leading buttons too, so their edge slides
// a few points until the push ends, dragging a shortened title with it. Hold
// the edge where this kind of page last settled in this bar.
static char kApolloTitleSettledLeadingEdgeKey;

static CGFloat ApolloTitleSettledLeadingEdge(UINavigationBar *bar, UIViewController *top,
                                             CGFloat leftLimit, BOOL navigating) {
    UINavigationItem *item = bar.topItem;
    if (!item || !top) return leftLimit;
    BOOL back = bar.backItem && !item.hidesBackButton;
    NSString *key = [NSString stringWithFormat:@"%@|%.0f|%lu|%d", NSStringFromClass(top.class),
                     CGRectGetWidth(bar.bounds), (unsigned long)item.leftBarButtonItems.count, back];
    NSMutableDictionary<NSString *, NSNumber *> *edges = objc_getAssociatedObject(bar, &kApolloTitleSettledLeadingEdgeKey);
    if (!navigating) {
        if (!edges) {
            edges = [NSMutableDictionary dictionary];
            objc_setAssociatedObject(bar, &kApolloTitleSettledLeadingEdgeKey, edges, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        edges[key] = @(leftLimit);
        return leftLimit;
    }
    NSNumber *edge = edges[key];
    return edge ? edge.doubleValue : leftLimit;
}

// Returns whether the recenter actually ran to a decision. NO means it bailed
// before evaluating (mid push/pop animation, bar not resolvable, zero width) —
// callers must NOT latch "geometry unchanged" observations against a bail, or
// the skipped recenter is never retried until the next real geometry change.
static BOOL ApolloRecenterTitleControl(ApolloNavigationTitleGlassController *controller) {
    UIView *titleControl = controller.titleControl;
    if (!titleControl.window || !titleControl.superview) return NO;

    UINavigationBar *bar = nil;
    for (UIView *v = titleControl.superview; v != nil; v = v.superview) {
        if ([v isKindOfClass:[UINavigationBar class]]) { bar = (UINavigationBar *)v; break; }
    }
    if (!bar) return NO;

    UIViewController *topVC = ApolloOwningTopViewController(titleControl);
    id<UIViewControllerTransitionCoordinator> transition = topVC.transitionCoordinator;
    NSArray<UIView *> *titleCandidates = [controller titleContentViews];
    BOOL segmentedTitle = titleCandidates.count == 1 &&
        [titleCandidates.firstObject isKindOfClass:UISegmentedControl.class];
    // Segmented/native titles already have UIKit's transition geometry. Owned
    // text titles must fit immediately: newly adopted controls start at 1pt,
    // and reused controls otherwise retain the outgoing title's width.
    if (transition.isAnimated && transition != controller.completedTransition &&
        (segmentedTitle || !ApolloNavigationTitlePresentationOwnsControl(titleControl))) {
        // UIKit may animate only nested hosts. Retry explicitly on transition
        // completion/cancellation instead of relying on another layout pass.
        if (controller.pendingTransition != transition) {
            controller.pendingTransition = transition;
            __weak ApolloNavigationTitleGlassController *weakController = controller;
            __weak id<UIViewControllerTransitionCoordinator> weakTransition = transition;
            BOOL registered = [transition animateAlongsideTransition:nil completion:^(__unused id<UIViewControllerTransitionCoordinatorContext> context) {
                ApolloNavigationTitleGlassController *strongController = weakController;
                id<UIViewControllerTransitionCoordinator> completed = weakTransition;
                if (!strongController || strongController.pendingTransition != completed) return;
                strongController.completedTransition = completed;
                strongController.pendingTransition = nil;
                [strongController scheduleTargetRefresh];
            }];
            if (!registered) {
                // NO does not rule out a completion callback. Schedule one
                // extra check for late registration; the coordinator still
                // decides whether the transition has ended.
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                    (int64_t)((transition.transitionDuration + 0.05) * NSEC_PER_SEC)),
                    dispatch_get_main_queue(), ^{ [weakController scheduleTargetRefresh]; });
            }
        }
        if (controller.completedTransition != transition) {
            // A presentation-owned control is reused across pages, so UIKit
            // supplies no size for it: it would keep the outgoing title's
            // fitted width ("Po… Co…" after a narrow profile title) for the
            // whole push. Give the segmented title its own width now; the
            // completion refresh still fits it against the settled edges.
            if (segmentedTitle && ApolloNavigationTitlePresentationOwnsControl(titleControl)) {
                // Never wider than the bar leaves between a standard 44pt
                // button on each side (narrow phones, large text).
                CGFloat available = CGRectGetWidth(bar.bounds) - 2.0 * (44.0 + 2.0 * kApolloTitleButtonSpacing);
                CGFloat naturalWidth = MIN([controller naturalContentWidth], MAX(0, available));
                if (naturalWidth > 1.0 && controller.fittedWidthConstraint &&
                    fabs(controller.fittedWidthConstraint.constant - naturalWidth) > 0.5) {
                    controller.fittedWidthConstraint.constant = naturalWidth;
                    [bar setNeedsLayout];
                }
            }
            return NO;
        }
    }

    // Preserve upstream's interruptible-transition guard for native titles.
    // Owned content must still settle when adopted, before its first frame.
    if (!ApolloNavigationTitlePresentationOwnsControl(titleControl) &&
        (bar.layer.animationKeys.count > 0 || ApolloNavTransitionInFlight())) return NO;

    // Refit even an empty squeezed title, or the old width cap can persist.
    CGRect contentFrame = [controller contentFrameInView:bar];
    CGRect titleBand = [titleControl convertRect:titleControl.bounds toView:bar];

    // A push or pop in flight. The actions' frames below are where they will
    // settle; refit once more at its end in case they settled elsewhere.
    BOOL navigating = transition.isAnimated && transition != controller.completedTransition;
    if (navigating && controller.settlingTransition != transition) {
        controller.settlingTransition = transition;
        __weak ApolloNavigationTitleGlassController *weakController = controller;
        BOOL registered = [transition animateAlongsideTransition:nil completion:^(__unused id<UIViewControllerTransitionCoordinatorContext> context) {
            [weakController scheduleTargetRefresh];
        }];
        if (!registered) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                (int64_t)((transition.transitionDuration + 0.05) * NSEC_PER_SEC)),
                dispatch_get_main_queue(), ^{ [weakController scheduleTargetRefresh]; });
        }
    }

    // Walk the bar's view tree to find the nearest visible content edges on
    // either side. Liquid Glass pills are _UINavigationBarPlatterView instances
    // — their frame IS the visual capsule edge, so treat them as opaque content
    // (don't recurse to the buttons inside, which sit a few points further in).
    // Otherwise recurse into containers (e.g. _UITAMICAdaptorView wrappers) and
    // treat controls / labels / image views / visual-effect bubbles as edges.
    // The medium account sheet sits below Duo's rail, which it already clears
    // from the bar's safe area; its layout margins can still include it.
    UIEdgeInsets chromeInsets = ApolloIsAccountSheetContent(bar)
        ? UIEdgeInsetsZero : ApolloDeviceChromeInsetsForView(bar);
    CGFloat leftLimit = CGRectGetMinX(bar.bounds) + chromeInsets.left;
    CGFloat rightLimit = CGRectGetMaxX(bar.bounds) - chromeInsets.right;
    // A pane's primary navigation bar can extend underneath UIKit's sidebar.
    // Its physical midpoint is then inside the occluded region, not the middle
    // of the visible feed. Fit/center in the usable header, including RTL's
    // trailing sidebar. iPhone keeps its existing whole-bar centering policy.
    CGRect titleBounds = bar.bounds;
    if (ApolloPaneUsesUnifiedChrome(bar) || ApolloDuoUsesCoverContentInsets()) {
        titleBounds.origin.x = leftLimit;
        titleBounds.size.width = MAX(0, rightLimit - leftLimit);
    }
    // A Duo split column is its own title area, and the side each button is on
    // is judged from its middle: a post's comments column starts past the
    // bar's middle, and judged from the bar's, its leading button counted as
    // a trailing one and left the title no room at all.
    CGRect columnBounds = ApolloDuoSplitContentFrame(topVC, bar);
    if (!CGRectIsNull(columnBounds)) titleBounds = columnBounds;
    UIView *jumpBar = ApolloFindJumpBar(titleControl);
    BOOL searching = jumpBar && ApolloJumpBarIsSearching(jumpBar);
    BOOL searchActions = NO;
    CGFloat searchActionsWidth = 0;
    for (UIBarButtonItem *item in bar.topItem.rightBarButtonItems) {
        searchActions |= item.action == @selector(cancelBarButtonItemTappedWithSender:);
        CGFloat width = item.customView ? item.customView.intrinsicContentSize.width : item.width;
        searchActionsWidth += MAX(44.0, width);
    }
    searchActions &= searching;
    // Outgoing platters remain visible during the search handoff. Their moving
    // edges are not the editor's available width; reserve the final items once.
    if (searchActions) {
        // 16pt gap before the cancel cluster. Do not re-subtract layout
        // margins — chromeInsets already honored any hinge extra.
        rightLimit -= 16.0 + searchActionsWidth;
    }
    // The Find in Comments navigator (ApolloFindInCommentsGlass.xm) holds the trailing
    // group for the length of a glass search. Its swap keeps the outgoing action pill's
    // platter on screen for a beat, and a recenter pass landing in that beat fitted the
    // title to that outgoing edge — "264 Comments" squeezed to a 128pt "264 Com…" until
    // the next pass refit it to the navigator's. The navigator's own platter is the edge,
    // laid out or not; the outgoing one is skipped like Apollo's search actions above.
    CGRect navigatorEdge = ApolloFindInCommentsGlassTrailingFrame(bar.topItem, bar);
    if (!searchActions && !CGRectIsNull(navigatorEdge)) {
        searchActions = YES;
        rightLimit = MIN(rightLimit, CGRectGetMinX(navigatorEdge));
    }
    CGRect collapsedActions = ApolloNavigationActionsCollapsedFrame(bar);
    if (!searchActions && !CGRectIsNull(collapsedActions)) {
        if (CGRectGetMidX(collapsedActions) >= CGRectGetMidX(titleBounds)) {
            rightLimit = MIN(rightLimit, CGRectGetMinX(collapsedActions));
        } else {
            leftLimit = MAX(leftLimit, CGRectGetMaxX(collapsedActions));
        }
    }
    NSArray<UIView *> *managedRoots = ApolloNavigationActionsManagedRoots(bar);
    NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithObject:bar];
    // Mid-push the incoming leading buttons fade in near where they settle.
    // Count them from the first frame, or the title fits to an empty edge and
    // is squeezed once they show. Faded trailing content is still skipped.
    NSMutableSet<UIView *> *faded = navigating ? [NSMutableSet set] : nil;
    for (NSUInteger index = 0; index < queue.count; index++) {
        UIView *v = queue[index];
        BOOL parentFaded = [faded containsObject:v];
        for (UIView *child in v.subviews) {
            // Keep fitting independent of the expanded actions. A separate
            // bounded collision offset below moves only titles needing room.
            if (ApolloNavigationActionsViewIsInManagedRoots(child, managedRoots)) continue;
            // The outgoing page's actions linger for a moment after a stack
            // change. Fitting to them squeezed Subreddits to "S" until a later
            // pass refit it (or never, when no later pass came).
            if (ApolloNavigationActionsViewIsStaleForItem(child, bar.topItem)) continue;
            BOOL childFaded = parentFaded || child.alpha < 0.01;
            if (child.hidden || (childFaded && !navigating)) continue;
            NSString *className = NSStringFromClass(child.class);
            // Exclude both titles and their hosts during navigation.
            if ([className containsString:@"NavigationBarTitleControl"] ||
                [className containsString:@"NavigationBarHostedView"] ||
                [className containsString:@"BarBackground"] ||
                [className containsString:@"Snapshot"]) continue;
            if ([titleControl isDescendantOfView:child]) {
                [queue addObject:child];
                if (childFaded) [faded addObject:child];
                continue;
            }
            BOOL isPlatter = [className containsString:@"NavigationBarPlatterView"];

            BOOL isContent = isPlatter ||
                             [child isKindOfClass:[UIControl class]] ||
                             [child isKindOfClass:[UILabel class]] ||
                             [child isKindOfClass:[UIImageView class]] ||
                             [child isKindOfClass:[UIVisualEffectView class]];
            if (!isContent) {
                [queue addObject:child];
                if (childFaded) [faded addObject:child];
                continue;
            }
            if (child.bounds.size.width <= 0 || child.bounds.size.height <= 0) continue;

            CGRect sibInBar = [child convertRect:child.bounds toView:bar];
            // Exclude non-button surfaces; classify pills by the bar midpoint,
            // not the potentially misplaced title.
            if (CGRectGetMaxY(sibInBar) <= CGRectGetMinY(titleBand) ||
                CGRectGetMinY(sibInBar) >= CGRectGetMaxY(titleBand) ||
                CGRectGetWidth(sibInBar) >= CGRectGetWidth(bar.bounds) - 1.0) continue;
            if (CGRectGetMidX(sibInBar) < CGRectGetMidX(titleBounds)) {
                leftLimit = MAX(leftLimit, CGRectGetMaxX(sibInBar));
            } else {
                if (!searchActions && !childFaded) rightLimit = MIN(rightLimit, CGRectGetMinX(sibInBar));
            }
        }
    }
    leftLimit = ApolloTitleSettledLeadingEdge(bar, topVC, leftLimit, navigating);

    const CGFloat kEdgePadding = kApolloTitleButtonSpacing;

    CGFloat capsulePadding = !searching && (jumpBar || !ApolloPaneUsesUnifiedChrome(bar)) &&
        ApolloResolvedScrollEdgeEffectStyle() != ApolloScrollEdgeEffectStyleHard
        ? kApolloTitleCapsuleHorizontalPadding : 0.0;
    CGRect floatingTabs = ApolloIPadFloatingTabsFrame(bar, topVC);
    BOOL lowerIPadTitle = !CGRectIsNull(floatingTabs);
    // Short bars (e.g. Settings) have no search/large-title space beneath the
    // buttons. Reserve only the missing space in the CONTENT controller; the
    // navigation bar and its Back/More buttons must stay on the top row.
    CGFloat contentInset = lowerIPadTitle
        ? MAX(0, CGRectGetMaxY(floatingTabs) + 60.0 - CGRectGetMaxY(bar.bounds)) : 0;
    CGFloat previousInset = [objc_getAssociatedObject(topVC, &kApolloIPadTitleContentInset) doubleValue];
    if (fabs(contentInset - previousInset) > 0.5) {
        UIEdgeInsets insets = topVC.additionalSafeAreaInsets;
        insets.top += contentInset - previousInset;
        objc_setAssociatedObject(topVC, &kApolloIPadTitleContentInset, @(contentInset), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        topVC.additionalSafeAreaInsets = insets;
        ApolloLog(@"[IPadTitleRow] content reservation %.0fpt", contentInset);
    }
    ApolloNavigationTitleGeometry geometry = ApolloNavigationTitleCenteredGeometry(
        titleBounds, leftLimit, rightLimit, capsulePadding, kEdgePadding);

    CGRect actions = ApolloNavigationActionsExpandedFrame(bar);
    // The preference centers between actual controls, never an empty edge.
    // Settings screens with only Back keep their title at the bar midpoint.
    BOOL centerBetweenButtons = !lowerIPadTitle && sCenterTitleBetweenButtons && !sCollapseNavigationActions &&
        !searching && !CGRectIsNull(actions) && !CGRectIsEmpty(actions) &&
        leftLimit > CGRectGetMinX(bar.bounds) + chromeInsets.left + 0.5;
    if (centerBetweenButtons) {
        rightLimit = MIN(rightLimit, CGRectGetMinX(actions));
        geometry.center = (leftLimit + rightLimit) / 2.0;
        geometry.maximumContentWidth = MAX(0, rightLimit - leftLimit -
            2 * (capsulePadding + kEdgePadding));
    }

    // The narrow Duo Account sidebar has Accounts/More on the left and its
    // toggle on the right. Fit the username in the space between those actual
    // groups; a fixed column midpoint unnecessarily cuts that space in half.
    if (ApolloDuoSplitIsSidebarController(topVC) &&
        [NSStringFromClass(topVC.class) isEqualToString:@"Apollo.ProfileViewController"] &&
        CGRectGetWidth(bar.bounds) < 380.0) {
        geometry.center = (leftLimit + rightLimit) / 2.0;
        geometry.maximumContentWidth = MAX(0, rightLimit - leftLimit -
            2 * (capsulePadding + kEdgePadding));
    }

    // Fit the original title through one constraint, preserving native text
    // truncation. Priority 999 yields to required transition constraints.
    // This deferred pass never writes from layoutSubviews, and expanding the
    // actions does not change the fitted width.
    if (lowerIPadTitle) {
        geometry.center = CGRectGetMidX(floatingTabs);
        geometry.maximumContentWidth = MAX(0, CGRectGetWidth(floatingTabs) -
            2 * (capsulePadding + kEdgePadding));
    }
    CGFloat maximumWidth = geometry.maximumContentWidth;
    CGFloat naturalWidth = [controller naturalContentWidth];
    // A newly adopted JumpBar may not have measured its labels yet. Installing
    // a zero-width constraint here makes that temporary size self-perpetuating.
    // Its content/layout callback retries once the native title is ready.
    if (!searching && naturalWidth <= 1.0) return NO;
    // A Live Activity on the unfolded Duo pushes the pill near the midpoint;
    // slide the title into the free space rather than squeezing it to "…".
    if (!searching && !lowerIPadTitle && !centerBetweenButtons) {
        ApolloNavigationTitleGeometry fitted = ApolloNavigationTitleFittedGeometry(geometry,
            MAX(leftLimit, CGRectGetMinX(titleBounds)), MIN(rightLimit, CGRectGetMaxX(titleBounds)),
            naturalWidth, capsulePadding, kEdgePadding);
        if (fitted.center != geometry.center || fitted.maximumContentWidth != geometry.maximumContentWidth) {
            os_log_debug(ApolloFixLog(), "[ApolloFix] [NavigationTitleLayout] %{public}@ slid title center %.1f -> %.1f max %.1f -> %.1f",
                         NSStringFromClass(topVC.class), geometry.center, fitted.center,
                         geometry.maximumContentWidth, fitted.maximumContentWidth);
            geometry = fitted;
            maximumWidth = geometry.maximumContentWidth;
        }
    }
    // Actions that never collapse are a fixed edge. The shift below only slides
    // the title left, so when the leading buttons stop it short of clearing the
    // pill (the same Live Activity with three buttons on the left), truncate
    // the title in the gap rather than leave the capsules overlapping.
    CGRect pinnedActions = ApolloNavigationActionsPinnedFrame(bar);
    BOOL truncatedForPinnedActions = NO;
    if (!searching && !lowerIPadTitle && !centerBetweenButtons &&
        ApolloNavigationTitlePresentationOwnsControl(titleControl) &&
        !CGRectIsNull(pinnedActions) && !CGRectIsEmpty(pinnedActions) &&
        CGRectGetMaxY(pinnedActions) > CGRectGetMinY(titleBand) &&
        CGRectGetMinY(pinnedActions) < CGRectGetMaxY(titleBand)) {
        CGFloat left = MAX(leftLimit, CGRectGetMinX(titleBounds));
        CGFloat right = MIN(CGRectGetMinX(pinnedActions), CGRectGetMaxX(titleBounds));
        CGFloat room = MAX(0, right - left - 2.0 * (capsulePadding + kEdgePadding));
        if (MIN(maximumWidth, naturalWidth) > room + 0.5) {
            geometry.center = (left + right) / 2.0;
            geometry.maximumContentWidth = room;
            maximumWidth = room;
            truncatedForPinnedActions = YES;
        }
    }
    CGFloat fittedWidth = searching ? maximumWidth : MIN(maximumWidth, naturalWidth);
    CGFloat widthTolerance = 0.5 / MAX(1.0, titleControl.traitCollection.displayScale);
    BOOL widthChanged = !controller.fittedWidthConstraint ||
        fabs(controller.fittedWidthConstraint.constant - fittedWidth) > widthTolerance;
    if (truncatedForPinnedActions && widthChanged) {
        ApolloLog(@"[NavigationTitleLayout] %@ truncated title %.1f -> %.1f before actions at x=%.1f",
                  NSStringFromClass(topVC.class), naturalWidth, fittedWidth, CGRectGetMinX(pinnedActions));
    }
    if (!controller.fittedWidthConstraint) {
        controller.fittedWidthConstraint = [titleControl.widthAnchor constraintEqualToConstant:fittedWidth];
        controller.fittedWidthConstraint.priority = 999;
        controller.fittedWidthConstraint.identifier = @"ApolloNavigationTitleFittedWidth";
        controller.fittedWidthConstraint.active = YES;
    } else if (widthChanged) {
        controller.fittedWidthConstraint.constant = fittedWidth;
    }
    if (widthChanged) {
        [bar setNeedsLayout];
        [bar layoutIfNeeded];
    }

    // Center visible JumpBar content; leave its transparent frame to Apollo/UIKit.
    contentFrame = [controller contentFrameInView:bar];
    if (maximumWidth <= 0) {
        [controller applyOverflowClip:CGRectZero];
        return YES;
    }
    if (CGRectIsNull(contentFrame) || CGRectIsEmpty(contentFrame)) {
        [controller applyOverflowClip:CGRectNull];
        return NO;
    }
    CGFloat targetCenter = geometry.center;
    CGRect expandedActions = ApolloNavigationActionsExpandedFrame(bar);
    if (!lowerIPadTitle && !centerBetweenButtons && ApolloNavigationTitlePresentationOwnsControl(titleControl) &&
        !CGRectIsNull(expandedActions) && !CGRectIsEmpty(expandedActions) &&
        CGRectGetMaxX(expandedActions) > geometry.center &&
        CGRectGetMaxY(expandedActions) > CGRectGetMinY(titleBand) &&
        CGRectGetMinY(expandedActions) < CGRectGetMaxY(titleBand)) {
        // Use the unshifted capsule to avoid feeding back our own correction.
        CGRect centered = CGRectOffset(contentFrame,
            geometry.center - CGRectGetMidX(contentFrame), 0);
        centered = CGRectInset(centered, -capsulePadding, 0);
        targetCenter += ApolloNavigationTitleExpandedActionsOffset(titleBounds,
            centered, leftLimit, CGRectGetMinX(expandedActions), kEdgePadding);
    }
    CGFloat delta = targetCenter - CGRectGetMidX(contentFrame);

    // Convert the correction to the parent's coordinates, preserving UIKit's
    // own transform. Only track a previous contribution if UIKit has not
    // replaced that transform since our last pass (e.g. an interactive pop).
    CGAffineTransform desired = titleControl.transform;
    CGFloat previous = CGAffineTransformEqualToTransform(desired, controller.lastAppliedTransform)
        ? controller.appliedTranslationX : 0;
    CGFloat previousY = CGAffineTransformEqualToTransform(desired, controller.lastAppliedTransform)
        ? controller.appliedTranslationY : 0;
    CGPoint origin = [bar convertPoint:CGPointZero toView:titleControl.superview];
    CGPoint shifted = [bar convertPoint:CGPointMake(delta, 0) toView:titleControl.superview];
    CGFloat parentDelta = shifted.x - origin.x;
    CGFloat parentDeltaY = shifted.y - origin.y;
    if (fabs(delta) >= 0.5) {
        desired.tx += parentDelta;
        desired.ty += parentDeltaY;
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        titleControl.transform = desired;
        [CATransaction commit];
        controller.appliedTranslationX = previous + parentDelta;
        controller.appliedTranslationY = previousY + parentDeltaY;
        controller.lastAppliedTransform = desired;
        os_log_debug(ApolloFixLog(), "[ApolloFix] [NavigationTitleLayout] %{public}@ centered edges=%.1f/%.1f content=%.1f max=%.1f shift=%.1f",
                       NSStringFromClass(topVC.class), leftLimit, rightLimit,
                       CGRectGetWidth(contentFrame), maximumWidth, delta);
    }
    if (CGRectGetWidth(contentFrame) > maximumWidth + 0.5) {
        CGFloat halfWidth = maximumWidth / 2.0 + capsulePadding;
        CGRect safe = CGRectMake(targetCenter - halfWidth, CGRectGetMinY(titleBand) - 100,
                                 halfWidth * 2.0, CGRectGetHeight(titleBand) + 200);
        [controller applyOverflowClip:[bar convertRect:safe toView:titleControl]];
    } else {
        [controller applyOverflowClip:CGRectNull];
    }
    return YES;
}

%hook _UINavigationBarTitleControl

- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event {
    ApolloNavigationTitleGlassController *controller =
        objc_getAssociatedObject(self, &kApolloNavigationTitleGlassControllerKey);
    if (controller.overflowMask && !CGRectContainsPoint(controller.overflowClipRect, point)) return NO;
    return %orig;
}

- (void)didMoveToWindow {
    %orig;
    if (!IsLiquidGlass()) return;
    if (!self.window) {
        ApolloNavigationTitleGlassController *controller =
            objc_getAssociatedObject(self, &kApolloNavigationTitleGlassControllerKey);
        if (controller.glassView) ApolloLog(@"[NavigationTitleGlass] title control left the window; capsule dropped");
        [controller invalidate];
        objc_setAssociatedObject(self, &kApolloNavigationTitleGlassControllerKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return;
    }
    // Strong capture, deliberately. This used to capture __weak and reload inside
    // the block, and issue #893 crashed in objc_retain on the reloaded pointer at
    // ApolloUpdateNavigationTitleGlass's entry — i.e. the weak slot handed back a
    // dangling _UINavigationBarTitleControl instead of nil on iOS 27. Owning the
    // view for the one main-queue turn the block takes removes that path entirely
    // and costs nothing: a nav-bar title control outliving its removal by a single
    // runloop hop has no observable effect, and the function already no-ops on a
    // view with no window.
    UIView *titleControl = (UIView *)self;
    dispatch_async(dispatch_get_main_queue(), ^{
        ApolloUpdateNavigationTitleGlass(titleControl);
    });
}

- (void)layoutSubviews {
    %orig;
    if (!IsLiquidGlass()) return;
    // Refresh outside layoutSubviews so capsule sizing and the recenter's own
    // transform/JumpBar writes cannot feed back into UIKit's navigation-bar
    // layout pass.
    if (ApolloNavigationTitlePresentationSuppressesControl((UIView *)self)) return;
    ApolloNavigationTitleGlassController *controller =
        objc_getAssociatedObject(self, &kApolloNavigationTitleGlassControllerKey);
    if (controller) {
        [controller scheduleTargetRefreshIfNeeded];
    } else {
        UIView *titleControl = (UIView *)self;   // strong — see didMoveToWindow (#893)
        dispatch_async(dispatch_get_main_queue(), ^{
            ApolloUpdateNavigationTitleGlass(titleControl);
        });
    }
}

%end

// MARK: - JumpBar search-mode capsule tracking

static void ApolloRefreshJumpBarSearchPresentation(UIView *jumpBar) {
    if (!IsLiquidGlass() || !jumpBar.window) return;
    for (UIView *view = jumpBar.superview; view; view = view.superview) {
        if (![view isMemberOfClass:ApolloClassUINavigationBarTitleControl]) continue;
        ApolloNavigationTitleGlassController *controller =
            objc_getAssociatedObject(view, &kApolloNavigationTitleGlassControllerKey);
        // Settle the field and capsule before the Cancel-item animation commits.
        [controller refreshTargets];
        return;
    }
}
//
// The capsule is only re-measured from _UINavigationBarTitleControl's own
// layout pass, and that pass does not fire when search mode opens or closes:
// Apollo swaps the name label for searchTextField and resizes it from the
// JumpBar's layout, inside a title control whose bounds never change. The
// capsule therefore kept whatever geometry it had before the swap. Re-measuring
// from the JumpBar's own layout is what actually tracks it.

%hook _TtC6Apollo7JumpBar

- (void)endTrackingWithTouch:(UITouch *)touch withEvent:(UIEvent *)event {
    %orig;
    ApolloRefreshJumpBarSearchPresentation((UIView *)self);
}

- (void)searchTextFieldChanged:(UITextField *)field {
    %orig;
    ApolloRefreshJumpBarSearchPresentation((UIView *)self);
}

- (void)layoutSubviews {
    %orig;
    if (!IsLiquidGlass()) return;
    // Schedule only — never size the capsule from inside a layout pass (the
    // glass view is our own subview of this bar). The controller's refresh is
    // already coalesced and no-ops when the frame is unchanged.
    for (UIView *view = ((UIView *)self).superview; view != nil; view = view.superview) {
        if ([view isMemberOfClass:ApolloClassUINavigationBarTitleControl]) {
            ApolloNavigationTitleGlassController *controller =
                objc_getAssociatedObject(view, &kApolloNavigationTitleGlassControllerKey);
            [controller scheduleTargetRefreshIfNeeded];
            return;
        }
    }
}

%end

// Neither the title control NOR UIKit's own bar layout react when a pill
// changes: Apollo installs its trailing buttons asynchronously (mod status,
// translation globe, …), and once a platter appears or resizes, (a) the title
// control keeps the transform computed against the OLD pills, and (b) UIKit's
// content-view constraint solve — which positioned/sized the title wrapper
// against the old pill geometry — goes stale too (observed: wrapper still
// overlapping a platter that had since widened by the globe merge). So on any
// real platter geometry change, mark BOTH the bar's content view (re-solves
// the wrapper) and the title control (re-runs the recenter) dirty. Gated on an
// actual frame delta so steady-state layout passes never dirty an ancestor —
// that's what makes this loop-proof.
//
// Refresh when platter visibility changes, even with an unchanged title frame,
// so only visible platters reserve space.
static const void *kApolloPlatterLastFrameKey = &kApolloPlatterLastFrameKey;

void ApolloNavigationTitlesRefreshBar(UINavigationBar *bar) {
    if (!IsLiquidGlass() || !bar) return;
    ApolloNavigationTitlePresentationRefresh(bar);
    NSMutableArray<UIView *> *q = [NSMutableArray arrayWithObject:(UIView *)bar];
    for (NSUInteger index = 0; index < q.count; index++) {
        UIView *v = q[index];
        NSString *cls = NSStringFromClass(v.class);
        if ([cls containsString:@"NavigationBarContentView"]) {
            [v setNeedsLayout];
        } else if ([cls containsString:@"NavigationBarTitleControl"]) {
            [v setNeedsLayout];
            ApolloUpdateNavigationTitleGlass(v);
            continue;
        }
        for (UIView *c in v.subviews) [q addObject:c];
    }
}

static void ApolloPokeTitleLayoutNearPlatter(UIView *fromView) {
    for (UIView *view = fromView; view; view = view.superview) {
        if ([view isKindOfClass:UINavigationBar.class]) {
            ApolloNavigationTitlesRefreshBar((UINavigationBar *)view);
            return;
        }
    }
}

// Bar-level title/action refresh and hosted-title hit testing. These touch only
// classes that exist on every Liquid Glass runtime, so they are kept out of the
// platter group below: iOS 27 dropped _UINavigationBarPlatterView, which left
// pane titles unrefitted after sidebar and column-width changes there.
%group ApolloLGNavigationBarRefresh

// MARK: - Keep translated titles reachable through their native host
//
// A centered title may extend outside its native wrapper. clipsToBounds=NO
// makes it visible, not hittable; extend only its entry check and keep UIKit's
// hit-test traversal intact.
@interface _UINavigationBarHostedViewWrapper : UIView
@end

static BOOL ApolloHostedTitleContainsPoint(UIView *container, CGPoint point, UIEvent *event) {
    for (UIView *child in container.subviews) {
        if (child.hidden || child.alpha <= 0.01 || !child.userInteractionEnabled) continue;
        CGPoint childPoint = [child convertPoint:point fromView:container];
        if ([NSStringFromClass(child.class) containsString:@"NavigationBarTitleControl"]) {
            if (!objc_getAssociatedObject(child, &kApolloNavigationTitleGlassControllerKey)) continue;
            // Its native pointInside remains authoritative, including our
            // zero-width/overflow mask guard and any UIKit-specific hit slop.
            if ([child pointInside:childPoint withEvent:event]) return YES;
            continue;
        }
        // Keep intervening controls' hit boundaries and sibling regions intact.
        if ([child pointInside:childPoint withEvent:event] &&
            ApolloHostedTitleContainsPoint(child, childPoint, event)) return YES;
    }
    return NO;
}

%hook _UINavigationBarHostedViewWrapper

- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event {
    BOOL nativeContainsPoint = %orig(point, event);
    if (nativeContainsPoint) return YES;
    if (!IsLiquidGlass() || !self.window || self.hidden || self.alpha <= 0.01 ||
        !self.userInteractionEnabled) return NO;
    return ApolloHostedTitleContainsPoint(self, point, event);
}

%end

%hook UINavigationBar

- (void)layoutSubviews {
    %orig;
    if (!IsLiquidGlass()) return;
    // Read/schedule only: bar changes may skip title layout. Check all titles,
    // including the incoming one during navigation.
    ApolloNavigationActionsRefresh(self);
    ApolloNavigationTitlePresentationRefresh(self);
    NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithObject:(UIView *)self];
    for (NSUInteger index = 0; index < queue.count; index++) {
        UIView *view = queue[index];
        if ([NSStringFromClass(view.class) containsString:@"NavigationBarTitleControl"]) {
            ApolloNavigationTitleGlassController *controller =
                objc_getAssociatedObject(view, &kApolloNavigationTitleGlassControllerKey);
            if (controller) [controller scheduleTargetRefreshIfNeeded];
            else ApolloUpdateNavigationTitleGlass(view);
        } else {
            [queue addObjectsFromArray:view.subviews];
        }
    }
}

%end

%end

%group ApolloLGPlatterPoke

%hook _UINavigationBarPlatterView

- (void)setAlpha:(CGFloat)alpha {
    BOOL wasInvisible = self.alpha < 0.01;
    %orig;
    BOOL visibilityChanged = wasInvisible != (self.alpha < 0.01);
    if (IsLiquidGlass() && visibilityChanged) ApolloPokeTitleLayoutNearPlatter(self);
}

- (void)setHidden:(BOOL)hidden {
    BOOL changed = self.hidden != hidden;
    %orig;
    if (IsLiquidGlass() && changed) ApolloPokeTitleLayoutNearPlatter(self);
}

- (void)layoutSubviews {
    %orig;
    if (!IsLiquidGlass()) return;
    CGRect frame = self.frame;
    NSValue *last = objc_getAssociatedObject(self, kApolloPlatterLastFrameKey);
    if (last && CGRectEqualToRect(last.CGRectValue, frame)) return;
    objc_setAssociatedObject(self, kApolloPlatterLastFrameKey, [NSValue valueWithCGRect:frame], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    ApolloPokeTitleLayoutNearPlatter(self);
}

- (void)willMoveToSuperview:(UIView *)newSuperview {
    // Removal never lays the removed pill out again — poke via the superview
    // chain while we still have one.
    if (IsLiquidGlass() && !newSuperview && self.superview) {
        ApolloPokeTitleLayoutNearPlatter(self.superview);
    }
    %orig;
}

%end

%end

// Global appearance changes may not change UIKit's title frame. Refresh every
// live bar; local title/action changes use ApolloNavigationTitlesRefreshBar.
void ApolloNavigationTitlesRefresh(void) {
    if (!IsLiquidGlass()) return;
    for (UIWindow *window in ApolloAllWindows()) {
        NSMutableArray<UIView *> *q = [NSMutableArray arrayWithObject:(UIView *)window];
        for (NSUInteger index = 0; index < q.count; index++) {
            UIView *v = q[index];
            if ([v isKindOfClass:[UINavigationBar class]]) {
                ApolloNavigationTitlesRefreshBar((UINavigationBar *)v);
                continue;
            }
            for (UIView *c in v.subviews) [q addObject:c];
        }
    }
}

// MARK: - AccountManagerViewController top padding fix for Liquid Glass
// In Liquid Glass mode the account switcher popup has no built-in top margin,
// so the X and Edit bar buttons touch the top edge.
//
// Fix: Add additional 12 pts top padding via additionalSafeAreaInsets if using liquid glass.

%hook _TtC6Apollo28AccountManagerViewController

- (void)viewDidLoad {
    %orig;
    if (!IsLiquidGlass()) return;
    ((UIViewController *)self).additionalSafeAreaInsets = UIEdgeInsetsMake(12.0, 0, 0, 0);
}

%end

%ctor {
    %init;
    // Back from the background the Duo may have rebuilt its floating bars.
    [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidBecomeActiveNotification
                                                      object:nil queue:NSOperationQueue.mainQueue
                                                  usingBlock:^(__unused NSNotification *notification) {
        UIViewController *tabs = ApolloMainTabBarController();
        if ([tabs isKindOfClass:UITabBarController.class]) {
            ApolloTabBarSwipeScheduleLensCheck((UITabBarController *)tabs);
        }
    }];
    // Programmatic entry also needs a refresh, but editing starts before Apollo
    // finishes replacing the trailing buttons. Measure after that setup returns.
    [[NSNotificationCenter defaultCenter] addObserverForName:UITextFieldTextDidBeginEditingNotification
                                                     object:nil queue:nil
                                                 usingBlock:^(NSNotification *notification) {
        UIView *field = notification.object;
        if ([field isKindOfClass:UITextField.class] &&
            [field.superview isMemberOfClass:ApolloClassJumpBar]) {
            __weak UIView *jumpBar = field.superview;
            dispatch_async(dispatch_get_main_queue(), ^{
                ApolloRefreshJumpBarSearchPresentation(jumpBar);
            });
        }
    }];
    // _UINavigationBarPlatterView only exists on iOS 26+ — register the poke
    // hooks only when the class is present so older runtimes skip it cleanly.
    %init(ApolloLGNavigationBarRefresh);
    if (objc_getClass("_UINavigationBarPlatterView")) {
        %init(ApolloLGPlatterPoke);
    }
    // Header Style switches change no title geometry, so the change-gated
    // capsule refresh would see an identical bar and do nothing — force a
    // refresh on every live bar to install/remove the capsule immediately.
    [[NSNotificationCenter defaultCenter] addObserverForName:ApolloScrollEdgeEffectStyleChangedNotification
                                                       object:nil
                                                        queue:[NSOperationQueue mainQueue]
                                                   usingBlock:^(__unused NSNotification *notification) {
        ApolloNavigationTitlesRefresh();
    }];
}
