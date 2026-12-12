// Holiday Snow (Interface > Special): light snowfall over the whole app, drawn
// by ApolloSnow. Default OFF.
//
// The snowfall is one touch-through view per app window, raised with a large
// zPosition so presented screens (added later as window subviews) stay under
// it without re-ordering subviews. It pauses while fullscreen media is up, in
// Low Power Mode and, inside ApolloSnow, with Reduce Motion on.

#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import "ApolloCommon.h"
#import "ApolloHolidaySnow.h"
#import "ApolloSnow.h"
#import "ApolloState.h"
#import "UserDefaultConstants.h"

NSString *const ApolloHolidaySnowChangedNotification = @"ApolloHolidaySnowChangedNotification";

// Sparser than the What's New sheet: it sits over content people are reading.
static const CGFloat kApolloHolidaySnowDensity = 0.1;

static char kApolloHolidaySnowfallKey;

// MediaViewerControllers on screen; weak so a leaked count can't pin snow off.
static NSHashTable *sApolloHolidaySnowMediaViewers;

static BOOL ApolloHolidaySnowShouldFall(void) {
    if (!sHolidaySnowfallEnabled) return NO;
    if (NSProcessInfo.processInfo.isLowPowerModeEnabled) return NO;
    return sApolloHolidaySnowMediaViewers.count == 0;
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
    if (ApolloHolidaySnowShouldFall()) {
        ApolloSnowStartSnowfall(snow);
    } else {
        ApolloSnowStopSnowfall(snow);
    }
}

static void ApolloHolidaySnowSyncAllWindows(void) {
    for (UIWindow *window in ApolloAllWindows()) ApolloHolidaySnowSyncWindow(window);
}

void ApolloHolidaySnowSetSnowfallEnabled(BOOL enabled) {
    sHolidaySnowfallEnabled = enabled;
    [NSUserDefaults.standardUserDefaults setBool:enabled forKey:UDKeyHolidaySnowfallEnabled];
    [NSNotificationCenter.defaultCenter postNotificationName:ApolloHolidaySnowChangedNotification object:nil];
}

static void ApolloHolidaySnowRefresh(void) {
    ApolloHolidaySnowSyncAllWindows();
}

%group ApolloHolidaySnowMedia
%hook _TtC6Apollo21MediaViewerController
- (void)viewWillAppear:(BOOL)animated {
    %orig;
    [sApolloHolidaySnowMediaViewers addObject:(id)self];
    if (sHolidaySnowfallEnabled) ApolloHolidaySnowSyncAllWindows();
}
- (void)viewDidDisappear:(BOOL)animated {
    %orig;
    [sApolloHolidaySnowMediaViewers removeObject:(id)self];
    if (sHolidaySnowfallEnabled) ApolloHolidaySnowSyncAllWindows();
}
%end
%end

%ctor {
    sApolloHolidaySnowMediaViewers = [NSHashTable weakObjectsHashTable];
    if (objc_getClass("_TtC6Apollo21MediaViewerController")) %init(ApolloHolidaySnowMedia);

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
        if (sHolidaySnowfallEnabled) ApolloHolidaySnowRefresh();
    }];
    [center addObserverForName:NSProcessInfoPowerStateDidChangeNotification object:nil queue:main
                    usingBlock:^(__unused NSNotification *note) {
        if (sHolidaySnowfallEnabled) ApolloHolidaySnowSyncAllWindows();
    }];
    ApolloLog(@"[HolidaySnow] Loaded");
}
