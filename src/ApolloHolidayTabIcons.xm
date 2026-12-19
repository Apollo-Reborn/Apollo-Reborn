// ApolloHolidayTabIcons — Theme Manager > Reborn Themes > Holiday > Tab Bar Icons.
//
// Swaps the five tab icons for bundled full-color holiday art: a gift
// (Posts), a stocking (Inbox), a snowman (Profile), a magnifier with a
// candy-cane handle (Search) and a wreath (Settings). Like the Holiday feed
// icons, they keep their dark outline in Light and Dark Mode.
//   - The items' image setters are wrapped: whatever Apollo installs is kept
//     as the original and the holiday icon goes in instead, so Apollo's own
//     refreshes can't put its icons back. Turning the setting off restores
//     the originals.
//   - Classic bar: unselected tabs get a faded copy so the selected tab
//     stands out.
//   - Liquid Glass: the selection bubble marks the selected tab, so every tab
//     shows the full icon. iOS 26 grays unselected icons (its "monochromatic
//     treatment"); the profile picture icon's clamp in ApolloUserAvatars.xm
//     keeps that off these icons too.
//   - iPad Layout: the sidebar's rows show the icons too (its top tabs are
//     text only).
//   - The profile picture tab icon wins over the snowman.

#import "ApolloHolidayTabIcons.h"

#import <objc/runtime.h>

#import "ApolloCommon.h"
#import "ApolloDuoRail.h"
#import "ApolloState.h"
#import "UserDefaultConstants.h"
#import "ipad/ApolloPaneSidebar.h"

#define HolidayTabIconsLog(fmt, ...) ApolloLog(@"[HolidayTabIcons] " fmt, ##__VA_ARGS__)

// Apollo's tab order.
typedef NS_ENUM(NSInteger, ApolloHolidayTab) {
    ApolloHolidayTabPosts,
    ApolloHolidayTabInbox,
    ApolloHolidayTabProfile,
    ApolloHolidayTabSearch,
    ApolloHolidayTabSettings,
    ApolloHolidayTabCount,
};

// The profile picture icon's size.
static const CGFloat kApolloHolidayTabIconSide = 30.0;
// Apollo's tab assets. The iPad sidebar sizes its rows to the image, so a
// bigger one makes them taller than the Subreddits row.
static const CGFloat kApolloHolidaySidebarIconSide = 26.0;
static const CGFloat kApolloHolidayTabIconFadedAlpha = 0.5;

static char kApolloHolidayTabKey;                 // the tab index of an item this module manages
static char kApolloHolidayOriginalImageKey;
static char kApolloHolidayOriginalSelectedImageKey;
static char kApolloHolidayImageKey;               // marks images drawn here
static char kApolloHolidayInstalledKey;           // YES while an item shows our icon

// The bitmaps behind every icon. UITabBarItem's getters hand out copies that
// drop the mark but share the bitmap, so an item's image is ours when its
// CGImage is one of these.
static NSHashTable *sApolloHolidayBitmaps;

// Each tab's icon as a coarse one-bit silhouette, for a copy that UIKit resized
// or redrew: its bitmap is new, but its shape still matches. Apollo's own icons
// are framed and shaped differently, so they never come close.
static const size_t kApolloHolidaySilhouetteSide = 16;
static NSData *sApolloHolidaySilhouettes[ApolloHolidayTabCount];

static NSData *ApolloHolidaySilhouette(UIImage *image) {
    CGImageRef bitmap = image.CGImage;
    if (!bitmap) return nil;
    const size_t side = kApolloHolidaySilhouetteSide;
    uint8_t alpha[side * side] = {0};
    CGContextRef context = CGBitmapContextCreate(alpha, side, side, 8, side, NULL, (CGBitmapInfo)kCGImageAlphaOnly);
    if (!context) return nil;
    CGContextDrawImage(context, CGRectMake(0, 0, side, side), bitmap);
    CGContextRelease(context);
    uint8_t bits[side * side / 8] = {0};
    for (size_t i = 0; i < side * side; i++) {
        if (alpha[i] > 64) bits[i / 8] |= (uint8_t)(1 << (i % 8));
    }
    return [NSData dataWithBytes:bits length:sizeof bits];
}

static BOOL ApolloHolidayMatchesSilhouette(UIImage *image, NSInteger tab) {
    NSData *ours = tab >= 0 && tab < ApolloHolidayTabCount ? sApolloHolidaySilhouettes[tab] : nil;
    NSData *theirs = ours ? ApolloHolidaySilhouette(image) : nil;
    if (theirs.length != ours.length || !ours.length) return NO;
    const uint8_t *a = (const uint8_t *)ours.bytes, *b = (const uint8_t *)theirs.bytes;
    NSUInteger differing = 0;
    for (NSUInteger i = 0; i < ours.length; i++) differing += __builtin_popcount(a[i] ^ b[i]);
    // Resampling moves a few edge pixels; a different icon differs by dozens.
    return differing <= 12;
}

#pragma mark - Drawing

static UIImage *ApolloHolidayRender(ApolloHolidayTab tab, BOOL faded, CGFloat side) {
    static NSString *const names[ApolloHolidayTabCount] = {
        @"Posts", @"Inbox", @"Profile", @"Search", @"Settings"
    };
    NSString *name = [NSString stringWithFormat:@"holiday-tab-%@", names[tab]];
    NSString *path = ApolloBundledResourcePath(name, @"png");
    UIImage *source = path.length ? [UIImage imageWithContentsOfFile:path] : nil;
    if (!source) return nil;

    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(side, side)];
    UIImage *image = [renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
        CGContextSetInterpolationQuality(context.CGContext, kCGInterpolationHigh);
        [source drawInRect:CGRectMake(0, 0, side, side)
                 blendMode:kCGBlendModeNormal
                     alpha:faded ? kApolloHolidayTabIconFadedAlpha : 1.0];
    }];
    image = [image imageWithRenderingMode:UIImageRenderingModeAlwaysOriginal];
    objc_setAssociatedObject(image, &kApolloHolidayImageKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return image;
}

// A tab's icon, drawn once per size. Main thread only.
static UIImage *ApolloHolidayIconOfSide(ApolloHolidayTab tab, BOOL faded, CGFloat side) {
    static NSMutableDictionary<NSNumber *, UIImage *> *icons;
    if (!icons) icons = [NSMutableDictionary dictionary];
    NSNumber *key = @(side * 100 + tab * 2 + (faded ? 1 : 0));
    UIImage *icon = icons[key];
    if (!icon) {
        icon = ApolloHolidayRender(tab, faded, side);
        if (!icon) return nil;
        if (!sApolloHolidayBitmaps) sApolloHolidayBitmaps = [NSHashTable hashTableWithOptions:NSPointerFunctionsObjectPointerPersonality];
        [sApolloHolidayBitmaps addObject:(__bridge id)icon.CGImage];
        if (!sApolloHolidaySilhouettes[tab]) sApolloHolidaySilhouettes[tab] = ApolloHolidaySilhouette(icon);
        icons[key] = icon;
        HolidayTabIconsLog(@"drew tab %ld%@ at %.0f pt", (long)tab, faded ? @" faded" : @"", side);
    }
    return icon;
}

static UIImage *ApolloHolidayIcon(ApolloHolidayTab tab, BOOL faded) {
    return ApolloHolidayIconOfSide(tab, faded, kApolloHolidayTabIconSide);
}

#pragma mark - Items

static NSNumber *ApolloHolidayItemTab(UITabBarItem *item) {
    return item ? objc_getAssociatedObject(item, &kApolloHolidayTabKey) : nil;
}

// The profile picture icon (ApolloUserAvatars.xm) owns the item while it shows.
static BOOL ApolloHolidayItemShowsAvatar(UITabBarItem *item) {
    return [objc_getAssociatedObject(item, @selector(apollo_profileTabAvatarIconActive)) boolValue];
}

BOOL ApolloHolidayTabIconsImageIsOurs(UIImage *image) {
    return image && [objc_getAssociatedObject(image, &kApolloHolidayImageKey) boolValue];
}

// Also catches a copy UIKit made of the tab's icon. Only for tab items: the
// image view hot path reads the mark alone.
static BOOL ApolloHolidayImageComesFromUs(UIImage *image, NSInteger tab) {
    if (!image) return NO;
    if (ApolloHolidayTabIconsImageIsOurs(image)) return YES;
    CGImageRef bitmap = sApolloHolidayBitmaps.count ? image.CGImage : NULL;
    if (bitmap && [sApolloHolidayBitmaps containsObject:(__bridge id)bitmap]) return YES;
    return ApolloHolidayMatchesSilhouette(image, tab);
}

static void ApolloHolidaySetInstalled(UITabBarItem *item, BOOL installed) {
    objc_setAssociatedObject(item, &kApolloHolidayInstalledKey, installed ? @YES : nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

BOOL ApolloHolidayTabIconsShowOnItem(UITabBarItem *item) {
    return sHolidayTabIconsEnabled && ApolloHolidayItemTab(item) && !ApolloHolidayItemShowsAvatar(item);
}

UIImage *ApolloHolidayTabIconsGlassImageForItem(UITabBarItem *item) {
    if (!IsLiquidGlass() || !ApolloHolidayTabIconsShowOnItem(item)) return nil;
    return ApolloHolidayIcon((ApolloHolidayTab)ApolloHolidayItemTab(item).integerValue, NO);
}

// What an item's image setter installs: the holiday icon while it shows,
// otherwise Apollo's image, which is remembered as it arrives.
static UIImage *ApolloHolidayImageForSetter(UITabBarItem *item, UIImage *image, BOOL selected) {
    NSNumber *tab = ApolloHolidayItemTab(item);
    if (!tab) return image;
    if (ApolloHolidayItemShowsAvatar(item)) {
        ApolloHolidaySetInstalled(item, NO);
        return image;
    }

    const void *key = selected ? &kApolloHolidayOriginalSelectedImageKey : &kApolloHolidayOriginalImageKey;
    BOOL ours = ApolloHolidayImageComesFromUs(image, tab.integerValue);
    if (!ours) objc_setAssociatedObject(item, key, image, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    ApolloHolidaySetInstalled(item, sHolidayTabIconsEnabled);
    if (sHolidayTabIconsEnabled) {
        // Liquid Glass shows every tab at full strength; its bubble marks the selected one.
        BOOL faded = !IsLiquidGlass() && !selected;
        return ApolloHolidayIcon((ApolloHolidayTab)tab.integerValue, faded) ?: image;
    }
    // Off: never leave a holiday icon behind (the profile picture icon can
    // hand one back when it restores what it replaced).
    if (!ours) return image;
    UIImage *original = objc_getAssociatedObject(item, key);
    if (!original && !selected) HolidayTabIconsLog(@"no original image to restore for tab %@", tab);
    return original ?: image;
}

// iPad Layout's sidebar tabs report no viewControllers; the pane keeps
// Apollo's five roots.
static void ApolloHolidaySyncTabBarController(UITabBarController *tabs, NSString *reason) {
    if (![tabs isKindOfClass:UITabBarController.class]) return;
    NSArray<UIViewController *> *controllers = ApolloPaneSidebarRootControllers(tabs) ?: tabs.viewControllers;
    if (controllers.count != ApolloHolidayTabCount) {
        HolidayTabIconsLog(@"skipped (%@): %lu tabs", reason, (unsigned long)controllers.count);
        return;
    }

    NSUInteger changed = 0;
    for (NSInteger index = 0; index < ApolloHolidayTabCount; index++) {
        UITabBarItem *item = controllers[index].tabBarItem;
        if (!item) continue;
        if (!ApolloHolidayItemTab(item)) {
            if (!sHolidayTabIconsEnabled) continue;
            objc_setAssociatedObject(item, &kApolloHolidayTabKey, @(index), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        BOOL wantsOurs = ApolloHolidayTabIconsShowOnItem(item);
        BOOL installed = [objc_getAssociatedObject(item, &kApolloHolidayInstalledKey) boolValue];
        if (wantsOurs && !installed) {
            // The setter hooks below keep Apollo's image and put the holiday icon in.
            item.image = item.image;
            item.selectedImage = item.selectedImage;
            changed++;
        } else if (!wantsOurs && installed) {
            // Straight from what was kept: the image showing now can be a copy
            // of ours that nothing marks any more.
            UIImage *original = objc_getAssociatedObject(item, &kApolloHolidayOriginalImageKey);
            UIImage *selectedOriginal = objc_getAssociatedObject(item, &kApolloHolidayOriginalSelectedImageKey);
            if (original) item.image = original;
            item.selectedImage = selectedOriginal;  // nil when Apollo never set one
            if (!original) HolidayTabIconsLog(@"no original image to restore for tab %ld", (long)index);
            changed++;
        }
        // Also when nothing changed: a rebuilt sidebar copied the tab bar's size.
        ApolloPaneSidebarSetTabImage(item, wantsOurs
            ? ApolloHolidayIconOfSide((ApolloHolidayTab)ApolloHolidayItemTab(item).integerValue, NO,
                                      kApolloHolidaySidebarIconSide) ?: item.image
            : item.image);
    }
    if (changed) {
        ApolloDuoRailRefreshGlyphs();
        HolidayTabIconsLog(@"%@: %@ on %lu tab(s)", reason, sHolidayTabIconsEnabled ? @"installed" : @"restored", (unsigned long)changed);
    }
}

// Every window's tab bar: an iPad can have several.
static void ApolloHolidaySyncTabBars(NSString *reason) {
    NSMutableArray<UIViewController *> *synced = [NSMutableArray array];
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        UIViewController *tabs = ApolloMainTabBarControllerForScene((UIWindowScene *)scene);
        if (!tabs || [synced indexOfObjectIdenticalTo:tabs] != NSNotFound) continue;
        [synced addObject:tabs];
        ApolloHolidaySyncTabBarController((UITabBarController *)tabs, reason);
    }
}

void ApolloHolidayTabIconsApplyToTabBarController(UITabBarController *tabs) {
    if (sHolidayTabIconsEnabled) ApolloHolidaySyncTabBarController(tabs, @"tabs rebuilt");
}

void ApolloHolidayTabIconsSetEnabled(BOOL enabled) {
    if (sHolidayTabIconsEnabled == enabled) return;
    sHolidayTabIconsEnabled = enabled;
    [NSUserDefaults.standardUserDefaults setBool:enabled forKey:UDKeyHolidayTabIconsEnabled];
    ApolloHolidaySyncTabBars(@"setting changed");
}

#pragma mark - Hooks

%hook UITabBarItem

- (void)setImage:(UIImage *)image {
    %orig(ApolloHolidayImageForSetter((UITabBarItem *)self, image, NO));
}

- (void)setSelectedImage:(UIImage *)selectedImage {
    %orig(ApolloHolidayImageForSetter((UITabBarItem *)self, selectedImage, YES));
}

%end

%hook UITabBar

// The main tab bar arriving, and new items (Apollo can replace a tab's item).
- (void)didMoveToWindow {
    %orig;
    if (!sHolidayTabIconsEnabled || !((UIView *)self).window) return;
    dispatch_async(dispatch_get_main_queue(), ^{ ApolloHolidaySyncTabBars(@"tab bar in window"); });
}

- (void)setItems:(NSArray<UITabBarItem *> *)items animated:(BOOL)animated {
    %orig;
    if (!sHolidayTabIconsEnabled) return;
    dispatch_async(dispatch_get_main_queue(), ^{ ApolloHolidaySyncTabBars(@"items changed"); });
}

%end

%ctor {
    %init;
    HolidayTabIconsLog(@"module loaded (%@)", sHolidayTabIconsEnabled ? @"on" : @"off");
}
