#import <AVFoundation/AVFoundation.h>

// A short read-ahead limit for the first seconds of a streamed video.
// Why it exists and what was measured: ApolloVideoStartBufferHooks.xm.
// AVFoundation-only, so the .m compiles into a host-side test
// (tests/run_video_start_buffer_tests.sh).

NS_ASSUME_NONNULL_BEGIN

// Seconds of video the player may load ahead while the limit is on.
FOUNDATION_EXPORT const NSTimeInterval kApolloVideoStartBufferSeconds;
// How long after playback starts the limit is lifted.
FOUNDATION_EXPORT const NSTimeInterval kApolloVideoStartBufferLiftDelay;

// Puts the limit on a new item. Only streams that switch quality (HLS
// playlists) are touched, and only when nothing has set a value already.
// Returns YES when the limit was applied.
FOUNDATION_EXPORT BOOL ApolloVideoStartBufferLimit(AVPlayerItem *_Nullable item);

// Call when an item starts playing (any thread, any number of times). Gives
// the item its normal read-ahead back after the delay, once, and only if the
// limit is still the value set above.
FOUNDATION_EXPORT void ApolloVideoStartBufferPlaybackBegan(AVPlayerItem *_Nullable item);

NS_ASSUME_NONNULL_END
