#import <UIKit/UIKit.h>

// New Year's look for the 4.3.1 What's New sheet (January 2027): the sheet
// turns dark like a night sky and the fireworks from Messages (the screen
// effect "Happy New Year!" sets off) burst behind the text, with the same
// sound and haptics. The sound follows the ringer switch, like any sound in
// Apollo. Only that version's sheet gets it: once after updating, and again
// whenever it's reopened from Settings → What's New. Delete this file,
// ApolloWhatsNewNewYear.m, the Makefile line and the calls in
// ApolloWhatsNew.xm once 4.3.1 is no longer the current release.
//
// Nothing of Apple's ships with the tweak. The effect is iOS's own plug-in,
// /System/Library/Messages/iMessageEffects/CKFireworksEffect.bundle, loaded at
// run time (see ApolloWhatsNewNewYear.m). If iOS doesn't have it, or won't let
// Apollo load it, the sheet shows without fireworks.
//
// Same shape as ApolloWhatsNewHalloween, ApolloWhatsNewSnow and
// ApolloWhatsNewChristmas: no hooks, settings or global state. The fireworks
// ignore touches and accessibility, and don't play with Reduce Motion on.
//
// Called from ApolloWhatsNew.xm (Objective-C++), defined in plain ObjC, so the
// declarations are wrapped in extern "C" like ApolloWhatsNew.h.
NS_ASSUME_NONNULL_BEGIN

#ifdef __cplusplus
extern "C" {
#endif

// YES only for the New Year's release ("4.3.1").
BOOL ApolloWhatsNewNewYearWantedForVersion(NSString *version);

// YES when the fireworks can be expected to play: Reduce Motion is off and iOS
// has the effect plug-in. The sheet only goes dark when this is YES.
BOOL ApolloWhatsNewFireworksAvailable(void);

// A full-size, touch-through view the fireworks play in. Put it behind the
// sheet's content, then call ApolloWhatsNewStartFireworks once the sheet is on
// screen. The show starts `delay` seconds later, runs once (about six seconds)
// and fades out; the view then removes itself. It also stops, sound and
// haptics included, if the sheet goes away, the app leaves the foreground,
// Reduce Motion is switched on or an iPhone Duo folds or unfolds.
UIView *ApolloWhatsNewMakeFireworksView(void);
void ApolloWhatsNewStartFireworks(UIView *fireworksView, NSTimeInterval delay);

#ifdef __cplusplus
}
#endif

NS_ASSUME_NONNULL_END
