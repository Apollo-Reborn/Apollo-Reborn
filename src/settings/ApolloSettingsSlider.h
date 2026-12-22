#import <UIKit/UIKit.h>

// A free-running UISlider for a row on one of the tweak's settings screens.
//
// A stock UISlider can't be used there on a Liquid Glass build: iOS 26 moves
// the thumb with a private fluid interaction, and Apollo's full-width Back
// swipe wins against it, so a drag on the slider pops the screen instead. This
// one keeps the drag (see the .m for how) and behaves the same on every build:
//   - a touch anywhere on the bar starts tracking; the thumb comes to a touch
//     on the bare track, and stays under the finger when grabbed off-center;
//   - `magnetValues` pull the thumb onto them when it comes close, with a tick,
//     so a default can be found again by feel;
//   - the thumb ticks the same way when it reaches either end of the track;
//   - `onChange` reports each move, and once more with `settled` YES when the
//     finger lifts (or the touch is cancelled).
//
// The three-stop sliders in Inline Media and Apollo AI have their own classes
// with the same touch handling; this is the continuous one.
NS_ASSUME_NONNULL_BEGIN

@interface ApolloSettingsSlider : UISlider

@property (nonatomic, copy, nullable) NSArray<NSNumber *> *magnetValues;
// How close, in value units, the thumb has to come to a magnet. Default 0.025.
@property (nonatomic) float magnetRange;
@property (nonatomic, copy, nullable) void (^onChange)(float value, BOOL settled);

@end

NS_ASSUME_NONNULL_END
