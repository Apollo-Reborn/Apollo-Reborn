#import <UIKit/UIKit.h>

// Snowy look for the 4.2.0 What's New sheet (December 2026): the header shows
// Ye Snow Guardian (Apollo's own snowman icon) instead of the current app icon,
// snow falls gently behind the text for as long as the sheet is up, and the
// Continue button and the header icon wear a cap of snow. Only that version's
// sheet gets it, and the sheet itself is shown once per version, so each user
// sees it once. Delete this file, ApolloWhatsNewSnow.m, the Makefile line and
// the calls in ApolloWhatsNew.xm once 4.2.0 is no longer the current release.
// Keep ApolloSnow, which draws the snow here and for Holiday Snow.
// The 4.2.1 and 4.3.0 Christmas sheets (ApolloWhatsNewChristmas) snow too, using the
// snowfall and the snow caps from here, so keep this file until that one goes.
//
// Same shape as ApolloWhatsNewHalloween (3.9.0 / 4.0.1): no hooks, settings or
// global state. The overlays ignore touches and accessibility.
//
// Called from ApolloWhatsNew.xm (Objective-C++), defined in plain ObjC, so the
// declarations are wrapped in extern "C" like ApolloWhatsNew.h.
NS_ASSUME_NONNULL_BEGIN

#ifdef __cplusplus
extern "C" {
#endif

// YES only for the snowy release ("4.2.0").
BOOL ApolloWhatsNewSnowWantedForVersion(NSString *version);

// Ye Snow Guardian, the snowman icon that ships inside Apollo itself (Qi Sandor,
// Ultra pack). Read from Apollo's own bundle, which has the files on the
// standard and the Liquid Glass builds alike. nil if they're missing, so the
// caller keeps the current app icon.
UIImage *_Nullable ApolloWhatsNewSnowIcon(void);

// A full-size, touch-through view that snows. Put it behind the sheet's
// content (it sizes its emitter to its own bounds on every layout, so folds,
// rotations and detent changes keep the snow spanning the sheet), then call
// ApolloWhatsNewStartSnowfall once the sheet is on screen. With Reduce Motion
// on, it stays empty; switching Reduce Motion on while it snows clears it, and
// switching it back off starts the snow again.
UIView *ApolloWhatsNewMakeSnowfallView(void);
void ApolloWhatsNewStartSnowfall(UIView *snowfallView);

// Puts a cap of snow on `target`, a rounded rect with the given corner radius:
// a lumpy mound along its top edge that drapes over the corners and drips a
// little down its face. The cap is added to `container` (target itself when it
// doesn't clip, or a non-clipping ancestor) and pinned to target with Auto
// Layout, so it follows target's size and, when it's target's subview, its
// alpha and transform. `compact` gives a smaller mound and shorter drips for
// an icon-sized target. `seed` varies the lumps and drips.
UIView *ApolloWhatsNewAddSnowCap(UIView *target, UIView *container, CGFloat cornerRadius, BOOL compact, uint32_t seed);

#ifdef __cplusplus
}
#endif

NS_ASSUME_NONNULL_END
