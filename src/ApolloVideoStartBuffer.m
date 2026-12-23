#import "ApolloVideoStartBuffer.h"

#import <objc/runtime.h>

const NSTimeInterval kApolloVideoStartBufferSeconds = 8.0;
const NSTimeInterval kApolloVideoStartBufferLiftDelay = 5.0;

// @YES = limited, and nobody is counting its playing time.
static const void *kApolloVideoStartBufferPendingKey = &kApolloVideoStartBufferPendingKey;

BOOL ApolloVideoStartBufferLimit(AVPlayerItem *item) {
    AVAsset *asset = item.asset;
    if (![asset isKindOfClass:[AVURLAsset class]]) return NO;
    // Apollo plays v.redd.it through its own video-player:// scheme, so go by
    // the playlist's extension and not the scheme or host.
    NSString *extension = ((AVURLAsset *)asset).URL.pathExtension;
    if (!extension || [extension caseInsensitiveCompare:@"m3u8"] != NSOrderedSame) return NO;
    if (item.preferredForwardBufferDuration != 0) return NO;
    item.preferredForwardBufferDuration = kApolloVideoStartBufferSeconds;
    objc_setAssociatedObject(item, kApolloVideoStartBufferPendingKey, @YES, OBJC_ASSOCIATION_RETAIN);
    return YES;
}

// Looks once a second. A player's rate goes up as soon as it is told to play, long
// before the first picture on a slow start, so only its status tells playing from
// waiting, and a second counts only when it was playing at both ends of it. A pause,
// or another item in the player, ends the count; the item's next start begins a new one.
static void ApolloVideoStartBufferCount(AVPlayer *player, AVPlayerItem *item, NSUInteger playedSeconds) {
    BOOL wasPlaying = player.timeControlStatus == AVPlayerTimeControlStatusPlaying;
    __weak AVPlayer *weakPlayer = player;
    __weak AVPlayerItem *weakItem = item;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        AVPlayer *strongPlayer = weakPlayer;
        AVPlayerItem *strongItem = weakItem;
        // Someone else (a gallery tile) may have picked its own value since.
        if (!strongItem || strongItem.preferredForwardBufferDuration != kApolloVideoStartBufferSeconds) return;
        if (strongPlayer.rate == 0 || strongPlayer.currentItem != strongItem) {
            objc_setAssociatedObject(strongItem, kApolloVideoStartBufferPendingKey, @YES, OBJC_ASSOCIATION_RETAIN);
            return;
        }
        BOOL playing = strongPlayer.timeControlStatus == AVPlayerTimeControlStatusPlaying;
        NSUInteger played = playedSeconds + (wasPlaying && playing ? 1 : 0);
        if (played >= kApolloVideoStartBufferLiftDelay) {
            strongItem.preferredForwardBufferDuration = 0; // 0 = the system decides
        } else {
            ApolloVideoStartBufferCount(strongPlayer, strongItem, played);
        }
    });
}

void ApolloVideoStartBufferPlaybackBegan(AVPlayer *player) {
    AVPlayerItem *item = player.currentItem;
    if (!item || !objc_getAssociatedObject(item, kApolloVideoStartBufferPendingKey)) return;
    objc_setAssociatedObject(item, kApolloVideoStartBufferPendingKey, nil, OBJC_ASSOCIATION_RETAIN);
    ApolloVideoStartBufferCount(player, item, 0);
}
