#import "ApolloVideoStartBuffer.h"

#import <objc/runtime.h>

const NSTimeInterval kApolloVideoStartBufferSeconds = 8.0;
const NSTimeInterval kApolloVideoStartBufferLiftDelay = 5.0;

// @YES = limited, lift not scheduled yet. Cleared when the lift is scheduled.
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

void ApolloVideoStartBufferPlaybackBegan(AVPlayerItem *item) {
    if (!item || !objc_getAssociatedObject(item, kApolloVideoStartBufferPendingKey)) return;
    objc_setAssociatedObject(item, kApolloVideoStartBufferPendingKey, nil, OBJC_ASSOCIATION_RETAIN);
    __weak AVPlayerItem *weakItem = item;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kApolloVideoStartBufferLiftDelay * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        AVPlayerItem *strongItem = weakItem;
        // Someone else (a gallery tile) may have picked its own value since.
        if (strongItem.preferredForwardBufferDuration == kApolloVideoStartBufferSeconds) {
            strongItem.preferredForwardBufferDuration = 0; // 0 = the system decides
        }
    });
}
