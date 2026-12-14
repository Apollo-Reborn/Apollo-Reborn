// Holiday Snow (Interface > Special): light snowfall over the whole app and a
// cap of snow on the tab bar (on the Duo, on the side rail's tabs), drawn by
// ApolloSnow. Each has its own toggle, both default OFF.
//
// The snowfall is one touch-through view per app window, raised with a large
// zPosition so presented screens (added later as window subviews) stay under
// it without re-ordering subviews. It pauses while fullscreen media or the
// photo picker is up, in Low Power Mode and, inside ApolloSnow, with Reduce
// Motion on.

#import <UIKit/UIKit.h>
#import <PhotosUI/PhotosUI.h>
#import <objc/runtime.h>
#import "ApolloCommon.h"
#import "ApolloHolidaySnow.h"
#import "ApolloSnow.h"
#import "ApolloState.h"
#import "ApolloSwiftRuntime.h"
#import "UserDefaultConstants.h"

NSString *const ApolloHolidaySnowChangedNotification = @"ApolloHolidaySnowChangedNotification";

// Sparser than the What's New sheet: it sits over content people are reading.
static const CGFloat kApolloHolidaySnowDensity = 0.1;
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
// MediaViewerControllers and photo pickers on screen; weak so a leaked count
// can't pin snow off.
static NSHashTable *sApolloHolidaySnowPausingScreens;

static BOOL ApolloHolidaySnowShouldFall(void) {
    if (!sHolidaySnowfallEnabled) return NO;
    if (NSProcessInfo.processInfo.isLowPowerModeEnabled) return NO;
    return sApolloHolidaySnowPausingScreens.count == 0;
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
        ApolloSnowSetSnowfallDensity(snow, kApolloHolidaySnowDensity);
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

// Puts the cap on the Liquid Glass platters, the floating rail, or along the
// top of a classic bar. Idempotent: a cap stays while its target does.
static void ApolloHolidaySnowSyncTabBar(UITabBarController *controller) {
    UITabBar *bar = controller.tabBar;
    if (!bar) return;
    if (!sHolidaySnowCapEnabled) {
        ApolloHolidaySnowRemoveBarCap(bar);
        ApolloHolidaySnowRemovePlatterCaps(bar, @[]);
        ApolloHolidaySnowRemoveMorphCap(bar);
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
        return;
    }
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
    if (sHolidaySnowfallEnabled) ApolloHolidaySnowSyncAllWindows();
}
%end
%end

// The photo picker draws in another process, and on device (seen on iOS 27.3)
// it ignores taps while any of the app's layers sits over it, even one that
// takes no touches. It inherits both methods from UIViewController.
%group ApolloHolidaySnowPicker
%hook UIViewController
- (void)viewWillAppear:(BOOL)animated {
    %orig;
    if (![self isKindOfClass:PHPickerViewController.class]) return;
    [sApolloHolidaySnowPausingScreens addObject:self];
    if (sHolidaySnowfallEnabled) ApolloHolidaySnowSyncAllWindows();
}
- (void)viewDidDisappear:(BOOL)animated {
    %orig;
    if (![self isKindOfClass:PHPickerViewController.class]) return;
    [sApolloHolidaySnowPausingScreens removeObject:self];
    if (sHolidaySnowfallEnabled) ApolloHolidaySnowSyncAllWindows();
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
