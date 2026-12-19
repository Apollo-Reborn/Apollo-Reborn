// ApolloTabBarTitles — optional icon-only main navigation.
//
// Clearing a UITabBarItem's title is the public UIKit way to remove its visible
// label and, on the iOS 26 floating tab bar, lets the system choose the compact
// icon-only item layout. We keep the latest real title beside the item so the
// setting can be toggled live and so Apollo remains free to rename an item while
// its label is hidden. VoiceOver receives that real title explicitly whenever
// the item did not already provide a custom accessibility label.
//
// Pre-Liquid-Glass tab bars need the traditional six-point image adjustment to
// center an icon in the space formerly shared with its label. iOS 26 performs
// that centering itself, so its original image insets are left untouched.
//
// An iPad's top tabs keep their titles: ApolloUserAvatars draws each tab's icon
// over its name, with Liquid Glass on or off. UIKit's own icon-only top tabs
// crop the icons to circles. Only a tab bar docked at the bottom with Liquid
// Glass off (a narrow window, or iPadOS before top tabs) clears them there.

#import <UIKit/UIKit.h>
#import <objc/runtime.h>

#import "ApolloClasses.h"
#import "ApolloCommon.h"
#import "ApolloState.h"
#import "UserDefaultConstants.h"
#import "settings/ApolloSettingsGeneralTable.h"

// Apollo's native "Hide Username on Tab Bar" key + change notification are
// shared definitions in UserDefaultConstants.h (UDKeyNativeHideUsernameOnTabBar)
// — the Interface settings screen mirrors the same key.

static char kApolloTabBarItemDockedKey;
static char kApolloTabBarTitleStateCapturedKey;
static char kApolloTabBarOriginalTitleKey;
static char kApolloTabBarOriginalImageInsetsKey;
static char kApolloTabBarOriginalAccessibilityLabelKey;
static char kApolloTabBarGeneratedAccessibilityLabelKey;
static char kApolloTabBarRevealPendingKey;

// All UIKit mutations below synchronously re-enter the UITabBarItem hooks. A
// narrow guard distinguishes our apply/restore writes from Apollo's real title
// and inset updates, which must be remembered even while the labels are hidden.
static BOOL sApolloTabBarTitlesMutating = NO;

static BOOL ApolloTabBarIsPad(void) {
    return UIDevice.currentDevice.userInterfaceIdiom == UIUserInterfaceIdiomPad;
}

// Icon-Only suspends Hide Username, except on iPad, where the name stays laid
// out under the icon.
static BOOL ApolloTabBarIconOnlySuspendsHideUsername(void) {
    return sHideTabBarTitles && !ApolloTabBarIsPad();
}

static BOOL ApolloTabBarIconOnlyClearsTitle(UITabBarItem *item) {
    if (!sHideTabBarTitles) return NO;
    if (!ApolloTabBarIsPad()) return YES;
    return !IsLiquidGlass() && [objc_getAssociatedObject(item, &kApolloTabBarItemDockedKey) boolValue];
}

static void ApolloTabBarConfigureNativeUsernameSubviews(UIView *view, BOOL enabled) {
    if ([view isKindOfClass:UISwitch.class]) {
        UISwitch *toggle = (UISwitch *)view;
        BOOL nativeSettingOn = [NSUserDefaults.standardUserDefaults
            boolForKey:UDKeyNativeHideUsernameOnTabBar];
        [toggle setOn:(enabled && nativeSettingOn) animated:NO];
        toggle.enabled = enabled;
    } else if ([view isKindOfClass:UILabel.class]) {
        ((UILabel *)view).enabled = enabled;
    }
    for (UIView *subview in view.subviews) {
        ApolloTabBarConfigureNativeUsernameSubviews(subview, enabled);
    }
}

static void ApolloTabBarConfigureNativeUsernameCell(UITableViewCell *cell) {
    if (!cell) return;
    BOOL enabled = !ApolloTabBarIconOnlySuspendsHideUsername();
    ApolloTabBarConfigureNativeUsernameSubviews(cell.contentView, enabled);
    if (cell.accessoryView && ![cell.accessoryView isDescendantOfView:cell.contentView]) {
        ApolloTabBarConfigureNativeUsernameSubviews(cell.accessoryView, enabled);
        cell.accessoryView.alpha = enabled ? 1.0 : 0.5;
    }
    cell.contentView.alpha = enabled ? 1.0 : 0.5;
}

static NSNumber *ApolloRememberedHideUsernamePreference(void) {
    id value = [NSUserDefaults.standardUserDefaults
        objectForKey:UDKeyIconOnlySavedHideUsernameOnTabBar];
    return [value isKindOfClass:NSNumber.class] ? (NSNumber *)value : nil;
}

static void ApolloSetNativeHideUsernamePreference(BOOL enabled) {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    if ([defaults boolForKey:UDKeyNativeHideUsernameOnTabBar] == enabled) return;
    [defaults setBool:enabled forKey:UDKeyNativeHideUsernameOnTabBar];
    [[NSNotificationCenter defaultCenter]
        postNotificationName:ApolloNativeHideUsernameOnTabBarChangedNotification
                      object:nil];
}

void ApolloNormalizeNativeHideUsernameForIconOnlyTabBar(void) {
    if (!ApolloTabBarIconOnlySuspendsHideUsername()) return;
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    if (!ApolloRememberedHideUsernamePreference()) {
        [defaults setBool:[defaults boolForKey:UDKeyNativeHideUsernameOnTabBar]
                   forKey:UDKeyIconOnlySavedHideUsernameOnTabBar];
    }
    if (![defaults boolForKey:UDKeyNativeHideUsernameOnTabBar]) return;

    ApolloSetNativeHideUsernamePreference(NO);
    ApolloLog(@"[TabBarTitles] Suspended native Hide Username while Icon-Only is active");
}

void ApolloSetHideTabBarTitlesEnabled(BOOL enabled) {
    BOOL wasEnabled = sHideTabBarTitles;
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    if (enabled && !wasEnabled) {
        [defaults setBool:[defaults boolForKey:UDKeyNativeHideUsernameOnTabBar]
                   forKey:UDKeyIconOnlySavedHideUsernameOnTabBar];
    }

    sHideTabBarTitles = enabled;
    [defaults setBool:enabled forKey:UDKeyHideTabBarTitles];
    if (enabled) {
        ApolloNormalizeNativeHideUsernameForIconOnlyTabBar();
    } else {
        NSNumber *remembered = ApolloRememberedHideUsernamePreference();
        if (wasEnabled && remembered) {
            BOOL restore = remembered.boolValue;
            [defaults removeObjectForKey:UDKeyIconOnlySavedHideUsernameOnTabBar];
            ApolloSetNativeHideUsernamePreference(restore);
            ApolloLog(@"[TabBarTitles] Restored native Hide Username preference=%d", restore);
        } else if (!wasEnabled) {
            // Clean up a stale snapshot without changing the live native value.
            [defaults removeObjectForKey:UDKeyIconOnlySavedHideUsernameOnTabBar];
        }
    }
    [[NSNotificationCenter defaultCenter]
        postNotificationName:ApolloTabBarTitlesChangedNotification
                      object:nil];
}

static id ApolloTabBarNullableValue(id value) {
    return value ?: NSNull.null;
}

static id ApolloTabBarUnwrapNullableValue(id value) {
    return value == NSNull.null ? nil : value;
}

static BOOL ApolloTabBarTitleStateWasCaptured(UITabBarItem *item) {
    return [objc_getAssociatedObject(item, &kApolloTabBarTitleStateCapturedKey) boolValue];
}

static void ApolloTabBarCaptureTitleStateIfNeeded(UITabBarItem *item) {
    if (!item || ApolloTabBarTitleStateWasCaptured(item)) return;

    objc_setAssociatedObject(item, &kApolloTabBarTitleStateCapturedKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(item, &kApolloTabBarOriginalTitleKey,
                             ApolloTabBarNullableValue(item.title), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(item, &kApolloTabBarOriginalImageInsetsKey,
                             [NSValue valueWithUIEdgeInsets:item.imageInsets], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(item, &kApolloTabBarOriginalAccessibilityLabelKey,
                             ApolloTabBarNullableValue(item.accessibilityLabel), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static NSString *ApolloTabBarStoredTitle(UITabBarItem *item) {
    return ApolloTabBarUnwrapNullableValue(objc_getAssociatedObject(item, &kApolloTabBarOriginalTitleKey));
}

static UIEdgeInsets ApolloTabBarIconOnlyInsets(UIEdgeInsets originalInsets) {
    if (IsLiquidGlass()) return originalInsets;
    return UIEdgeInsetsMake(originalInsets.top + 6.0,
                            originalInsets.left,
                            originalInsets.bottom - 6.0,
                            originalInsets.right);
}

static void ApolloTabBarPreserveAccessibilityName(UITabBarItem *item, NSString *title) {
    if (!item || title.length == 0 || item.accessibilityLabel.length > 0) return;

    item.accessibilityLabel = title;
    objc_setAssociatedObject(item, &kApolloTabBarGeneratedAccessibilityLabelKey,
                             @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

// Returns YES when it put an item's hidden title back.
static BOOL ApolloTabBarApplyIconOnlyToItem(UITabBarItem *item) {
    if (!item) return NO;

    if (!ApolloTabBarIconOnlyClearsTitle(item)) {
        if (!ApolloTabBarTitleStateWasCaptured(item)) return NO;

        NSString *storedTitle = ApolloTabBarStoredTitle(item);
        NSValue *storedInsets = objc_getAssociatedObject(item, &kApolloTabBarOriginalImageInsetsKey);
        BOOL generatedAccessibilityLabel =
            [objc_getAssociatedObject(item, &kApolloTabBarGeneratedAccessibilityLabelKey) boolValue];
        id originalAccessibilityValue =
            objc_getAssociatedObject(item, &kApolloTabBarOriginalAccessibilityLabelKey);

        sApolloTabBarTitlesMutating = YES;
        item.title = storedTitle;
        if (storedInsets) item.imageInsets = storedInsets.UIEdgeInsetsValue;
        // Only undo the label we generated. If another component replaced it
        // while icon-only mode was active, that newer explicit label wins.
        if (generatedAccessibilityLabel &&
            (item.accessibilityLabel.length == 0 || [item.accessibilityLabel isEqualToString:storedTitle])) {
            item.accessibilityLabel = ApolloTabBarUnwrapNullableValue(originalAccessibilityValue);
        }
        sApolloTabBarTitlesMutating = NO;

        objc_setAssociatedObject(item, &kApolloTabBarTitleStateCapturedKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(item, &kApolloTabBarOriginalTitleKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(item, &kApolloTabBarOriginalImageInsetsKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(item, &kApolloTabBarOriginalAccessibilityLabelKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(item, &kApolloTabBarGeneratedAccessibilityLabelKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return YES;
    }

    ApolloTabBarCaptureTitleStateIfNeeded(item);
    NSString *storedTitle = ApolloTabBarStoredTitle(item);
    NSValue *storedInsets = objc_getAssociatedObject(item, &kApolloTabBarOriginalImageInsetsKey);
    ApolloTabBarPreserveAccessibilityName(item, storedTitle);

    sApolloTabBarTitlesMutating = YES;
    item.title = nil;
    if (storedInsets && !IsLiquidGlass()) {
        item.imageInsets = ApolloTabBarIconOnlyInsets(storedInsets.UIEdgeInsetsValue);
    }
    sApolloTabBarTitlesMutating = NO;
    return NO;
}

static BOOL ApolloTabBarLayerHasFilterNamed(CALayer *layer, NSString *name) {
    for (id filter in layer.filters) {
        if ([[filter valueForKey:@"name"] isEqual:name]) return YES;
    }
    return NO;
}

// When the open Duo's side rail turns back into the bottom bar, UIKit brings
// each tab's label in (alpha 0 -> 1, blur -> 0) only if its item has a title
// at that moment, and never looks again. With Icon-Only on the titles are
// empty then, so after Icon-Only is turned off the labels stay hidden until
// the next rotation. A label holder is otherwise always at alpha 1 with no
// blur, empty title or not, so put back any that the rail left hidden. Only
// the bar's own platter: while the bar opens, the minimized pill (the plain
// _UITabBarPlatterView next to it) still holds its tab with the label hidden
// on purpose.
static NSUInteger ApolloTabBarRevealFadedTitles(UITabBar *tabBar) {
    if (!ApolloClassUITabBarItemPlatterView) return 0;
    NSUInteger revealed = 0;
    NSMutableArray<UIView *> *pending = [NSMutableArray array];
    for (UIView *child in tabBar.subviews) {
        if ([child isKindOfClass:ApolloClassUITabBarItemPlatterView]) [pending addObject:child];
    }
    while (pending.count) {
        UIView *view = pending.lastObject;
        [pending removeLastObject];
        if (view.alpha < 0.01 && strstr(object_getClassName(view), "TitleWrapperView")) {
            view.alpha = 1.0;
            if (ApolloTabBarLayerHasFilterNamed(view.layer, @"gaussianBlur")) {
                [view.layer setValue:@0 forKeyPath:@"filters.gaussianBlur.inputRadius"];
            }
            revealed++;
            continue;
        }
        [pending addObjectsFromArray:view.subviews];
    }
    return revealed;
}

// Shows the labels only on a bar known to be expanded. A minimized or morphing
// one hides its labels on purpose, so remember it and finish when UIKit reports
// the bar expanded (_handleCurrentMorphTargetChange below).
static void ApolloTabBarRevealOrDefer(UITabBar *tabBar) {
    BOOL known = NO;
    NSInteger morph = ApolloTabBarVisualMorphTarget(tabBar, &known);
    BOOL defer = known && morph != 0;
    objc_setAssociatedObject(tabBar, &kApolloTabBarRevealPendingKey,
                             defer ? @YES : nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (defer) {
        ApolloLog(@"[TabBarTitles] Bar not expanded (morph target %ld), showing labels when it opens",
                  (long)morph);
        return;
    }
    if (!known) return;
    NSUInteger revealed = ApolloTabBarRevealFadedTitles(tabBar);
    if (revealed > 0) {
        ApolloLog(@"[TabBarTitles] Showed %lu label(s) UIKit left hidden after the side rail",
                  (unsigned long)revealed);
    }
}

static void ApolloTabBarApplyIconOnlyToBar(UITabBar *tabBar) {
    // While an iPad shows its tabs at the top, the tab bar that owns the items
    // isn't in a window.
    NSNumber *docked = tabBar.window ? @YES : nil;
    BOOL restoredTitles = NO;
    for (UITabBarItem *item in tabBar.items) {
        objc_setAssociatedObject(item, &kApolloTabBarItemDockedKey, docked, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        if (ApolloTabBarApplyIconOnlyToItem(item)) restoredTitles = YES;
    }
    if (!restoredTitles) return;
    ApolloTabBarRevealOrDefer(tabBar);
}

static NSUInteger ApolloTabBarApplyToViewTree(UIView *view) {
    if (!view) return 0;
    NSUInteger barCount = 0;
    if ([view isKindOfClass:UITabBar.class]) {
        ApolloTabBarApplyIconOnlyToBar((UITabBar *)view);
        barCount++;
    }
    for (UIView *subview in view.subviews) {
        barCount += ApolloTabBarApplyToViewTree(subview);
    }
    return barCount;
}

static void ApolloTabBarRefreshVisibleBars(NSString *reason) {
    dispatch_async(dispatch_get_main_queue(), ^{
        NSUInteger barCount = 0;
        for (UIWindow *window in ApolloAllWindows()) {
            if (!window.hidden && window.alpha > 0.01) {
                barCount += ApolloTabBarApplyToViewTree(window);
            }
        }
        ApolloLog(@"[TabBarTitles] %@ labels on %lu visible tab bar(s) (%@)",
                  sHideTabBarTitles ? @"Hid" : @"Restored",
                  (unsigned long)barCount,
                  reason ?: @"refresh");
    });
}

%hook UITabBarItem

- (void)setTitle:(NSString *)title {
    if (sApolloTabBarTitlesMutating) {
        %orig(title);
        return;
    }

    if (!ApolloTabBarIconOnlyClearsTitle(self)) {
        // An off-screen item may have missed the live window walk. Restore its
        // other state before accepting Apollo's newest title.
        if (ApolloTabBarTitleStateWasCaptured(self)) {
            ApolloTabBarApplyIconOnlyToItem(self);
        }
        %orig(title);
        return;
    }

    ApolloTabBarCaptureTitleStateIfNeeded(self);
    NSString *previousStoredTitle = ApolloTabBarStoredTitle(self);
    objc_setAssociatedObject(self, &kApolloTabBarOriginalTitleKey,
                             ApolloTabBarNullableValue(title), OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    BOOL generatedAccessibilityLabel =
        [objc_getAssociatedObject(self, &kApolloTabBarGeneratedAccessibilityLabelKey) boolValue];
    if (generatedAccessibilityLabel &&
        (self.accessibilityLabel.length == 0 || [self.accessibilityLabel isEqualToString:previousStoredTitle])) {
        self.accessibilityLabel = title;
    } else {
        ApolloTabBarPreserveAccessibilityName(self, title);
    }
    %orig(nil);
}

- (void)setImageInsets:(UIEdgeInsets)imageInsets {
    if (sApolloTabBarTitlesMutating) {
        %orig(imageInsets);
        return;
    }

    if (!ApolloTabBarIconOnlyClearsTitle(self)) {
        if (ApolloTabBarTitleStateWasCaptured(self)) {
            ApolloTabBarApplyIconOnlyToItem(self);
        }
        %orig(imageInsets);
        return;
    }

    ApolloTabBarCaptureTitleStateIfNeeded(self);
    objc_setAssociatedObject(self, &kApolloTabBarOriginalImageInsetsKey,
                             [NSValue valueWithUIEdgeInsets:imageInsets], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    %orig(ApolloTabBarIconOnlyInsets(imageInsets));
}

%end

%hook UITabBar

- (void)didMoveToWindow {
    %orig;
    ApolloTabBarApplyIconOnlyToBar(self);
}

- (void)setItems:(NSArray<UITabBarItem *> *)items animated:(BOOL)animated {
    %orig(items, animated);
    ApolloTabBarApplyIconOnlyToBar(self);
}

%end

// iOS 26 and later (private): UIKit calls this when the bar starts to minimize
// or expand.
%group ApolloTabBarTitlesMorph
%hook UITabBar

- (void)_handleCurrentMorphTargetChange {
    %orig;
    if (!objc_getAssociatedObject(self, &kApolloTabBarRevealPendingKey)) return;
    // Icon-Only is back on for this bar's tabs: their labels stay hidden.
    if (ApolloTabBarIconOnlyClearsTitle(self.items.firstObject)) {
        objc_setAssociatedObject(self, &kApolloTabBarRevealPendingKey, nil,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return;
    }
    ApolloTabBarRevealOrDefer(self);
}

%end
%end

%ctor {
    %init;
    if (class_getInstanceMethod(UITabBar.class, @selector(_handleCurrentMorphTargetChange))) {
        %init(ApolloTabBarTitlesMorph);
        ApolloLog(@"[TabBarTitles] Morph target hook installed (labels wait for a minimized bar to open)");
    }

    // Fail-soft fallback: the native row is normally hidden after being moved
    // to Interface. If Apollo's table shape changes and the hide matcher stops
    // finding it, keep the duplicate coherent while Icon-Only is active.
    ApolloGeneralTableConfigureNativeRow(@"Hide Username on Tab Bar",
        ^(__unused UIViewController *vc, UITableViewCell *cell) {
            ApolloTabBarConfigureNativeUsernameCell(cell);
        });

    [[NSNotificationCenter defaultCenter]
        addObserverForName:ApolloTabBarTitlesChangedNotification
                    object:nil
                     queue:NSOperationQueue.mainQueue
                usingBlock:^(__unused NSNotification *notification) {
        ApolloNormalizeNativeHideUsernameForIconOnlyTabBar();
        ApolloGeneralTableRefreshNativeRowConfigurations();
        ApolloTabBarRefreshVisibleBars(@"setting changed");
    }];

    // A settings restore or another native caller can try to re-enable the
    // narrower username option. Icon-only mode wins while active; refresh the
    // fail-soft native row too in case it could not be hidden.
    [[NSNotificationCenter defaultCenter]
        addObserverForName:ApolloNativeHideUsernameOnTabBarChangedNotification
                    object:nil
                     queue:NSOperationQueue.mainQueue
                usingBlock:^(__unused NSNotification *notification) {
        ApolloNormalizeNativeHideUsernameForIconOnlyTabBar();
        ApolloGeneralTableRefreshNativeRowConfigurations();
    }];
}
