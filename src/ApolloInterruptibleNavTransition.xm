// ApolloInterruptibleNavTransition — run Apollo's push/pop animation through an interruptible
// UIViewPropertyAnimator on Liquid Glass, so UIKit drives the navigation bar the way it does
// for its own transitions.
//
// THE SYMPTOM
// On iOS 26, starting a swipe-back on a feed snaps the navigation bar to the previous screen
// the instant the edge pan is recognised: the title flips (Home -> Subreddits), the search
// palette collapses and the bar loses its height, all before the finger has moved more than a
// few points and while the feed is still fully on screen. Letting go (cancel) snaps it all
// back, with a one-frame layout jump under the bar. The right-hand pills never change, so the
// bar is visibly not cross-fading — it is being re-displayed.
//
// THE CAUSE (traced against decompiled UIKitCore 23B85 + a live sim trace)
// Apollo's ApolloNavigationAnimator is a plain UIViewControllerAnimatedTransitioning: it
// implements transitionDuration:/animateTransition: only, driving UIView block animations.
// For such a NON-interruptible animator, UINavigationController falls back to
// "tracked animations" for the bar: _UINavigationBarTransitionAssistant starts a
// UIViewPropertyAnimator tracking scope, runs the bar's item change inside it, and later
// scrubs the tracked animator with the gesture percent. That scope captures nothing from the
// iOS 26 bar (assistant animationCount stays 0; the item change lands as a plain layout), so
// the bar swaps immediately and the scrubbing has nothing to move.
//
// UIKit's own navigation transition is INTERRUPTIBLE (interruptibleAnimatorForTransition:),
// and on that path the bar's transition animations are added alongside the interruptible
// animator and scrubbed through its fractionComplete by the percent-driven interaction — the
// title cross-fades with the finger, the palette height animates, and a cancel reverses the
// whole thing smoothly. This module puts Apollo's transition on that path.
//
// WHAT IT DOES
// Registers interruptibleAnimatorForTransition: on Apollo's animator class, Liquid Glass only
// (the method is added by %init of a gated group, so pre-26 builds keep Apollo's class
// untouched). animateTransition: then just starts that animator. The animator reproduces
// Apollo's own geometry, recovered from the binary and confirmed with a live capture
// (sub_100683738 pop / sub_100682b04 push / sub_1006845bc shadow):
//   pop:  incoming view starts at x = -width/3 and slides to 0 under a black 15% dim that
//         fades out; outgoing view slides to x = width with a shadow view (black, alpha 0.25
//         light / 0.05 dark, offset (-5,0), radius 4, opacity 0.3) that fades out with it.
//   push: mirror image — incoming view slides in from x = width with the shadow, outgoing
//         view slides to x = -width/3 under the dim fading in.
//   0.225s linear when interactive, 0.5s spring (damping 1.0, initial velocity 4.0) otherwise.
// Apollo's search-mode special cases (hiding the bar while a search is presented) are not
// reproduced: on Liquid Glass the native search bar module keeps the bar in place anyway.
//
// ONE ANIMATOR PER TRANSITION, FOUND BY ITS CONTEXT
// ApolloNavigationController keeps a single ApolloNavigationAnimator and reuses it for every
// push and pop (it only flips isPresenting), so "the animator cached on that object" cannot
// tell transitions apart. UIKit asks interruptibleAnimatorForTransition: several times per
// transition (the bar's alongside animations, the percent-driven scrub, and our own
// animateTransition:) and every ask for one context must get the same UIViewPropertyAnimator,
// while a different context must always get a fresh one. Transitions also overlap on the
// stack: completeTransition: runs the navigation controller's completion synchronously, and a
// push or pop issued from there (didShowViewController: and friends) is built and started
// before the finishing transition's completion block even returns, with UIKit's own
// animationEnded: arriving last of all. So the cache is keyed on the context: the latest
// animator is kept on Apollo's animator object, each animator remembers (weakly) the context
// it was built for, and a lookup only hits when that context is the one asking. Nothing is
// ever cleared. A finished animator simply sits there until the next transition replaces it,
// and because the context reference is weak, a context that has been freed reads as nil, so a
// new context recycled at the same address can never be handed a finished animator.
//
// FIVE THINGS THE INTERRUPTIBLE PATH CHANGES, HANDLED HERE
// - UIKit only disables user interaction on the transitioning views for NON-interruptible
//   animators. Left interactive, the finger that started the edge pan still delivers its
//   delayed touch to the post cell under it, which lit up the cell's highlight for two
//   frames at the start of every swipe. Only the outgoing view is made non-interactive
//   and restored on completion. The incoming page must accept a new scroll immediately:
//   a touch that begins while it is disabled is lost for the whole drag, even if the final
//   few frames of the transition finish and restore interaction a moment later.
// - The bar now genuinely cross-fades, so the incoming title control exists at partial alpha
//   for the whole drag. ApolloLiquidGlass installs its title capsule on any title control
//   that appears, which put a translucent capsule at the incoming title's (differently
//   centred) position — the "faded bubble in an odd spot" on a cancelled swipe. The capsule
//   code consults ApolloNavTransitionInFlight() and skips new installs/recentres while an
//   INTERACTIVE transition runs; the completion below asks it to refresh the settled bar,
//   where the winning title's capsule fades in. Timed push/pop is left exactly as before.
// - UIPercentDrivenInteractiveTransition uses completionCurve to settle a legacy animator,
//   but an interruptible animator uses timingCurve instead. With no timingCurve it resumes
//   our linear drag animation, losing Apollo's quick release even at the same duration.
//   Bridge the native driver's completionCurve when it is handed to UIKit, using the same
//   UICubicTimingParameters conversion as UIKit's legacy path. UIKit still owns remaining
//   distance, completionSpeed, reversal and completion; dragging stays linear.
// - UIKit parks a starting transition's alongside animations (the tab bar coming back from a
//   hidesBottomBarWhenPushed screen, for one) until the next UIView animation block opens,
//   expecting that block to be the interruptible animator's own. Building the animator puts
//   the incoming page back in the window, and on iOS 27 the trait update that triggers runs
//   one of UIKit's spring blocks first. That block took the alongside animations, inside the
//   paused tracking scope UIKit opens around every interactive transition, so they landed in
//   a separate tracking animator that nothing resumes on the interruptible path. After a
//   swipe back from Edit Profile the tab bar's glass stayed frozen at its first, invisible
//   frame while the icons were already back (#1429). The parked batch is held aside while
//   an interactive transition's animator is built and put back before UIKit starts it, so
//   it rides this animator: it follows the finger, reverses on cancel and finishes with the
//   swipe. Timed transitions open no tracking scope and are left as they were.
// - The same scope catches what the incoming page's own layout animates. Putting the page
//   back in the window lays it out, and the animations that pass starts are left paused,
//   with nothing to resume them. On an ordinary swipe back that caught only the page's
//   scroll edge effect fades. After an iPhone Duo fold, unfold or inner-screen rotation had
//   moved the feed to a new width under an open thread, the pass moved and resized all its
//   rows, and the feed stopped updating on screen until a tab switch took it out of the
//   window (#1784). An interactive transition inserts and lays out the incoming page without
//   animation before the rest of the build.

#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import "ApolloCommon.h"
#import "ipad/ApolloPaneLayout.h"
#import "ApolloSearchNativeBar.h"
#import "ApolloSwiftRuntime.h"
#import "ApolloClasses.h"

// Apollo's animator object -> the most recently built UIViewPropertyAnimator.
static const void *kApolloNavAnimatorKey = &kApolloNavAnimatorKey;
// UIViewPropertyAnimator -> ApolloNavContextRef naming the transition context it was built for.
static const void *kApolloNavAnimatorContextKey = &kApolloNavAnimatorContextKey;
static NSUInteger sApolloNavTransitionsInFlight;

// Weak on purpose: the context must not outlive UIKit's own interest in it (a popped controller
// deallocates with its transition, not at the next one), and a freed context reads as nil here
// rather than aliasing whatever gets allocated at its address next.
@interface ApolloNavContextRef : NSObject
@property (nonatomic, weak) id<UIViewControllerContextTransitioning> context;
@end
@implementation ApolloNavContextRef
@end

static UIViewPropertyAnimator *ApolloNavAnimatorForContext(id animatorObject,
                                                            id<UIViewControllerContextTransitioning> ctx) {
    UIViewPropertyAnimator *animator = objc_getAssociatedObject(animatorObject, kApolloNavAnimatorKey);
    if (!animator || !ctx) return nil;
    ApolloNavContextRef *ref = objc_getAssociatedObject(animator, kApolloNavAnimatorContextKey);
    id<UIViewControllerContextTransitioning> owner = ref.context;
    return (owner && owner == ctx) ? animator : nil;
}

BOOL ApolloNavTransitionInFlight(void) {
    return sApolloNavTransitionsInFlight > 0;
}

BOOL ApolloFinishNavigationPopForPostsTap(UINavigationController *navigationController) {
    id<UIViewControllerTransitionCoordinator> transition = navigationController.transitionCoordinator;
    if (!IsLiquidGlass() || !transition || transition.isInteractive) return NO;
    id owner = ApolloObjectIvar(navigationController, "animator");
    if (ApolloReadBoolIvar(owner, "isPresenting", YES)) return NO;
    UIViewPropertyAnimator *animator = objc_getAssociatedObject(owner, kApolloNavAnimatorKey);
    if (![animator isKindOfClass:UIViewPropertyAnimator.class] ||
        animator.state != UIViewAnimatingStateActive || animator.reversed) return NO;
    // Run the normal completion, including UIKit's stack/interaction cleanup.
    // The next re-selection runs on the next turn, after that cleanup returns.
    [animator stopAnimation:NO];
    [animator finishAnimationAtPosition:UIViewAnimatingPositionEnd];
    ApolloLog(@"[PostsTab] Finished back animation for repeat tap");
    return YES;
}

static const CGFloat kApolloNavParallaxDivisor = 3.0;
static const NSTimeInterval kApolloNavInteractiveDuration = 0.225;
static const NSTimeInterval kApolloNavNonInteractiveDuration = 0.5;
static const CGFloat kApolloNavDimAlpha = 0.15;

static UIView *ApolloNavMakeShadowView(CGRect frame, UITraitCollection *traits) {
    UIView *shadow = [[UIView alloc] initWithFrame:frame];
    shadow.backgroundColor = UIColor.clearColor;
    shadow.clipsToBounds = NO;
    BOOL dark = traits.userInterfaceStyle == UIUserInterfaceStyleDark;
    CALayer *layer = shadow.layer;
    layer.shadowColor = [UIColor colorWithWhite:0.0 alpha:dark ? 0.05 : 0.25].CGColor;
    layer.shadowOffset = CGSizeMake(-5.0, 0.0);
    layer.shadowRadius = 4.0;
    layer.shadowOpacity = 0.3f;
    layer.shadowPath = [UIBezierPath bezierPathWithRect:shadow.bounds].CGPath;
    layer.shouldRasterize = YES;
    layer.rasterizationScale = MAX(1.0, traits.displayScale);
    return shadow;
}

// The glass search field draws its pill through an intermediate layer UIKit wraps around
// the field's own layer (a _UIMultiLayer between the field and its container). When an
// interactive transition run through this animator is cancelled, UIKit leaves the outgoing
// item's field UNWRAPPED: the view hierarchy, the material bookkeeping
// (_resolvedBackgroundMaterial, _wantsDynamicBackgroundMaterial) and the background-
// suppression count all read as before, but the pill is gone. Apollo's own animator keeps
// it, so this is the interruptible path's to repair — measured on iOS 26.5 and 27.0, on the
// comments screen and Home. The wrapper is still present right after completeTransition:
// and gone by the next main-queue turn. Re-running the field's dynamic-material application
// puts it back; a layout pass, a backdrop-style re-evaluation or toggling the flag without
// the update does not.
// iOS 27.2 draws the pill without the wrapper and loses it the same way on a cancel, whether
// or not the bar was scrolled away; there a field that resolves its background to glass is
// the only sign it has a pill to lose.
@interface UITextField (ApolloNavSearchFieldMaterial)
- (BOOL)_wantsDynamicBackgroundMaterial;
- (void)_setWantsDynamicBackgroundMaterial:(BOOL)wants;
- (void)_updateBackgroundMaterial;
- (BOOL)_isResolvedBackgroundGlass;
@end

static UITextField *ApolloNavSearchFieldForItem(UINavigationItem *item) {
    return item.searchController.searchBar.searchTextField;
}

static BOOL ApolloNavSearchFieldHasMaterialLayer(UITextField *field) {
    CALayer *superlayer = field.layer.superlayer;
    return field.superview != nil && superlayer != nil && superlayer != field.superview.layer;
}

static BOOL ApolloNavSearchFieldDrawsGlass(UITextField *field) {
    if (ApolloNavSearchFieldHasMaterialLayer(field)) return YES;
    return [field respondsToSelector:@selector(_isResolvedBackgroundGlass)] && [field _isResolvedBackgroundGlass];
}

static void ApolloNavRestoreSearchFieldMaterial(UITextField *field, const char *when) {
    if (!field || !field.window || ApolloNavSearchFieldHasMaterialLayer(field)) return;
    if (![field respondsToSelector:@selector(_wantsDynamicBackgroundMaterial)] ||
        ![field respondsToSelector:@selector(_setWantsDynamicBackgroundMaterial:)] ||
        ![field respondsToSelector:@selector(_updateBackgroundMaterial)] ||
        ![field _wantsDynamicBackgroundMaterial]) {
        return;
    }
    [field _setWantsDynamicBackgroundMaterial:NO];
    [field _updateBackgroundMaterial];
    [field _setWantsDynamicBackgroundMaterial:YES];
    [field _updateBackgroundMaterial];
    ApolloLog(@"[InterruptibleNav] re-applied the search field's glass after a cancelled transition %s (wrapper=%d)",
              when, (int)ApolloNavSearchFieldHasMaterialLayer(field));
}

// Where +[UIView _setAlongsideAnimations:toRunByEndOfBlock:animated:] parks a starting
// transition's alongside animations until the next animation block opens (private UIKit API,
// checked before use).
@interface UIView (ApolloNavAlongsideAnimations)
+ (id)_alongsideAnimations;
+ (void)_setAlongsideAnimations:(id)animations;
@end

// Takes the parked alongside animations out of UIKit's slot, so no animation block opened
// while the animator is built can claim them. Nil when nothing is parked.
static id ApolloNavHoldAlongsideAnimations(void) {
    if (![UIView respondsToSelector:@selector(_alongsideAnimations)] ||
        ![UIView respondsToSelector:@selector(_setAlongsideAnimations:)]) {
        static BOOL sLoggedMissingSlot;
        if (!sLoggedMissingSlot) {
            sLoggedMissingSlot = YES;
            ApolloLog(@"[InterruptibleNav] UIKit has no alongside-animations slot; alongside animations are NOT held (tab bar return after a swipe back may stick)");
        }
        return nil;
    }
    id parked = [UIView _alongsideAnimations];
    if (parked) [UIView _setAlongsideAnimations:nil];
    return parked;
}

static UIViewPropertyAnimator *ApolloNavBuildAnimator(id animatorObject,
                                                       id<UIViewControllerContextTransitioning> ctx) {
    BOOL interactive = ctx.isInteractive;
    // Loading the views and setting frames can synchronously lay out the bar.
    // Cover setup too, so transient title controls cannot install capsules.
    if (interactive) sApolloNavTransitionsInFlight++;
    UIView *container = ctx.containerView;
    UIViewController *fromVC = [ctx viewControllerForKey:UITransitionContextFromViewControllerKey];
    UIViewController *toVC = [ctx viewControllerForKey:UITransitionContextToViewControllerKey];
    UIView *fromView = [ctx viewForKey:UITransitionContextFromViewKey] ?: fromVC.view;
    UIView *toView = [ctx viewForKey:UITransitionContextToViewKey] ?: toVC.view;
    BOOL push = ApolloReadBoolIvar(animatorObject, "isPresenting", YES);
    UINavigationItem *fromItem = fromVC.navigationItem;
    UISearchController *fromSearch = fromItem.searchController;
    UINavigationController *navigationController = fromVC.navigationController;
    // Noted before the transition can touch it: whether the outgoing item's search field
    // draws its glass pill, so a cancelled transition can be checked against it.
    UITextField *fromField = interactive ? ApolloNavSearchFieldForItem(fromItem) : nil;
    BOOL fromFieldHadMaterial = fromField && ApolloNavSearchFieldDrawsGlass(fromField);
    BOOL hadRevealedSearch = ApolloNativeFeedSearchEnabled() && interactive && !push && fromSearch && !fromSearch.active &&
        fromItem.hidesSearchBarWhenScrolling && CGRectGetHeight(fromSearch.searchBar.bounds) > 1.0;
    __block BOOL holdsRevealedInset = NO;
    if (hadRevealedSearch) {
        [fromVC.transitionCoordinator notifyWhenInteractionChangesUsingBlock:^(id<UIViewControllerTransitionCoordinatorContext> context) {
            if (!context.isCancelled || fromItem.searchController != fromSearch || fromSearch.active) return;
            // A cancelled pop must keep the outgoing page's existing safe-area band.
            // Otherwise UIKit briefly removes it and reparks the entire feed upward.
            holdsRevealedInset = YES;
            fromItem.hidesSearchBarWhenScrolling = NO;
        }];
    }
    BOOL paneTransition = ApolloPaneSplitControllerFor(fromVC) || ApolloPaneSplitControllerFor(toVC);
    BOOL reduceMotion = paneTransition && UIAccessibilityIsReduceMotionEnabled();
    CGFloat fromAlpha = fromView.alpha, toAlpha = toView.alpha;
    CGFloat direction = paneTransition && container.effectiveUserInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionRightToLeft ? -1.0 : 1.0;
    CGFloat width = CGRectGetWidth(container.bounds) * direction;
    CGFloat parallax = width / kApolloNavParallaxDivisor;

    CGRect fromRest = (CGRect){CGPointZero, fromView.bounds.size};
    CGRect toRest = (CGRect){CGPointZero, toView.bounds.size};
    UIView *shadow = nil;
    UIView *dim = [[UIView alloc] initWithFrame:container.bounds];
    dim.backgroundColor = [UIColor colorWithWhite:0.0 alpha:kApolloNavDimAlpha];
    dim.accessibilityIdentifier = @"ApolloNavTransitionDim";

    // Inserting the incoming page lays it out. An interactive transition does that first,
    // without animation, so nothing it animates lands in the paused tracking scope (see the
    // header).
    void (^insertIncoming)(void) = ^{
        if (push) [container addSubview:toView];
        else [container insertSubview:toView belowSubview:fromView];
        toView.frame = push ? CGRectOffset(toRest, width, 0.0) : CGRectOffset(toRest, -parallax, 0.0);
        if (interactive) [toView layoutIfNeeded];
    };
    if (interactive) [UIView performWithoutAnimation:insertIncoming];
    else insertIncoming();

    if (push) {
        fromView.frame = fromRest;
        shadow = ApolloNavMakeShadowView(toView.frame, container.traitCollection);
        shadow.accessibilityIdentifier = @"ApolloNavTransitionShadow";
        [container insertSubview:shadow belowSubview:toView];
        dim.alpha = 0.0;
        [container insertSubview:dim belowSubview:shadow];
    } else {
        fromView.frame = fromRest;
        shadow = ApolloNavMakeShadowView(fromRest, container.traitCollection);
        shadow.accessibilityIdentifier = @"ApolloNavTransitionShadow";
        [container insertSubview:shadow belowSubview:fromView];
        dim.alpha = 1.0;
        [container insertSubview:dim belowSubview:shadow];
    }

    if (reduceMotion) {
        fromView.frame = fromRest;
        toView.frame = toRest;
        toView.alpha = push ? 0.0 : toAlpha;
        shadow.hidden = YES;
        dim.hidden = YES;
    }

    // Suppress the original swipe's delayed cell highlight on the outgoing page only.
    // The incoming page owns new touches: disabling it until animation completion drops
    // an immediate follow-up scroll for its entire drag, making the list feel frozen.
    BOOL fromWasInteractive = fromView.userInteractionEnabled;
    fromView.userInteractionEnabled = NO;
    UINavigationBar *navigationBar = toVC.navigationController.navigationBar
        ?: fromVC.navigationController.navigationBar;

    ApolloLog(@"[InterruptibleNav] built %s animator for ctx %p (interactive=%d, %@ -> %@)",
              push ? "push" : "pop", (__bridge void *)ctx, interactive,
              NSStringFromClass(fromVC.class), NSStringFromClass(toVC.class));
    // Only an interactive transition holds the title capsules back: a finger-driven cross-fade
    // can sit at partial alpha indefinitely and then reverse, which is where a capsule on the
    // incoming title reads as a stray bubble. A timed push/pop cross-fades capsule and title
    // together in half a second, exactly as it always did.
    NSTimeInterval duration = reduceMotion ? 0.16 : (interactive ? kApolloNavInteractiveDuration : kApolloNavNonInteractiveDuration);
    UIViewPropertyAnimator *animator;
    if (interactive || reduceMotion) {
        animator = [[UIViewPropertyAnimator alloc] initWithDuration:duration
                                                              curve:UIViewAnimationCurveLinear
                                                         animations:nil];
    } else {
        // Same velocity on both axes, as Apollo's own scalar initialSpringVelocity: 4.0 gives.
        // An unequal vector (it used to be (4.0, 0.0)) makes UIKit split every position change
        // in this animator into separate X and Y springs (-[UIViewPropertyAnimator
        // _generatePointValueSpringAnimationsForKeyPath:] is YES only when dx != dy, iOS 26.2 and
        // 27.1). That path then asks the pending animation for its spring stiffness, assuming it
        // is a CASpringAnimation. When the navigation bar's crossfade animates its background
        // inside this animator with its own non-spring animation, the message goes to a plain
        // CABasicAnimation and UIKit aborts with an unrecognized selector (#1642, Settings ->
        // General under LiveContainer on the iPhone Duo). UIKit's own transitions never take
        // that path, and with equal components neither does this one.
        UISpringTimingParameters *spring =
            [[UISpringTimingParameters alloc] initWithDampingRatio:1.0 initialVelocity:CGVectorMake(4.0, 4.0)];
        animator = [[UIViewPropertyAnimator alloc] initWithDuration:duration timingParameters:spring];
    }

    [animator addAnimations:^{
        if (reduceMotion) {
            if (push) toView.alpha = toAlpha;
            else fromView.alpha = 0.0;
        } else if (push) {
            toView.frame = toRest;
            shadow.frame = toRest;
            fromView.frame = CGRectOffset(fromRest, -parallax, 0.0);
            dim.alpha = 1.0;
        } else {
            fromView.frame = CGRectOffset(fromRest, width, 0.0);
            shadow.frame = CGRectOffset(fromRest, width, 0.0);
            shadow.alpha = 0.0;
            toView.frame = toRest;
            dim.alpha = 0.0;
        }
    }];
    [animator addCompletion:^(UIViewAnimatingPosition position) {
        [shadow removeFromSuperview];
        [dim removeFromSuperview];
        BOOL cancelled = ctx.transitionWasCancelled;
        if (cancelled) {
            // Reversal already put the views back; make the rest frames exact.
            fromView.frame = fromRest;
        }
        fromView.alpha = fromAlpha;
        toView.alpha = toAlpha;
        fromView.userInteractionEnabled = fromWasInteractive;
        ApolloLog(@"[InterruptibleNav] %s animator for ctx %p finished (cancelled=%d)",
                  push ? "push" : "pop", (__bridge void *)ctx, cancelled);
        // No cache bookkeeping here: this may synchronously start the next transition (a push or
        // pop issued from didShowViewController:), whose animator must survive untouched. The
        // per-context lookup in interruptibleAnimatorForTransition: keeps the two apart.
        void (^complete)(void) = ^{
            [ctx completeTransition:!cancelled];
            // Keep the guard through UIKit's synchronous item-stack restoration.
            if (interactive && sApolloNavTransitionsInFlight > 0) sApolloNavTransitionsInFlight--;
            if (holdsRevealedInset) {
                holdsRevealedInset = NO;
                // UIKit defers its final content-overlay layout until after
                // completeTransition:. Flush it while the existing band is held;
                // releasing the policy first lets that pass briefly remove it.
                if (!ApolloNavTransitionInFlight() &&
                    navigationController.topViewController == fromVC &&
                    navigationController.visibleViewController == fromVC) {
                    [navigationController.view setNeedsLayout];
                    [navigationController.view layoutIfNeeded];
                }
                fromItem.hidesSearchBarWhenScrolling = YES;
            }
            if (cancelled && interactive) ApolloNavigationTitleGlassRefreshNavigationBar(navigationBar);
            if (cancelled && interactive && fromFieldHadMaterial) {
                // Only a field that drew its pill before the transition is checked. The
                // wrapper goes missing between completeTransition: and the next main-queue
                // turn (10 ms later on both 26.5 and 27.0); a second look a quarter second
                // on is the backstop for a slower pass. Both are no-ops once it is back.
                dispatch_async(dispatch_get_main_queue(), ^{
                    ApolloNavRestoreSearchFieldMaterial(fromField, "on the next turn");
                });
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                    ApolloNavRestoreSearchFieldMaterial(fromField, "250 ms on");
                });
            }
        };
        // The reversed animator has already returned the page to its rest frame.
        // Item, inset and title restoration must not start a second animation.
        if (cancelled) [UIView performWithoutAnimation:complete];
        else complete();
        // The bar has settled on whichever item won; give the title capsules that were held
        // back during the cross-fade their chance now (they fade in rather than pop).
        if (interactive && !cancelled) ApolloNavigationTitleGlassRefreshNavigationBar(navigationBar);
    }];
    // The animator's blocks hold ctx, the views and the dim/shadow until it finishes;
    // UIViewPropertyAnimator drops them then, so nothing here outlives the transition.
    return animator;
}

%group ApolloInterruptibleNav

%hook _TtC6Apollo26ApolloNavigationController

- (id<UIViewControllerInteractiveTransitioning>)navigationController:(UINavigationController *)navigationController
                       interactionControllerForAnimationController:(id<UIViewControllerAnimatedTransitioning>)animationController {
    id<UIViewControllerInteractiveTransitioning> interactionController = %orig;
    // Scope the bridge to the Apollo animator replaced below. Preserve a timing provider
    // supplied by the app, and leave non-percent-driven interaction controllers alone.
    Class animatorClass = ApolloClassApolloNavigationAnimator;
    if ([(id)animationController isKindOfClass:animatorClass] &&
        [(id)interactionController isKindOfClass:UIPercentDrivenInteractiveTransition.class]) {
        UIPercentDrivenInteractiveTransition *driver = (id)interactionController;
        if (!driver.timingCurve) {
            // Read the native value rather than hardcoding an easing curve: UIKit's
            // default includes system timing behavior beyond the public curve enum.
            driver.timingCurve = [[UICubicTimingParameters alloc] initWithAnimationCurve:driver.completionCurve];
            ApolloLog(@"[InterruptibleNav] preserving native gesture completion curve (%ld)",
                      (long)driver.completionCurve);
        }
    }
    return interactionController;
}

%end

%hook _TtC6Apollo24ApolloNavigationAnimator

%new
- (id<UIViewImplicitlyAnimating>)interruptibleAnimatorForTransition:(id<UIViewControllerContextTransitioning>)ctx {
    if (!ctx) return nil;
    UIViewPropertyAnimator *animator = ApolloNavAnimatorForContext(self, ctx);
    if (animator) return animator;
    // Starting an interactive transition, UIKit pauses the animator as soon as this returns,
    // and that first animation block takes whatever alongside animations are parked. Keep them
    // away from the blocks the build itself opens; only interactive transitions run inside a
    // paused tracking scope.
    id alongside = ctx.isInteractive ? ApolloNavHoldAlongsideAnimations() : nil;
    animator = ApolloNavBuildAnimator(self, ctx);
    if (alongside) {
        [UIView _setAlongsideAnimations:alongside];
        ApolloLog(@"[InterruptibleNav] held the alongside animations for ctx %p until its animator starts",
                  (__bridge void *)ctx);
    }
    ApolloNavContextRef *ref = [ApolloNavContextRef new];
    ref.context = ctx;
    objc_setAssociatedObject(animator, kApolloNavAnimatorContextKey, ref, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(self, kApolloNavAnimatorKey, animator, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return animator;
}

- (void)animateTransition:(id<UIViewControllerContextTransitioning>)ctx {
    UIViewPropertyAnimator *animator = (UIViewPropertyAnimator *)
        [(id<UIViewControllerAnimatedTransitioning>)self interruptibleAnimatorForTransition:ctx];
    if (!animator) {
        %orig;
        return;
    }
    [animator startAnimation];
}

// No animationEnded: on purpose. UIKit sends it from completeTransition: after the navigation
// controller's completion handler has run, so by then the next transition may already own the
// cache slot, and with one shared animator object there is no way to tell which transition the
// call is about. The per-context lookup above makes it unnecessary.

%end

%end

%ctor {
    if (!IsLiquidGlass() && !ApolloPaneLayoutEnabled()) return;
    Class animatorClass = ApolloClassApolloNavigationAnimator;
    if (!animatorClass || !class_getInstanceVariable(animatorClass, "isPresenting")) {
        ApolloLog(@"[InterruptibleNav] ApolloNavigationAnimator not found or changed shape; inactive");
        return;
    }
    %init(ApolloInterruptibleNav);
    ApolloLog(@"[InterruptibleNav] hook installed (push/pop run through an interruptible animator)");
}
