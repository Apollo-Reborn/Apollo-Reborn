#import <UIKit/UIKit.h>

// Falling snow and snow caps, shared by the 4.2.0 What's New sheet
// (ApolloWhatsNewSnow) and Holiday Snow (ApolloHolidaySnow). The views ignore
// touches and accessibility.
//
// Called from Objective-C++ (.xm), defined in plain ObjC, so the declarations
// are wrapped in extern "C".
NS_ASSUME_NONNULL_BEGIN

#ifdef __cplusplus
extern "C" {
#endif

// A touch-through view that snows across its bounds. It sizes its emitter on
// every layout, so folds and rotations keep the snow spanning it. Nothing falls
// until ApolloSnowStartSnowfall. With Reduce Motion on it stays empty, and
// switching Reduce Motion on or off while it's wanted clears or restarts it.
UIView *ApolloSnowMakeSnowfallView(void);
void ApolloSnowStartSnowfall(UIView *snowfallView);
// Stops and clears the flakes already falling.
void ApolloSnowStopSnowfall(UIView *snowfallView);
// Birth-rate multiplier: 1 is the What's New sheet's density, lower is sparser
// and 0 lets the flakes already falling finish with none after them. New
// flakes come at the new rate at once; the ones on screen fall on as they were.
void ApolloSnowSetSnowfallDensity(UIView *snowfallView, CGFloat density);
// Clears the snow and starts it again as if it had been falling at its density
// for a while, so a changed density shows over the whole view straight away.
// Does nothing unless snow is falling.
void ApolloSnowRefillSnowfall(UIView *snowfallView);

// Puts a cap of snow on `target`, a rounded rect with the given corner radius:
// a lumpy mound along its top edge that drapes over the corners and drips a
// little down its face. The cap is added to `container` (target itself when it
// doesn't clip, or a non-clipping ancestor). Inside target it's sized by
// autoresizing, so nothing ties it to views outside; in an ancestor it's
// pinned to target with Auto Layout. Either way it follows target's size.
// `compact` gives a smaller mound and shorter drips for an icon-sized target.
// `seed` varies the lumps and drips. A negative cornerRadius makes target a
// capsule: the cap follows half its narrower side.
UIView *ApolloSnowAddCap(UIView *target, UIView *container, CGFloat cornerRadius, BOOL compact, uint32_t seed);

// A cap that isn't tied to a target: add it to a view, then place it with
// ApolloSnowPlaceCap, which fits it over a target (in any view under the same
// window) by frame. Placing it again inside an animation block slides and
// reshapes it onto the new target; placing it where it already is does nothing.
UIView *ApolloSnowMakeFloatingCap(CGFloat cornerRadius, BOOL compact, uint32_t seed);
void ApolloSnowPlaceCap(UIView *cap, UIView *target);
// Places a floating cap over `frame`, in its superview's coordinates: where
// `target` shows on screen when that isn't its own frame (mid-animation).
void ApolloSnowPlaceCapOverFrame(UIView *cap, UIView *target, CGRect frame);
// The view a cap sits on.
UIView *_Nullable ApolloSnowCapTarget(UIView *cap);

#ifdef __cplusplus
}
#endif

NS_ASSUME_NONNULL_END
