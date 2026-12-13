#import "ApolloAutoHideTabBar.h"
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <math.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import "ApolloAutoHideTabBar.h"
#import "ApolloCommon.h"
#import "ApolloTopBarScrollPresentation.h"
#import "ApolloCompactTabBarView.h"
#import <WebKit/WebKit.h>
#import "ApolloListLayoutSupport.h"
#import "ApolloState.h"
#import "ApolloDuoRail.h"
#import "ipad/ApolloPaneLayout.h"
#import "ipad/ApolloPaneSplitViewController.h"
#import "ApolloUserAvatars.h"
#import "ApolloIPadTabBarBottom.h"
#import "UserDefaultConstants.h"
#import "ApolloClasses.h"
#import "ApolloSwiftRuntime.h"

// MARK: - Tab Bar Auto-Hide Reveal Fix
//
// Apollo's "Hide Bars on Scroll" (Settings > General > Other) toggles
// UINavigationController.hidesBarsOnSwipe on every nav controller. Two paths:
//
// iOS 26+ (Liquid Glass):
//   Left/Right use UIKit's native scroll-down collapse and a provider-driven
//   reveal. A scoped guard prevents bottom rubber-banding from expanding them.
//   Fade hides the full bar. Down slides/fades it away. Minimize morphs into
//   a compact, centered glass pill naming the current tab, like Safari's
//   Bottom toolbar. Tap it to expand.
//
//   Two-Gesture preserves the established legacy semantics: a deliberate
//   reverse scroll expands before the top, and the first following collapse
//   gesture is consumed so the second collapses. Classic uses the normalized
//   one-gesture response: reverse motion expands and the very next downward
//   gesture collapses. Left/Right reveal through UIKit's floating provider;
//   Fade/Down/Minimize use custom
//   presentation animations. Hide Top Bar Too optionally springs the navigation
//   bar out and back with the same targets, leaving native layout intact.
//
// iOS <26 (legacy mirror):
//   Apollo's hide-on-swipe hides the bottom UITabBar but never restores it.
//   The top nav bar still reveals because iOS owns that path via
//   barHideOnSwipeGestureRecognizer. We piggyback on the working top-bar
//   show/hide and mirror it onto the enclosing UITabBarController's tab bar.

@interface UITabBarController (ApolloHideFix)
- (void)setTabBarHidden:(BOOL)hidden animated:(BOOL)animated; // private
- (void)_apolloExpandCompactTabBar:(id)sender;
@end

// iOS 26 SDK selector — declared via NSInteger to avoid a hard SDK dependency.
typedef NS_ENUM(NSInteger, ApolloTabBarMinimizeBehavior) {
    ApolloTabBarMinimizeBehaviorNever = 1,
    ApolloTabBarMinimizeBehaviorOnScrollDown = 2,
};

static char kApolloRequestedHidesBarsOnSwipeKey;
static char kApolloTabBarRuntimeStateKey;
static char kApolloTabBarScrollRuntimeStateKey;
static char kApolloAutoHidePanObserverAttachedKey;
static char kApolloTabBarPresentationOwnershipKey;
static char kApolloNativeBottomGuardInteractionKey;

static void ApolloPrepareNativeScrollAwayBottomGuard(UITabBarController *tbc);
static void ApolloRefreshNativeScrollAwayBottomGuard(UITabBarController *tbc);

// UIKit's native collapse settles quickly; use the same compact cadence for
// our provider-driven reveal so reversing scroll direction feels symmetric.
static const NSTimeInterval ApolloAnimatedRevealDurationSeconds = 0.18;
static const NSTimeInterval ApolloTabBarPresentationDurationSeconds = 0.25;
static const NSTimeInterval ApolloRevealTransientRetrySeconds = 0.12;
static const NSInteger ApolloRevealMaxTransientRetries = 8;
static const CGFloat ApolloTwoGestureUpwardRevealDistanceThreshold = 120.0;
static const CGFloat ApolloTabBarPresentationDirectionThreshold = 12.0;
static NSUInteger sApolloScrollGestureToken = 0;
// Process-wide prerequisite cache. This must mirror Apollo's persisted
// preference, not the most recent UINavigationController setter argument:
// individual navigation contexts can temporarily request NO during lifecycle
// restoration even while the app-wide setting remains enabled.
static BOOL sApolloNativeHideBarsOnScrollPreferenceEnabled = NO;

static BOOL ApolloNativeHideBarsOnScrollPreferenceEnabled(void) {
    return [[NSUserDefaults standardUserDefaults] boolForKey:UDKeyNativeHideBarsOnScroll];
}

// UIKit's minimize can't move the iPad top tabs, so every style takes the
// custom path there. iPad's bottom tabs are UIKit's bar and need nothing.
static BOOL ApolloTabBarCustomPresentationEnabled(void) {
    return ApolloTabBarHideStyleUsesCustomPresentation(sTabBarHideStyle) || ApolloIPadTabsNeedScrollHiding();
}

static BOOL ApolloTabBarManualNativeMorphEnabled(void) {
    return (sTabBarHideStyle == ApolloTabBarHideStyleLeft ||
            sTabBarHideStyle == ApolloTabBarHideStyleRight) && !ApolloIPadTabsNeedScrollHiding();
}

static ApolloTabBarMinimizeBehavior ApolloDesiredTabBarMinimizeBehavior(BOOL enabled) {
    return enabled && ApolloTabBarManualNativeMorphEnabled()
        ? ApolloTabBarMinimizeBehaviorOnScrollDown
        : ApolloTabBarMinimizeBehaviorNever;
}

@class ApolloTabBarRevealAnimator;
@class ApolloMinimizeTransitionAnimator;

@interface UIScrollView (ApolloAutoHidePan)
- (void)_apolloAutoHideTabBarPanChanged:(UIPanGestureRecognizer *)pan;
@end

// One controller-owned mutable state object replaces the former collection of
// boxed associated values. Scroll tracking mutates primitive fields without
// allocating an NSNumber on every content-offset update.
@interface ApolloTabBarRuntimeState : NSObject
@property (nonatomic, assign) BOOL hasAppliedMinimizeBehavior;
@property (nonatomic, assign) BOOL hasDuoScrollPolicy;
@property (nonatomic, assign) BOOL duoBottomBarEligible;
@property (nonatomic, assign) BOOL duoPolicyUpdateScheduled;
@property (nonatomic, assign) NSInteger appliedMinimizeBehavior;
@property (nonatomic, strong) ApolloTabBarRevealAnimator *revealAnimator;
@property (nonatomic, weak) UIViewController *scrollToTopOwner;
// Set with scrollToTopOwner but not weak, so the hold still releases after the
// owner is gone.
@property (nonatomic, assign) BOOL scrollToTopHeld;
@property (nonatomic, assign) BOOL twoGestureRevealActive;
@property (nonatomic, assign) BOOL twoGestureRearmAfterGesture;
@property (nonatomic, assign) NSUInteger twoGestureRevealGestureToken;
@property (nonatomic, assign) BOOL hasPresentationTarget;
@property (nonatomic, assign) BOOL presentationTargetHidden;
@property (nonatomic, assign) BOOL presentationAnimationActive;
@property (nonatomic, assign) NSUInteger presentationGeneration;
@property (nonatomic, assign) ApolloTabBarHideStyle presentationStyle;
@property (nonatomic, strong) ApolloCompactTabBarView *compactPill;
@property (nonatomic, strong) ApolloMinimizeTransitionAnimator *minimizeAnimator;
@property (nonatomic, assign) CGRect minimizeExpandedFrame;
@property (nonatomic, assign) CGRect minimizeCompactFrame;
@property (nonatomic, assign) BOOL minimizeRevalidationScheduled;
@end

@implementation ApolloTabBarRuntimeState
@end

static ApolloTabBarRuntimeState *ApolloRuntimeState(UITabBarController *tbc,
                                                     BOOL create) {
    if (!tbc) return nil;
    ApolloTabBarRuntimeState *state =
        objc_getAssociatedObject(tbc, &kApolloTabBarRuntimeStateKey);
    if (!state && create) {
        state = [ApolloTabBarRuntimeState new];
        objc_setAssociatedObject(tbc, &kApolloTabBarRuntimeStateKey, state,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    return state;
}

// Per-list primitives keep the Two-Gesture semantics without
// bringing back NSNumber allocation on every content-offset update.
@interface ApolloTabBarScrollRuntimeState : NSObject
@property (nonatomic, assign) NSUInteger gestureToken;
@property (nonatomic, assign) CGFloat upwardRevealDistance;
@property (nonatomic, assign) CGFloat lastIntentPanTranslationY;
@property (nonatomic, assign) BOOL hasIntentPanTranslation;
@property (nonatomic, assign) NSInteger presentationDirection;
@property (nonatomic, assign) CGFloat presentationDirectionalDistance;
@property (nonatomic, assign) BOOL presentationDirectionTriggered;
@property (nonatomic, weak) UITabBarController *cachedTabBarController;
@property (nonatomic, assign) BOOL hasCachedMinimizeEligibility;
@property (nonatomic, assign) BOOL cachedMinimizeEligibility;
@end

@implementation ApolloTabBarScrollRuntimeState
@end

static ApolloTabBarScrollRuntimeState *ApolloScrollRuntimeState(UIScrollView *scrollView,
                                                                 BOOL create) {
    if (!scrollView) return nil;
    ApolloTabBarScrollRuntimeState *state =
        objc_getAssociatedObject(scrollView, &kApolloTabBarScrollRuntimeStateKey);
    if (!state && create) {
        state = [ApolloTabBarScrollRuntimeState new];
        objc_setAssociatedObject(scrollView, &kApolloTabBarScrollRuntimeStateKey, state,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    return state;
}

typedef NS_ENUM(NSInteger, ApolloTabBarPresentationScrollDirection) {
    ApolloTabBarPresentationScrollDirectionNone = 0,
    ApolloTabBarPresentationScrollDirectionTowardTop = -1,
    ApolloTabBarPresentationScrollDirectionAwayFromTop = 1,
};

static void ApolloResetPresentationScrollIntent(ApolloTabBarScrollRuntimeState *state) {
    if (!state) return;
    state.presentationDirection = ApolloTabBarPresentationScrollDirectionNone;
    state.presentationDirectionalDistance = 0.0;
    state.presentationDirectionTriggered = NO;
}

static BOOL ApolloAccumulatePresentationScrollIntent(ApolloTabBarScrollRuntimeState *state,
                                                       ApolloTabBarPresentationScrollDirection direction,
                                                       CGFloat distance) {
    if (!state || direction == ApolloTabBarPresentationScrollDirectionNone || distance <= 0.0) {
        return NO;
    }
    if (state.presentationDirection != direction) {
        state.presentationDirection = direction;
        state.presentationDirectionalDistance = distance;
        state.presentationDirectionTriggered = NO;
    } else if (!state.presentationDirectionTriggered) {
        state.presentationDirectionalDistance += distance;
    }
    if (state.presentationDirectionTriggered ||
        state.presentationDirectionalDistance < ApolloTabBarPresentationDirectionThreshold) return NO;

    state.presentationDirectionTriggered = YES;
    state.presentationDirectionalDistance = 0.0;
    return YES;
}

static SEL ApolloMinimizeBehaviorSetter(void) {
    return @selector(setTabBarMinimizeBehavior:);
}

BOOL ApolloSupportsNativeTabBarScrollBehavior(void) {
    static BOOL supported = NO;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        supported = IsLiquidGlass() &&
            [UITabBarController instancesRespondToSelector:ApolloMinimizeBehaviorSetter()];
    });
    return supported;
}

static NSInteger ApolloCurrentMinimizeBehavior(UITabBarController *tbc) {
    SEL getter = @selector(tabBarMinimizeBehavior);
    if (!tbc || ![tbc respondsToSelector:getter]) return NSNotFound;
    return ((NSInteger (*)(id, SEL))objc_msgSend)(tbc, getter);
}

static void ApolloApplyMinimizeBehaviorInternal(UITabBarController *tbc,
                                                ApolloTabBarMinimizeBehavior behavior,
                                                BOOL reconcileUIKitState) {
    if (!tbc || !ApolloSupportsNativeTabBarScrollBehavior()) return;
    if (!ApolloDuoAllowsTabBarScrollHiding()) behavior = ApolloTabBarMinimizeBehaviorNever;
    ApolloTabBarRuntimeState *state = ApolloRuntimeState(tbc, YES);
    if (state.hasAppliedMinimizeBehavior &&
        state.appliedMinimizeBehavior == (NSInteger)behavior) {
        if (!reconcileUIKitState) return;
        if (ApolloCurrentMinimizeBehavior(tbc) == (NSInteger)behavior) return;
    }

    SEL sel = ApolloMinimizeBehaviorSetter();
    NSMethodSignature *sig = [tbc methodSignatureForSelector:sel];
    if (!sig) return;
    NSInvocation *inv = [NSInvocation invocationWithMethodSignature:sig];
    inv.target = tbc;
    inv.selector = sel;
    NSInteger raw = (NSInteger)behavior;
    [inv setArgument:&raw atIndex:2];
    [inv invoke];
    state.hasAppliedMinimizeBehavior = YES;
    state.appliedMinimizeBehavior = raw;
    if (behavior == ApolloTabBarMinimizeBehaviorOnScrollDown) {
        ApolloRefreshNativeScrollAwayBottomGuard(tbc);
    }
    ApolloLog(@"[AutoHideTabBarFix] Native tabBarMinimizeBehavior=%ld reconcile=%d on %@",
              (long)raw, reconcileUIKitState, NSStringFromClass([tbc class]));
}

static void ApolloApplyMinimizeBehavior(UITabBarController *tbc,
                                        ApolloTabBarMinimizeBehavior behavior) {
    // This helper is reached from scroll callbacks and Apollo's repeated
    // hidesBarsOnSwipe configuration. Trust our requested-value cache here:
    // consulting UIKit's live property on every call made iOS 27 repeatedly
    // reapply its own transition state at display-link cadence.
    ApolloApplyMinimizeBehaviorInternal(tbc, behavior, NO);
}

static void ApolloHoldCompletedTwoGestureReveal(UITabBarController *tbc) {
    ApolloTabBarRuntimeState *state = ApolloRuntimeState(tbc, NO);
    BOOL topTapHold = state.scrollToTopOwner &&
        state.scrollToTopOwner.navigationController.topViewController == state.scrollToTopOwner;
    if ((!topTapHold && (!state.twoGestureRevealActive || sClassicTabBarScrollBehavior)) ||
        state.revealAnimator || !ApolloTabBarManualNativeMorphEnabled()) return;

    // Left/Right need .never to consume the next gesture, but changing that
    // policy also makes UIKit expand the bar immediately. Only install the
    // hold once our reveal has reached its expanded endpoint; doing it when
    // the display link starts snaps open, then back to the collapsed frame.
    ApolloApplyMinimizeBehavior(tbc, ApolloTabBarMinimizeBehaviorNever);
}

// Walk only the parentViewController chain so modally-presented nav controllers
// (share sheets, document pickers, etc.) are skipped — mirroring their hidden
// state onto the main tab bar would spuriously hide it.
static UITabBarController *ApolloLocateTabBarController(UINavigationController *nav) {
    UIViewController *vc = nav;
    while (vc) {
        if ([vc isKindOfClass:[UITabBarController class]]) return (UITabBarController *)vc;
        vc = vc.parentViewController;
    }
    return nil;
}

static void ApolloStoreRequestedHidesBarsOnSwipe(UINavigationController *nav, BOOL value) {
    if (!nav) return;
    objc_setAssociatedObject(nav, &kApolloRequestedHidesBarsOnSwipeKey, @(value), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static BOOL ApolloNavWantsNativeTabBarMinimize(UINavigationController *nav) {
    if (!nav) return NO;
    NSNumber *stored = objc_getAssociatedObject(nav, &kApolloRequestedHidesBarsOnSwipeKey);
    if ([stored isKindOfClass:[NSNumber class]]) {
        return stored.boolValue;
    }
    return nav.hidesBarsOnSwipe;
}

// This predicate sits directly in UIScrollView.setContentOffset: while Mode B
// is enabled. The generic shared enumerator returns a newly-created NSArray for
// every tab child, which previously meant at least one autoreleased allocation
// per content-offset update on iPhone and several mutable/immutable arrays per
// update on iPad. Keep the two real app topologies allocation-free and reserve
// the generic enumerator for an unrelated UISplitViewController fallback.
#if APOLLO_SIM_BUILD
static NSUInteger sApolloAutoHideDirectTabScans = 0;
static NSUInteger sApolloAutoHidePaneTabScans = 0;
static NSUInteger sApolloAutoHideGenericFallbackScans = 0;
#endif

static BOOL ApolloTabChildWantsNativeMinimize(UIViewController *child) {
    if (!child) return NO;

    if ([child isKindOfClass:[UINavigationController class]]) {
#if APOLLO_SIM_BUILD
        sApolloAutoHideDirectTabScans++;
#endif
        return ApolloNavWantsNativeTabBarMinimize((UINavigationController *)child);
    }

    if (ApolloPaneLayoutActive() &&
        [child isKindOfClass:[ApolloPaneSplitViewController class]]) {
#if APOLLO_SIM_BUILD
        sApolloAutoHidePaneTabScans++;
#endif
        ApolloPaneSplitViewController *pane = (ApolloPaneSplitViewController *)child;
        if (!pane.isCollapsed) return NO; // Neighboring pane context rows stay fixed.
        UIViewController *visible = [pane apollo_preferredContentColumnController];
        return [visible isKindOfClass:UINavigationController.class] &&
            ApolloNavWantsNativeTabBarMinimize((id)visible);
    }

    if ([child isKindOfClass:[UISplitViewController class]]) {
#if APOLLO_SIM_BUILD
        sApolloAutoHideGenericFallbackScans++;
#endif
        for (UINavigationController *nav in ApolloAllNavigationControllersForTabChild(child)) {
            if (ApolloNavWantsNativeTabBarMinimize(nav)) return YES;
        }
        return NO;
    }

    // Plain tab children are rare in Apollo, but this preserves the shared
    // helper's stock fallback without creating a one-element array.
    UINavigationController *nav = child.navigationController;
#if APOLLO_SIM_BUILD
    sApolloAutoHideDirectTabScans++;
#endif
    return ApolloNavWantsNativeTabBarMinimize(nav);
}

static BOOL ApolloTabBarControllerWantsNativeMinimize(UITabBarController *tbc) {
    if (!tbc || !ApolloDuoAllowsTabBarScrollHiding()) return NO;
    return ApolloTabChildWantsNativeMinimize(tbc.selectedViewController);
}

#if APOLLO_SIM_BUILD
NSString *ApolloAutoHideTabBarSimScanStatus(NSUInteger iterations) {
    UIViewController *controller = ApolloMainTabBarController();
    UITabBarController *tbc = [controller isKindOfClass:[UITabBarController class]]
        ? (UITabBarController *)controller : nil;
    if (!tbc) return @"no tab bar controller pass=0";

    iterations = MIN(MAX(iterations, 1), 100000);
    sApolloAutoHideDirectTabScans = 0;
    sApolloAutoHidePaneTabScans = 0;
    sApolloAutoHideGenericFallbackScans = 0;
    CFTimeInterval started = CACurrentMediaTime();
    BOOL wanted = NO;
    for (NSUInteger index = 0; index < iterations; index++) {
        wanted = ApolloTabBarControllerWantsNativeMinimize(tbc);
    }
    CFTimeInterval elapsed = CACurrentMediaTime() - started;
    BOOL pane = ApolloPaneLayoutActive();
    BOOL pass = sApolloAutoHideGenericFallbackScans == 0 &&
        (pane ? sApolloAutoHidePaneTabScans > 0 : sApolloAutoHideDirectTabScans > 0);
    return [NSString stringWithFormat:
        @"iterations=%lu pane=%d directScans=%lu paneScans=%lu "
         "genericFallbackArrayScans=%lu elapsedMs=%.3f checksum=%d pass=%d",
        (unsigned long)iterations, pane,
        (unsigned long)sApolloAutoHideDirectTabScans,
        (unsigned long)sApolloAutoHidePaneTabScans,
        (unsigned long)sApolloAutoHideGenericFallbackScans,
        elapsed * 1000.0, wanted, pass];
}

NSString *ApolloAutoHideTabBarSimSetPolicy(BOOL enabled) {
    UIViewController *controller = ApolloMainTabBarController();
    UITabBarController *tbc = [controller isKindOfClass:[UITabBarController class]]
        ? (UITabBarController *)controller : nil;
    if (!tbc) return @"policy unavailable pass=0";
    for (UIViewController *child in tbc.viewControllers) {
        if ([child isKindOfClass:[UINavigationController class]]) {
            ((UINavigationController *)child).hidesBarsOnSwipe = enabled;
            continue;
        }
        if (ApolloPaneLayoutActive() &&
            [child isKindOfClass:[ApolloPaneSplitViewController class]]) {
            ApolloPaneSplitViewController *pane = (ApolloPaneSplitViewController *)child;
            UINavigationController *primary =
                [pane apollo_navigationControllerForColumn:ApolloPaneColumnPrimary];
            UINavigationController *detail =
                [pane apollo_navigationControllerForColumn:ApolloPaneColumnSecondary];
            primary.hidesBarsOnSwipe = enabled;
            if (detail != primary) detail.hidesBarsOnSwipe = enabled;
            continue;
        }
        for (UINavigationController *navigationController in
                ApolloAllNavigationControllersForTabChild(child)) {
            navigationController.hidesBarsOnSwipe = enabled;
        }
    }
    BOOL wanted = ApolloTabBarControllerWantsNativeMinimize(tbc);
    NSInteger behavior = ApolloCurrentMinimizeBehavior(tbc);
    BOOL pass = wanted == enabled && behavior == (enabled
        ? ApolloTabBarMinimizeBehaviorOnScrollDown
        : ApolloTabBarMinimizeBehaviorNever);
    return [NSString stringWithFormat:
        @"enabled=%d wanted=%d behavior=%ld pane=%d pass=%d", enabled, wanted,
        (long)behavior, ApolloPaneLayoutActive(), pass];
}
#endif

BOOL ApolloTabBarIsHideOnScrollPresentationOwned(UITabBar *tabBar) {
    return [objc_getAssociatedObject(tabBar,
                                     &kApolloTabBarPresentationOwnershipKey) boolValue];
}

static void ApolloSetTabBarPresentationOwnership(UITabBar *tabBar, BOOL owned) {
    objc_setAssociatedObject(tabBar, &kApolloTabBarPresentationOwnershipKey,
                             owned ? @YES : nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static void ApolloCommitTabBarPresentation(UITabBar *tabBar,
                                           CGFloat alpha,
                                           CATransform3D sublayerTransform,
                                           BOOL hidden) {
    tabBar.alpha = alpha;
    tabBar.transform = CGAffineTransformIdentity;
    tabBar.layer.sublayerTransform = sublayerTransform;
    tabBar.userInteractionEnabled = !hidden;
    tabBar.accessibilityElementsHidden = hidden;
    ApolloSetTabBarPresentationOwnership(tabBar, hidden);
}

// MARK: Safari-style Minimize presentation
//
// Measured from Safari's Bottom toolbar on iOS 26.5 (402x874 points): its
// compact capsule is 96x32 at (153,828), with a 14-point bottom gap. Collapse
// settles in ~0.367s. Reveal reaches 99% in ~0.345s after the press, then
// has a slight settling tail. Keep UIKit's real tab-bar frame/insets
// untouched and resize only the native glass platter. A clear sibling supplies
// the compact title without adding another backdrop or a copied selection.
static CGRect ApolloMinimizeExpandedFrame(UITabBar *tabBar) {
    UIView *platter = ApolloExpandedTabBarPlatter(tabBar);
    // Read the untransformed native owner before taking presentation control.
    return platter && tabBar.superview
        ? [platter convertRect:platter.bounds toView:tabBar.superview] : CGRectNull;
}

static CGRect ApolloMinimizeCompactFrame(UITabBar *tabBar, ApolloCompactTabBarView *pill) {
    CGRect barFrame = [tabBar.superview convertRect:tabBar.bounds fromView:tabBar];
    CGSize size = [pill compactSize];
    size.width = MIN(size.width, MAX(44.0, barFrame.size.width - 32.0));
    CGFloat bottomGap = MAX(8.0, tabBar.window.safeAreaInsets.bottom - 20.0);
    return CGRectMake(CGRectGetMidX(barFrame) - size.width * 0.5,
        CGRectGetMaxY(barFrame) - bottomGap - size.height, size.width, size.height);
}

static BOOL ApolloMinimizeCanPresent(UITabBarController *tbc, CGRect expanded) {
    // Release Minimize when a fold moves the bottom bar into the side rail.
    if (!ApolloDuoAllowsTabBarScrollHiding()) return NO;
    UITabBar *tabBar = tbc.tabBar;
    if (CGRectIsNull(expanded) || CGRectIsEmpty(expanded) || !tabBar.window || tabBar.hidden) return NO;
    if (@available(iOS 18.0, *)) {
        if (tbc.isTabBarHidden) return NO;
    }
    CGRect frame = [tbc.view convertRect:tabBar.bounds fromView:tabBar];
    return CGRectGetMidY(frame) >= CGRectGetMidY(tbc.view.bounds);
}

static NSString *ApolloMinimizeTabTitle(UITabBar *tabBar) {
    UITabBarItem *item = tabBar.selectedItem;
    // Icon-Only clears title while preserving its real accessibility label.
    NSString *title = item.title.length ? item.title : item.accessibilityLabel;
    return title.length ? title : @"Tabs";
}

// Geometry samples from Safari Bottom on the same iOS 26.5 simulator. These
// are elapsed seconds, not evenly spaced video frames: simctl recordings use
// variable frame rate. Separate curves retain Safari's different collapse and
// reveal cadence instead of approximating both with one UIKit ease/spring.
typedef struct {
    NSTimeInterval time;
    CGFloat progress;
} ApolloMinimizeMotionSample;

// Retain the measured curve and its settling shape at a slightly brisker pace.
static const CGFloat ApolloMinimizeMotionPlaybackRate = 1.10;

static const ApolloMinimizeMotionSample ApolloMinimizeCollapseMotion[] = {
    {0.000000, -0.000000},
    {0.015000, 0.175270},
    {0.046667, 0.196879},
    {0.058333, 0.237695},
    {0.091667, 0.321729},
    {0.103333, 0.396158},
    {0.120000, 0.500600},
    {0.135000, 0.597839},
    {0.151667, 0.660264},
    {0.168333, 0.727491},
    {0.186667, 0.785114},
    {0.201667, 0.828331},
    {0.218333, 0.870348},
    {0.235000, 0.903962},
    {0.255000, 0.925570},
    {0.268333, 0.948379},
    {0.285000, 0.965186},
    {0.303333, 0.977191},
    {0.336667, 0.986795},
    {0.366667, 1.000000},
};
static const ApolloMinimizeMotionSample ApolloMinimizeExpandMotion[] = {
    {0.000000, 0.000000},
    {0.013333, 0.035760},
    {0.030000, 0.109834},
    {0.048333, 0.212005},
    {0.063333, 0.335888},
    {0.081667, 0.499361},
    {0.088333, 0.554278},
    {0.111667, 0.633461},
    {0.145000, 0.767561},
    {0.178333, 0.803321},
    {0.211667, 0.854406},
    {0.246667, 0.896552},
    {0.281667, 0.937420},
    {0.311667, 0.970626},
    {0.345000, 0.991060},
    {0.376667, 1.000000},
    {0.423333, 1.019157},
    {0.505000, 1.011494},
    {0.625000, 0.997446},
    {0.905000, 1.000000},
};

@interface ApolloMinimizeTransitionAnimator : NSObject
@property (nonatomic, strong) CADisplayLink *displayLink;
@property (nonatomic, assign) BOOL compact;
@property (nonatomic, assign) CFTimeInterval startedAt;
@property (nonatomic, assign) NSTimeInterval startOffset;
@property (nonatomic, copy) void (^update)(CGFloat expansionProgress);
@property (nonatomic, copy) void (^completion)(void);
- (void)startFromExpansionProgress:(CGFloat)progress;
- (void)invalidate;
- (void)step:(CADisplayLink *)link;
@end

@interface ApolloMinimizeDisplayLinkProxy : NSObject
@property (nonatomic, weak) ApolloMinimizeTransitionAnimator *animator;
- (void)tick:(CADisplayLink *)link;
@end
@implementation ApolloMinimizeDisplayLinkProxy
- (void)tick:(CADisplayLink *)link {
    ApolloMinimizeTransitionAnimator *animator = self.animator;
    if (animator) [animator step:link];
    else [link invalidate];
}
@end

@implementation ApolloMinimizeTransitionAnimator
- (void)startFromExpansionProgress:(CGFloat)progress {
    const ApolloMinimizeMotionSample *samples = self.compact ? ApolloMinimizeCollapseMotion : ApolloMinimizeExpandMotion;
    NSUInteger count = self.compact ? sizeof(ApolloMinimizeCollapseMotion) / sizeof(*samples)
                                   : sizeof(ApolloMinimizeExpandMotion) / sizeof(*samples);
    CGFloat motionProgress = self.compact ? 1.0 - progress : progress;
    // A reversal resumes at the recorded curve's matching size. It never
    // jumps to an endpoint or reruns a full-duration animation for a sliver.
    for (NSUInteger i = 1; i < count; i++) {
        if (motionProgress > samples[i].progress) continue;
        CGFloat span = samples[i].progress - samples[i - 1].progress;
        CGFloat fraction = span > 0.0 ? (motionProgress - samples[i - 1].progress) / span : 0.0;
        self.startOffset = samples[i - 1].time + fraction * (samples[i].time - samples[i - 1].time);
        break;
    }
    // Begin the measured timeline on the first display callback. Preparing
    // UIKit's new glass can defer that callback; charging setup time against
    // the motion would skip its wide intermediate frames and look like a snap.
    self.startedAt = 0.0;
    ApolloMinimizeDisplayLinkProxy *proxy = [ApolloMinimizeDisplayLinkProxy new];
    proxy.animator = self;
    self.displayLink = [CADisplayLink displayLinkWithTarget:proxy selector:@selector(tick:)];
    if (@available(iOS 15.0, *)) {
        float maximum = (float)UIScreen.mainScreen.maximumFramesPerSecond;
        self.displayLink.preferredFrameRateRange = CAFrameRateRangeMake(MIN(60.0f, maximum), maximum, maximum);
    }
    [self.displayLink addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
}
- (void)step:(CADisplayLink *)link {
    const ApolloMinimizeMotionSample *samples = self.compact ? ApolloMinimizeCollapseMotion : ApolloMinimizeExpandMotion;
    NSUInteger count = self.compact ? sizeof(ApolloMinimizeCollapseMotion) / sizeof(*samples)
                                   : sizeof(ApolloMinimizeExpandMotion) / sizeof(*samples);
    // timestamp is the PREVIOUS display frame, which can be 33 ms old on
    // the first callback. Starting there would skip the reveal's gentle onset.
    if (self.startedAt == 0.0) self.startedAt = link.targetTimestamp;
    NSTimeInterval played = MAX(0.0, link.targetTimestamp - self.startedAt) *
        ApolloMinimizeMotionPlaybackRate;
    NSTimeInterval elapsed = played + self.startOffset;
    BOOL inactive = UIApplication.sharedApplication.applicationState != UIApplicationStateActive;
    BOOL motionFinished = elapsed >= samples[count - 1].time;
    CGFloat progress = 1.0;
    if (!motionFinished && !inactive) {
        for (NSUInteger i = 1; i < count; i++) {
            if (elapsed > samples[i].time) continue;
            CGFloat fraction = (elapsed - samples[i - 1].time) / (samples[i].time - samples[i - 1].time);
            progress = samples[i - 1].progress + fraction * (samples[i].progress - samples[i - 1].progress);
            break;
        }
    }
    if (self.update) {
        [UIView performWithoutAnimation:^{ self.update(self.compact ? 1.0 - progress : progress); }];
    }
    if (inactive || motionFinished) {
        void (^completion)(void) = self.completion;
        [self invalidate];
        if (completion) completion();
    }
}
- (void)invalidate {
    [self.displayLink invalidate];
    self.displayLink = nil;
    self.update = nil;
    self.completion = nil;
}
- (void)dealloc {
    [_displayLink invalidate];
}
@end

static CGRect ApolloMinimizeInterpolatedFrame(CGRect expanded, CGRect compact, CGFloat progress) {
    return CGRectMake(compact.origin.x + (expanded.origin.x - compact.origin.x) * progress,
        compact.origin.y + (expanded.origin.y - compact.origin.y) * progress,
        compact.size.width + (expanded.size.width - compact.size.width) * progress,
        compact.size.height + (expanded.size.height - compact.size.height) * progress);
}

static void ApolloReleaseMinimizePresentation(UITabBarController *tbc, NSString *reason) {
    ApolloTabBarRuntimeState *state = ApolloRuntimeState(tbc, NO);
    ApolloTopBarSetScrollHidden(tbc, NO, NO, reason);
    if (!state.compactPill) return;
    [state.minimizeAnimator invalidate];
    state.minimizeAnimator = nil;
    ++state.presentationGeneration;
    state.presentationAnimationActive = NO;
    state.presentationTargetHidden = NO;
    [UIView performWithoutAnimation:^{
        [state.compactPill restoreNativeTabBar];
        [state.compactPill removeFromSuperview];
        state.compactPill = nil;
        ApolloCommitTabBarPresentation(tbc.tabBar, 1.0, CATransform3DIdentity, NO);
    }];
    ApolloRefreshProfileTabAvatarAfterPresentation();
    ApolloLog(@"[AutoHideTabBarFix] Released Minimize native presentation reason=%@", reason);
}

static void ApolloSetMinimizePresentation(UITabBarController *tbc, BOOL compact,
                                      BOOL animated, NSString *reason) {
    UITabBar *tabBar = tbc.tabBar;
    ApolloTabBarRuntimeState *state = ApolloRuntimeState(tbc, YES);
    if (state.compactPill && ![state.compactPill ownsNativeTabBar:tabBar]) {
        ApolloReleaseMinimizePresentation(tbc, @"native platter replaced");
        return;
    }
    CGRect expanded = state.compactPill ? state.compactPill.expandedFrame : ApolloMinimizeExpandedFrame(tabBar);
    if (!ApolloMinimizeCanPresent(tbc, expanded)) {
        if (compact) ApolloLog(@"[AutoHideTabBarFix] Minimize unavailable expanded=%@ barHidden=%d inWindow=%d",
            NSStringFromCGRect(expanded), tabBar.hidden, tabBar.window != nil);
        compact = NO;
    }
    // Minimize has its own early-return path in ApolloSetTabBarPresentationHidden,
    // so it must forward the final normalized target here. Without this call,
    // Hide Header on Scroll works for every presentation except Minimize.
    ApolloTopBarSetScrollHidden(tbc, compact, animated, reason);
    BOOL sameTarget = state.hasPresentationTarget && state.presentationTargetHidden == compact &&
        state.presentationStyle == sTabBarHideStyle;
    if (sameTarget && state.presentationAnimationActive && animated) return;
    if (sameTarget && compact && !state.presentationAnimationActive &&
        state.compactPill.superview == tabBar.superview) {
        state.compactPill.title = ApolloMinimizeTabTitle(tabBar);
        return;
    }

    if (sameTarget && !compact && !state.compactPill && tabBar.alpha == 1.0 &&
        CATransform3DIsIdentity(tabBar.layer.sublayerTransform)) return;

    [state.minimizeAnimator invalidate];
    state.minimizeAnimator = nil;
    state.hasPresentationTarget = YES;
    state.presentationTargetHidden = compact;
    state.presentationStyle = sTabBarHideStyle;
    NSUInteger generation = ++state.presentationGeneration;
    ApolloCompactTabBarView *pill = state.compactPill;
    if (compact && !pill) {
        pill = [[ApolloCompactTabBarView alloc] initWithFrame:expanded];
        [pill addTarget:tbc action:@selector(_apolloExpandCompactTabBar:)
            forControlEvents:UIControlEventTouchUpInside];
        pill.expansionProgress = 1.0;
        state.compactPill = pill;
    }
    pill.title = ApolloMinimizeTabTitle(tabBar);
    pill.overrideUserInterfaceStyle = tabBar.traitCollection.userInterfaceStyle;
    CGRect target = pill ? ApolloMinimizeCompactFrame(tabBar, pill) : CGRectZero;
    state.minimizeExpandedFrame = expanded;
    state.minimizeCompactFrame = target;
    BOOL canAnimate = animated && !UIAccessibilityIsReduceMotionEnabled() && pill && !CGRectIsNull(expanded);
    if (pill && ![pill prepareNativeTabBar:tabBar]) {
        ApolloReleaseMinimizePresentation(tbc, @"native platter unavailable");
        return;
    }
    if (compact && pill.superview != tabBar.superview) {
        [pill removeFromSuperview];
        [tabBar.superview insertSubview:pill aboveSubview:tabBar];
        pill.frame = expanded;
        pill.expansionProgress = 1.0;
        [pill layoutIfNeeded];
    }

    tabBar.userInteractionEnabled = NO;
    tabBar.accessibilityElementsHidden = YES;
    pill.userInteractionEnabled = YES;
    pill.accessibilityElementsHidden = NO;
    ApolloSetTabBarPresentationOwnership(tabBar, YES);
    [UIView performWithoutAnimation:^{
        tabBar.alpha = 1.0;
        tabBar.transform = CGAffineTransformIdentity;
        tabBar.layer.sublayerTransform = CATransform3DIdentity;
        pill.alpha = 1.0;
    }];

    state.presentationAnimationActive = canAnimate;
    __weak UITabBarController *weakTBC = tbc;
    void (^finish)(void) = ^{
        UITabBarController *strongTBC = weakTBC;
        ApolloTabBarRuntimeState *current = ApolloRuntimeState(strongTBC, NO);
        if (!current || current.presentationGeneration != generation) return;
        current.presentationAnimationActive = NO;
        current.minimizeAnimator = nil;
        [UIView performWithoutAnimation:^{
            ApolloCommitTabBarPresentation(strongTBC.tabBar, 1.0,
                CATransform3DIdentity, compact);
            if (compact) {
                [current.compactPill applyNativeFrame:ApolloMinimizeCompactFrame(strongTBC.tabBar, current.compactPill)
                    expansionProgress:0.0];
            } else {
                [current.compactPill restoreNativeTabBar];
                [current.compactPill removeFromSuperview];
                current.compactPill = nil;
                ApolloRefreshProfileTabAvatarAfterPresentation();
            }
        }];
    };
    if (!canAnimate) {
        finish();
        return;
    }

    ApolloMinimizeTransitionAnimator *animator = [ApolloMinimizeTransitionAnimator new];
    animator.compact = compact;
    animator.update = ^(CGFloat expansionProgress) {
        [pill applyNativeFrame:ApolloMinimizeInterpolatedFrame(expanded, target, expansionProgress)
            expansionProgress:expansionProgress];
        // At 95% the native items have their final positions and opacity.
        // Give them taps during the glass settling tail instead of letting
        // the transparent pill intercept a tap meant to select another tab.
        BOOL itemsReady = !compact && expansionProgress >= 0.95;
        UITabBar *currentBar = weakTBC.tabBar;
        currentBar.userInteractionEnabled = itemsReady;
        currentBar.accessibilityElementsHidden = !itemsReady;
        pill.userInteractionEnabled = !itemsReady;
        pill.accessibilityElementsHidden = itemsReady;
    };
    animator.completion = finish;
    state.minimizeAnimator = animator;
    [animator startFromExpansionProgress:pill.expansionProgress];
    ApolloLog(@"[AutoHideTabBarFix] Minimize %@ sampled Safari motion target=%@ reason=%@",
        compact ? @"compact" : @"expanded", NSStringFromCGRect(target), reason);
}

static CATransform3D ApolloTabBarHiddenSublayerTransform(UITabBar *tabBar,
                                                        ApolloTabBarHideStyle style) {
    // Preserve UIKit-owned tab-bar geometry; move only its rendered sublayers.
    switch (style) {
        case ApolloTabBarHideStyleDown:
            return CATransform3DMakeTranslation(0.0,
                MAX(18.0, tabBar.bounds.size.height * 0.55), 0.0);
        default:
            return CATransform3DIdentity;
    }
}

static BOOL ApolloTabBarStyleFades(ApolloTabBarHideStyle style) {
    return style == ApolloTabBarHideStyleFade || style == ApolloTabBarHideStyleDown;
}

static BOOL ApolloTabBarPresentationMatches(UITabBar *tabBar,
                                            CGFloat alpha,
                                            CATransform3D sublayerTransform) {
    CATransform3D current = tabBar.layer.sublayerTransform;
    return fabs(tabBar.alpha - alpha) < 0.001 &&
           CGAffineTransformIsIdentity(tabBar.transform) &&
           fabs(current.m41 - sublayerTransform.m41) < 0.5 &&
           fabs(current.m42 - sublayerTransform.m42) < 0.5;
}

static void ApolloNormalizeDownTabBarGeometry(UITabBarController *tbc) {
    if (!tbc) return;
    UITabBar *tabBar = tbc.tabBar;
    if (CGAffineTransformIsIdentity(tabBar.transform)) return;
    // Down owns only the rendered sublayers. Normalize a stale outer transform
    // before measuring its distance; normal gestures never enter this path.
    [UIView performWithoutAnimation:^{
        tabBar.transform = CGAffineTransformIdentity;
        [tbc.view setNeedsLayout];
        [tbc.view layoutIfNeeded];
    }];
}

// Custom styles are presentation-only: keep UIKit's floating tab bar fully
// expanded so there is no side pill, then animate the full bar as a unit.
// The controller state is authoritative for target/generation, while the tab
// bar carries only an explicit ownership marker for other layout modules.
static void ApolloSetTabBarPresentationHidden(UITabBarController *tbc,
                                              BOOL hidden,
                                              BOOL animated,
                                              NSString *reason) {
    UITabBar *tabBar = tbc.tabBar;
    if (!tabBar) return;
    if (hidden && !ApolloDuoAllowsTabBarScrollHiding()) return;

    ApolloTabBarRuntimeState *state = ApolloRuntimeState(tbc, YES);
    if (hidden && state.scrollToTopOwner &&
        state.scrollToTopOwner.navigationController.topViewController == state.scrollToTopOwner) return;
    ApolloTabBarHideStyle style = sTabBarHideStyle;
    // Minimize's pill grows out of UIKit's bottom bar, which the iPad top tabs lack.
    BOOL minimizes = style == ApolloTabBarHideStyleMinimize && !ApolloIPadTabsNeedScrollHiding();
    if (minimizes || (!hidden && state.compactPill)) {
        ApolloSetMinimizePresentation(tbc, hidden && style == ApolloTabBarHideStyleMinimize, animated, reason);
        return;
    }
    if (style == ApolloTabBarHideStyleDown && ApolloDuoAllowsTabBarScrollHiding()) {
        ApolloNormalizeDownTabBarGeometry(tbc);
    }
    ApolloTopBarSetScrollHidden(tbc, hidden, animated, reason);
    CGFloat targetAlpha = (hidden && ApolloTabBarStyleFades(style)) ? 0.0 : 1.0;
    CATransform3D targetSublayerTransform = hidden
        ? ApolloTabBarHiddenSublayerTransform(tabBar, style)
        : CATransform3DIdentity;
    BOOL sameTarget = state.hasPresentationTarget && state.presentationTargetHidden == hidden &&
        state.presentationStyle == style;
    if (sameTarget && state.presentationAnimationActive) return;
    if (sameTarget && ApolloTabBarPresentationMatches(tabBar, targetAlpha,
                                                       targetSublayerTransform)) {
        ApolloCommitTabBarPresentation(tabBar, targetAlpha,
                                       targetSublayerTransform, hidden);
        return;
    }

    state.hasPresentationTarget = YES;
    state.presentationTargetHidden = hidden;
    state.presentationStyle = style;
    NSUInteger generation = ++state.presentationGeneration;

    if (hidden) {
        // Keep a still-visible transition tappable; disable it only after the
        // current generation reaches its hidden target. VoiceOver should stop
        // targeting controls as soon as their disappearance starts.
        tabBar.userInteractionEnabled = YES;
        tabBar.accessibilityElementsHidden = YES;
        ApolloSetTabBarPresentationOwnership(tabBar, YES);
    } else {
        // A reversing reveal becomes usable immediately. The old hide
        // completion is generation-guarded and cannot disable it afterward.
        tabBar.userInteractionEnabled = YES;
        tabBar.accessibilityElementsHidden = NO;
    }

    NSTimeInterval duration = (animated && !UIAccessibilityIsReduceMotionEnabled())
        ? ApolloTabBarPresentationDurationSeconds : 0.0;
    if (duration <= 0.0) {
        state.presentationAnimationActive = NO;
        ApolloCommitTabBarPresentation(tabBar, targetAlpha,
                                       targetSublayerTransform, hidden);
        return;
    }

    state.presentationAnimationActive = YES;
    UIViewAnimationOptions curve = hidden
        ? UIViewAnimationOptionCurveEaseIn
        : UIViewAnimationOptionCurveEaseOut;
    __weak UITabBarController *weakTBC = tbc;
    __weak UITabBar *weakTabBar = tabBar;
    void (^animations)(void) = ^{
        tabBar.alpha = targetAlpha;
        tabBar.transform = CGAffineTransformIdentity;
        tabBar.layer.sublayerTransform = targetSublayerTransform;
    };
    void (^completion)(BOOL) = ^(__unused BOOL finished) {
        UITabBarController *strongTBC = weakTBC;
        UITabBar *strongTabBar = weakTabBar;
        ApolloTabBarRuntimeState *strongState = ApolloRuntimeState(strongTBC, NO);
        if (!strongTBC || !strongTabBar || !strongState ||
            strongState.presentationGeneration != generation ||
            strongState.presentationTargetHidden != hidden ||
            strongState.presentationStyle != style) return;

        strongState.presentationAnimationActive = NO;
        // Layout can change the bar's height while the animation runs (for
        // example, during rotation). Recompute Down's final translation from
        // the settled layout instead of restoring the animation's old target.
        CATransform3D settledSublayerTransform = hidden
            ? ApolloTabBarHiddenSublayerTransform(strongTabBar, style)
            : CATransform3DIdentity;
        ApolloCommitTabBarPresentation(strongTabBar, targetAlpha,
                                       settledSublayerTransform, hidden);
    };
    UIViewAnimationOptions options = UIViewAnimationOptionBeginFromCurrentState |
        UIViewAnimationOptionAllowUserInteraction | curve;
    [UIView animateWithDuration:duration
                          delay:0.0
                        options:options
                     animations:animations
                     completion:completion];
    ApolloLog(@"[AutoHideTabBarFix] Tab bar custom style=%ld target=%@ reason=%@",
              (long)style,
              hidden ? @"hidden" : @"visible", reason ?: @"unknown");
}

void ApolloRestoreHideOnScrollPresentation(UITabBarController *tabBarController,
                                           NSString *reason) {
    ApolloTopBarSetScrollHidden(tabBarController, NO, NO,
                               reason ?: @"external tab-bar restore");
    ApolloSetTabBarPresentationHidden(tabBarController, NO, NO,
                                      reason ?: @"external tab-bar restore");
}

// Down's slide distance depends on the bar's height. Recompute its hidden
// transform after rotation/layout without resizing UIKit's tab-bar frame.
static void ApolloRevalidateHiddenDownPresentation(UITabBarController *tbc) {
    if (!ApolloDuoAllowsTabBarScrollHiding()) return;
    ApolloTabBarRuntimeState *state = ApolloRuntimeState(tbc, NO);
    if (!state.hasPresentationTarget || !state.presentationTargetHidden ||
        state.presentationStyle != ApolloTabBarHideStyleDown ||
        sTabBarHideStyle != ApolloTabBarHideStyleDown ||
        state.presentationAnimationActive) return;

    UITabBar *tabBar = tbc.tabBar;
    CATransform3D target = ApolloTabBarHiddenSublayerTransform(
        tabBar, ApolloTabBarHideStyleDown);
    if (ApolloTabBarPresentationMatches(tabBar, 0.0, target)) return;

    [UIView performWithoutAnimation:^{
        ApolloCommitTabBarPresentation(tabBar, 0.0, target, YES);
    }];
    ApolloLog(@"[AutoHideTabBarFix] Revalidated hidden Down presentation after layout");
}

static void ApolloRevalidateMinimizePresentation(UITabBarController *tbc) {
    ApolloTabBarRuntimeState *state = ApolloRuntimeState(tbc, NO);
    ApolloCompactTabBarView *pill = state.compactPill;
    if (!pill) return;
    UITabBar *tabBar = tbc.tabBar;
    CGRect expanded = pill.expandedFrame;
    if (![pill ownsNativeTabBar:tabBar] || !ApolloMinimizeCanPresent(tbc, expanded) ||
        sTabBarHideStyle != ApolloTabBarHideStyleMinimize ||
        pill.superview != tabBar.superview) {
        ApolloReleaseMinimizePresentation(tbc, @"native bar unavailable");
        return;
    }
    CGRect target = ApolloMinimizeCompactFrame(tabBar, pill);
    if (state.presentationAnimationActive) {
        // A window can move the bar without changing its size. The animator
        // captures both endpoint frames, so reconcile their origins as well.
        if (!CGRectEqualToRect(expanded, state.minimizeExpandedFrame) ||
            !CGRectEqualToRect(target, state.minimizeCompactFrame)) {
            ApolloSetMinimizePresentation(tbc, state.presentationTargetHidden, NO, @"geometry changed");
        }
        return;
    }
    if (!state.presentationTargetHidden) return;
    pill.title = ApolloMinimizeTabTitle(tabBar);
    pill.overrideUserInterfaceStyle = tabBar.traitCollection.userInterfaceStyle;
    target = ApolloMinimizeCompactFrame(tabBar, pill);
    state.minimizeExpandedFrame = expanded;
    state.minimizeCompactFrame = target;
    if (!CGRectEqualToRect(pill.frame, target)) {
        [UIView performWithoutAnimation:^{
            [pill applyNativeFrame:target expansionProgress:0.0];
        }];
    }
    // UIKit can restore visibility during its own layout reconciliation.
    // Reassert only the presentation properties we own, never native frames.
    if (tabBar.alpha != 1.0 || tabBar.userInteractionEnabled ||
        !tabBar.accessibilityElementsHidden || !ApolloTabBarIsHideOnScrollPresentationOwned(tabBar)) {
        [UIView performWithoutAnimation:^{
            tabBar.alpha = 1.0;
            tabBar.userInteractionEnabled = NO;
            tabBar.accessibilityElementsHidden = YES;
            ApolloSetTabBarPresentationOwnership(tabBar, YES);
        }];
    }
}

static void ApolloScheduleMinimizePresentationRevalidation(UITabBarController *tbc) {
    ApolloTabBarRuntimeState *state = ApolloRuntimeState(tbc, NO);
    if (!state.compactPill || state.minimizeRevalidationScheduled) return;
    state.minimizeRevalidationScheduled = YES;
    NSUInteger generation = state.presentationGeneration;
    __weak UITabBarController *weakTBC = tbc;
    dispatch_async(dispatch_get_main_queue(), ^{
        UITabBarController *strongTBC = weakTBC;
        ApolloTabBarRuntimeState *current = ApolloRuntimeState(strongTBC, NO);
        current.minimizeRevalidationScheduled = NO;
        if (!current.compactPill) return;
        if (current.presentationGeneration != generation) {
            ApolloScheduleMinimizePresentationRevalidation(strongTBC);
            return;
        }
        // Geometry repair may lay out the platter. Always do it after the
        // originating UIKit layout pass, never recursively inside that pass.
        ApolloRevalidateMinimizePresentation(strongTBC);
    });
}

// MARK: - Native floating-provider reveal
//
// UITabBar's `_setMinimized:` is guarded by an Apple-app assertion (calling it
// in Apollo raises "This can only be called by an approved app"). The floating
// provider's scroll-away callback is the unguarded entry point UIKit itself
// uses to scrub the Liquid Glass morph. Runtime inspection on iOS 26.5 found:
//
//   -[_UITabBarVisualProvider_Floating
//       scrollAwayInteraction:progressDidChange:tracking:]
//
// with progress 1 = minimized and 0 = expanded. UIKit owns Left/Right collapse;
// this driver supplies the smooth reveal missing on iOS 27.
@interface ApolloTabBarRevealAnimator : NSObject
@property (nonatomic, weak) UITabBarController *controller;
@property (nonatomic, strong) id provider;
@property (nonatomic, strong) id interaction;
@property (nonatomic, strong) CADisplayLink *displayLink;
@property (nonatomic, assign) CFTimeInterval startedAt;
@property (nonatomic, assign) CGFloat startProgress;
@property (nonatomic, assign) CGFloat targetProgress;
@property (nonatomic, assign) NSTimeInterval duration;
@property (nonatomic, assign) CGFloat providerProgress;
- (instancetype)initWithController:(UITabBarController *)controller
                           provider:(id)provider
                        interaction:(id)interaction
                      startProgress:(CGFloat)startProgress
                     targetProgress:(CGFloat)targetProgress;
- (void)start;
- (void)invalidate;
- (void)retargetToProgress:(CGFloat)progress;
- (void)finishProviderTracking;
- (void)apollo_step:(CADisplayLink *)displayLink;
@end

// CADisplayLink retains its target. Keep that edge weak so an animator which
// loses its controller/window cannot form animator -> link -> animator forever.
@interface ApolloTabBarRevealDisplayLinkProxy : NSObject
@property (nonatomic, weak) ApolloTabBarRevealAnimator *animator;
- (void)tick:(CADisplayLink *)displayLink;
@end

@implementation ApolloTabBarRevealDisplayLinkProxy
- (void)tick:(CADisplayLink *)displayLink {
    ApolloTabBarRevealAnimator *animator = self.animator;
    if (animator) {
        [animator apollo_step:displayLink];
    } else {
        [displayLink invalidate];
    }
}
@end

@implementation ApolloTabBarRevealAnimator

- (instancetype)initWithController:(UITabBarController *)controller
                           provider:(id)provider
                        interaction:(id)interaction
                      startProgress:(CGFloat)startProgress
                     targetProgress:(CGFloat)targetProgress {
    self = [super init];
    if (self) {
        _controller = controller;
        _provider = provider;
        _interaction = interaction;
        _providerProgress = startProgress;
        _startProgress = startProgress;
        _targetProgress = targetProgress;
        _duration = MAX(0.04, ApolloAnimatedRevealDurationSeconds *
                               fabs(targetProgress - startProgress));
    }
    return self;
}

- (void)start {
    if (self.displayLink) return;
    ApolloTabBarRevealDisplayLinkProxy *proxy = [ApolloTabBarRevealDisplayLinkProxy new];
    proxy.animator = self;
    self.displayLink = [CADisplayLink displayLinkWithTarget:proxy selector:@selector(tick:)];
    [self.displayLink addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
}

- (void)invalidate {
    [self.displayLink invalidate];
    self.displayLink = nil;
    UITabBarController *controller = self.controller;
    ApolloTabBarRuntimeState *state = ApolloRuntimeState(controller, NO);
    if (state.revealAnimator == self) {
        state.revealAnimator = nil;
    }
    self.provider = nil;
    self.interaction = nil;
}

- (void)finishProviderTracking {
    id provider = self.provider;
    id interaction = self.interaction;
    if (provider && interaction) {
        SEL selector = @selector(scrollAwayInteraction:progressDidChange:tracking:);
        @try {
            ((void (*)(id, SEL, id, double, BOOL))objc_msgSend)(
                provider, selector, interaction, (double)self.providerProgress, NO);
        } @catch (NSException *exception) {
            ApolloLogError(@"[AutoHideTabBarFix] Ending animated reveal tracking failed: %@",
                      exception.name);
        }
    }
    [self invalidate];
}

- (void)retargetToProgress:(CGFloat)progress {
    progress = MIN(1.0, MAX(0.0, progress));
    if (fabs(self.targetProgress - progress) < 0.001) return;
    self.startProgress = self.providerProgress;
    self.targetProgress = progress;
    self.duration = MAX(0.04, ApolloAnimatedRevealDurationSeconds *
                               fabs(self.targetProgress - self.startProgress));
    self.startedAt = 0.0;
}

- (void)apollo_step:(CADisplayLink *)displayLink {
    if (!self.controller || !self.provider || !ApolloDuoAllowsTabBarScrollHiding()) {
        [self finishProviderTracking];
        return;
    }
    if (UIApplication.sharedApplication.applicationState != UIApplicationStateActive) {
        // Do not strand UIKit in tracking=YES if the app resigns active during
        // the 180 ms reveal window.
        [self finishProviderTracking];
        return;
    }

    if (self.startedAt <= 0.0) self.startedAt = displayLink.timestamp;
    CGFloat elapsed = (CGFloat)(displayLink.timestamp - self.startedAt);
    CGFloat fraction = MIN(1.0, MAX(0.0, elapsed / self.duration));
    // Cubic ease-out between the current and requested provider progress. This
    // also permits a rapid direction reversal without first asking UIKit to
    // settle a partially tracked reveal in the opposite direction.
    CGFloat remaining = 1.0 - fraction;
    CGFloat eased = 1.0 - remaining * remaining * remaining;
    CGFloat providerProgress = self.startProgress +
        (self.targetProgress - self.startProgress) * eased;
    self.providerProgress = providerProgress;
    SEL selector = @selector(scrollAwayInteraction:progressDidChange:tracking:);

    @try {
        ((void (*)(id, SEL, id, double, BOOL))objc_msgSend)(
            self.provider, selector, self.interaction, (double)providerProgress,
            fraction < 1.0);
    } @catch (NSException *exception) {
        ApolloLogError(@"[AutoHideTabBarFix] Animated reveal provider call failed: %@", exception.name);
        // Earlier frames used tracking=YES. Always attempt the matching final
        // tracking=NO callback before tearing the driver down.
        [self finishProviderTracking];
        return;
    }

    if (fraction >= 1.0) {
        UITabBarController *controller = self.controller;
        BOOL completedReveal = self.targetProgress == 0.0;
        [self invalidate];
        if (completedReveal) ApolloHoldCompletedTwoGestureReveal(controller);
    }
}

@end

typedef NS_ENUM(NSInteger, ApolloTabBarRevealResult) {
    ApolloTabBarRevealResultUnsupported = 0,
    ApolloTabBarRevealResultTransient,
    ApolloTabBarRevealResultAlreadyExpanded,
    ApolloTabBarRevealResultActive,
    ApolloTabBarRevealResultStarted,
};

static BOOL ApolloIvarCanStoreObject(Class cls, Ivar ivar) {
    if (!cls || !ivar) return NO;
    ptrdiff_t offset = ivar_getOffset(ivar);
    if (offset < 0 || (size_t)offset + sizeof(id) > class_getInstanceSize(cls)) return NO;

    // UIKit's ObjC ivars encode objects as '@'. The floating provider is a
    // Swift class and its stored object ivars expose an empty encoding, so an
    // empty type is accepted only after the bounds check above.
    const char *encoding = ivar_getTypeEncoding(ivar);
    return !encoding || encoding[0] == '\0' || encoding[0] == '@';
}

static BOOL ApolloRevealCallbackHasExpectedABI(id provider, SEL callback) {
    if (!provider || !callback) return NO;
    Method method = class_getInstanceMethod(object_getClass(provider), callback);
    if (!method || method_getNumberOfArguments(method) != 5) return NO;

    char returnType[8] = {0};
    char interactionType[8] = {0};
    char progressType[8] = {0};
    char trackingType[8] = {0};
    method_getReturnType(method, returnType, sizeof(returnType));
    method_getArgumentType(method, 2, interactionType, sizeof(interactionType));
    method_getArgumentType(method, 3, progressType, sizeof(progressType));
    method_getArgumentType(method, 4, trackingType, sizeof(trackingType));
    return returnType[0] == 'v' && interactionType[0] == '@' &&
           progressType[0] == 'd' &&
           (trackingType[0] == 'B' || trackingType[0] == 'c');
}

// Resolve the private bridge once per provider class. A future iOS layout
// mismatch must fail open without repeating runtime/ABI inspection on every
// scroll frame.
static Class sApolloRevealProviderClass = Nil;
static Ivar sApolloRevealInteractionIvar = NULL;
static BOOL sApolloRevealProviderChecked = NO;
static BOOL sApolloRevealProviderSupported = NO;

static BOOL ApolloResolveRevealProviderBridge(id provider, SEL callback) {
    if (!provider || !callback) return NO;
    Class providerClass = object_getClass(provider);
    if (providerClass != sApolloRevealProviderClass) {
        sApolloRevealProviderClass = providerClass;
        sApolloRevealProviderChecked = YES;
        sApolloRevealInteractionIvar = class_getInstanceVariable(providerClass,
                                                                 "scrollAwayInteraction");
        sApolloRevealProviderSupported =
            [provider respondsToSelector:callback] &&
            ApolloRevealCallbackHasExpectedABI(provider, callback) &&
            ApolloIvarCanStoreObject(providerClass, sApolloRevealInteractionIvar);
        ApolloLog(@"[AutoHideTabBarFix] Reveal bridge class=%@ supported=%d callback=%@ interactionOffset=%td",
                  NSStringFromClass(providerClass), sApolloRevealProviderSupported,
                  NSStringFromSelector(callback),
                  sApolloRevealInteractionIvar ? ivar_getOffset(sApolloRevealInteractionIvar) : -1);
    }
    return sApolloRevealProviderChecked && sApolloRevealProviderSupported;
}

// Left/Right collapse is driven by UIKit, including paths which never cross
// our custom-style scroll threshold. Observe its existing progress callback
// so the optional top bar follows the real bottom-bar direction. The weak
// owner avoids adding a provider -> controller retain cycle.
@interface ApolloNativeTopBarObserverState : NSObject
@property (nonatomic, weak) UITabBarController *controller;
@property (nonatomic, assign) BOOL hasProgress;
@property (nonatomic, assign) CGFloat intentProgress;
@property (nonatomic, assign) BOOL hasTarget;
@property (nonatomic, assign) BOOL targetHidden;
@end
@implementation ApolloNativeTopBarObserverState
@end

static char kApolloNativeTopBarObserverStateKey;
typedef void (*ApolloNativeProviderProgressIMP)(id, SEL, id, double, BOOL);
static NSMutableSet<NSString *> *sApolloNativeProviderProgressClasses;

static void ApolloObserveNativeProviderProgress(id provider, double rawProgress) {
    ApolloNativeTopBarObserverState *observer =
        objc_getAssociatedObject(provider, &kApolloNativeTopBarObserverStateKey);
    UITabBarController *tbc = observer.controller;
    if (!tbc || !ApolloDuoAllowsTabBarScrollHiding() ||
        !ApolloTabBarManualNativeMorphEnabled() || !isfinite(rawProgress)) return;

    CGFloat progress = MIN(1.0, MAX(0.0, rawProgress));
    ApolloTabBarRuntimeState *runtimeState = ApolloRuntimeState(tbc, NO);
    ApolloTabBarRevealAnimator *animator = runtimeState.revealAnimator;
    if (animator && animator.provider == provider) {
        // Explicit reveal/retarget already set the top-bar target. Its first
        // provider sample still describes the old endpoint (e.g. 1 while
        // revealing), which must not reverse that spring. Keep observing the
        // position and authoritative target so native gestures resume from
        // the final sample after the driver relinquishes ownership.
        // Both normal completion and finishProviderTracking send their last
        // callback before invalidate clears state.revealAnimator.
        observer.hasProgress = YES;
        observer.intentProgress = progress;
        observer.hasTarget = YES;
        observer.targetHidden = animator.targetProgress > 0.5;
        return;
    }
    BOOL endpoint = progress <= 0.001 || progress >= 0.999;
    if (!observer.hasProgress) {
        observer.hasProgress = YES;
        observer.intentProgress = progress;
        if (!endpoint) return;
    }
    CGFloat delta = progress - observer.intentProgress;
    // Ignore tiny settling fluctuations; real reversal accumulates from the
    // last accepted direction sample instead of restarting the spring per tick.
    if (!endpoint && fabs(delta) < 0.015) return;
    BOOL hidden = endpoint ? progress >= 0.999 : delta > 0.0;
    observer.intentProgress = progress;
    // After a Two-Gesture reveal, the first downward gesture is deliberately
    // consumed while the bottom bar stays expanded. UIKit's provider still
    // reports direction samples during that gesture; mirroring them directly
    // made the top bar behave like Classic and hide on the first gesture.
    if (!sClassicTabBarScrollBehavior && runtimeState.twoGestureRevealActive && hidden) {
        if (!observer.hasTarget || observer.targetHidden) {
            observer.hasTarget = YES;
            observer.targetHidden = NO;
            ApolloTopBarSetScrollHidden(tbc, NO, YES,
                @"two-gesture consumed downward progress");
        }
        return;
    }
    if (observer.hasTarget && observer.targetHidden == hidden) return;
    observer.hasTarget = YES;
    observer.targetHidden = hidden;
    ApolloTopBarSetScrollHidden(tbc, hidden, YES, @"native bottom-bar progress");
}

static void ApolloPrepareNativeTopBarObserver(UITabBarController *tbc, id provider, SEL callback) {
    if (!tbc || !provider || !ApolloRevealCallbackHasExpectedABI(provider, callback)) return;
    Class cls = object_getClass(provider);
    @synchronized ([UITabBar class]) {
        if (!sApolloNativeProviderProgressClasses) {
            sApolloNativeProviderProgressClasses = [NSMutableSet set];
        }
        NSString *key = NSStringFromClass(cls);
        if (![sApolloNativeProviderProgressClasses containsObject:key]) {
            Method method = class_getInstanceMethod(cls, callback);
            ApolloNativeProviderProgressIMP original =
                (ApolloNativeProviderProgressIMP)method_getImplementation(method);
            if (!original) return;
            // Capture this exact original instead of resolving it from self's
            // runtime class: a subclass's super call must not recurse back
            // into the subclass override. Every callback forwards unchanged.
            IMP replacement = imp_implementationWithBlock(^(id owner, id interaction,
                                                            double progress, BOOL tracking) {
                original(owner, callback, interaction, progress, tracking);
                ApolloObserveNativeProviderProgress(owner, progress);
            });
            if (!replacement) return;
            // Add an override when the method is inherited; never replace an
            // unrelated provider superclass's implementation globally.
            class_replaceMethod(cls, callback, replacement,
                                method_getTypeEncoding(method));
            [sApolloNativeProviderProgressClasses addObject:key];
            ApolloLog(@"[AutoHideTabBarFix] Observing native bottom-bar progress on %@", key);
        }
    }
    ApolloNativeTopBarObserverState *observer =
        objc_getAssociatedObject(provider, &kApolloNativeTopBarObserverStateKey);
    if (!observer) {
        observer = [ApolloNativeTopBarObserverState new];
        objc_setAssociatedObject(provider, &kApolloNativeTopBarObserverStateKey, observer,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    BOOL known = NO;
    NSInteger morph = ApolloTabBarVisualMorphTarget(tbc.tabBar, &known);
    BOOL endpoint = known && (morph == 0 || morph == 2);
    if (observer.controller != tbc || endpoint) {
        observer.controller = tbc;
        observer.hasProgress = endpoint;
        observer.intentProgress = morph == 2 ? 1.0 : 0.0;
        observer.hasTarget = observer.hasProgress;
        observer.targetHidden = morph == 2;
    }
}

typedef void (*ApolloScrollAwayDidScrollIMP)(id, SEL, id);
typedef void (*ApolloScrollAwayDidEndDraggingIMP)(id, SEL, id, BOOL);
static ApolloScrollAwayDidScrollIMP sApolloScrollAwayDidScrollOriginal = NULL;
static ApolloScrollAwayDidScrollIMP sApolloScrollAwayDidEndDeceleratingOriginal = NULL;
static ApolloScrollAwayDidEndDraggingIMP sApolloScrollAwayDidEndDraggingOriginal = NULL;
static Class sApolloScrollAwayInteractionHookedClass = Nil;
static Ivar sApolloScrollAwayContentScrollViewIvar = NULL;

static BOOL ApolloScrollAwayObserverHasExpectedABI(Method method) {
    if (!method || method_getNumberOfArguments(method) != 3) return NO;
    char returnType[8] = {0};
    char argumentType[8] = {0};
    method_getReturnType(method, returnType, sizeof(returnType));
    method_getArgumentType(method, 2, argumentType, sizeof(argumentType));
    return returnType[0] == 'v' && argumentType[0] == '@';
}

static BOOL ApolloScrollAwayEndDraggingHasExpectedABI(Method method) {
    if (!method || method_getNumberOfArguments(method) != 4) return NO;
    char returnType[8] = {0};
    char notificationType[8] = {0};
    char decelerateType[8] = {0};
    method_getReturnType(method, returnType, sizeof(returnType));
    method_getArgumentType(method, 2, notificationType, sizeof(notificationType));
    method_getArgumentType(method, 3, decelerateType, sizeof(decelerateType));
    return returnType[0] == 'v' && notificationType[0] == '@' &&
        (decelerateType[0] == 'B' || decelerateType[0] == 'c');
}

static BOOL ApolloScrollViewIsAtOrBeyondBottom(UIScrollView *scrollView) {
    if (!scrollView) return NO;
    UIEdgeInsets inset = scrollView.adjustedContentInset;
    CGFloat minimumOffsetY = -inset.top;
    CGFloat maximumOffsetY = MAX(minimumOffsetY,
        scrollView.contentSize.height - scrollView.bounds.size.height + inset.bottom);
    return scrollView.contentOffset.y >= maximumOffsetY - 0.5;
}

static BOOL ApolloGuardedScrollAwayInteractionIsAtBottom(id interaction) {
    if (![objc_getAssociatedObject(interaction,
        &kApolloNativeBottomGuardInteractionKey) boolValue] ||
        !sApolloScrollAwayContentScrollViewIvar) return NO;
    id candidate = object_getIvar(interaction, sApolloScrollAwayContentScrollViewIvar);
    return [candidate isKindOfClass:[UIScrollView class]] &&
        ApolloScrollViewIsAtOrBeyondBottom((UIScrollView *)candidate);
}

static void ApolloScrollAwayDidScroll(id self, SEL _cmd, id notification) {
    // Ignore the bottom rubber-band reversal that would expand Left/Right.
    if (ApolloGuardedScrollAwayInteractionIsAtBottom(self)) return;
    if (sApolloScrollAwayDidScrollOriginal) {
        sApolloScrollAwayDidScrollOriginal(self, _cmd, notification);
    }
}

static void ApolloScrollAwayDidEndDecelerating(id self, SEL _cmd, id notification) {
    // Always let UIKit settle a partial morph (it floors progress to 0/1);
    // the at-bottom expand we suppress lives in the didScroll math.
    if (sApolloScrollAwayDidEndDeceleratingOriginal) {
        sApolloScrollAwayDidEndDeceleratingOriginal(self, _cmd, notification);
    }
}

static void ApolloScrollAwayDidEndDragging(id self, SEL _cmd, id notification,
                                            BOOL decelerate) {
    // willDecelerate:YES re-enters the didScroll math with the animation
    // target; at the bottom, take the plain settle path instead.
    BOOL atBottom = ApolloGuardedScrollAwayInteractionIsAtBottom(self);
    if (sApolloScrollAwayDidEndDraggingOriginal) {
        sApolloScrollAwayDidEndDraggingOriginal(self, _cmd, notification,
                                                decelerate && !atBottom);
    }
}

static BOOL ApolloInstallScrollAwayBottomGuard(id interaction) {
    Class cls = object_getClass(interaction);
    if (!cls) return NO;
    @synchronized ([UITabBar class]) {
        if (!sApolloScrollAwayInteractionHookedClass) {
            Method didScrollMethod = class_getInstanceMethod(cls,
                @selector(_observeScrollViewDidScroll:));
            Method didEndDeceleratingMethod = class_getInstanceMethod(cls,
                @selector(_observeScrollViewDidEndDecelerating:));
            Method didEndDraggingMethod = class_getInstanceMethod(cls,
                @selector(_observeScrollViewDidEndDragging:willDecelerate:));
            Ivar contentScrollViewIvar = class_getInstanceVariable(cls, "contentScrollView");
            if (!ApolloScrollAwayObserverHasExpectedABI(didScrollMethod) ||
                !ApolloScrollAwayObserverHasExpectedABI(didEndDeceleratingMethod) ||
                !ApolloScrollAwayEndDraggingHasExpectedABI(didEndDraggingMethod) ||
                !ApolloIvarCanStoreObject(cls, contentScrollViewIvar)) {
                ApolloLog(@"[AutoHideTabBarFix] Bottom guard unsupported on %@",
                          NSStringFromClass(cls));
                return NO;
            }
            sApolloScrollAwayDidScrollOriginal =
                (ApolloScrollAwayDidScrollIMP)method_getImplementation(didScrollMethod);
            sApolloScrollAwayDidEndDeceleratingOriginal =
                (ApolloScrollAwayDidScrollIMP)method_getImplementation(
                    didEndDeceleratingMethod);
            sApolloScrollAwayDidEndDraggingOriginal =
                (ApolloScrollAwayDidEndDraggingIMP)method_getImplementation(
                    didEndDraggingMethod);
            ApolloSetMethodImplementation(cls, didScrollMethod, (IMP)ApolloScrollAwayDidScroll);
            ApolloSetMethodImplementation(cls, didEndDeceleratingMethod,
                                          (IMP)ApolloScrollAwayDidEndDecelerating);
            ApolloSetMethodImplementation(cls, didEndDraggingMethod,
                                          (IMP)ApolloScrollAwayDidEndDragging);
            sApolloScrollAwayContentScrollViewIvar = contentScrollViewIvar;
            sApolloScrollAwayInteractionHookedClass = cls;
            ApolloLog(@"[AutoHideTabBarFix] Installed bottom-only scroll-away guard on %@",
                      NSStringFromClass(cls));
        }
        if (sApolloScrollAwayInteractionHookedClass != cls) return NO;
    }
    objc_setAssociatedObject(interaction, &kApolloNativeBottomGuardInteractionKey,
                             @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return YES;
}

static void ApolloPrepareNativeScrollAwayBottomGuard(UITabBarController *tbc) {
    if (!tbc || !ApolloTabBarManualNativeMorphEnabled()) return;
    id provider = ApolloTabBarVisualProvider(tbc.tabBar);
    SEL callback = @selector(scrollAwayInteraction:progressDidChange:tracking:);
    if (!ApolloResolveRevealProviderBridge(provider, callback)) return;
    ApolloPrepareNativeTopBarObserver(tbc, provider, callback);
    id interaction = sApolloRevealInteractionIvar
        ? object_getIvar(provider, sApolloRevealInteractionIvar) : nil;
    if (interaction) ApolloInstallScrollAwayBottomGuard(interaction);
}

static void ApolloRefreshNativeScrollAwayBottomGuard(UITabBarController *tbc) {
    ApolloPrepareNativeScrollAwayBottomGuard(tbc);
    __weak UITabBarController *weakTBC = tbc;
    dispatch_async(dispatch_get_main_queue(), ^{
        UITabBarController *strongTBC = weakTBC;
        if (strongTBC && ApolloCurrentMinimizeBehavior(strongTBC) ==
                         ApolloTabBarMinimizeBehaviorOnScrollDown) {
            ApolloPrepareNativeScrollAwayBottomGuard(strongTBC);
        }
    });
}

static ApolloTabBarRevealResult ApolloSetNativeTabBarManuallyHidden(
    UITabBarController *tbc, BOOL hidden, BOOL animated, NSString *reason) {
    if (!tbc || !ApolloSupportsNativeTabBarScrollBehavior() ||
        !ApolloDuoAllowsTabBarScrollHiding()) {
        return ApolloTabBarRevealResultUnsupported;
    }
    // A native-provider reset for Fade/Down/Minimize must not cancel the
    // independent header spring that navigation has just started.
    BOOL drivesHeader = ApolloTabBarManualNativeMorphEnabled();
    ApolloTabBarRuntimeState *state = ApolloRuntimeState(tbc, YES);
    ApolloTabBarRevealAnimator *active = state.revealAnimator;
    if (active) {
        if (drivesHeader) ApolloTopBarSetScrollHidden(tbc, hidden, animated, reason);
        [active retargetToProgress:hidden ? 1.0 : 0.0];
        return ApolloTabBarRevealResultActive;
    }

    BOOL morphKnown = NO;
    NSInteger morphTarget = ApolloTabBarVisualMorphTarget(tbc.tabBar, &morphKnown);
    if (!morphKnown) return ApolloTabBarRevealResultUnsupported;
    if (!hidden && morphTarget == 0) {
        if (drivesHeader) ApolloTopBarSetScrollHidden(tbc, NO, animated, reason);
        return ApolloTabBarRevealResultAlreadyExpanded;
    }
    if (hidden && morphTarget == 2) {
        if (drivesHeader) ApolloTopBarSetScrollHidden(tbc, YES, animated, reason);
        return ApolloTabBarRevealResultStarted;
    }
    // Never restart an animation from a guessed endpoint while UIKit reports
    // an unsettled morph. Navigation/status-bar requests retry; scroll input
    // can issue its target again on the next meaningful direction change.
    if (morphTarget == 1) return ApolloTabBarRevealResultTransient;
    if (morphTarget != 0 && morphTarget != 2) {
        ApolloLog(@"[AutoHideTabBarFix] Unknown tab-bar morph target=%ld; manual morph skipped",
                  (long)morphTarget);
        return ApolloTabBarRevealResultUnsupported;
    }

    id provider = ApolloTabBarVisualProvider(tbc.tabBar);
    SEL callback = @selector(scrollAwayInteraction:progressDidChange:tracking:);
    if (!ApolloResolveRevealProviderBridge(provider, callback)) {
        return ApolloTabBarRevealResultUnsupported;
    }
    ApolloPrepareNativeTopBarObserver(tbc, provider, callback);
    id interaction = sApolloRevealInteractionIvar
        ? object_getIvar(provider, sApolloRevealInteractionIvar) : nil;
    if (!interaction) return ApolloTabBarRevealResultTransient;

    CGFloat startProgress = morphTarget == 2 ? 1.0 : 0.0;
    CGFloat targetProgress = hidden ? 1.0 : 0.0;
    if (!animated || UIAccessibilityIsReduceMotionEnabled()) {
        @try {
            ((void (*)(id, SEL, id, double, BOOL))objc_msgSend)(
                provider, callback, interaction, (double)targetProgress, NO);
            if (drivesHeader) ApolloTopBarSetScrollHidden(tbc, hidden, NO, reason);
            return ApolloTabBarRevealResultStarted;
        } @catch (NSException *exception) {
            ApolloLogError(@"[AutoHideTabBarFix] Manual native morph failed: %@", exception.name);
            return ApolloTabBarRevealResultUnsupported;
        }
    }

    ApolloTabBarRevealAnimator *animator =
        [[ApolloTabBarRevealAnimator alloc] initWithController:tbc
                                                      provider:provider
                                                   interaction:interaction
                                                 startProgress:startProgress
                                                targetProgress:targetProgress];
    state.revealAnimator = animator;
    if (drivesHeader) ApolloTopBarSetScrollHidden(tbc, hidden, YES, reason);
    [animator start];
    ApolloLog(@"[AutoHideTabBarFix] Started manual native %@ reason=%@ morph=%ld",
              hidden ? @"collapse" : @"reveal", reason ?: @"unknown",
              (long)morphTarget);
    return ApolloTabBarRevealResultStarted;
}

static ApolloTabBarRevealResult ApolloStartAnimatedTabBarReveal(UITabBarController *tbc,
                                                                 NSString *reason) {
    return ApolloSetNativeTabBarManuallyHidden(tbc, NO, YES, reason);
}

static void ApolloFinishAnimatedTabBarReveal(UITabBarController *tbc) {
    ApolloTabBarRevealAnimator *animator = ApolloRuntimeState(tbc, NO).revealAnimator;
    [animator finishProviderTracking];
}

static BOOL ApolloTwoGestureRevealIsActive(UITabBarController *tbc) {
    return ApolloRuntimeState(tbc, NO).twoGestureRevealActive;
}

static void ApolloClearTwoGestureRevealState(UITabBarController *tbc) {
    ApolloTabBarRuntimeState *state = ApolloRuntimeState(tbc, NO);
    if (!state) return;
    state.scrollToTopOwner = nil;
    state.scrollToTopHeld = NO;
    state.twoGestureRevealActive = NO;
    state.twoGestureRearmAfterGesture = NO;
    state.twoGestureRevealGestureToken = 0;
}

// Drops a scroll-to-top or Two-Gesture hold and gives hiding back to UIKit.
// Clearing the state alone leaves Left/Right on .never, and the bar stays up
// until something else reapplies the behavior. Where the Duo doesn't allow
// scroll hiding, .never is the right behavior, so there's nothing to release.
static void ApolloReleaseRevealHold(UITabBarController *tbc, NSString *reason) {
    ApolloTabBarRuntimeState *state = ApolloRuntimeState(tbc, NO);
    ApolloClearTwoGestureRevealState(tbc);
    if (!state.hasAppliedMinimizeBehavior ||
        state.appliedMinimizeBehavior != ApolloTabBarMinimizeBehaviorNever ||
        !ApolloDuoAllowsTabBarScrollHiding()) return;
    ApolloTabBarMinimizeBehavior desired =
        ApolloDesiredTabBarMinimizeBehavior(ApolloTabBarControllerWantsNativeMinimize(tbc));
    if (desired == ApolloTabBarMinimizeBehaviorNever) return;
    ApolloLog(@"[AutoHideTabBarFix] Released the reveal hold (%@)", reason ?: @"unknown");
    ApolloApplyMinimizeBehavior(tbc, desired);
}

// UIKit only minimizes during a drag that began under .onScrollDown; switching
// the policy partway through a drag leaves the bar up for the rest of it.
static void ApolloReleaseScrollToTopHold(UITabBarController *tbc, NSString *reason) {
    ApolloTabBarRuntimeState *state = ApolloRuntimeState(tbc, NO);
    if (!state.scrollToTopHeld) return;
    state.scrollToTopOwner = nil;
    state.scrollToTopHeld = NO;
    ApolloLog(@"[AutoHideTabBarFix] Released the scroll-to-top hold (%@)", reason);
    ApolloApplyMinimizeBehavior(tbc,
        ApolloDesiredTabBarMinimizeBehavior(ApolloTabBarControllerWantsNativeMinimize(tbc)));
}

static void ApolloSynchronizeTopBarWithBottom(UITabBarController *tbc, NSString *reason) {
    ApolloTabBarRuntimeState *state = ApolloRuntimeState(tbc, NO);
    BOOL hidden = NO;
    if (ApolloTabBarCustomPresentationEnabled()) {
        hidden = state.hasPresentationTarget && state.presentationTargetHidden;
    } else if (ApolloTabBarManualNativeMorphEnabled()) {
        if (state.revealAnimator) {
            hidden = state.revealAnimator.targetProgress > 0.5;
        } else {
            BOOL known = NO;
            NSInteger morph = ApolloTabBarVisualMorphTarget(tbc.tabBar, &known);
            if (known && (morph == 0 || morph == 2)) {
                hidden = morph == 2;
            } else {
                ApolloNativeTopBarObserverState *observer = objc_getAssociatedObject(
                    ApolloTabBarVisualProvider(tbc.tabBar), &kApolloNativeTopBarObserverStateKey);
                hidden = observer.hasTarget && observer.targetHidden;
            }
        }
    }
    // The top-bar module also checks the master preference and its own toggle,
    // so the same synchronization immediately restores a disabled feature.
    ApolloTopBarSetScrollHidden(tbc, hidden, state.presentationAnimationActive, reason);
}

static ApolloTabBarRevealResult ApolloStartTwoGestureReveal(UITabBarController *tbc,
                                                             NSString *reason,
                                                             NSUInteger gestureToken) {
    ApolloTabBarRuntimeState *state = ApolloRuntimeState(tbc, YES);
    BOOL customPresentationMode = ApolloTabBarCustomPresentationEnabled();
    ApolloTabBarRevealResult result;
    if (customPresentationMode) {
        if (!state.presentationTargetHidden) {
            return ApolloTabBarRevealResultAlreadyExpanded;
        }
        ApolloSetTabBarPresentationHidden(tbc, NO, YES, reason);
        result = ApolloTabBarRevealResultStarted;
    } else {
        result = ApolloStartAnimatedTabBarReveal(tbc, reason);
    }
    if (result == ApolloTabBarRevealResultTransient ||
        result == ApolloTabBarRevealResultAlreadyExpanded) return result;

    state.twoGestureRevealActive = YES;
    state.twoGestureRearmAfterGesture = NO;
    state.twoGestureRevealGestureToken = gestureToken;

    if (!customPresentationMode) {
        // Animated reveals install the hold on completion. Immediate reveals
        // (Reduce Motion) and the unsupported-provider path have no animator.
        ApolloHoldCompletedTwoGestureReveal(tbc);
    }

    if (result == ApolloTabBarRevealResultUnsupported) {
        // Preserve Two-Gesture behavior if a future provider
        // layout defeats the animation bridge. This is intentionally limited
        // to Two-Gesture; Classic always fails open to native UIKit.
        return ApolloTabBarRevealResultStarted;
    }

    return result;
}

static void ApolloReapplyNativeMinimizeBehavior(UITabBarController *tbc, NSString *reason) {
    if (!tbc || !ApolloSupportsNativeTabBarScrollBehavior()) return;

    BOOL anyWantsMinimize = ApolloTabBarControllerWantsNativeMinimize(tbc);
    ApolloFinishAnimatedTabBarReveal(tbc);
    ApolloClearTwoGestureRevealState(tbc);

    BOOL customPresentationMode = anyWantsMinimize && ApolloTabBarCustomPresentationEnabled();
    ApolloTabBarMinimizeBehavior behavior =
        ApolloDesiredTabBarMinimizeBehavior(anyWantsMinimize);
    ApolloApplyMinimizeBehavior(tbc, behavior);
    if (behavior == ApolloTabBarMinimizeBehaviorOnScrollDown) {
        ApolloRefreshNativeScrollAwayBottomGuard(tbc);
    }
    ApolloTabBarRuntimeState *presentationState = ApolloRuntimeState(tbc, NO);
    BOOL styleChanged = presentationState.hasPresentationTarget &&
        presentationState.presentationStyle != sTabBarHideStyle;
    if (!customPresentationMode) {
        // Left/Right own the native provider morph, not the tab-bar layer.
        ApolloSetTabBarPresentationHidden(tbc, NO, NO, @"custom presentation inactive");
    } else if (styleChanged) {
        // Switching custom styles starts from a fully visible canonical state;
        // the next downward gesture applies the newly selected animation.
        ApolloSetTabBarPresentationHidden(tbc, NO, NO, @"custom presentation style changed");
    } else if (!ApolloTabBarIsHideOnScrollPresentationOwned(tbc.tabBar) &&
               ApolloTabBarPresentationMatches(tbc.tabBar, 1.0,
                                                CATransform3DIdentity)) {
        ApolloSetTabBarPresentationHidden(tbc, NO, NO, @"visible presentation normalization");
    }
    if (!anyWantsMinimize) {
        ApolloSetNativeTabBarManuallyHidden(tbc, NO, NO, @"hide on scroll disabled");
    }
    ApolloSynchronizeTopBarWithBottom(tbc, reason);
    ApolloLog(@"[AutoHideTabBarFix] Reapplied native minimize desired=%d customMode=%d classicMode=%d reason=%@",
              anyWantsMinimize, customPresentationMode, sClassicTabBarScrollBehavior,
              reason ?: @"unknown");
}

static void ApolloReconcileNativeMinimizeBehaviorAfterActivation(UITabBarController *tbc,
                                                                 NSString *reason) {
    if (!tbc || !ApolloSupportsNativeTabBarScrollBehavior()) return;

    BOOL anyWantsMinimize = ApolloTabBarControllerWantsNativeMinimize(tbc);
    ApolloClearTwoGestureRevealState(tbc);
    BOOL customPresentationMode = anyWantsMinimize && ApolloTabBarCustomPresentationEnabled();
    ApolloTabBarMinimizeBehavior behavior =
        ApolloDesiredTabBarMinimizeBehavior(anyWantsMinimize);

    // This is the only path that compares against UIKit's live property. It
    // runs once after activation, when iOS 27 may have restored stale policy,
    // and never from scrolling/layout callbacks.
    ApolloApplyMinimizeBehaviorInternal(tbc, behavior, YES);
    if (behavior == ApolloTabBarMinimizeBehaviorOnScrollDown) {
        ApolloRefreshNativeScrollAwayBottomGuard(tbc);
    }
    // Always return from a real background transition with usable navigation.
    // The next downward list gesture can hide it again immediately.
    ApolloSetTabBarPresentationHidden(tbc, NO, NO, @"foreground reconciliation");
    if (anyWantsMinimize && ApolloTabBarManualNativeMorphEnabled()) {
        ApolloSetNativeTabBarManuallyHidden(tbc, NO, NO, @"foreground reconciliation");
    }
    ApolloTopBarSetScrollHidden(tbc, NO, NO, @"foreground reconciliation");
    ApolloLog(@"[AutoHideTabBarFix] Reconciled native minimize desired=%d customMode=%d reason=%@",
              anyWantsMinimize, customPresentationMode, reason ?: @"unknown");
}

static void ApolloRefreshDuoHeaderPolicies(UIViewController *controller) {
    if (!controller || !ApolloDuoUsesAdaptiveBars()) return;
    ApolloTopBarApplyNativeScrollPolicy(controller, nil);
    for (UIViewController *child in controller.childViewControllers) {
        ApolloRefreshDuoHeaderPolicies(child);
    }
}

// Layout only observes a change of pose. Reconcile once outside that layout
// pass so UIKit can finish moving its native bar before we change its policy.
void ApolloScheduleDuoBarPolicyUpdate(UITabBarController *tbc) {
    if (!tbc || !ApolloDuoUsesAdaptiveBars()) return;
    ApolloTabBarRuntimeState *state = ApolloRuntimeState(tbc, YES);
    BOOL eligible = ApolloDuoAllowsTabBarScrollHiding();
    if (state.duoPolicyUpdateScheduled ||
        (state.hasDuoScrollPolicy && state.duoBottomBarEligible == eligible)) return;
    state.duoPolicyUpdateScheduled = YES;
    __weak UITabBarController *weakTabs = tbc;
    dispatch_async(dispatch_get_main_queue(), ^{
        UITabBarController *tabs = weakTabs;
        ApolloTabBarRuntimeState *current = ApolloRuntimeState(tabs, NO);
        if (!tabs || !current) return;
        BOOL bottomBar = ApolloDuoAllowsTabBarScrollHiding();
        current.hasDuoScrollPolicy = YES;
        current.duoBottomBarEligible = bottomBar;
        if (!bottomBar && current.presentationAnimationActive) {
            // Invalidate the old completion before restoring its presentation.
            // Only cancel our own fade/slide, never UIKit's fold animation.
            ++current.presentationGeneration;
            current.presentationAnimationActive = NO;
            [tabs.tabBar.layer removeAnimationForKey:@"opacity"];
            [tabs.tabBar.layer removeAnimationForKey:@"transform"];
            [tabs.tabBar.layer removeAnimationForKey:@"sublayerTransform"];
        }
        ApolloReapplyNativeMinimizeBehavior(tabs, @"Duo bar placement changed");
        ApolloRefreshDuoHeaderPolicies(tabs);
        // Folding can keep the content scroll views in the same window.
        // Reconcile Minimize's bottom edge without waiting for reattachment.
        ApolloApplyScrollEdgeEffectStyleToViewController(tabs);
        current.duoPolicyUpdateScheduled = NO;
        ApolloLog(@"[AutoHideTabBarFix] Duo bottom-scroll eligible=%d", bottomBar);
    });
}

// Non-static: ApolloListBottomInsetGuard reads these to stand down while a
// slide is animating the bar with pristine model state (declared in
// ApolloListLayoutSupport.h).
NSString *const ApolloTabBarSlideDownAnimationKey = @"apolloTabBarSlideDown";
NSString *const ApolloTabBarSlideUpAnimationKey = @"apolloTabBarSlideUp";
// KVC key stamped on each slide-down animation with its owning generation.
static NSString *const ApolloTabBarSlideGenerationKey = @"apolloTabBarSlideGeneration";

static BOOL ApolloTabBarLooksHidden(UITabBar *tabBar) {
    if (!tabBar) return NO;
    if (tabBar.hidden) return YES;
    if (tabBar.alpha < 0.95) return YES;
    if (tabBar.transform.ty != 0.0 || tabBar.transform.tx != 0.0) return YES;
    // An in-flight hide slide keeps the model pristine (explicit layer
    // animation); it still counts as hidden so a reveal can take over.
    if ([tabBar.layer animationForKey:ApolloTabBarSlideDownAnimationKey]) return YES;
    UIView *parent = tabBar.superview;
    if (parent && tabBar.frame.origin.y >= parent.bounds.size.height - 1.0) return YES;
    return NO;
}

// Monotonically increasing token per tab bar controller; a Hide whose slide is
// still in flight abandons its completion work when a Show (or newer Hide)
// has started since.
static char kApolloTabBarMirrorGenerationKey;
// Non-nil while an animated hide-slide is in flight (holds that slide's
// generation). Repeat Hide calls during the slide — the gesture-end mirror and
// UIKit's transition-completion setNavigationBarHidden: both fire — must be
// no-ops, or the second call restarts the slide from the resting position and
// the bar visibly snaps back.
static char kApolloTabBarHideInFlightKey;

static NSInteger ApolloBumpTabBarMirrorGeneration(UITabBarController *tbc) {
    NSInteger generation = [objc_getAssociatedObject(tbc, &kApolloTabBarMirrorGenerationKey) integerValue] + 1;
    objc_setAssociatedObject(tbc, &kApolloTabBarMirrorGenerationKey, @(generation), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return generation;
}

// How far the bar must translate to be fully off the bottom of the screen
// (bar height plus anything below it, e.g. the home-indicator area).
static CGFloat ApolloTabBarSlideDistance(UITabBar *tabBar) {
    UIView *parent = tabBar.superview;
    CGFloat below = parent ? MAX(0.0, parent.bounds.size.height - CGRectGetMaxY(tabBar.frame)) : 0.0;
    CGFloat distance = CGRectGetHeight(tabBar.frame) + below;
    return distance > 1.0 ? distance : 120.0;
}

static void ApolloShowTabBar(UITabBarController *tbc, BOOL animated) {
    if (!tbc) return;
    UITabBar *tabBar = tbc.tabBar;
    if (!ApolloTabBarLooksHidden(tabBar)) return;

    ApolloLog(@"[AutoHideTabBarFix] Show (hidden=%d alpha=%.2f tx=%.1f ty=%.1f y=%.1f)",
              tabBar.hidden, tabBar.alpha,
              tabBar.transform.tx, tabBar.transform.ty, tabBar.frame.origin.y);
    ApolloBumpTabBarMirrorGeneration(tbc);
    objc_setAssociatedObject(tbc, &kApolloTabBarHideInFlightKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    // Where the bar currently appears, so the reveal slides up from there:
    // fully parked below the screen when hidden, or mid-flight if a hide
    // slide is still running.
    CGFloat startTy = 0.0;
    if ([tabBar.layer animationForKey:ApolloTabBarSlideDownAnimationKey]) {
        CALayer *presentation = tabBar.layer.presentationLayer;
        startTy = presentation ? [[presentation valueForKeyPath:@"transform.translation.y"] doubleValue] : 0.0;
        [tabBar.layer removeAnimationForKey:ApolloTabBarSlideDownAnimationKey];
    } else if (tabBar.hidden) {
        startTy = ApolloTabBarSlideDistance(tabBar);
    } else if (tabBar.transform.ty > 0.0) {
        startTy = tabBar.transform.ty;
    }

    // Restore the model state outright (non-animated so the safe area updates
    // once); the explicit layer animation below renders the slide-up. A UIView
    // block animation on view.transform is NOT safe here — Apollo's own
    // gesture-end handler writes the bar's model state right after us, which
    // cancels or re-anchors it (see the hide path).
    if (tabBar.hidden) {
        SEL setHiddenSelector = @selector(setTabBarHidden:animated:);
        if ([tbc respondsToSelector:setHiddenSelector]) {
            ((void (*)(id, SEL, BOOL, BOOL))objc_msgSend)(tbc, setHiddenSelector, NO, NO);
        } else {
            tabBar.hidden = NO;
        }
    }
    tabBar.hidden = NO;
    tabBar.alpha = 1.0;
    tabBar.transform = CGAffineTransformIdentity;

    if (animated && startTy > 0.5) {
        CABasicAnimation *slideUp = [CABasicAnimation animationWithKeyPath:@"transform.translation.y"];
        slideUp.fromValue = @(startTy);
        slideUp.toValue = @0;
        slideUp.duration = 0.25;
        slideUp.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
        [tabBar.layer addAnimation:slideUp forKey:ApolloTabBarSlideUpAnimationKey];
    }

    // iOS 27 may not re-deliver a safe-area signal for the just-grown safe
    // area, leaving the list's bottom inset at its hidden-bar value — the
    // last rows (and the next-page link) end up stranded behind the re-shown
    // bar (issue #809's mechanism). Verify after the slide-up settles; the
    // guard stands down while the slide animation is still running.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(350 * NSEC_PER_MSEC)),
                   dispatch_get_main_queue(), ^{
        ApolloListVerifyBottomInsetForVisibleLists(@"legacyTabBarShown");
    });
}

static char kApolloScrollToTopRevealGeneration;

void ApolloTabBarCancelScrollToTopReveal(UITabBarController *controller) {
    if (!controller) return;
    NSUInteger generation = [objc_getAssociatedObject(controller, &kApolloScrollToTopRevealGeneration) unsignedIntegerValue];
    objc_setAssociatedObject(controller, &kApolloScrollToTopRevealGeneration,
        @(generation + 1), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static void ApolloAttemptScrollToTopReveal(UITabBarController *controller,
                                           NSUInteger generation, NSUInteger attempt) {
    if (!controller.view.window || UIApplication.sharedApplication.applicationState != UIApplicationStateActive ||
        [objc_getAssociatedObject(controller, &kApolloScrollToTopRevealGeneration) unsignedIntegerValue] != generation) return;
    if (!ApolloSupportsNativeTabBarScrollBehavior()) {
        ApolloShowTabBar(controller, !UIAccessibilityIsReduceMotionEnabled());
        return;
    }
    if (!ApolloTabBarControllerWantsNativeMinimize(controller)) return;
    ApolloTabBarRevealResult result;
    if (!sClassicTabBarScrollBehavior) {
        result = ApolloStartTwoGestureReveal(controller, @"status-bar reached top", 0);
    } else if (ApolloTabBarCustomPresentationEnabled()) {
        ApolloSetTabBarPresentationHidden(controller, NO, YES, @"status-bar reached top");
        return;
    } else {
        result = ApolloStartAnimatedTabBarReveal(controller, @"status-bar reached top");
    }
    // UIKit can still be settling its previous morph when the jump finishes.
    // Retry only that transient state, bounded and tied to this return action.
    if (result != ApolloTabBarRevealResultTransient || attempt >= ApolloRevealMaxTransientRetries) return;
    __weak UITabBarController *weakController = controller;
    __weak UIViewController *selected = controller.selectedViewController;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
        (int64_t)(ApolloRevealTransientRetrySeconds * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        UITabBarController *live = weakController;
        if (!live || live.selectedViewController != selected) return;
        ApolloAttemptScrollToTopReveal(live, generation, attempt + 1);
    });
}

void ApolloTabBarRevealAfterScrollToTop(UITabBarController *controller) {
    if (!controller) return;
    ApolloTabBarCancelScrollToTopReveal(controller);
    NSUInteger generation = [objc_getAssociatedObject(controller, &kApolloScrollToTopRevealGeneration) unsignedIntegerValue];
    ApolloAttemptScrollToTopReveal(controller, generation, 0);
}

static void ApolloHideTabBar(UITabBarController *tbc, BOOL animated) {
    if (!tbc || !ApolloDuoAllowsTabBarScrollHiding()) return;
    UITabBar *tabBar = tbc.tabBar;
    if (tabBar.hidden) return;

    // Preserve the stable visible-bar baseline before the legacy hide changes
    // safe-area geometry. The settled show verifier can then restore exactly
    // the prior list-specific value (including comments' extra), without a
    // permanent setContentInset observer. This retains issue #809 protection.
    ApolloListCaptureHealthyBottomForVisibleLists(@"legacyTabBarWillHide");

    ApolloLog(@"[AutoHideTabBarFix] Hide (animated=%d)", animated);

    SEL setHiddenSelector = @selector(setTabBarHidden:animated:);
    BOOL canSystemHide = [tbc respondsToSelector:setHiddenSelector];

    void (^commitHidden)(void) = ^{
        if (canSystemHide) {
            ((void (*)(id, SEL, BOOL, BOOL))objc_msgSend)(tbc, setHiddenSelector, YES, NO);
        } else {
            tabBar.hidden = YES;
        }
        // Leave alpha at 1 so the flag alone controls visibility from here on.
        tabBar.alpha = 1.0;
    };

    if (!animated) {
        objc_setAssociatedObject(tbc, &kApolloTabBarHideInFlightKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        tabBar.transform = CGAffineTransformIdentity;
        commitHidden();
        return;
    }

    // A slide is already running — the gesture-end mirror and UIKit's
    // transition-completion setNavigationBarHidden: both land here. Restarting
    // would snap the bar back to its resting position for a frame.
    if (objc_getAssociatedObject(tbc, &kApolloTabBarHideInFlightKey)) return;

    NSInteger generation = ApolloBumpTabBarMirrorGeneration(tbc);
    objc_setAssociatedObject(tbc, &kApolloTabBarHideInFlightKey, @(generation), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    tabBar.transform = CGAffineTransformIdentity;
    // Take over from an in-flight reveal slide, starting the hide from where
    // the bar currently appears instead of snapping it to rest first.
    CGFloat slideFromTy = 0.0;
    if ([tabBar.layer animationForKey:ApolloTabBarSlideUpAnimationKey]) {
        CALayer *presentation = tabBar.layer.presentationLayer;
        slideFromTy = presentation ? [[presentation valueForKeyPath:@"transform.translation.y"] doubleValue] : 0.0;
        [tabBar.layer removeAnimationForKey:ApolloTabBarSlideUpAnimationKey];
    }

    // Slide the bar off the bottom ourselves. Two traps here:
    //  - Do NOT use setTabBarHidden:YES animated:YES: on iOS 26 with a
    //    legacy-linked (pre-26 SDK) app, that animation never moves the bar's
    //    model position — it stacks additive position animations that net out
    //    to a visible up-and-back "bounce" and only actually hides the bar by
    //    flipping .hidden at completion (issue #382's tab-bar pop).
    //  - Do NOT animate view.transform with a UIView block animation: Apollo's
    //    own gesture-end handler writes the bar's model state right after us,
    //    which re-anchors the additive animation and plays the slide from
    //    ABOVE the bar's resting position instead of down off-screen.
    // An explicit layer animation on transform.translation.y is immune to
    // both — model writes by other actors don't remove or re-anchor it. The
    // system flag is then flipped non-animated at completion for
    // safe-area/state correctness.
    CABasicAnimation *slide = [CABasicAnimation animationWithKeyPath:@"transform.translation.y"];
    slide.fromValue = @(slideFromTy);
    slide.toValue = @(ApolloTabBarSlideDistance(tabBar));
    slide.duration = 0.25;
    slide.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseIn];
    slide.fillMode = kCAFillModeForwards;
    slide.removedOnCompletion = NO;
    // Stamp the slide with its generation so a stale completion can tell
    // whether the key still holds ITS animation. A rapid Hide→Show→Hide
    // within the slide duration re-uses the key for the newer hide; the old
    // completion must not tear that live animation down (the bar would snap
    // back to its resting position — the very pop this module exists to fix).
    [slide setValue:@(generation) forKey:ApolloTabBarSlideGenerationKey];

    [CATransaction begin];
    [CATransaction setCompletionBlock:^{
        NSNumber *inFlight = objc_getAssociatedObject(tbc, &kApolloTabBarHideInFlightKey);
        if (inFlight.integerValue == generation) {
            objc_setAssociatedObject(tbc, &kApolloTabBarHideInFlightKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        CAAnimation *active = [tabBar.layer animationForKey:ApolloTabBarSlideDownAnimationKey];
        BOOL keyStillOurs = [[active valueForKey:ApolloTabBarSlideGenerationKey] integerValue] == generation;
        NSInteger current = [objc_getAssociatedObject(tbc, &kApolloTabBarMirrorGenerationKey) integerValue];
        if (current != generation) {
            // A Show or newer Hide took over mid-slide; only clean up the
            // filled-forward animation if it is still ours.
            if (keyStillOurs) {
                [tabBar.layer removeAnimationForKey:ApolloTabBarSlideDownAnimationKey];
            }
            return;
        }
        // Same runloop tick — the fill removal and the hidden flip commit in
        // one transaction, so no intermediate frame renders.
        if (keyStillOurs) {
            [tabBar.layer removeAnimationForKey:ApolloTabBarSlideDownAnimationKey];
        }
        commitHidden();
        // The hidden flip just changed the bottom safe-area inset; animate the
        // resulting layout so floating safe-area-anchored views (e.g. the
        // jump-to-bottom button in comments) glide into the freed space
        // instead of jumping. The swipe gesture and UIKit's interactive
        // transition are long finished here, so this cannot clobber them.
        [UIView animateWithDuration:0.15
                              delay:0.0
                            options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionCurveEaseOut
                         animations:^{
            [tbc.view setNeedsLayout];
            [tbc.view layoutIfNeeded];
        } completion:nil];
    }];
    [tabBar.layer addAnimation:slide forKey:ApolloTabBarSlideDownAnimationKey];
    [CATransaction commit];
}

static UITabBarController *ApolloResolveTabBarControllerForScrollView(UIScrollView *scrollView) {
    if (!scrollView) return nil;

    UIResponder *responder = scrollView;
    while ((responder = responder.nextResponder)) {
        if (![responder isKindOfClass:[UIViewController class]]) continue;
        UIViewController *vc = (UIViewController *)responder;
        while (vc) {
            if ([vc isKindOfClass:[UITabBarController class]]) {
                return (UITabBarController *)vc;
            }
            vc = vc.parentViewController;
        }
        // The first controller owns this scroll view. A modal's responder
        // chain can continue into its presenter, but that does not make its
        // scrolling belong to the feed underneath. Only controller containment
        // may supply a tab owner; otherwise the sheet can hide the feed's bars.
        return nil;
    }
    return nil;
}

static UITabBarController *ApolloCachedTabBarControllerForScrollView(
    UIScrollView *scrollView, ApolloTabBarScrollRuntimeState *state) {
    if (!scrollView || !state) return nil;
    UITabBarController *tbc = state.cachedTabBarController;
    if (tbc) return tbc;

    tbc = ApolloResolveTabBarControllerForScrollView(scrollView);
    state.cachedTabBarController = tbc;
    state.hasCachedMinimizeEligibility = NO;
    return tbc;
}

static void ApolloRefreshScrollMinimizeEligibility(
    UIScrollView *scrollView, ApolloTabBarScrollRuntimeState *state) {
    UITabBarController *tbc = ApolloCachedTabBarControllerForScrollView(scrollView, state);
    state.cachedMinimizeEligibility = ApolloTabBarControllerWantsNativeMinimize(tbc);
    state.hasCachedMinimizeEligibility = YES;
}

static BOOL ApolloCachedScrollWantsNativeMinimize(
    UIScrollView *scrollView, ApolloTabBarScrollRuntimeState *state) {
    if (!state.hasCachedMinimizeEligibility) {
        ApolloRefreshScrollMinimizeEligibility(scrollView, state);
    }
    // Eligibility can change during a live drag when the phone folds.
    return state.cachedMinimizeEligibility && ApolloDuoAllowsTabBarScrollHiding();
}

// A page's plain scroll view that stands in for Apollo's table (Traffic Stats).
static char kApolloTabBarScrollParticipantKey;

static BOOL ApolloTabBarScrollViewParticipates(UIScrollView *scrollView) {
    // Search's landing uses a plain scroll view in place of Apollo's table.
    // Keep its hide/reveal gestures eligible without admitting nested scrollers.
    return [scrollView isKindOfClass:UITableView.class] ||
           [scrollView isKindOfClass:UICollectionView.class] ||
           [scrollView.accessibilityIdentifier isEqualToString:@"ApolloSearchLanding.Scroll"] ||
           objc_getAssociatedObject(scrollView, &kApolloTabBarScrollParticipantKey);
}

static void ApolloBeginTwoGestureRearm(ApolloTabBarScrollRuntimeState *scrollState) {
    UITabBarController *tbc = scrollState.cachedTabBarController;
    ApolloTabBarRuntimeState *state = ApolloRuntimeState(tbc, NO);
    if (!state.twoGestureRevealActive) return;

    if (ApolloTabBarCustomPresentationEnabled() &&
        state.twoGestureRearmAfterGesture) {
        ApolloClearTwoGestureRevealState(tbc);
        ApolloLog(@"[AutoHideTabBarFix] Two-Gesture custom reveal re-armed");
    } else if (scrollState.gestureToken != state.twoGestureRevealGestureToken) {
        state.twoGestureRearmAfterGesture = YES;
    }
}

static void ApolloFinishTwoGestureRearm(ApolloTabBarScrollRuntimeState *scrollState) {
    if (ApolloTabBarCustomPresentationEnabled()) return;

    UITabBarController *tbc = scrollState.cachedTabBarController;
    ApolloTabBarRuntimeState *state = ApolloRuntimeState(tbc, NO);
    if (!state.twoGestureRevealActive || !state.twoGestureRearmAfterGesture) return;

    ApolloClearTwoGestureRevealState(tbc);
    ApolloApplyMinimizeBehavior(tbc, ApolloTabBarMinimizeBehaviorOnScrollDown);
    ApolloLog(@"[AutoHideTabBarFix] Two-Gesture native reveal re-armed");
}

static void ApolloEnsureAutoHidePanObserver(UIScrollView *scrollView) {
    if (!scrollView || !ApolloSupportsNativeTabBarScrollBehavior() ||
        !ApolloTabBarScrollViewParticipates(scrollView)) return;

    UIPanGestureRecognizer *pan = scrollView.panGestureRecognizer;
    if (!pan || objc_getAssociatedObject(pan, &kApolloAutoHidePanObserverAttachedKey)) return;
    objc_setAssociatedObject(pan, &kApolloAutoHidePanObserverAttachedKey, @YES,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [pan addTarget:scrollView action:@selector(_apolloAutoHideTabBarPanChanged:)];

    // ASTableView may first reach us after its recognizer has already begun.
    // Stamp that live gesture so a reveal it starts is not mistaken for the
    // next gesture and prematurely re-armed at its own completion.
    if ((pan.state == UIGestureRecognizerStateBegan ||
         pan.state == UIGestureRecognizerStateChanged) &&
        (scrollView.tracking || scrollView.dragging)) {
        ApolloTabBarScrollRuntimeState *state = ApolloScrollRuntimeState(scrollView, YES);
        state.gestureToken = ++sApolloScrollGestureToken;
        state.upwardRevealDistance = 0.0;
        ApolloResetPresentationScrollIntent(state);
        ApolloRefreshScrollMinimizeEligibility(scrollView, state);

        if (!sClassicTabBarScrollBehavior) ApolloBeginTwoGestureRearm(state);
    }
}

static void ApolloVisitTabBarControllers(UIViewController *vc, NSMutableSet<UITabBarController *> *seen, void (^block)(UITabBarController *tbc)) {
    if (!vc) return;
    if ([vc isKindOfClass:[UITabBarController class]]) {
        UITabBarController *tbc = (UITabBarController *)vc;
        if (![seen containsObject:tbc]) {
            [seen addObject:tbc];
            block(tbc);
        }
    }
    for (UIViewController *child in vc.childViewControllers) {
        ApolloVisitTabBarControllers(child, seen, block);
    }
    ApolloVisitTabBarControllers(vc.presentedViewController, seen, block);
}

static void ApolloForEachVisibleTabBarController(void (^block)(UITabBarController *tbc)) {
    if (!block) return;
    NSMutableSet<UITabBarController *> *seen = [NSMutableSet set];
    for (UIWindow *window in ApolloAllWindows()) {
        if (window.hidden || window.alpha <= 0.0) continue;
        ApolloVisitTabBarControllers(window.rootViewController, seen, block);
    }
}

// Mirror nav-bar visibility onto the tab bar. Called from every nav-bar
// hide/show entry point. iOS <26 only — on iOS 26 we use the native
// UITabBarController.tabBarMinimizeBehavior path.
static void ApolloMirrorNavBarStateToTabBar(UINavigationController *nav, BOOL navHidden, BOOL animated) {
    if (ApolloSupportsNativeTabBarScrollBehavior()) return;
    UITabBarController *tbc = ApolloLocateTabBarController(nav);
    if (!tbc) return;
    if (navHidden) {
        ApolloHideTabBar(tbc, animated);
    } else {
        ApolloShowTabBar(tbc, animated);
    }
}

// hidesBarsOnSwipe drives the nav bar through a percent-driven interactive
// transition: UIKit calls setNavigationBarHidden:animated: the moment the pan
// crosses the hide threshold (via _gestureRecognizedInteractiveHide:), then
// scrubs that animation with the finger. Mirroring the tab bar from inside
// that call kicks off setTabBarHidden: + a layout pass while UIKit's
// transition is still in flight, which clobbers it — the nav bar (and the tab
// bar with it) visibly snaps back to fully visible before hiding again
// (issue #382, "legacy navigation bar stutters before collapsing"). Skip the
// mirror while the swipe gesture is actively panning; _apolloBarHideSwipeFired:
// mirrors the settled state once the gesture ends.
static BOOL ApolloBarSwipeGestureActive(UINavigationController *nav) {
    if (!nav.hidesBarsOnSwipe) return NO;
    UIGestureRecognizerState state = nav.barHideOnSwipeGestureRecognizer.state;
    return state == UIGestureRecognizerStateBegan || state == UIGestureRecognizerStateChanged;
}

%hook _TtC6Apollo24RedditListViewController

- (void)setEditing:(BOOL)editing animated:(BOOL)animated {
    %orig(editing, animated);
    UIViewController *controller = (UIViewController *)self;
    UINavigationController *nav = controller.navigationController;
    if (nav.topViewController != controller) return;
    ApolloTopBarApplyNativeScrollPolicy(controller, nav);

    // Reordering and the alphabet index can return to the top without the
    // reverse pan UIKit expects to reveal its bars. Keep Done reachable for
    // the whole edit session, and re-read the preference when it ends.
    nav.hidesBarsOnSwipe = !controller.isEditing && ApolloNativeHideBarsOnScrollPreferenceEnabled();
    if (controller.isEditing) {
        ApolloTopBarRestoreNavigationController(nav);
        [nav setNavigationBarHidden:NO animated:animated];
    }
}

%end

// Friends keeps its three lists (Friends, Posts, Comments) as sibling tables
// and hides the two that aren't selected. Apollo registers no content scroll
// view there, so UIKit tracks the first table, the Friends list, even while
// it's hidden, so scrolling Posts or Comments never minimizes the Left/Right
// tab bar or the iPhone Duo's header (#1798). Point UIKit at the list that's
// showing. The custom styles watch every table's pan and don't need this.
static void ApolloFriendsRegisterVisibleList(UIViewController *controller) {
    if (!ApolloSupportsNativeTabBarScrollBehavior() || !controller.isViewLoaded) return;
    if (@available(iOS 15.0, *)) {
        UIScrollView *visible = nil;
        for (UIView *view in controller.view.subviews) {
            if ([view isKindOfClass:UIScrollView.class] && !view.hidden) {
                visible = (UIScrollView *)view;
                break;
            }
        }
        if (!visible || [controller contentScrollViewForEdge:NSDirectionalRectEdgeTop] == visible) return;
        [controller setContentScrollView:visible
                                 forEdge:NSDirectionalRectEdgeTop | NSDirectionalRectEdgeBottom];
        ApolloLog(@"[AutoHideTabBarFix] Friends content scroll view -> %@ %p",
                  NSStringFromClass(visible.class), visible);
    }
}

%hook _TtC6Apollo21FriendsViewController

- (void)viewWillAppear:(BOOL)animated {
    %orig(animated);
    UIViewController *controller = (UIViewController *)self;
    ApolloFriendsRegisterVisibleList(controller);
    // The Friends/Posts/Comments strip sits under the header; hide it too.
    if (ApolloSupportsNativeTabBarScrollBehavior()) {
        ApolloTopBarSetHeaderAccessory(controller, ApolloObjectIvar(self, "segmentedControlToolbar"));
        ApolloTopBarSyncHeaderAccessory(controller.navigationController, NO);
    }
}

- (void)typeSegmentedControlValueChangedWithSender:(id)sender {
    %orig(sender);
    ApolloFriendsRegisterVisibleList((UIViewController *)self);
}

%end

// Traffic Stats swaps between the Uniques and Views chart scroll views and the
// Tables web view, built once the stats load. Like Friends, UIKit otherwise
// tracks whichever came first, so point it at the one that's showing.
static BOOL ApolloTrafficViewShowing(UIView *view, UIView *root) {
    if (!view.window) return NO;
    for (UIView *v = view; v && v != root; v = v.superview) {
        if (v.hidden || v.alpha < 0.01) return NO;
    }
    return YES;
}

static void ApolloTrafficRegisterVisibleList(UIViewController *controller) {
    if (!ApolloSupportsNativeTabBarScrollBehavior() || !controller.isViewLoaded) return;
    if (@available(iOS 15.0, *)) {
        UIView *root = controller.view;
        WKWebView *tables = ApolloObjectIvar(controller, "tablesWebView");
        UIScrollView *uniques = ApolloObjectIvar(controller, "uniquesScrollView");
        UIScrollView *views = ApolloObjectIvar(controller, "viewsScrollView");
        // The custom hide styles only follow tables; these lists count too.
        for (id list in @[ uniques ?: NSNull.null, views ?: NSNull.null,
                            tables.scrollView ?: NSNull.null ]) {
            if ([list isKindOfClass:UIScrollView.class]) {
                objc_setAssociatedObject(list, &kApolloTabBarScrollParticipantKey, @YES,
                                         OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
        }
        UIScrollView *visible = nil;
        if (ApolloTrafficViewShowing(uniques, root)) visible = uniques;
        else if (ApolloTrafficViewShowing(views, root)) visible = views;
        else if (ApolloTrafficViewShowing(tables, root)) visible = tables.scrollView;
        if (!visible || [controller contentScrollViewForEdge:NSDirectionalRectEdgeTop] == visible) return;
        [controller setContentScrollView:visible
                                 forEdge:NSDirectionalRectEdgeTop | NSDirectionalRectEdgeBottom];
        ApolloLog(@"[AutoHideTabBarFix] Traffic content scroll view -> %@ %p",
                  NSStringFromClass(visible.class), visible);
    }
}

@interface UIViewController (ApolloTrafficStats)
- (void)apollo_trafficTypeChanged:(UISegmentedControl *)sender;
@end

%hook _TtC6Apollo30SubredditTrafficViewController

- (void)viewWillAppear:(BOOL)animated {
    %orig(animated);
    UIViewController *controller = (UIViewController *)self;
    if (!ApolloSupportsNativeTabBarScrollBehavior()) return;
    // The Uniques/Views/Tables strip sits under the header; hide it too.
    UIView *strip = ApolloObjectIvar(self, "segmentedControlToolbar");
    ApolloTopBarSetHeaderAccessory(controller, strip);
    ApolloTopBarSyncHeaderAccessory(controller.navigationController, NO);
    // Apollo's segment action isn't an ObjC method, so follow the control.
    UISegmentedControl *segments = ApolloObjectIvar(self, "trafficTypeSegmentedControl");
    [segments addTarget:self action:@selector(apollo_trafficTypeChanged:)
       forControlEvents:UIControlEventValueChanged];
    ApolloTrafficRegisterVisibleList(controller);
}

- (void)viewDidLayoutSubviews {
    %orig;
    // The chart scroll views only exist once the stats load. Register outside
    // the layout pass.
    __weak UIViewController *weakSelf = (UIViewController *)self;
    dispatch_async(dispatch_get_main_queue(), ^{
        ApolloTrafficRegisterVisibleList(weakSelf);
    });
}

%new
- (void)apollo_trafficTypeChanged:(UISegmentedControl *)sender {
    // Apollo's own action may run after this target, so wait a turn.
    __weak UIViewController *weakSelf = (UIViewController *)self;
    dispatch_async(dispatch_get_main_queue(), ^{
        ApolloTrafficRegisterVisibleList(weakSelf);
    });
}

%end

%hook UINavigationController

- (void)setNavigationBarHidden:(BOOL)hidden {
    if (ApolloSubredditListIsEditing(self)) hidden = NO;
    if (hidden) ApolloTopBarRestoreNavigationController(self);
    %orig(hidden);
    if (ApolloSupportsNativeTabBarScrollBehavior()) return;
    if (ApolloBarSwipeGestureActive(self)) return;
    ApolloMirrorNavBarStateToTabBar(self, hidden, NO);
}

- (void)setNavigationBarHidden:(BOOL)hidden animated:(BOOL)animated {
    if (ApolloSubredditListIsEditing(self)) hidden = NO;
    if (hidden) ApolloTopBarRestoreNavigationController(self);
    %orig(hidden, animated);
    if (ApolloSupportsNativeTabBarScrollBehavior()) return;
    if (ApolloBarSwipeGestureActive(self)) return;
    ApolloMirrorNavBarStateToTabBar(self, hidden, animated);
}

%end

// Apollo's own barHideOnSwipeGesturePanned: (a manually-added second target on
// UIKit's swipe gesture) animates the tab bar itself at gesture end — a fade
// in comment threads, a direct hide in the feed — which fights the slide this
// module drives and reads as a stutter. Every tab-bar touch in that handler
// is guarded by `if (self.tabBarController != nil)`, so returning nil from
// that getter for exactly the duration of the handler makes Apollo skip its
// tab-bar work while keeping its statusBarBackgroundView and contentInset
// bookkeeping intact. The mirror in this module is then the only thing
// animating the tab bar.
static BOOL sApolloInBarHideSwipeHandler = NO;

%hook _TtC6Apollo26ApolloNavigationController

- (void)barHideOnSwipeGesturePanned:(UIPanGestureRecognizer *)gr {
    if (ApolloSupportsNativeTabBarScrollBehavior()) {
        %orig;
        return;
    }
    sApolloInBarHideSwipeHandler = YES;
    @try {
        %orig;
    } @finally {
        // If the handler ever raises, the flag must not stick — a stuck YES
        // would make tabBarController return nil app-wide for Apollo's nav
        // controllers.
        sApolloInBarHideSwipeHandler = NO;
    }
}

%end

%hook UIViewController

- (void)viewWillAppear:(BOOL)animated {
    %orig(animated);
    ApolloTopBarApplyNativeScrollPolicy(self, nil);
}

- (UITabBarController *)tabBarController {
    if (sApolloInBarHideSwipeHandler &&
        [self isMemberOfClass:ApolloClassApolloNavigationController]) {
        return nil;
    }
    return %orig;
}

%end

// hidesBarsOnSwipe entry point. Two modes:
//   iOS 26+: suppress the native nav-bar swipe driver and configure the
//            chosen bottom presentation. The optional top-bar spring follows
//            that presentation's targets without changing navigation layout.
//   iOS <26: leave Apollo's behavior intact and observe the gesture so we
//            can mirror nav-bar visibility onto the tab bar.
// Navigation reveals use the same animation drivers as scroll reveals. Never
// tear down the header's current presentation before starting its return spring.
static char kApolloNavigationRevealGeneration;

static void ApolloCancelNavigationReveal(UITabBarController *tbc) {
    if (!tbc) return;
    NSUInteger generation = [objc_getAssociatedObject(tbc, &kApolloNavigationRevealGeneration) unsignedIntegerValue];
    objc_setAssociatedObject(tbc, &kApolloNavigationRevealGeneration, @(generation + 1), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static void ApolloAnimateBarsForNavigation(UINavigationController *navigationController,
                                            NSString *reason, NSUInteger generation,
                                            NSUInteger attempt) {
    UITabBarController *tbc = ApolloLocateTabBarController(navigationController);
    if (!tbc || [objc_getAssociatedObject(tbc, &kApolloNavigationRevealGeneration)
        unsignedIntegerValue] != generation) return;
    ApolloTopBarRevealNavigationController(navigationController, reason);
    if (!ApolloSupportsNativeTabBarScrollBehavior()) return;
    // Navigation only releases scroll-owned presentation. UIKit may have
    // hidden this bar deliberately for a pushed screen (for example Chat).
    if (tbc.tabBar.hidden || tbc.isTabBarHidden) return;
    if (ApolloTabBarCustomPresentationEnabled()) {
        if (ApolloTabBarIsHideOnScrollPresentationOwned(tbc.tabBar)) {
            ApolloSetTabBarPresentationHidden(tbc, NO, YES, reason);
        }
        return;
    }
    if (!sApolloNativeHideBarsOnScrollPreferenceEnabled) return;
    ApolloTabBarRevealResult result = ApolloStartAnimatedTabBarReveal(tbc, reason);
    // Left/Right may still be settling a native collapse when navigation starts.
    // Retry only that transient state; new navigation/scroll input cancels it.
    if (result != ApolloTabBarRevealResultTransient || attempt >= ApolloRevealMaxTransientRetries) return;
    __weak UINavigationController *weakNav = navigationController;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
        (int64_t)(ApolloRevealTransientRetrySeconds * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        UINavigationController *nav = weakNav;
        if (nav.viewIfLoaded.window) ApolloAnimateBarsForNavigation(nav, reason, generation, attempt + 1);
    });
}

static void ApolloRestoreBarsForNavigationTransition(UINavigationController *navigationController,
                                                       NSString *reason) {
    if (!navigationController) return;
    // Preserve the legacy navigation behavior. Its hidden bars can belong to
    // hidesBottomBarWhenPushed, not our Liquid Glass scroll presentation.
    if (!ApolloSupportsNativeTabBarScrollBehavior()) {
        ApolloTopBarRestoreNavigationController(navigationController);
        // Like Liquid Glass, any push/pop brings scroll-hidden bars back. The hidden flag lives on the
        // nav controller, so it otherwise carried into the next page (reopened subreddit: no nav bar,
        // banner strip above the search field). The hook above mirrors this onto the tab bar.
        if (navigationController.hidesBarsOnSwipe && navigationController.isNavigationBarHidden) {
            ApolloLog(@"[AutoHideTabBarFix] %@: revealing scroll-hidden nav bar", reason);
            [navigationController setNavigationBarHidden:NO animated:YES];
            // Apollo fades its status-bar backing in while the bars are hidden and out again only from
            // its swipe handler; left at alpha 1 it tints the top of the next page gray.
            UIView *statusBacking = ApolloObjectIvar(navigationController, "statusBarBackgroundView");
            if ([statusBacking isKindOfClass:[UIView class]] && statusBacking.alpha > 0.0) {
                [UIView animateWithDuration:0.25 animations:^{ statusBacking.alpha = 0.0; }];
            }
        }
        return;
    }
    UITabBarController *tbc = ApolloLocateTabBarController(navigationController);
    ApolloTopBarRevealNavigationController(navigationController, reason);
    if (!tbc) return;
    ApolloTabBarCancelScrollToTopReveal(tbc);
    ApolloCancelNavigationReveal(tbc);
    ApolloReleaseRevealHold(tbc, reason);
    NSUInteger generation = [objc_getAssociatedObject(tbc, &kApolloNavigationRevealGeneration) unsignedIntegerValue];
    ApolloAnimateBarsForNavigation(navigationController, reason, generation, 0);
}

%hook UINavigationController

- (void)pushViewController:(UIViewController *)viewController animated:(BOOL)animated {
    ApolloRestoreBarsForNavigationTransition(self, @"navigation push");
    ApolloTopBarApplyNativeScrollPolicy(viewController, self);
    %orig(viewController, animated);
}

- (UIViewController *)popViewControllerAnimated:(BOOL)animated {
    ApolloRestoreBarsForNavigationTransition(self, @"navigation pop");
    return %orig(animated);
}

- (NSArray<UIViewController *> *)popToViewController:(UIViewController *)viewController animated:(BOOL)animated {
    ApolloRestoreBarsForNavigationTransition(self, @"navigation pop to controller");
    return %orig(viewController, animated);
}

- (NSArray<UIViewController *> *)popToRootViewControllerAnimated:(BOOL)animated {
    ApolloRestoreBarsForNavigationTransition(self, @"navigation pop to root");
    return %orig(animated);
}

- (void)setViewControllers:(NSArray<UIViewController *> *)viewControllers animated:(BOOL)animated {
    ApolloRestoreBarsForNavigationTransition(self, @"navigation stack replacement");
    for (UIViewController *controller in viewControllers) ApolloTopBarApplyNativeScrollPolicy(controller, self);
    %orig(viewControllers, animated);
}

- (void)setViewControllers:(NSArray<UIViewController *> *)viewControllers {
    ApolloRestoreBarsForNavigationTransition(self, @"navigation stack replacement");
    for (UIViewController *controller in viewControllers) ApolloTopBarApplyNativeScrollPolicy(controller, self);
    %orig(viewControllers);
}

- (void)viewDidLayoutSubviews {
    %orig;
    ApolloTopBarRevalidateNavigationController(self);
}

- (void)viewDidDisappear:(BOOL)animated {
    %orig(animated);
    if (!self.viewIfLoaded.window) ApolloTopBarRestoreNavigationController(self);
}

- (void)setHidesBarsOnSwipe:(BOOL)value {
    if (ApolloSupportsNativeTabBarScrollBehavior()) {
        // Apollo usually applies its app-wide preference to each navigation
        // controller, but controller-local lifecycle restoration can also call
        // this setter with NO. Never let one such call disable the classic
        // reveal hook process-wide while the persisted setting is still ON.
        // Reading defaults here is off the scroll hot path and also picks up a
        // real settings change before Apollo's notification reaches every nav.
        sApolloNativeHideBarsOnScrollPreferenceEnabled =
            ApolloNativeHideBarsOnScrollPreferenceEnabled();
        BOOL effectiveValue = sApolloNativeHideBarsOnScrollPreferenceEnabled;
        if (value != effectiveValue) {
            ApolloLog(@"[AutoHideTabBarFix] Ignoring controller-local hidesBarsOnSwipe=%d for global prerequisite; preference=%d controller=%@",
                      value, effectiveValue,
                      NSStringFromClass([self class]));
        }
        // Suppress Apollo's nav-bar hide-on-swipe so it cannot compete
        // with the optional top-bar spring that follows our bottom target.
        ApolloStoreRequestedHidesBarsOnSwipe(self, effectiveValue);
        %orig(NO);
        UITabBarController *tbc = ApolloLocateTabBarController(self);
        if (tbc) {
            BOOL customPresentationMode = effectiveValue && ApolloTabBarCustomPresentationEnabled();
            ApolloTabBarMinimizeBehavior behavior =
                ApolloDesiredTabBarMinimizeBehavior(effectiveValue);
            // Repeated Apollo configuration must not break Two-Gesture's
            // reveal or its subsequent .never hold before the consumed
            // re-arm gesture.
            if (!effectiveValue || customPresentationMode || !ApolloTwoGestureRevealIsActive(tbc)) {
                ApolloApplyMinimizeBehavior(tbc, behavior);
            }
            if (!effectiveValue) {
                ApolloFinishAnimatedTabBarReveal(tbc);
                ApolloClearTwoGestureRevealState(tbc);
                ApolloSetNativeTabBarManuallyHidden(tbc, NO, NO,
                                                     @"hide on scroll disabled");
                ApolloSetTabBarPresentationHidden(tbc, NO, NO, @"hide on scroll disabled");
                ApolloTopBarSetScrollHidden(tbc, NO, NO, @"hide on scroll disabled");
            } else if (customPresentationMode) {
                // Custom styles do not use the private provider driver. Keep
                // Two-Gesture's consumed-gesture state across repeat setup.
                ApolloFinishAnimatedTabBarReveal(tbc);
                if (sClassicTabBarScrollBehavior) {
                    ApolloClearTwoGestureRevealState(tbc);
                }
                ApolloSetNativeTabBarManuallyHidden(tbc, NO, NO,
                                                     @"custom presentation selected");
            }
        }
        return;
    }

    BOOL effectiveValue = value && !ApolloSubredditListIsEditing(self);
    %orig(effectiveValue);
    if (!effectiveValue) return;
    UIPanGestureRecognizer *gr = self.barHideOnSwipeGestureRecognizer;
    if (!gr) return;
    static char kAttachedKey;
    if (objc_getAssociatedObject(gr, &kAttachedKey)) return;
    objc_setAssociatedObject(gr, &kAttachedKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [gr addTarget:self action:@selector(_apolloBarHideSwipeFired:)];
    ApolloLog(@"[AutoHideTabBarFix] Attached observer to barHideOnSwipeGestureRecognizer");
}

%new
- (void)_apolloBarHideSwipeFired:(UIPanGestureRecognizer *)gr {
    if (ApolloSupportsNativeTabBarScrollBehavior()) return;
    if (gr.state != UIGestureRecognizerStateEnded &&
        gr.state != UIGestureRecognizerStateCancelled &&
        gr.state != UIGestureRecognizerStateFailed) return;
    // After the gesture concludes, the nav controller has settled on its final
    // hidden state. Mirror it onto the tab bar so the bottom dock matches what
    // the top bar just did.
    BOOL navHidden = self.isNavigationBarHidden;
    ApolloLog(@"[AutoHideTabBarFix] Swipe ended state=%ld navHidden=%d", (long)gr.state, navHidden);
    ApolloMirrorNavBarStateToTabBar(self, navHidden, YES);
}

%end

static void ApolloRevealBarsForScrollToTop(UIViewController *owner);

// Apollo's navigation tap and section index can move the real table directly,
// bypassing UIScrollViewDelegate's status-bar callbacks. Observe that movement
// at the table itself, including the animated setter's destination.
static BOOL ApolloScrollReturnsToTop(UIScrollView *scroll, CGPoint target) {
    if (!sApolloNativeHideBarsOnScrollPreferenceEnabled ||
        !ApolloSupportsNativeTabBarScrollBehavior() || !scroll.window ||
        !ApolloTabBarScrollViewParticipates(scroll)) return NO;
    CGFloat top = -scroll.adjustedContentInset.top;
    return scroll.contentOffset.y > top + 1.0 && target.y <= top + 1.0;
}

static void ApolloRevealBarsForTopScrollView(UIScrollView *scroll) {
    UITabBarController *tbc = ApolloResolveTabBarControllerForScrollView(scroll);
    UIViewController *selected = tbc.selectedViewController;
    UINavigationController *nav = [selected isKindOfClass:UINavigationController.class]
        ? (UINavigationController *)selected : selected.navigationController;
    UIView *content = nav.topViewController.viewIfLoaded;
    if (content && [scroll isDescendantOfView:content])
        ApolloRevealBarsForScrollToTop(nav.topViewController);
}

%hook UIScrollView

- (void)didMoveToWindow {
    %orig;
    ApolloTabBarScrollRuntimeState *state = ApolloScrollRuntimeState(self, NO);
    state.cachedTabBarController = nil;
    state.hasCachedMinimizeEligibility = NO;
    if (self.window) {
        ApolloApplyScrollEdgeEffectStyle(self);
        ApolloEnsureAutoHidePanObserver(self);
    }
}

%new
- (void)_apolloAutoHideTabBarPanChanged:(UIPanGestureRecognizer *)pan {
    ApolloTabBarScrollRuntimeState *scrollState = ApolloScrollRuntimeState(self, YES);
    BOOL gestureEnded = pan.state == UIGestureRecognizerStateEnded ||
        pan.state == UIGestureRecognizerStateCancelled ||
        pan.state == UIGestureRecognizerStateFailed;
    if (pan.state == UIGestureRecognizerStateBegan) {
        ApolloRefreshScrollMinimizeEligibility(self, scrollState);
        ApolloCancelNavigationReveal(scrollState.cachedTabBarController);
    }
    if (pan.state == UIGestureRecognizerStateBegan || gestureEnded) {
        ApolloResetPresentationScrollIntent(scrollState);
        scrollState.lastIntentPanTranslationY = [pan translationInView:self.window].y;
        scrollState.hasIntentPanTranslation = !gestureEnded;
    }
    if (sClassicTabBarScrollBehavior) return;

    if (pan.state == UIGestureRecognizerStateBegan) {
        scrollState.gestureToken = ++sApolloScrollGestureToken;
        scrollState.upwardRevealDistance = 0.0;
        ApolloBeginTwoGestureRearm(scrollState);
    } else if (gestureEnded) {
        scrollState.upwardRevealDistance = 0.0;
        ApolloFinishTwoGestureRearm(scrollState);
    }
}

// Verified on the running UIKit: BOOL return, one BOOL argument. Both
// status-bar window dispatch and direct native scroll-to-top requests enter
// here before the scroll animation begins, including Apollo's proxy view.
- (BOOL)_scrollToTopIfPossible:(BOOL)animated {
    if (self.window && self.scrollsToTop) {
        ApolloRevealBarsForTopScrollView(self);
    }
    return %orig(animated);
}

// Called when a drag starts, before UIKit's scroll-away observer hears about
// it. Classic hides on the first downward drag, so the hold ends here;
// Two-Gesture keeps it for one more gesture.
- (void)_scrollViewWillBeginDragging {
    if (sClassicTabBarScrollBehavior && ApolloTabBarScrollViewParticipates(self)) {
        ApolloReleaseScrollToTopHold(ApolloCachedTabBarControllerForScrollView(
            self, ApolloScrollRuntimeState(self, YES)), @"drag began");
    }
    %orig;
}

- (void)setContentOffset:(CGPoint)contentOffset animated:(BOOL)animated {
    BOOL returnsToTop = ApolloScrollReturnsToTop(self, contentOffset);
    %orig(contentOffset, animated);
    if (returnsToTop) ApolloRevealBarsForTopScrollView(self);
}

- (void)setContentOffset:(CGPoint)contentOffset {
    if (ApolloScrollReturnsToTop(self, contentOffset)) {
        %orig(contentOffset);
        ApolloRevealBarsForTopScrollView(self);
        return;
    }

    BOOL customPresentationMode = ApolloTabBarCustomPresentationEnabled();
    BOOL mainList = ApolloTabBarScrollViewParticipates(self);
    if (!sApolloNativeHideBarsOnScrollPreferenceEnabled ||
        !ApolloDuoAllowsTabBarScrollHiding() ||
        !ApolloSupportsNativeTabBarScrollBehavior() || !self.window ||
        !(self.tracking || self.dragging || self.decelerating)) {
        %orig(contentOffset);
        return;
    }

    BOOL userDriven = self.tracking || self.dragging;
    if (mainList && userDriven && contentOffset.y > self.contentOffset.y + 0.5 &&
        contentOffset.y > -self.adjustedContentInset.top + 1.0) {
        ApolloReleaseScrollToTopHold(ApolloCachedTabBarControllerForScrollView(
            self, ApolloScrollRuntimeState(self, YES)), @"scrolled down");
    }
    // Attach against the live recognizer as well as didMoveToWindow;
    // AsyncDisplayKit can replace its table view recognizer after mounting.
    ApolloEnsureAutoHidePanObserver(self);

    CGPoint oldOffset = self.contentOffset;
    UIEdgeInsets adjustedInset = self.adjustedContentInset;
    CGFloat minimumOffsetY = -adjustedInset.top;
    CGFloat maximumOffsetY = MAX(minimumOffsetY,
        self.contentSize.height - self.bounds.size.height + adjustedInset.bottom);
    // Ignore rubber-band travel outside the real scroll range. In particular,
    // the spring back from the bottom must not masquerade as a deliberate
    // scroll toward the top and reveal the tab bar.
    CGFloat clampedOldOffsetY = MIN(maximumOffsetY,
        MAX(minimumOffsetY, oldOffset.y));
    CGFloat clampedNewOffsetY = MIN(maximumOffsetY,
        MAX(minimumOffsetY, contentOffset.y));
    CGFloat deltaY = clampedNewOffsetY - clampedOldOffsetY;
    if (userDriven && mainList) {
        // A changing search palette adjusts the safe area and re-parks the
        // table while isDragging is still YES. Those offset writes are not
        // new finger movement. Treating them as intent made Hide Header on
        // Scroll alternate hidden/revealed every frame during a quick reversal
        // at the top of comments, repeatedly pulling the content back up.
        // Consume each pan translation once, BEFORE changing bar presentation,
        // so synchronous inset corrections cannot reuse the same movement.
        // Use window coordinates: the table's own geometry is changing here.
        ApolloTabBarScrollRuntimeState *intentState = ApolloScrollRuntimeState(self, YES);
        UIPanGestureRecognizer *pan = self.panGestureRecognizer;
        BOOL livePan = pan.state == UIGestureRecognizerStateBegan ||
                       pan.state == UIGestureRecognizerStateChanged;
        CGFloat translationY = [pan translationInView:self.window].y;
        CGFloat panDeltaY = intentState.hasIntentPanTranslation && livePan
            ? intentState.lastIntentPanTranslationY - translationY : 0.0;
        intentState.lastIntentPanTranslationY = translationY;
        intentState.hasIntentPanTranslation = livePan;
        // Retain the rubber-band exclusion, but bound the intent distance to
        // actual gesture travel and reject geometry moving against the finger.
        deltaY = deltaY * panDeltaY > 0.0
            ? copysign(MIN(fabs(deltaY), fabs(panDeltaY)), panDeltaY) : 0.0;
    }
    if (fabs(deltaY) >= 0.5) {
        ApolloTabBarScrollRuntimeState *scrollState =
            ApolloScrollRuntimeState(self, YES);
        UITabBarController *tbc = ApolloCachedTabBarControllerForScrollView(self, scrollState);
        if (ApolloCachedScrollWantsNativeMinimize(self, scrollState)) {
            BOOL userDrivenTowardTop = mainList && userDriven && deltaY < 0.0;
            BOOL userDrivenTowardBottom = mainList && userDriven && deltaY > 0.0;
            if (userDrivenTowardTop || userDrivenTowardBottom) {
                ApolloTabBarPresentationScrollDirection direction = userDrivenTowardTop
                    ? ApolloTabBarPresentationScrollDirectionTowardTop
                    : ApolloTabBarPresentationScrollDirectionAwayFromTop;
                BOOL twoGestureMode = !sClassicTabBarScrollBehavior;
                ApolloTabBarRuntimeState *state = ApolloRuntimeState(tbc, YES);
                if (twoGestureMode && userDrivenTowardBottom) {
                    scrollState.upwardRevealDistance = 0.0;
                    if (customPresentationMode &&
                        !state.twoGestureRevealActive &&
                        ApolloAccumulatePresentationScrollIntent(
                            scrollState, direction, fabs(deltaY))) {
                        ApolloSetTabBarPresentationHidden(tbc, YES, YES,
                                                         @"scroll away from top");
                    }
                } else if (twoGestureMode && userDrivenTowardTop &&
                           !state.twoGestureRevealActive) {
                    BOOL needsReveal = state.presentationTargetHidden;
                    if (!customPresentationMode) {
                        BOOL morphKnown = NO;
                        NSInteger morphTarget = ApolloTabBarVisualMorphTarget(
                            tbc.tabBar, &morphKnown);
                        needsReveal = !morphKnown || morphTarget != 0;
                    }
                    if (needsReveal) {
                        scrollState.upwardRevealDistance += fabs(deltaY);
                        if (scrollState.upwardRevealDistance >=
                            ApolloTwoGestureUpwardRevealDistanceThreshold) {
                            scrollState.upwardRevealDistance = 0.0;
                            if (scrollState.gestureToken == 0) {
                                scrollState.gestureToken = ++sApolloScrollGestureToken;
                            }
                            ApolloStartTwoGestureReveal(tbc,
                                @"two-gesture upward scroll",
                                scrollState.gestureToken);
                        }
                    } else {
                        scrollState.upwardRevealDistance = 0.0;
                    }
                } else if (!twoGestureMode &&
                           ApolloAccumulatePresentationScrollIntent(
                               scrollState, direction, fabs(deltaY))) {
                    BOOL hidden = direction ==
                        ApolloTabBarPresentationScrollDirectionAwayFromTop;
                    if (customPresentationMode) {
                        ApolloSetTabBarPresentationHidden(tbc, hidden, YES,
                            hidden ? @"scroll away from top" : @"scroll toward top");
                    } else if (!hidden) {
                        // UIKit owns ordinary Left/Right collapse. Keep the
                        // synthetic provider path only for the iOS 27 reveal
                        // animation that otherwise snaps to its endpoint.
                        ApolloSetNativeTabBarManuallyHidden(tbc, NO, YES,
                                                            @"scroll toward top");
                    } else if (state.revealAnimator) {
                        // A quick reversal while the synthetic reveal is still
                        // running should continue from its current frame;
                        // otherwise native .onScrollDown owns the collapse.
                        ApolloSetNativeTabBarManuallyHidden(tbc, YES, YES,
                                                            @"reversed during reveal");
                    }
                }
            }
        }
    }

    %orig(contentOffset);
}

%end

// On iOS 26, when the app launches with the toggle already ON, Apollo sets
// hidesBarsOnSwipe before the tab bar controller is fully wired up. Re-apply
// the minimize behavior on appearance from the stored requested state. We can't
// trust the nav controller's hidesBarsOnSwipe property because the iOS 26 path
// intentionally forwards NO to keep the nav bar visible.
%hook UITabBarController

%new
- (void)_apolloExpandCompactTabBar:(id)sender {
    ApolloTabBarRuntimeState *state = ApolloRuntimeState(self, NO);
    if (!state.presentationTargetHidden) {
        if (state.presentationAnimationActive && state.compactPill) {
            ApolloSetMinimizePresentation(self, NO, NO, @"tap during expansion settling");
        }
        return;
    }
    if (sClassicTabBarScrollBehavior) {
        ApolloSetTabBarPresentationHidden(self, NO, YES, @"compact pill tapped");
    } else {
        ApolloStartTwoGestureReveal(self, @"compact pill tapped", 0);
    }
}

- (void)setSelectedIndex:(NSUInteger)index {
    BOOL changed = self.selectedIndex != index;
    if (changed) {
        ApolloReleaseMinimizePresentation(self, @"selected tab changing");
    }
    %orig(index);
}

- (void)setSelectedViewController:(UIViewController *)controller {
    BOOL changed = self.selectedViewController != controller;
    if (changed) {
        ApolloReleaseMinimizePresentation(self, @"selected controller changing");
    }
    %orig(controller);
}

- (void)viewWillTransitionToSize:(CGSize)size withTransitionCoordinator:(id<UIViewControllerTransitionCoordinator>)coordinator {
    ApolloReleaseMinimizePresentation(self, @"container size changing");
    %orig(size, coordinator);
}

- (void)viewDidLayoutSubviews {
    %orig;
    ApolloScheduleMinimizePresentationRevalidation(self);
    ApolloRevalidateHiddenDownPresentation(self);
}

- (void)viewWillAppear:(BOOL)animated {
    %orig(animated);
    ApolloReapplyNativeMinimizeBehavior(self, @"viewWillAppear");
}

- (void)viewDidAppear:(BOOL)animated {
    %orig(animated);
    ApolloReapplyNativeMinimizeBehavior(self, @"viewDidAppear");
}

%end

%group ApolloMinimizePlatterGeometry
%hook ApolloNativeTabBarPlatter
// Floating-provider layout sets bounds/center directly (verified on iOS 26.5).
// While Minimize owns this one platter, retain UIKit's proposed expanded geometry
// but forward the current display-link geometry. No layout hook writes frames.
- (void)setBounds:(CGRect)bounds {
    %orig(ApolloCompactNativePlatterBounds((UIView *)self, bounds));
}
- (void)setCenter:(CGPoint)center {
    %orig(ApolloCompactNativePlatterCenter((UIView *)self, center));
}
%end
%end

%group ApolloMinimizeItemGeometry
%hook ApolloNativeTabBarButton
- (void)setAlpha:(CGFloat)alpha {
    %orig(ApolloCompactNativeItemAlpha((UIView *)self, alpha));
}
- (void)setBounds:(CGRect)bounds {
    %orig(ApolloCompactNativeItemBounds((UIView *)self, bounds));
}
- (void)setCenter:(CGPoint)center {
    %orig(ApolloCompactNativeItemCenter((UIView *)self, center));
}
- (void)setFrame:(CGRect)frame {
    %orig(ApolloCompactNativeItemFrame((UIView *)self, frame));
}
%end
%hook ApolloNativeTabBarLens
- (void)setBounds:(CGRect)bounds {
    %orig(ApolloCompactNativeItemBounds((UIView *)self, bounds));
}
- (void)setCenter:(CGPoint)center {
    %orig(ApolloCompactNativeItemCenter((UIView *)self, center));
}
- (void)setFrame:(CGRect)frame {
    %orig(ApolloCompactNativeItemFrame((UIView *)self, frame));
}
%end
%hook ApolloNativeTabBarMask
- (void)setBounds:(CGRect)bounds {
    %orig(ApolloCompactNativeItemBounds((UIView *)self, bounds));
}
- (void)setCenter:(CGPoint)center {
    %orig(ApolloCompactNativeItemCenter((UIView *)self, center));
}
- (void)setFrame:(CGRect)frame {
    %orig(ApolloCompactNativeItemFrame((UIView *)self, frame));
}
%end
%end

void ApolloInstallMinimizeItemGeometryHooks(Class buttonClass, Class lensClass, Class maskClass) {
    // Resolve from the live native hierarchy, then guard only associated
    // views while Minimize owns them. Other tab bars retain UIKit's geometry.
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        %init(ApolloMinimizeItemGeometry, ApolloNativeTabBarButton = buttonClass,
            ApolloNativeTabBarLens = lensClass, ApolloNativeTabBarMask = maskClass);
    });
}

// A status/navigation-bar tap is a reveal request even when Apollo's proxy
// returns NO and scrolls its real table itself. Do not depend on reverse pans
// or on a particular content offset reaching the tab-bar scroll observer.
static void ApolloRevealBarsForScrollToTop(UIViewController *owner) {
    UINavigationController *nav = [owner isKindOfClass:UINavigationController.class]
        ? (UINavigationController *)owner : owner.navigationController;
    if (!nav.viewIfLoaded.window ||
        (owner != nav && nav.topViewController != owner)) return;
    UITabBarController *tbc = ApolloLocateTabBarController(nav);
    if (!ApolloSupportsNativeTabBarScrollBehavior()) {
        if (nav.hidesBarsOnSwipe) [nav setNavigationBarHidden:NO animated:YES];
        return;
    }
    if (!ApolloTabBarControllerWantsNativeMinimize(tbc)) return;
    ApolloTabBarRuntimeState *state = ApolloRuntimeState(tbc, YES);
    state.scrollToTopOwner = nav.topViewController;
    state.scrollToTopHeld = YES;
    // Start both existing presentation animations in the same run-loop turn.
    // Repeated taps reuse their targets instead of restarting the animations.
    ApolloTopBarSetScrollHidden(tbc, NO, YES, @"scroll to top");
    if (!sClassicTabBarScrollBehavior) {
        ApolloStartTwoGestureReveal(tbc, @"scroll to top", 0);
    } else if (ApolloTabBarCustomPresentationEnabled()) {
        ApolloSetTabBarPresentationHidden(tbc, NO, YES, @"scroll to top");
    } else {
        ApolloStartAnimatedTabBarReveal(tbc, @"scroll to top");
    }
    ApolloHoldCompletedTwoGestureReveal(tbc);
}

// iOS <26: once a hide-on-swipe cycle has run, UIKit reports the navigation controller's view as using
// the minimum safe areas (54.67pt on Dynamic Island iPhones, the legacy status bar height) and keeps doing
// so after the bar comes back. Every bar-position and page-inset path then reads that instead of the 61pt
// safe area, so the revealed bar and every page under it sat ~6pt high until relaunch. Report the normal
// safe areas again while the bar is visible; UIKit keeps its own answer while the bar is hidden.
%hook UILayoutContainerView

- (BOOL)_usesMinimumSafeAreas {
    BOOL uses = %orig;
    if (!uses || ApolloSupportsNativeTabBarScrollBehavior()) return uses;
    UIResponder *owner = ((UIView *)self).nextResponder;
    if (![owner isKindOfClass:[UINavigationController class]]) return uses;
    UINavigationController *nav = (UINavigationController *)owner;
    return (nav.hidesBarsOnSwipe && !nav.isNavigationBarHidden) ? NO : uses;
}

%end

// iOS 27 (private): the bar reports here as it minimizes or restores the Duo
// header, inside UIKit's own animation. A page's header accessory follows.
%group ApolloDuoHeaderMinimizationHooks
%hook UINavigationController
- (void)_navigationBarDidUpdateMinimizationTopSafeAreaOffset:(id)bar {
    %orig(bar);
    if (ApolloDuoUsesAdaptiveBars()) ApolloTopBarSyncHeaderAccessory(self, YES);
}
%end
%end

%ctor {
    %init;
    Class platterClass = NSClassFromString(@"UIKit._UITabBarPlatterView");
    if (platterClass) {
        %init(ApolloMinimizePlatterGeometry, ApolloNativeTabBarPlatter = platterClass);
    }
    if (ApolloDeviceIsDuo()) {
        // Without it, a page's header accessory stays put on the Duo.
        BOOL minimization = class_getInstanceMethod(UINavigationController.class,
            @selector(_navigationBarDidUpdateMinimizationTopSafeAreaOffset:)) != NULL;
        if (minimization) %init(ApolloDuoHeaderMinimizationHooks);
        ApolloLog(@"[AutoHideTopBar] Duo header minimization hook %@",
                  minimization ? @"installed" : @"unavailable; header accessories stay in place");
    }
    sApolloNativeHideBarsOnScrollPreferenceEnabled =
        ApolloNativeHideBarsOnScrollPreferenceEnabled();
    NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
    [center addObserverForName:ApolloTabBarScrollBehaviorChangedNotification
                        object:nil
                         queue:[NSOperationQueue mainQueue]
                    usingBlock:^(__unused NSNotification *notification) {
        sApolloNativeHideBarsOnScrollPreferenceEnabled =
            ApolloNativeHideBarsOnScrollPreferenceEnabled();
        ApolloForEachVisibleTabBarController(^(UITabBarController *tbc) {
            ApolloReapplyNativeMinimizeBehavior(tbc, @"scrollBehaviorChanged");
            ApolloRefreshDuoHeaderPolicies(tbc);
            ApolloTopBarSetScrollHidden(tbc, NO, NO, @"scroll behavior changed");
        });
    }];

    // iOS 27 can restore stale tab-bar policy while foregrounding. Reconcile
    // once, on the next main-queue turn after activation. Repeating this at
    // will-enter, did-become, and next-turn made the glass transition restart;
    // putting the live-property comparison in the general apply path was worse
    // because scroll callbacks then fought UIKit every frame.
    //
    // Keyed off a real background->foreground transition: bare didBecomeActive
    // (Notification/Control Center dismissal) cannot restore stale policy, and
    // reconciling there churned behavior state mid-interaction.
    static BOOL sPendingForegroundReconcile = NO;
    [center addObserverForName:UIApplicationWillEnterForegroundNotification
                        object:nil
                         queue:[NSOperationQueue mainQueue]
                    usingBlock:^(__unused NSNotification *notification) {
        sPendingForegroundReconcile = YES;
        // Heal the process-wide fast-path cache from the source of truth. A
        // controller-local setter call during suspension/restore must not make
        // classic reveal remain dormant until the next process launch.
        sApolloNativeHideBarsOnScrollPreferenceEnabled =
            ApolloNativeHideBarsOnScrollPreferenceEnabled();
        ApolloForEachVisibleTabBarController(^(UITabBarController *tbc) {
            ApolloFinishAnimatedTabBarReveal(tbc);
            ApolloClearTwoGestureRevealState(tbc);
        });
    }];
    [center addObserverForName:UIApplicationDidBecomeActiveNotification
                        object:nil
                         queue:[NSOperationQueue mainQueue]
                    usingBlock:^(__unused NSNotification *notification) {
        if (!sPendingForegroundReconcile) return;
        sPendingForegroundReconcile = NO;
        dispatch_async(dispatch_get_main_queue(), ^{
            ApolloForEachVisibleTabBarController(^(UITabBarController *tbc) {
                ApolloReconcileNativeMinimizeBehaviorAfterActivation(
                    tbc, @"didBecomeActive.nextTurn");
            });
        });
    }];
}
