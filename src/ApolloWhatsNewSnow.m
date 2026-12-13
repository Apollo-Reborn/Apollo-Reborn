// ApolloWhatsNewSnow — snowy look for the 4.2.0 What's New sheet (Ye Snow
// Guardian icon, falling snow, snow caps). See ApolloWhatsNewSnow.h for when it
// applies and how to remove it. The snowfall and caps themselves are in
// ApolloSnow, which Holiday Snow also uses.

#import "ApolloWhatsNewSnow.h"

#import "ApolloCommon.h"
#import "ApolloSnow.h"

// The snowy release (December 2026).
static NSArray<NSString *> *ApolloWhatsNewSnowVersions(void) {
    return @[ @"4.2.0" ];
}

BOOL ApolloWhatsNewSnowWantedForVersion(NSString *version) {
    return [ApolloWhatsNewSnowVersions() containsObject:version];
}

UIImage *ApolloWhatsNewSnowIcon(void) {
    // Apollo's alternate icon files for "ye-snow-guardian" (CFBundleIconFiles
    // app-icon-iphone-ye-snow-guardian, @2x/@3x), with the iPad files as a
    // fallback. imageNamed: reads Apollo's crushed PNGs and picks the scale.
    for (NSString *name in @[ @"app-icon-iphone-ye-snow-guardian",
                              @"app-icon-ipad-pro-ye-snow-guardian",
                              @"app-icon-ipad-ye-snow-guardian" ]) {
        UIImage *image = [UIImage imageNamed:name inBundle:NSBundle.mainBundle compatibleWithTraitCollection:nil];
        if (image) return image;
    }
    ApolloLog(@"[WhatsNew] Ye Snow Guardian icon missing from Apollo's bundle; keeping the app icon");
    return nil;
}

// MARK: - Snow (ApolloSnow)

UIView *ApolloWhatsNewMakeSnowfallView(void) {
    return ApolloSnowMakeSnowfallView();
}

void ApolloWhatsNewStartSnowfall(UIView *snowfallView) {
    ApolloSnowStartSnowfall(snowfallView);
}

UIView *ApolloWhatsNewAddSnowCap(UIView *target, UIView *container, CGFloat cornerRadius, BOOL compact, uint32_t seed) {
    return ApolloSnowAddCap(target, container, cornerRadius, compact, seed);
}
