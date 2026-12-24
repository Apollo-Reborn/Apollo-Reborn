// Holiday Snow (Theme Manager > Reborn Themes > Holiday): light snowfall over
// the whole app, as much of it as the page's slider asks for, and a
// cap of snow on the tab bar (on the Duo, on the side rail's tabs), drawn by
// ApolloSnow. Each has its own toggle, both default OFF.
//
// The snowfall is one touch-through view per app window, raised with a large
// zPosition so presented screens (added later as window subviews) stay under
// it without re-ordering subviews. It pauses while fullscreen media, Gallery
// View or a screen another process draws (pickers, share sheet, Mail, Safari)
// is up, in Low Power Mode and, inside ApolloSnow, with Reduce Motion on.

#import <UIKit/UIKit.h>
#import <PhotosUI/PhotosUI.h>
#import <SafariServices/SafariServices.h>
#import <objc/runtime.h>
#import "ApolloCommon.h"
#import "ApolloGalleryImageViewer.h"
#import "ApolloGalleryViewController.h"
#import "ApolloHolidaySnow.h"
#import "ApolloSnow.h"
#import "ApolloState.h"
#import "ApolloSwiftRuntime.h"
#import "UserDefaultConstants.h"

NSString *const ApolloHolidaySnowChangedNotification = @"ApolloHolidaySnowChangedNotification";

// Sparser than the What's New sheet: it sits over content people are reading.
// This is the density at the amount Snowfall shipped with, the slider's middle.
static const CGFloat kApolloHolidaySnowDensity = 0.1;
// The slider's top, as a multiple of the middle.
static const CGFloat kApolloHolidaySnowHeaviest = 4.0;
static const uint32_t kApolloHolidaySnowCapSeed = 1225;

static char kApolloHolidaySnowfallKey;
static char kApolloHolidaySnowCapKey;
// On a Liquid Glass tab bar platter: its cap. On the bar: the platters capped.
static char kApolloHolidaySnowPlatterCapKey;
static char kApolloHolidaySnowBarPlattersKey;
// On the bar: the cap that slides between platters while one morphs into the
// other. On a platter: when UIKit last showed it, from a running count, so the
// newest one on screen is the one the bar is turning into where UIKit doesn't
// say (ApolloHolidaySnowMorphTarget).
static char kApolloHolidaySnowMorphCapKey;
static char kApolloHolidaySnowPlatterShownAtKey;
static NSUInteger sApolloHolidaySnowPlatterShowCount;
// On the bar: when UIKit last retargeted its glass morph, cleared when the morph
// animations end. Only kept where UIKit reports both (sApolloHolidaySnowMorphEndKnown).
static char kApolloHolidaySnowMorphStartedKey;
static BOOL sApolloHolidaySnowMorphEndKnown;
// A morph takes about 0.8 s; past this one that never reported its end is over.
static const CFTimeInterval kApolloHolidaySnowMorphTimeout = 1.5;

static Class sApolloHolidaySnowPlatterClass;
// iOS 27's floating tab rail (the iPhone Duo's sidebar tabs) draws its capsule
// here, outside the UITabBar.
static Class sApolloHolidaySnowRailPlatterClass;
// MediaViewerControllers and screens another process draws, while they're up;
// weak so a leaked count can't pin snow off.
static NSHashTable *sApolloHolidaySnowPausingScreens;

static BOOL ApolloHolidaySnowShouldFall(void) {
    if (!sHolidaySnowfallEnabled) return NO;
    if (NSProcessInfo.processInfo.isLowPowerModeEnabled) return NO;
    // Not count: a weak table still counts a screen that went away unannounced.
    return sApolloHolidaySnowPausingScreens.anyObject == nil;
}

// The amount (0...1) as a birth-rate multiplier. The lower half is a straight
// line from nothing to the shipped density, so the slider's bottom fades out
// rather than stopping short; the upper half bends upward so the top is a real
// snowfall and the steps just above the middle stay small.
static CGFloat ApolloHolidaySnowDensity(void) {
    CGFloat amount = MIN(1.0, MAX(0.0, sHolidaySnowfallAmount));
    CGFloat scale = amount <= 0.5
        ? amount / 0.5
        : 1.0 + (kApolloHolidaySnowHeaviest - 1.0) * pow((amount - 0.5) / 0.5, 1.5);
    return kApolloHolidaySnowDensity * scale;
}

// App content windows only: no keyboard, text-effects or alert windows.
static BOOL ApolloHolidaySnowWindowEligible(UIWindow *window) {
    if (!window || window.hidden || !window.rootViewController) return NO;
    if (window.windowLevel != UIWindowLevelNormal) return NO;
    NSString *name = NSStringFromClass(window.class);
    return ![name containsString:@"Keyboard"] && ![name containsString:@"TextEffects"];
}

static void ApolloHolidaySnowSyncWindow(UIWindow *window) {
    UIView *snow = objc_getAssociatedObject(window, &kApolloHolidaySnowfallKey);
    if (!sHolidaySnowfallEnabled || !ApolloHolidaySnowWindowEligible(window)) {
        if (snow) {
            ApolloSnowStopSnowfall(snow);
            [snow removeFromSuperview];
            objc_setAssociatedObject(window, &kApolloHolidaySnowfallKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        return;
    }
    if (!snow) {
        snow = ApolloSnowMakeSnowfallView();
        snow.frame = window.bounds;
        snow.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        snow.layer.zPosition = 10000;
        ApolloSnowSetSnowfallDensity(snow, ApolloHolidaySnowDensity());
        [window addSubview:snow];
        objc_setAssociatedObject(window, &kApolloHolidaySnowfallKey, snow, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        ApolloLog(@"[HolidaySnow] Snowfall added to %@", NSStringFromClass(window.class));
    }
    BOOL fall = ApolloHolidaySnowShouldFall();
    // Hidden as well as cleared, so nothing of it covers the photo picker.
    snow.hidden = !fall;
    if (fall) {
        ApolloSnowStartSnowfall(snow);
    } else {
        ApolloSnowStopSnowfall(snow);
    }
}

static void ApolloHolidaySnowSyncAllWindows(void) {
    for (UIWindow *window in ApolloAllWindows()) ApolloHolidaySnowSyncWindow(window);
}

static UIView *ApolloHolidaySnowFindView(UIView *root, Class cls) {
    if (!cls) return nil;
    for (UIView *sub in root.subviews) {
        if ([sub isKindOfClass:cls]) return sub;
        UIView *found = ApolloHolidaySnowFindView(sub, cls);
        if (found) return found;
    }
    return nil;
}

static void ApolloHolidaySnowCollectViews(UIView *root, Class cls, NSMutableArray<UIView *> *found) {
    if (!cls) return;
    for (UIView *sub in root.subviews) {
        if ([sub isKindOfClass:cls]) {
            [found addObject:sub];
        } else {
            ApolloHolidaySnowCollectViews(sub, cls, found);
        }
    }
}

// The floating rail's capsule (iOS 27's sidebar tabs on the iPhone Duo), when it's up.
static UIView *ApolloHolidaySnowFindRail(UITabBarController *controller) {
    UIView *rail = ApolloHolidaySnowFindView(controller.view, sApolloHolidaySnowRailPlatterClass);
    if (rail && !rail.hidden && rail.window && CGRectGetWidth(rail.bounds) > 0) return rail;
    return nil;
}

static void ApolloHolidaySnowRemoveBarCap(UITabBar *bar) {
    [objc_getAssociatedObject(bar, &kApolloHolidaySnowCapKey) removeFromSuperview];
    objc_setAssociatedObject(bar, &kApolloHolidaySnowCapKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static void ApolloHolidaySnowRemoveMorphCap(UITabBar *bar) {
    [objc_getAssociatedObject(bar, &kApolloHolidaySnowMorphCapKey) removeFromSuperview];
    objc_setAssociatedObject(bar, &kApolloHolidaySnowMorphCapKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static NSUInteger ApolloHolidaySnowPlatterShownAt(UIView *platter) {
    return [objc_getAssociatedObject(platter, &kApolloHolidaySnowPlatterShownAtKey) unsignedIntegerValue];
}

// The bar's Liquid Glass visual provider: it runs the morph between the full bar
// and its pill. Nil off Liquid Glass or where UIKit has none.
static id ApolloHolidaySnowVisualProvider(UITabBar *bar) {
    return ApolloObjectIvar(bar, "_visualProvider");
}

// What the bar is, or is turning into: UIKit sets it the moment a morph starts,
// before either platter's hidden state changes. -1 where UIKit doesn't have it.
static const long kApolloHolidaySnowMorphTargetBar = 0;
static const long kApolloHolidaySnowMorphTargetPill = 2;
static long ApolloHolidaySnowMorphTarget(UITabBar *bar) {
    id provider = ApolloHolidaySnowVisualProvider(bar);
    if (![provider respondsToSelector:@selector(currentMorphTarget)]) return -1;
    return ((long (*)(id, SEL))objc_msgSend)(provider, @selector(currentMorphTarget));
}

// Runs animations on the spring UIKit morphs the glass with, so the sliding cap
// keeps pace with it. Its damping and response, 0.8 and 0.3 on iOS 27, are
// read from UIKit the first time they're there.
static void ApolloHolidaySnowAnimateWithMorph(UITabBar *bar, void (^animations)(void)) {
    static double sDamping = 0.8, sResponse = 0.3;
    static BOOL sRead = NO;
    if (!sRead) {
        id provider = ApolloHolidaySnowVisualProvider(bar);
        id spring = [provider respondsToSelector:@selector(morphTargetSpringBehavior)]
            ? ((id (*)(id, SEL))objc_msgSend)(provider, @selector(morphTargetSpringBehavior)) : nil;
        if ([spring respondsToSelector:@selector(dampingRatio)] && [spring respondsToSelector:@selector(response)]) {
            double damping = ((double (*)(id, SEL))objc_msgSend)(spring, @selector(dampingRatio));
            double response = ((double (*)(id, SEL))objc_msgSend)(spring, @selector(response));
            if (damping > 0 && damping <= 1 && response > 0 && response < 2) {
                sDamping = damping;
                sResponse = response;
            }
            sRead = YES;
            ApolloLog(@"[HolidaySnow] Morph spring: damping %.2f, response %.2f", sDamping, sResponse);
        }
    }
    UIViewAnimationOptions options = UIViewAnimationOptionBeginFromCurrentState;
    if (@available(iOS 17.0, *)) {
        // A spring's bounce is 1 - its damping ratio, its duration its response.
        [UIView animateWithSpringDuration:sResponse bounce:1.0 - sDamping initialSpringVelocity:0 delay:0
                                  options:options animations:animations completion:nil];
    } else {
        [UIView animateWithDuration:sResponse delay:0 usingSpringWithDamping:sDamping initialSpringVelocity:0
                            options:options animations:animations completion:nil];
    }
}

static void ApolloHolidaySnowQueueSync(UITabBar *bar);

static void ApolloHolidaySnowNoteMorphStarted(UITabBar *bar) {
    if (!sApolloHolidaySnowMorphEndKnown) return;
    objc_setAssociatedObject(bar, &kApolloHolidaySnowMorphStartedKey, @(CACurrentMediaTime()),
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    // Look again once the morph must be over, in case UIKit never says.
    __weak UITabBar *weakBar = bar;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kApolloHolidaySnowMorphTimeout * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        UITabBar *strongBar = weakBar;
        if (strongBar && sHolidaySnowCapEnabled) ApolloHolidaySnowQueueSync(strongBar);
    });
}

static BOOL ApolloHolidaySnowBarIsMorphing(UITabBar *bar) {
    NSNumber *started = objc_getAssociatedObject(bar, &kApolloHolidaySnowMorphStartedKey);
    return started && CACurrentMediaTime() - started.doubleValue < kApolloHolidaySnowMorphTimeout;
}

// While the full bar and its pill morph into each other (Hide Style Left or
// Right), UIKit shows both platters for most of a second and fades the incoming
// one's contents, our cap included, in only at the end. For that stretch one cap
// on the bar slides from the outgoing platter onto the incoming one, and the
// platters' own caps step aside. Otherwise only the platter on screen shows its
// cap, so a hidden one doesn't flash its cap when UIKit shows it again.
static void ApolloHolidaySnowSyncMorph(UITabBar *bar, NSArray<UIView *> *platters) {
    NSMutableArray<UIView *> *shown = [NSMutableArray array];
    for (UIView *platter in platters) {
        if (!platter.hidden && platter.alpha > 0.01) [shown addObject:platter];
    }
    UIView *morph = objc_getAssociatedObject(bar, &kApolloHolidaySnowMorphCapKey);
    // UIKit can hide the outgoing platter before the glass stops morphing (a
    // scroll to the top turns hiding off mid-morph). Until it stops, UIKit draws
    // the platters clipped to the glass, so a platter's own cap would lose its
    // top; the sliding cap isn't clipped, so it stays on until then.
    if (shown.count == 1 && morph && ApolloHolidaySnowBarIsMorphing(bar)) {
        for (UIView *platter in platters) {
            ((UIView *)objc_getAssociatedObject(platter, &kApolloHolidaySnowPlatterCapKey)).alpha = 0;
        }
        if (ApolloSnowCapTarget(morph) != shown.firstObject) {
            ApolloLog(@"[HolidaySnow] Morph cap moves to the platter still showing until the glass settles");
        }
        ApolloHolidaySnowAnimateWithMorph(bar, ^{ ApolloSnowPlaceCap(morph, shown.firstObject); });
        return;
    }
    if (shown.count < 2) {
        if (morph) {
            ApolloHolidaySnowRemoveMorphCap(bar);
            ApolloLog(@"[HolidaySnow] Morph cap removed (%lu platter(s) showing)", (unsigned long)shown.count);
        }
        for (UIView *platter in platters) {
            UIView *cap = objc_getAssociatedObject(platter, &kApolloHolidaySnowPlatterCapKey);
            cap.alpha = [shown containsObject:platter] ? 1 : 0;
        }
        return;
    }
    // The incoming platter is the one UIKit's morph target names (the pill is a
    // plain platter, the full bar its item-platter subclass). A scroll right
    // after an expand turns the bar back while both are still showing, so no
    // hidden state changes to go by. Without a target, the one shown last.
    UIView *incoming = nil;
    long target = ApolloHolidaySnowMorphTarget(bar);
    if (target == kApolloHolidaySnowMorphTargetBar || target == kApolloHolidaySnowMorphTargetPill) {
        for (UIView *platter in shown) {
            BOOL pill = [platter isMemberOfClass:sApolloHolidaySnowPlatterClass];
            if (pill == (target == kApolloHolidaySnowMorphTargetPill)) incoming = platter;
        }
    }
    if (!incoming) {
        for (UIView *platter in shown) {
            if (!incoming || ApolloHolidaySnowPlatterShownAt(platter) > ApolloHolidaySnowPlatterShownAt(incoming)) {
                incoming = platter;
            }
        }
    }
    UIView *outgoing = nil;
    for (UIView *platter in shown) {
        if (platter != incoming) outgoing = platter;
    }
    for (UIView *platter in platters) {
        ((UIView *)objc_getAssociatedObject(platter, &kApolloHolidaySnowPlatterCapKey)).alpha = 0;
    }
    if (!morph) {
        morph = ApolloSnowMakeFloatingCap(-1, NO, kApolloHolidaySnowCapSeed);
        morph.layer.zPosition = 1000;
        [bar addSubview:morph];
        // Fit to the incoming platter first, so the outline has the mounds both
        // shapes need and morphs between them rather than jumping.
        [UIView performWithoutAnimation:^{
            ApolloSnowPlaceCap(morph, incoming);
            ApolloSnowPlaceCap(morph, outgoing);
        }];
        objc_setAssociatedObject(bar, &kApolloHolidaySnowMorphCapKey, morph, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        ApolloLog(@"[HolidaySnow] Morph cap slides from %.0f pt wide to %.0f pt wide (target %ld)",
                  CGRectGetWidth(outgoing.bounds), CGRectGetWidth(incoming.bounds), target);
    } else if (ApolloSnowCapTarget(morph) != incoming) {
        ApolloLog(@"[HolidaySnow] Morph cap turns back to %.0f pt wide (target %ld)",
                  CGRectGetWidth(incoming.bounds), target);
    }
    // Placing it again where it already is does nothing, so a slide in flight
    // carries on; a platter that moved or resized pulls it along.
    ApolloHolidaySnowAnimateWithMorph(bar, ^{ ApolloSnowPlaceCap(morph, incoming); });
}

// Uncaps the platters this bar capped that aren't in keep.
static void ApolloHolidaySnowRemovePlatterCaps(UITabBar *bar, NSArray<UIView *> *keep) {
    NSHashTable *capped = objc_getAssociatedObject(bar, &kApolloHolidaySnowBarPlattersKey);
    for (UIView *platter in capped.allObjects) {
        if ([keep containsObject:platter]) continue;
        [objc_getAssociatedObject(platter, &kApolloHolidaySnowPlatterCapKey) removeFromSuperview];
        objc_setAssociatedObject(platter, &kApolloHolidaySnowPlatterCapKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [capped removeObject:platter];
    }
}

// The first image view under `view`, nearest first: a classic tab button's icon.
static UIImageView *ApolloHolidaySnowFirstImageView(UIView *view) {
    NSMutableArray<UIView *> *queue = [view.subviews mutableCopy];
    while (queue.count) {
        UIView *candidate = queue.firstObject;
        [queue removeObjectAtIndex:0];
        if (candidate.hidden) continue;
        if ([candidate isKindOfClass:UIImageView.class] && ((UIImageView *)candidate).image &&
            CGRectGetHeight(candidate.bounds) > 0) {
            return (UIImageView *)candidate;
        }
        [queue addObjectsFromArray:candidate.subviews];
    }
    return nil;
}

// The top of the highest tab icon in the classic bar, or NAN before its
// buttons exist. With titles the icons sit a few points under the bar's edge;
// Icon-Only centers them lower.
static CGFloat ApolloHolidaySnowClassicIconTop(UITabBar *bar) {
    CGFloat top = CGFLOAT_MAX;
    for (UIView *button in bar.subviews) {
        if (![button isKindOfClass:UIControl.class] || button.hidden) continue;
        UIImageView *icon = ApolloHolidaySnowFirstImageView(button);
        if (!icon) continue;
        // Center and bounds, not frame, so a selection bounce doesn't move it.
        CGPoint center = [icon.superview convertPoint:icon.center toView:bar];
        top = MIN(top, center.y - CGRectGetHeight(icon.bounds) / 2);
    }
    return top == CGFLOAT_MAX ? NAN : top;
}

// The classic bar's cap hangs down to a point above the icons, at most
// ApolloSnow's full-size 16 pt, so the snow and its drips never cover them.
// The cap draws its face and drips from its height.
static void ApolloHolidaySnowFitClassicCap(UITabBar *bar, UIView *cap) {
    CGFloat iconTop = ApolloHolidaySnowClassicIconTop(bar);
    if (isnan(iconTop)) return;
    CGFloat above = -CGRectGetMinY(cap.frame);  // the mound, above the bar's edge
    CGFloat hang = MAX(3.0, MIN(16.0, floor(iconTop - 1.0)));
    CGRect frame = cap.frame;
    if (fabs(CGRectGetHeight(frame) - (above + hang)) < 0.5) return;
    frame.size.height = above + hang;
    cap.frame = frame;
    ApolloLog(@"[HolidaySnow] Classic cap hangs %.0f pt (icons at %.1f)", hang, iconTop);
}

// MARK: - Rail buttons

// The Duo rail's buttons (the back button, and the trophy and ••• pill) are
// glass pills beside the tab rail, in the same floating bar host. Their glass
// clips a cap inside them while they're pressed or turn into a menu, and draws
// over one beside them, so their caps live in an overlay above the host's whole
// glass tree. While anything on the rail moves, a display link puts each cap
// where its pill shows on screen and fades it with the pill, then stops.
//
// UIKit presses a pill on screen only: the layer's own transform stays put and
// no animation is added, so the link keeps following while a pill is scaled.
// It hides a pill the same way while its menu is open, and keeps it hidden for
// a second after the menu closes, while the glass draws the pill in its place,
// so a pill's own opacity says nothing. The cap hides as the menu displays and
// fades back in once the closing menu has morphed back into the pill, a second
// before the dismissal reports its end. Picking a back history entry pops with
// copies of the pills, so a copy taking a menu pill's place shares its menu.
//
// SwiftUI also moves a pill frame by frame (its spring as a press or menu ends,
// a glide into the rail after a rotation). Until that frame commits, the pill's
// presentation layer still shows the last step, so the cap takes the model frame.

// On the bar: the overlay with the rail buttons' caps.
static char kApolloHolidaySnowRailOverlayKey;
// On a rail button pill and its cap: the pill's menu.
static char kApolloHolidaySnowRailMenuKey;
// How long after its pill goes a menu waits for a copy taking its place
// (they're swapped in the same transaction).
static const CFTimeInterval kApolloHolidaySnowRailMenuHandOver = 0.3;
// UIKit's menu morph: a container it adds to the window, and the views in it
// that grow back into the pill as the menu closes. Private, found by name.
static Class sApolloHolidaySnowMorphContainerClass;
static Class sApolloHolidaySnowMorphViewClass;
// The pill looks whole again once the view growing back into it covers this
// much of the pill's frame (measured: the glass rounds the rest off).
static const CGFloat kApolloHolidaySnowMorphLandedCover = 0.7;

// Frames the link keeps following at full rate after a cap last moved (counted
// in frames, not time: opening a menu stalls the main thread for a moment), and
// while a pill stays pressed or hidden; past that it checks 10 times a second.
static const NSUInteger kApolloHolidaySnowRailSettleFrames = 30;
static const NSUInteger kApolloHolidaySnowRailHoldFrames = 600;
// The glass class of the tab rail and its buttons, and the floating bar host
// they're in. Both are private, so they're found by name once.
static Class sApolloHolidaySnowRailGlassClass;
static Class sApolloHolidaySnowRailHostClass;
// The live overlays (one per rail), weak.
static NSHashTable *sApolloHolidaySnowRailOverlays;

// A rail button's menu, shared by the pill and any copy taking its place.
@interface ApolloHolidaySnowRailMenu : NSObject
// Open (1), closing until it has morphed back into the pill (2), or over (0).
@property (nonatomic) NSInteger state;
// The pill's frame in the overlay, and when it left (to hand over to a copy).
@property (nonatomic) CGRect frame;
@property (nonatomic) CFTimeInterval leftAt;
@end

@implementation ApolloHolidaySnowRailMenu
@end

static ApolloHolidaySnowRailMenu *ApolloHolidaySnowRailMenuOf(UIView *view) {
    return objc_getAssociatedObject(view, &kApolloHolidaySnowRailMenuKey);
}

static void ApolloHolidaySnowSetRailMenu(UIView *view, ApolloHolidaySnowRailMenu *menu) {
    objc_setAssociatedObject(view, &kApolloHolidaySnowRailMenuKey, menu, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

@interface ApolloHolidaySnowRailOverlay : UIView
@property (nonatomic, weak) UIView *railGlass;
- (void)apollo_kick;
- (void)apollo_tick;
- (void)apollo_tickFadingIn:(BOOL)fadingIn;
- (void)apollo_syncNow;
@end

// A display link retains its target.
@interface ApolloHolidaySnowRailTicker : NSObject
@property (nonatomic, weak) ApolloHolidaySnowRailOverlay *overlay;
@end

@implementation ApolloHolidaySnowRailTicker
- (void)tick:(CADisplayLink *)link {
    ApolloHolidaySnowRailOverlay *overlay = self.overlay;
    if (overlay) {
        [overlay apollo_tick];
    } else {
        [link invalidate];
    }
}
@end

// The rail buttons: other pills of the tab rail's glass class in its host. A
// tab rail (its own cap) is told apart by its platter, since folding or
// unfolding brings a new one before the bar syncs.
static NSArray<UIView *> *ApolloHolidaySnowRailButtons(UIView *host, UIView *railGlass) {
    NSMutableArray<UIView *> *pills = [NSMutableArray array];
    Class glassClass = railGlass.class;
    if (!host || !glassClass) return pills;
    NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithObject:host];
    while (queue.count) {
        UIView *view = queue.lastObject;
        [queue removeLastObject];
        for (UIView *sub in view.subviews) {
            if ([sub isKindOfClass:ApolloHolidaySnowRailOverlay.class]) continue;
            if (sub.class != glassClass) {
                [queue addObject:sub];
            } else if (sub != railGlass && CGRectGetWidth(sub.bounds) > 0
                       && !ApolloHolidaySnowFindView(sub, sApolloHolidaySnowRailPlatterClass)) {
                [pills addObject:sub];
            }
        }
    }
    return pills;
}

// How opaque a view shows, up to (not including) `top`, and whether any of
// those views is animating. Only an animation's opacity counts, not the on-screen
// one: UIKit hides a pill on screen while the glass draws it elsewhere.
static CGFloat ApolloHolidaySnowShownOpacity(UIView *view, UIView *top, BOOL *animating) {
    CGFloat opacity = 1;
    for (UIView *v = view; v && v != top; v = v.superview) {
        if (v.hidden) return 0;
        BOOL animated = v.layer.animationKeys.count > 0;
        if (animated) *animating = YES;
        CALayer *shown = animated ? (v.layer.presentationLayer ?: v.layer) : v.layer;
        opacity *= shown.opacity;
    }
    return opacity;
}

static BOOL ApolloHolidaySnowIsClass(UIView *view, Class *cls, NSString *name) {
    if (*cls) return view.class == *cls;
    if (![NSStringFromClass(view.class) containsString:name]) return NO;
    *cls = view.class;
    return YES;
}

// A closing menu has morphed back into its pill: the morph view growing back
// into it covers most of the pill's frame. The menu's own morph view, larger
// than the pill, covers it too until it shrinks away, so it doesn't count.
static BOOL ApolloHolidaySnowRailMenuLanded(UIView *pill) {
    UIWindow *window = pill.window;
    if (!window) return YES;
    CGRect target = [pill convertRect:pill.bounds toView:window];
    CGFloat targetArea = CGRectGetWidth(target) * CGRectGetHeight(target);
    if (targetArea <= 0) return YES;
    CALayer *windowShown = window.layer.presentationLayer ?: window.layer;
    for (UIView *container in window.subviews) {
        if (!ApolloHolidaySnowIsClass(container, &sApolloHolidaySnowMorphContainerClass, @"MorphAnimationContainer")) continue;
        NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithObject:container];
        while (queue.count) {
            UIView *view = queue.lastObject;
            [queue removeLastObject];
            if (!ApolloHolidaySnowIsClass(view, &sApolloHolidaySnowMorphViewClass, @"MagicMorphView")) {
                [queue addObjectsFromArray:view.subviews];
                continue;
            }
            CALayer *shown = view.layer.presentationLayer ?: view.layer;
            CGRect frame = [shown convertRect:shown.bounds toLayer:windowShown];
            if (CGRectGetWidth(frame) > 1.25 * CGRectGetWidth(target) || CGRectGetHeight(frame) > 1.25 * CGRectGetHeight(target)) continue;
            CGRect overlap = CGRectIntersection(frame, target);
            if (CGRectIsNull(overlap)) continue;
            if (CGRectGetWidth(overlap) * CGRectGetHeight(overlap) >= kApolloHolidaySnowMorphLandedCover * targetArea) return YES;
        }
    }
    // Still on its way, or no morph to watch (renamed in a later iOS): the
    // dismissal's end brings the cap back.
    return NO;
}

@implementation ApolloHolidaySnowRailOverlay {
    CADisplayLink *_link;
    NSMutableArray<UIView *> *_caps;
    // Menus whose pill just left, waiting for a copy taking its place.
    NSMutableArray<ApolloHolidaySnowRailMenu *> *_leftMenus;
    NSUInteger _stillFrames;
    uint32_t _capsMade;
    BOOL _held;
    BOOL _ticking;
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.userInteractionEnabled = NO;
        self.accessibilityElementsHidden = YES;
        self.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        // Above the host's SwiftUI content, glass layers included, whatever
        // order it keeps its subviews in.
        self.layer.zPosition = 1000;
        _caps = [NSMutableArray array];
        _leftMenus = [NSMutableArray array];
    }
    return self;
}

- (void)dealloc {
    [_link invalidate];
}

- (void)willMoveToWindow:(UIWindow *)window {
    [super willMoveToWindow:window];
    if (window) return;
    [_link invalidate];
    _link = nil;
}

- (void)didMoveToWindow {
    [super didMoveToWindow];
    [self apollo_kick];
}

- (void)apollo_setHeld:(BOOL)held {
    if (held == _held) return;
    _held = held;
    if (@available(iOS 15.0, *)) {
        _link.preferredFrameRateRange = held ? CAFrameRateRangeMake(10, 10, 10) : CAFrameRateRangeDefault;
    }
}

- (void)apollo_kick {
    if (!self.window) return;
    _stillFrames = 0;
    if (!_link) {
        ApolloHolidaySnowRailTicker *ticker = [ApolloHolidaySnowRailTicker new];
        ticker.overlay = self;
        _link = [CADisplayLink displayLinkWithTarget:ticker selector:@selector(tick:)];
        [_link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
        _held = NO;
    }
    [self apollo_setHeld:NO];
    _link.paused = NO;
}

- (UIView *)apollo_capForPill:(UIView *)pill {
    for (UIView *cap in _caps) {
        if (ApolloSnowCapTarget(cap) == pill) return cap;
    }
    return nil;
}

- (void)apollo_tick {
    [self apollo_tickFadingIn:NO];
}

- (void)apollo_tickFadingIn:(BOOL)fadingIn {
    [self apollo_tickFadingIn:fadingIn fromModel:NO];
}

// SwiftUI just moved, added or removed a pill. The caps follow in the same
// transaction: a busy main thread (a pop setting up its slide) can hold the
// next frame callback back long after the pill shows in its new place.
- (void)apollo_syncNow {
    if (!self.window || _ticking) return;
    [self apollo_tickFadingIn:NO fromModel:YES];
    [self apollo_kick];
}

// fadingIn: a cap that comes back fades in rather than appearing at once.
// fromModel: place caps where the pills are about to show (mid-transaction, the
// screen still has the old frame), leaving animating pills to the display link.
- (void)apollo_tickFadingIn:(BOOL)fadingIn fromModel:(BOOL)fromModel {
    if (_ticking) return;
    _ticking = YES;
    [self apollo_tickPillsFadingIn:fadingIn fromModel:fromModel];
    _ticking = NO;
}

- (void)apollo_tickPillsFadingIn:(BOOL)fadingIn fromModel:(BOOL)fromModel {
    UIView *host = self.superview;
    if (!host || !self.window || !sHolidaySnowCapEnabled) {
        [_link invalidate];
        _link = nil;
        return;
    }
    NSArray<UIView *> *pills = ApolloHolidaySnowRailButtons(host, self.railGlass);
    BOOL moved = NO, busy = NO;
    CFTimeInterval now = CACurrentMediaTime();
    for (UIView *cap in [_caps copy]) {
        if ([pills containsObject:ApolloSnowCapTarget(cap)]) continue;
        ApolloHolidaySnowRailMenu *left = ApolloHolidaySnowRailMenuOf(cap);
        if (left.state) {
            left.leftAt = now;
            [_leftMenus addObject:left];
        }
        [cap removeFromSuperview];
        [_caps removeObject:cap];
        moved = YES;
        ApolloLog(@"[HolidaySnow] Rail button cap removed");
    }
    [_leftMenus filterUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(ApolloHolidaySnowRailMenu *left, id bindings) {
        return left.state && now - left.leftAt < kApolloHolidaySnowRailMenuHandOver;
    }]];
    CALayer *shown = self.layer.presentationLayer;
    for (UIView *pill in pills) {
        UIView *cap = [self apollo_capForPill:pill];
        BOOL added = !cap;
        if (!cap) {
            cap = ApolloSnowMakeFloatingCap(-1, NO, kApolloHolidaySnowCapSeed + 1 + (_capsMade++ % 3));
            [self addSubview:cap];
            [_caps addObject:cap];
            moved = YES;
            ApolloLog(@"[HolidaySnow] Rail button cap added (%.0fx%.0f)", CGRectGetWidth(pill.bounds), CGRectGetHeight(pill.bounds));
        }
        // Where the pill is on screen this frame: its press bounce, or a slide.
        CALayer *pillShown = pill.layer.presentationLayer;
        BOOL pillAnimating = pill.layer.animationKeys.count > 0;
        BOOL pillMoving = pillAnimating
                       || (pillShown && !CATransform3DIsIdentity(pillShown.transform));
        // Moved this turn with no animation: the presentation layer still has
        // the last committed frame.
        BOOL uncommitted = pillShown && !pillAnimating
                        && (fabs(pillShown.position.x - pill.layer.position.x) > 0.25
                            || fabs(pillShown.position.y - pill.layer.position.y) > 0.25
                            || fabs(CGRectGetWidth(pillShown.bounds) - CGRectGetWidth(pill.layer.bounds)) > 0.25
                            || fabs(CGRectGetHeight(pillShown.bounds) - CGRectGetHeight(pill.layer.bounds)) > 0.25);
        CGRect frame;
        if (fromModel && pillMoving && !added) {
            frame = cap.frame;
        } else if (fromModel || uncommitted || !shown || !pillShown) {
            frame = [pill convertRect:pill.bounds toView:self];
        } else {
            frame = [pillShown convertRect:pillShown.bounds toLayer:shown];
        }
        CGRect modelFrame = [pill convertRect:pill.bounds toView:self];
        ApolloHolidaySnowRailMenu *railMenu = ApolloHolidaySnowRailMenuOf(pill);
        if (!railMenu) {
            for (ApolloHolidaySnowRailMenu *left in _leftMenus) {
                if (fabs(CGRectGetMinX(left.frame) - CGRectGetMinX(modelFrame)) > 1
                    || fabs(CGRectGetMinY(left.frame) - CGRectGetMinY(modelFrame)) > 1
                    || fabs(CGRectGetWidth(left.frame) - CGRectGetWidth(modelFrame)) > 1
                    || fabs(CGRectGetHeight(left.frame) - CGRectGetHeight(modelFrame)) > 1) continue;
                railMenu = left;
                ApolloHolidaySnowSetRailMenu(pill, railMenu);
                [_leftMenus removeObject:left];
                ApolloLog(@"[HolidaySnow] Rail button copy took over its pill's menu");
                break;
            }
        }
        BOOL fadeIn = fadingIn;
        if (railMenu.state == 2 && ApolloHolidaySnowRailMenuLanded(pill)) {
            railMenu.state = 0;
            fadeIn = YES;
            ApolloLog(@"[HolidaySnow] Rail button menu closed back into its pill");
        }
        if (railMenu && !railMenu.state) {
            ApolloHolidaySnowSetRailMenu(pill, nil);
            railMenu = nil;
        }
        railMenu.frame = modelFrame;
        if (ApolloHolidaySnowRailMenuOf(cap) != railMenu) ApolloHolidaySnowSetRailMenu(cap, railMenu);
        NSInteger menu = railMenu.state;
        // A closing menu is checked every frame until it lands.
        if (menu == 2) busy = YES;
        CGFloat alpha = menu ? 0 : ApolloHolidaySnowShownOpacity(pill, host, &busy);
        if (pillShown && !CATransform3DIsIdentity(pillShown.transform)) busy = YES;
        CGRect before = cap.frame;
        CGFloat beforeAlpha = cap.alpha;
        if (!CGRectEqualToRect(frame, cap.frame) || added) {
            [UIView performWithoutAnimation:^{
                ApolloSnowPlaceCapOverFrame(cap, pill, frame);
            }];
        }
        if (fabs(beforeAlpha - alpha) > 0.001) {
            if (fadeIn && alpha > beforeAlpha) {
                [UIView animateWithDuration:0.15 delay:0 options:UIViewAnimationOptionBeginFromCurrentState
                                 animations:^{ cap.alpha = alpha; } completion:nil];
            } else {
                [UIView performWithoutAnimation:^{ cap.alpha = alpha; }];
            }
        }
        if (!CGRectEqualToRect(before, cap.frame) || fabs(beforeAlpha - cap.alpha) > 0.001) moved = YES;
    }
    if (fromModel) return;
    _stillFrames = moved ? 0 : _stillFrames + 1;
    if (_stillFrames < kApolloHolidaySnowRailSettleFrames || (busy && _stillFrames < kApolloHolidaySnowRailHoldFrames)) {
        [self apollo_setHeld:NO];
    } else if (busy) {
        [self apollo_setHeld:YES];
    } else if (!_link.paused) {
        _link.paused = YES;
    }
}
@end

static ApolloHolidaySnowRailOverlay *ApolloHolidaySnowRailOverlayIn(UIView *host) {
    for (UIView *sub in host.subviews) {
        if ([sub isKindOfClass:ApolloHolidaySnowRailOverlay.class]) return (ApolloHolidaySnowRailOverlay *)sub;
    }
    return nil;
}

// Replaces cls's sel with what `replacement` builds around the original.
static void ApolloHolidaySnowAfterMethod(Class cls, SEL sel, IMP (^replacement)(IMP orig)) {
    Method method = class_getInstanceMethod(cls, sel);
    if (!method) return;
    IMP imp = replacement(method_getImplementation(method));
    // Add when the class only inherits it, so its superclass stays as is.
    if (!class_addMethod(cls, sel, imp, method_getTypeEncoding(method))) method_setImplementation(method, imp);
}

// The host lays out as buttons come and go (the back button on a pushed
// screen), and hit-tests the touch that presses one. Its class is private, so
// it's swizzled once found.
static void ApolloHolidaySnowWatchRailHost(Class cls) {
    static Class watched;
    if (watched || !cls) return;
    watched = cls;
    SEL layout = @selector(layoutSubviews);
    ApolloHolidaySnowAfterMethod(cls, layout, ^IMP(IMP orig) {
        return imp_implementationWithBlock(^(UIView *host) {
            ((void (*)(id, SEL))orig)(host, layout);
            [ApolloHolidaySnowRailOverlayIn(host) apollo_kick];
        });
    });
    SEL hitTest = @selector(hitTest:withEvent:);
    ApolloHolidaySnowAfterMethod(cls, hitTest, ^IMP(IMP orig) {
        return imp_implementationWithBlock(^UIView *(UIView *host, CGPoint point, UIEvent *event) {
            UIView *hit = ((UIView * (*)(id, SEL, CGPoint, UIEvent *))orig)(host, hitTest, point, event);
            if (hit) [ApolloHolidaySnowRailOverlayIn(host) apollo_kick];
            return hit;
        });
    });
    ApolloLog(@"[HolidaySnow] Watching %@ for rail buttons", NSStringFromClass(cls));
}

// Brings the caps along with a pill SwiftUI just moved, added or removed. A
// glass view in a window only syncs the overlay in its own host.
static void ApolloHolidaySnowRailPillChanged(UIView *glass, BOOL inWindow) {
    for (ApolloHolidaySnowRailOverlay *overlay in sApolloHolidaySnowRailOverlays.allObjects) {
        if (glass == overlay.railGlass) continue;
        UIView *host = overlay.superview;
        if (!host || (inWindow && ![glass isDescendantOfView:host])) continue;
        [overlay apollo_syncNow];
    }
}

// SwiftUI swaps and moves a rail's pills (a pushed screen brings the back button
// and its own actions) without laying the host out. Its class is shared by
// every glass button in the app, so anything else bails on the first lines.
static void ApolloHolidaySnowWatchRailGlass(Class cls) {
    static Class watched;
    if (watched || !cls) return;
    watched = cls;
    SEL moved = @selector(didMoveToWindow);
    ApolloHolidaySnowAfterMethod(cls, moved, ^IMP(IMP orig) {
        return imp_implementationWithBlock(^(UIView *glass) {
            ((void (*)(id, SEL))orig)(glass, moved);
            if (!sHolidaySnowCapEnabled || !sApolloHolidaySnowRailOverlays.count) return;
            // One that just left a window can't be checked against the host.
            ApolloHolidaySnowRailPillChanged(glass, glass.window != nil);
        });
    });
    SEL setters[] = {@selector(setCenter:), @selector(setBounds:), @selector(setFrame:)};
    for (size_t i = 0; i < sizeof(setters) / sizeof(setters[0]); i++) {
        SEL sel = setters[i];
        BOOL takesPoint = sel == @selector(setCenter:);
        ApolloHolidaySnowAfterMethod(cls, sel, ^IMP(IMP orig) {
            if (takesPoint) {
                return imp_implementationWithBlock(^(UIView *glass, CGPoint value) {
                    if (!sHolidaySnowCapEnabled || !sApolloHolidaySnowRailOverlays.count || !glass.window) {
                        ((void (*)(id, SEL, CGPoint))orig)(glass, sel, value);
                        return;
                    }
                    CGPoint before = glass.center;
                    ((void (*)(id, SEL, CGPoint))orig)(glass, sel, value);
                    if (!CGPointEqualToPoint(before, glass.center)) ApolloHolidaySnowRailPillChanged(glass, YES);
                });
            }
            return imp_implementationWithBlock(^(UIView *glass, CGRect value) {
                if (!sHolidaySnowCapEnabled || !sApolloHolidaySnowRailOverlays.count || !glass.window) {
                    ((void (*)(id, SEL, CGRect))orig)(glass, sel, value);
                    return;
                }
                CGRect before = glass.frame;
                ((void (*)(id, SEL, CGRect))orig)(glass, sel, value);
                if (!CGRectEqualToRect(before, glass.frame)) ApolloHolidaySnowRailPillChanged(glass, YES);
            });
        });
    }
}

static void ApolloHolidaySnowRemoveRailOverlay(UITabBar *bar) {
    [objc_getAssociatedObject(bar, &kApolloHolidaySnowRailOverlayKey) removeFromSuperview];
    objc_setAssociatedObject(bar, &kApolloHolidaySnowRailOverlayKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

// Caps the rail's buttons from an overlay in the rail's floating bar host.
static void ApolloHolidaySnowSyncRailButtons(UITabBar *bar, UIView *rail) {
    UIView *glass = nil, *host = nil;
    for (UIView *view = rail.superview; view; view = view.superview) {
        if (!glass) {
            if (sApolloHolidaySnowRailGlassClass ? view.class == sApolloHolidaySnowRailGlassClass
                                                 : [NSStringFromClass(view.class) containsString:@"GlassInteractionView"]) {
                glass = view;
                sApolloHolidaySnowRailGlassClass = view.class;
            }
        } else if (sApolloHolidaySnowRailHostClass ? view.class == sApolloHolidaySnowRailHostClass
                                                   : [NSStringFromClass(view.class) containsString:@"FloatingBarContainer"]) {
            host = view;
            sApolloHolidaySnowRailHostClass = view.class;
            break;
        }
    }
    if (!host) {
        ApolloHolidaySnowRemoveRailOverlay(bar);
        return;
    }
    ApolloHolidaySnowWatchRailHost(host.class);
    ApolloHolidaySnowWatchRailGlass(glass.class);
    ApolloHolidaySnowRailOverlay *overlay = objc_getAssociatedObject(bar, &kApolloHolidaySnowRailOverlayKey);
    if (overlay.superview != host) {
        [overlay removeFromSuperview];
        overlay = [[ApolloHolidaySnowRailOverlay alloc] initWithFrame:host.bounds];
        overlay.railGlass = glass;
        [host addSubview:overlay];
        objc_setAssociatedObject(bar, &kApolloHolidaySnowRailOverlayKey, overlay, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        if (!sApolloHolidaySnowRailOverlays) sApolloHolidaySnowRailOverlays = [NSHashTable weakObjectsHashTable];
        [sApolloHolidaySnowRailOverlays addObject:overlay];
        ApolloLog(@"[HolidaySnow] Rail button overlay added to %@", NSStringFromClass(host.class));
    }
    overlay.railGlass = glass;
    [overlay apollo_kick];
    [overlay apollo_tick];
}

// The rail button pill holding control, and the overlay capping it.
static UIView *ApolloHolidaySnowRailPillForControl(UIView *control, ApolloHolidaySnowRailOverlay **overlay) {
    if (!sApolloHolidaySnowRailGlassClass || !sApolloHolidaySnowRailHostClass) return nil;
    UIView *pill = nil;
    for (UIView *view = control.superview; view; view = view.superview) {
        if (!pill) {
            if (view.class == sApolloHolidaySnowRailGlassClass) pill = view;
        } else if (view.class == sApolloHolidaySnowRailHostClass) {
            *overlay = ApolloHolidaySnowRailOverlayIn(view);
            return *overlay ? pill : nil;
        }
    }
    return nil;
}

// Puts the cap on the Liquid Glass platters, the floating rail, or along the
// top of a classic bar. Idempotent: a cap stays while its target does.
static void ApolloHolidaySnowSyncTabBar(UITabBarController *controller) {
    UITabBar *bar = controller.tabBar;
    if (!bar) return;
    if (!sHolidaySnowCapEnabled) {
        ApolloHolidaySnowRemoveBarCap(bar);
        ApolloHolidaySnowRemovePlatterCaps(bar, @[]);
        ApolloHolidaySnowRemoveMorphCap(bar);
        ApolloHolidaySnowRemoveRailOverlay(bar);
        return;
    }
    if (!IsLiquidGlass()) {
        if (bar.bounds.size.height <= 0) return;
        UIView *cap = objc_getAssociatedObject(bar, &kApolloHolidaySnowCapKey);
        if (cap.superview != bar) {
            [cap removeFromSuperview];
            cap = ApolloSnowAddCap(bar, bar, 0, NO, kApolloHolidaySnowCapSeed);
            objc_setAssociatedObject(bar, &kApolloHolidaySnowCapKey, cap, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            ApolloLog(@"[HolidaySnow] Tab bar cap added (classic bar)");
        }
        ApolloHolidaySnowFitClassicCap(bar, cap);
        return;
    }

    // The bottom bar has two platters: the full bar and the small pill it
    // collapses into (Hide Style Left/Right). Only one shows at a time, so each
    // gets its own cap, which hides along with its platter.
    NSMutableArray<UIView *> *platters = [NSMutableArray array];
    ApolloHolidaySnowCollectViews(bar, sApolloHolidaySnowPlatterClass, platters);
    [platters filterUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(UIView *platter, __unused id bindings) {
        return platter.window != nil;
    }]];
    if (platters.count) {
        ApolloHolidaySnowRemoveBarCap(bar);
        ApolloHolidaySnowRemoveRailOverlay(bar);
        ApolloHolidaySnowRemovePlatterCaps(bar, platters);
        NSHashTable *capped = objc_getAssociatedObject(bar, &kApolloHolidaySnowBarPlattersKey);
        if (!capped) {
            capped = [NSHashTable weakObjectsHashTable];
            objc_setAssociatedObject(bar, &kApolloHolidaySnowBarPlattersKey, capped, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        for (UIView *platter in platters) {
            if (objc_getAssociatedObject(platter, &kApolloHolidaySnowPlatterCapKey)) continue;
            if (platter.bounds.size.height <= 0) continue;  // not laid out yet
            UIView *cap = ApolloSnowAddCap(platter, platter, -1, NO, kApolloHolidaySnowCapSeed);
            objc_setAssociatedObject(platter, &kApolloHolidaySnowPlatterCapKey, cap, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            [capped addObject:platter];
            ApolloLog(@"[HolidaySnow] Tab bar cap added (%.0fx%.0f)",
                      CGRectGetWidth(platter.bounds), CGRectGetHeight(platter.bounds));
        }
        ApolloHolidaySnowSyncMorph(bar, platters);
        return;
    }

    // A platter that moved to the rail takes its cap with it; the rail has its own.
    ApolloHolidaySnowRemovePlatterCaps(bar, @[]);
    ApolloHolidaySnowRemoveMorphCap(bar);
    UIView *rail = ApolloHolidaySnowFindRail(controller);
    if (!rail) {
        // Not built yet (or hidden). The bare UITabBar is an invisible strip
        // here, so a cap on it would float in a corner; the next layout retries.
        // iPad tabs at the top land here too and stay bare on purpose: UIKit
        // draws them as its floating tab bar, neither the bottom bar's platters
        // nor the rail, so there's nothing for a cap to sit on.
        ApolloHolidaySnowRemoveBarCap(bar);
        ApolloHolidaySnowRemoveRailOverlay(bar);
        return;
    }
    ApolloHolidaySnowSyncRailButtons(bar, rail);
    // The cap lives inside the rail: UIKit moves platters between the bar and
    // the floating rail (the Duo's fold), and constraints from outside them
    // make that throw. Its superview says which one it's on.
    UIView *cap = objc_getAssociatedObject(bar, &kApolloHolidaySnowCapKey);
    if (cap.superview == rail) return;
    [cap removeFromSuperview];
    // The narrow rail still gets the full-size mound, so its top is piled with
    // snow that drapes well down its sides.
    cap = ApolloSnowAddCap(rail, rail, -1, NO, kApolloHolidaySnowCapSeed);
    objc_setAssociatedObject(bar, &kApolloHolidaySnowCapKey, cap, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    ApolloLog(@"[HolidaySnow] Rail cap added (%.0fx%.0f)", CGRectGetWidth(rail.bounds), CGRectGetHeight(rail.bounds));
}

static void ApolloHolidaySnowSyncTabBarsIn(UIViewController *vc) {
    if (!vc) return;
    if ([vc isKindOfClass:UITabBarController.class]) ApolloHolidaySnowSyncTabBar((UITabBarController *)vc);
    for (UIViewController *child in vc.childViewControllers) ApolloHolidaySnowSyncTabBarsIn(child);
}

void ApolloHolidaySnowSetSnowfallEnabled(BOOL enabled) {
    sHolidaySnowfallEnabled = enabled;
    [NSUserDefaults.standardUserDefaults setBool:enabled forKey:UDKeyHolidaySnowfallEnabled];
    [NSNotificationCenter.defaultCenter postNotificationName:ApolloHolidaySnowChangedNotification object:nil];
}

void ApolloHolidaySnowSetSnowfallAmount(CGFloat amount, BOOL settled) {
    amount = MIN(1.0, MAX(0.0, amount));
    sHolidaySnowfallAmount = amount;
    // 0 is the slider's "off": the caller switches Snowfall off for it, and
    // the last real amount stays saved for when it is switched back on.
    if (settled && amount > 0.0) {
        [NSUserDefaults.standardUserDefaults setDouble:amount forKey:UDKeyHolidaySnowfallAmount];
    }
    CGFloat density = ApolloHolidaySnowDensity();
    for (UIWindow *window in ApolloAllWindows()) {
        UIView *snow = objc_getAssociatedObject(window, &kApolloHolidaySnowfallKey);
        if (!snow) continue;
        ApolloSnowSetSnowfallDensity(snow, density);
        if (settled) ApolloSnowRefillSnowfall(snow);
    }
    if (settled) ApolloLog(@"[HolidaySnow] Snowfall amount %.2f (density x%.3f)", amount, density);
}

void ApolloHolidaySnowSetCapEnabled(BOOL enabled) {
    sHolidaySnowCapEnabled = enabled;
    [NSUserDefaults.standardUserDefaults setBool:enabled forKey:UDKeyHolidaySnowCapEnabled];
    [NSNotificationCenter.defaultCenter postNotificationName:ApolloHolidaySnowChangedNotification object:nil];
}

static void ApolloHolidaySnowRefresh(void) {
    ApolloHolidaySnowSyncAllWindows();
    for (UIWindow *window in ApolloAllWindows()) ApolloHolidaySnowSyncTabBarsIn(window.rootViewController);
}

// On a bar: a sync is already queued for it.
static char kApolloHolidaySnowSyncQueuedKey;

// Syncs the bar's tab bar controller on the next main-queue turn, outside the
// layout pass: adding a cap lays its bar or platter out again.
static void ApolloHolidaySnowQueueSync(UITabBar *bar) {
    if (!bar || objc_getAssociatedObject(bar, &kApolloHolidaySnowSyncQueuedKey)) return;
    id delegate = bar.delegate;
    if (![delegate isKindOfClass:UITabBarController.class]) return;
    objc_setAssociatedObject(bar, &kApolloHolidaySnowSyncQueuedKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    __weak UITabBar *weakBar = bar;
    __weak UITabBarController *controller = delegate;
    dispatch_async(dispatch_get_main_queue(), ^{
        UITabBar *strongBar = weakBar;
        if (strongBar) objc_setAssociatedObject(strongBar, &kApolloHolidaySnowSyncQueuedKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        UITabBarController *strongController = controller;
        if (strongController && sHolidaySnowCapEnabled) ApolloHolidaySnowSyncTabBar(strongController);
    });
}

// A rail button's cap hides with its pill as the button's menu opens, and fades
// back in once the menu has finished closing, when the pill shows again.
%group ApolloHolidaySnowRailMenus
%hook UIControl
- (void)contextMenuInteraction:(UIContextMenuInteraction *)interaction willDisplayMenuForConfiguration:(UIContextMenuConfiguration *)configuration animator:(id<UIContextMenuInteractionAnimating>)animator {
    %orig;
    if (!sHolidaySnowCapEnabled || !sApolloHolidaySnowRailOverlays.count) return;
    ApolloHolidaySnowRailOverlay *overlay = nil;
    UIView *pill = ApolloHolidaySnowRailPillForControl(self, &overlay);
    if (!pill) return;
    ApolloHolidaySnowRailMenu *menu = [ApolloHolidaySnowRailMenu new];
    menu.state = 1;
    ApolloHolidaySnowSetRailMenu(pill, menu);
    [overlay apollo_kick];
    [overlay apollo_tick];
}

- (void)contextMenuInteraction:(UIContextMenuInteraction *)interaction willEndForConfiguration:(UIContextMenuConfiguration *)configuration animator:(id<UIContextMenuInteractionAnimating>)animator {
    %orig;
    if (!sApolloHolidaySnowRailOverlays.count) return;
    ApolloHolidaySnowRailOverlay *overlay = nil;
    UIView *pill = ApolloHolidaySnowRailPillForControl(self, &overlay);
    ApolloHolidaySnowRailMenu *menu = ApolloHolidaySnowRailMenuOf(pill);
    if (!menu.state) return;
    menu.state = 2;
    [overlay apollo_kick];
    __weak ApolloHolidaySnowRailOverlay *weakOverlay = overlay;
    void (^ended)(void) = ^{
        // Already back if the morph was seen landing. A menu opened since has its own.
        if (menu.state != 2) return;
        menu.state = 0;
        ApolloLog(@"[HolidaySnow] Rail button cap back as the menu dismissal ended (its morph never landed)");
        ApolloHolidaySnowRailOverlay *strongOverlay = weakOverlay;
        [strongOverlay apollo_kick];
        [strongOverlay apollo_tickFadingIn:YES];
    };
    if (animator) {
        [animator addCompletion:ended];
    } else {
        ended();
    }
}
%end
%end

%group ApolloHolidaySnowTabs
%hook _TtC6Apollo22ApolloTabBarController
- (void)viewDidLayoutSubviews {
    %orig;
    if (sHolidaySnowCapEnabled) ApolloHolidaySnowQueueSync(((UITabBarController *)self).tabBar);
}
%end
%end

// Liquid Glass platters come and go, and the classic bar moves its icons when
// Icon-Only changes, with no layout from the tab bar controller.
%group ApolloHolidaySnowBars
%hook UITabBar
- (void)layoutSubviews {
    %orig;
    if (!sHolidaySnowCapEnabled) return;
    // A classic bar only needs its cap re-fitted; the tab bar controller adds it.
    if (!IsLiquidGlass() && !objc_getAssociatedObject(self, &kApolloHolidaySnowCapKey)) return;
    ApolloHolidaySnowQueueSync(self);
}
%end
%end

static UITabBar *ApolloHolidaySnowBarForPlatter(UIView *platter) {
    for (UIView *view = platter.superview; view; view = view.superview) {
        if ([view isKindOfClass:UITabBar.class]) return (UITabBar *)view;
    }
    return nil;
}

// UIKit morphs the bar into its pill and back (Hide Style Left or Right) by
// showing the incoming platter and, once the morph is over, hiding the outgoing
// one, often with no tab bar layout at either end, so these sync at both. It
// shows the incoming one at the start even when it's already showing, so every
// show counts.
%group ApolloHolidaySnowPlatters
%hook ApolloHolidaySnowPlatter
- (void)setHidden:(BOOL)hidden {
    %orig;
    if (!sHolidaySnowCapEnabled) return;
    UIView *platter = (UIView *)self;
    if (!hidden) {
        objc_setAssociatedObject(platter, &kApolloHolidaySnowPlatterShownAtKey,
                                 @(++sApolloHolidaySnowPlatterShowCount), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    ApolloHolidaySnowQueueSync(ApolloHolidaySnowBarForPlatter(platter));
}
- (void)didMoveToWindow {
    %orig;
    if (!sHolidaySnowCapEnabled) return;
    UIView *platter = (UIView *)self;
    if (platter.window && !platter.hidden) {
        objc_setAssociatedObject(platter, &kApolloHolidaySnowPlatterShownAtKey,
                                 @(++sApolloHolidaySnowPlatterShowCount), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    ApolloHolidaySnowQueueSync(ApolloHolidaySnowBarForPlatter(platter));
}
%end
%end

// UIKit retargets a morph here: the bar starts turning into the other platter,
// or back mid-morph.
%group ApolloHolidaySnowMorphTarget
%hook UITabBar
- (void)_handleCurrentMorphTargetChange {
    %orig;
    if (!sHolidaySnowCapEnabled) return;
    ApolloHolidaySnowNoteMorphStarted(self);
    ApolloHolidaySnowQueueSync(self);
}
%end
%end

// UIKit's glass morph is over, and it no longer draws the platters clipped to
// the glass.
%group ApolloHolidaySnowMorphEnd
%hook ApolloHolidaySnowFloatingProvider
- (void)morphAnimationsForHostedElementsDidEnd {
    %orig;
    if (!sHolidaySnowCapEnabled) return;
    UITabBar *bar = ((id (*)(id, SEL))objc_msgSend)(self, @selector(tabBar));
    if (![bar isKindOfClass:UITabBar.class]) return;
    objc_setAssociatedObject(bar, &kApolloHolidaySnowMorphStartedKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    ApolloHolidaySnowQueueSync(bar);
}
%end
%end

// Resuming waits a main-queue turn and brings the snowfall back as a new view:
// a stopped emitter restarted inside a screen's own dismissal (Done in Post &
// Comments' Full Screen), and now and then a turn later too (back from Gallery
// View), never drew another flake, whatever was set on it later.
static BOOL sApolloHolidaySnowResumeQueued;

static void ApolloHolidaySnowQueueResume(void) {
    if (sApolloHolidaySnowResumeQueued) return;
    sApolloHolidaySnowResumeQueued = YES;
    dispatch_async(dispatch_get_main_queue(), ^{
        sApolloHolidaySnowResumeQueued = NO;
        if (!sHolidaySnowfallEnabled) return;
        if (ApolloHolidaySnowShouldFall()) {
            for (UIWindow *window in ApolloAllWindows()) {
                [objc_getAssociatedObject(window, &kApolloHolidaySnowfallKey) removeFromSuperview];
                objc_setAssociatedObject(window, &kApolloHolidaySnowfallKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
        }
        ApolloHolidaySnowSyncAllWindows();
    });
}

%group ApolloHolidaySnowMedia
%hook _TtC6Apollo21MediaViewerController
- (void)viewWillAppear:(BOOL)animated {
    %orig;
    [sApolloHolidaySnowPausingScreens addObject:(id)self];
    if (sHolidaySnowfallEnabled) ApolloHolidaySnowSyncAllWindows();
}
- (void)viewDidDisappear:(BOOL)animated {
    %orig;
    [sApolloHolidaySnowPausingScreens removeObject:(id)self];
    if (sHolidaySnowfallEnabled) ApolloHolidaySnowQueueResume();
}
%end
%end

// The photo picker, the Files picker (Backup Settings' export, #1911) and the
// share sheet (Messages and other share extensions, #1910) draw in another
// process, and on device (seen on iOS 27.3) they ignore taps while any of the
// app's layers sits over them, even one that takes no touches. The other
// screens here draw the same way. All of them reach UIViewController's
// versions of both methods.
//
// Listed by class on purpose. The view controller UIKit hosts the other process
// in (_UISceneHostingViewController) looks like one test for them all, but the
// keyboard's suggestion bar uses it too and doesn't report disappearing when the
// keyboard closes, so typing once would leave the snow off.
static BOOL ApolloHolidaySnowPausesForController(UIViewController *controller) {
    // Gallery View's grid is all media, like the fullscreen viewer, and so is
    // its pager full screen. The pager embedded in the Duo's Post & Comments
    // column keeps the snow, which stops once that column opens it full screen.
    if ([controller isKindOfClass:ApolloGalleryViewController.class]) return YES;
    if ([controller isKindOfClass:ApolloGalleryImageViewer.class]) {
        return !((ApolloGalleryImageViewer *)controller).embedded;
    }
    if ([controller isKindOfClass:PHPickerViewController.class] ||
        [controller isKindOfClass:UIDocumentPickerViewController.class] ||
        [controller isKindOfClass:UIActivityViewController.class] ||
        [controller isKindOfClass:UIImagePickerController.class] ||
        [controller isKindOfClass:UIColorPickerViewController.class] ||
        [controller isKindOfClass:UIReferenceLibraryViewController.class] ||
        // Also the system sign-in page, a subclass.
        [controller isKindOfClass:SFSafariViewController.class] ||
        // Mail, which Apollo's own settings screens also open directly, and Messages.
        ApolloIsSystemShareComposeController(controller)) return YES;
    // Look Up and Translate in the text selection menu. Looked up each time:
    // iOS loads their frameworks on first use.
    Class lookUp = objc_getClass("DDParsecCollectionViewController");
    Class translate = objc_getClass("LTUITranslationViewController");
    return (lookUp && [controller isKindOfClass:lookUp]) || (translate && [controller isKindOfClass:translate]);
}

%group ApolloHolidaySnowPicker
%hook UIViewController
- (void)viewWillAppear:(BOOL)animated {
    %orig;
    if (!ApolloHolidaySnowPausesForController(self)) return;
    [sApolloHolidaySnowPausingScreens addObject:self];
    if (!sHolidaySnowfallEnabled) return;
    ApolloLog(@"[HolidaySnow] Paused for %@", NSStringFromClass([self class]));
    ApolloHolidaySnowSyncAllWindows();
}
- (void)viewDidDisappear:(BOOL)animated {
    %orig;
    if (!ApolloHolidaySnowPausesForController(self)) return;
    [sApolloHolidaySnowPausingScreens removeObject:self];
    if (!sHolidaySnowfallEnabled) return;
    ApolloLog(@"[HolidaySnow] Resumed after %@", NSStringFromClass([self class]));
    ApolloHolidaySnowQueueResume();
}
%end
%end

%ctor {
    sApolloHolidaySnowPausingScreens = [NSHashTable weakObjectsHashTable];
    sApolloHolidaySnowPlatterClass = objc_getClass("UIKit._UITabBarPlatterView");
    sApolloHolidaySnowRailPlatterClass = objc_getClass("UIKit._UITabBarExpansionPlatterContainer");
    if (objc_getClass("_TtC6Apollo22ApolloTabBarController")) %init(ApolloHolidaySnowTabs);
    if (objc_getClass("_TtC6Apollo21MediaViewerController")) %init(ApolloHolidaySnowMedia);
    %init(ApolloHolidaySnowPicker);
    %init(ApolloHolidaySnowBars);
    %init(ApolloHolidaySnowRailMenus);
    if (class_getInstanceMethod(UITabBar.class, @selector(_handleCurrentMorphTargetChange))) {
        %init(ApolloHolidaySnowMorphTarget);
        // The Duo's landscape provider is a subclass and inherits it.
        Class provider = objc_getClass("UIKit._UITabBarVisualProvider_Floating");
        if (class_getInstanceMethod(provider, @selector(morphAnimationsForHostedElementsDidEnd)) &&
            class_getInstanceMethod(provider, @selector(tabBar))) {
            %init(ApolloHolidaySnowMorphEnd, ApolloHolidaySnowFloatingProvider = provider);
            sApolloHolidaySnowMorphEndKnown = YES;
        }
    }
    if (sApolloHolidaySnowPlatterClass) {
        %init(ApolloHolidaySnowPlatters, ApolloHolidaySnowPlatter = sApolloHolidaySnowPlatterClass);
    }

    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    NSOperationQueue *main = NSOperationQueue.mainQueue;
    [center addObserverForName:ApolloHolidaySnowChangedNotification object:nil queue:main
                    usingBlock:^(__unused NSNotification *note) { ApolloHolidaySnowRefresh(); }];
    [center addObserverForName:UIWindowDidBecomeVisibleNotification object:nil queue:main
                    usingBlock:^(NSNotification *note) {
        if (sHolidaySnowfallEnabled) ApolloHolidaySnowSyncWindow(note.object);
    }];
    [center addObserverForName:UISceneDidActivateNotification object:nil queue:main
                    usingBlock:^(__unused NSNotification *note) {
        if (sHolidaySnowfallEnabled || sHolidaySnowCapEnabled) ApolloHolidaySnowRefresh();
    }];
    [center addObserverForName:NSProcessInfoPowerStateDidChangeNotification object:nil queue:main
                    usingBlock:^(__unused NSNotification *note) {
        if (sHolidaySnowfallEnabled) ApolloHolidaySnowSyncAllWindows();
    }];
    // Without the morph end hook, a cut-short morph shows the platter's own cap
    // early, clipped to the glass for a moment.
    ApolloLog(@"[HolidaySnow] Loaded (platter class %@, rail platter class %@, morph end hook %@)",
              sApolloHolidaySnowPlatterClass ? @"found" : @"missing",
              sApolloHolidaySnowRailPlatterClass ? @"found" : @"missing",
              sApolloHolidaySnowMorphEndKnown ? @"installed" : @"missing");
}
