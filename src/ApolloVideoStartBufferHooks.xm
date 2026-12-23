// ApolloVideoStartBufferHooks.xm
//
// The first video after launch plays for a moment, its picture freezes for one
// to two seconds while the sound and progress bar carry on, then it catches up
// (issue #1950; reported on home Wi-Fi only, never on cellular).
//
// Cause: an HLS stream starts at a low quality and steps up once AVFoundation
// has measured the connection. On a very fast one, a video of roughly 20 s is
// already fully loaded at the low quality by the time it steps up. AVFoundation
// then throws the loaded low-quality picture away from the current time and
// the better one can only start on its next keyframe, 2 s into a Reddit video.
// Later videos mostly escape it: the speed is known by then, so they start
// higher or step up at once.
//
// Measured with the reporter's own video (20 s, 4 s segments, a keyframe every
// 2 s), first play of a fresh process, unthrottled local server:
//   no limit            picture held 1.6 s, up to 2.00 s, in 17 of 20 plays
//   read-ahead 8 s/15 s no hold in 9 of 9
//   read-ahead 30 s     held in 3 of 4 (longer than the video = no limit)
//   lifted while the step up was still to come: the hold only moved to 4.00 s,
//   or was back in full when the video had not started yet (6 of 6 with 5.5 s
//   before the first video data, so the lift counts playing time, not waiting)
//   40 Mbps, no limit   no hold in 6 of 6 (the step up comes too late to hit it)
// Apollo 4.2.1 in the simulator held the same way (0.31 s to 1.96 s).
//
// Fix: a new HLS item may load 8 s ahead, so the step up always has a segment
// of its own to land on. Once it has played for five seconds the step up has
// long happened, and the item gets the system's own read-ahead back, so a
// patchy connection keeps its full buffer.
//
// The hook sits on AVPlayerItem because Apollo builds players in two places:
// Texture's -[ASVideoNode constructPlayerItem] (feed and comments) and
// MediaViewerController (full screen, Ghidra FUN_100363c90). Both end up in
// AVPlayerItem's designated initializer.

#import <AVFoundation/AVFoundation.h>

#import "ApolloCommon.h"
#import "ApolloVideoStartBuffer.h"

%hook AVPlayerItem

- (instancetype)initWithAsset:(AVAsset *)asset automaticallyLoadedAssetKeys:(NSArray<NSString *> *)keys {
    AVPlayerItem *item = %orig;
    if (ApolloVideoStartBufferLimit(item)) {
        static dispatch_once_t once;
        dispatch_once(&once, ^{
            ApolloLog(@"[VideoStartBuffer] first stream limited to %.0fs of read-ahead until %.0fs into playback",
                      kApolloVideoStartBufferSeconds, kApolloVideoStartBufferLiftDelay);
        });
    }
    return item;
}

%end

%ctor {
    %init;
    BOOL lifts = NO;
    if (@available(iOS 15.0, *)) {
        // Posted for every AVPlayer whichever way it was started (play, a rate
        // change, the system controls). Below iOS 15 the limit simply stays.
        [[NSNotificationCenter defaultCenter] addObserverForName:AVPlayerRateDidChangeNotification
                                                          object:nil
                                                           queue:nil
                                                      usingBlock:^(NSNotification *note) {
            AVPlayer *player = note.object;
            if ([player isKindOfClass:[AVPlayer class]] && player.rate > 0) {
                ApolloVideoStartBufferPlaybackBegan(player);
            }
        }];
        lifts = YES;
    }
    ApolloLog(@"[VideoStartBuffer] hook installed: AVPlayerItem initWithAsset:automaticallyLoadedAssetKeys: (lift %@)",
              lifts ? @"on" : @"unavailable");
}
