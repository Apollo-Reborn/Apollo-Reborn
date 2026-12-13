#import <UIKit/UIKit.h>

// Christmas look for the 4.2.1 What's New sheet (December 2026): the header
// shows Santapollo (Apollo's own Santa icon), the accent turns Christmas red
// with the row icons alternating red and green, a string of twinkling lights
// hangs across the top of the sheet, snow falls behind the text and caps the
// icon and the Continue button (ApolloWhatsNewSnow), and once the header lands
// Santa's sleigh and reindeer swoop around the sheet, trailing sparkles, and
// fly off the far edge. Only that version's sheet gets it: once after updating,
// and again whenever it's reopened from Settings → What's New. Delete this file,
// ApolloWhatsNewChristmas.m, the Makefile line and the calls in
// ApolloWhatsNew.xm once 4.2.1 is no longer the current release.
//
// Same shape as ApolloWhatsNewHalloween (3.9.0 / 4.0.1) and ApolloWhatsNewSnow
// (4.2.0): no hooks, settings or global state. Every overlay ignores touches
// and accessibility. With Reduce Motion on, the lights stay lit without
// twinkling and the sleigh doesn't fly.
//
// Called from ApolloWhatsNew.xm (Objective-C++), defined in plain ObjC, so the
// declarations are wrapped in extern "C" like ApolloWhatsNew.h.
NS_ASSUME_NONNULL_BEGIN

#ifdef __cplusplus
extern "C" {
#endif

// YES only for the Christmas release ("4.2.1").
BOOL ApolloWhatsNewChristmasWantedForVersion(NSString *version);

// Santapollo, the Santa icon that ships inside Apollo itself. Read from
// Apollo's own bundle, which has the files on the standard and the Liquid Glass
// builds alike. nil if they're missing, so the caller keeps the current app icon.
UIImage *_Nullable ApolloWhatsNewChristmasIcon(void);

// Christmas red for the Continue button and every other row icon. A dynamic
// color, a shade lighter in Dark Mode.
UIColor *ApolloWhatsNewChristmasAccent(void);

// The evergreen used for the other row icons. Dynamic like the accent.
UIColor *ApolloWhatsNewChristmasGreen(void);

// A touch-through strip of Christmas lights on a drooping wire. Pin it across
// the top of the sheet; it redraws its swags whenever its width changes (folds,
// rotations, detent changes). The bulbs twinkle unless Reduce Motion is on, and
// follow it if it's switched while the sheet is up.
UIView *ApolloWhatsNewMakeChristmasLightsView(void);

// Recommended height for the lights strip.
CGFloat ApolloWhatsNewChristmasLightsHeight(void);

// Santa's sleigh and four reindeer fly in from the left edge of hostView after
// `delay` seconds, loop around the upper part of the sheet trailing sparkles,
// and leave past the right edge. Plays once; the overlay removes itself when
// the flight ends, when hostView leaves its window, or when Reduce Motion is
// switched on mid-flight. Does nothing with Reduce Motion on. Returns the
// overlay (nil when skipped) so the sheet can fade it out under Release Notes;
// hold it weakly, since it removes itself.
UIView *_Nullable ApolloWhatsNewPlaySleigh(UIView *hostView, NSTimeInterval delay);

#ifdef __cplusplus
}
#endif

NS_ASSUME_NONNULL_END
