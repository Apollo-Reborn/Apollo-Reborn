// Host-side test of the start-of-stream read-ahead limit (#1950), run against
// the real AVPlayerItem. Nothing here touches the network.
#import "ApolloVideoStartBuffer.h"

static int failures = 0;
#define CHECK(cond, ...) do { if (!(cond)) { failures++; printf("FAIL line %d: ", __LINE__); printf(__VA_ARGS__); printf("\n"); } } while (0)

static AVPlayerItem *Item(NSString *url) {
    return [AVPlayerItem playerItemWithAsset:[AVURLAsset assetWithURL:[NSURL URLWithString:url]]];
}

static void Spin(NSTimeInterval seconds) {
    [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:seconds]];
}

int main(void) {
    @autoreleasepool {
        // Which items get the limit.
        for (NSString *url in @[@"https://v.redd.it/abc/HLSPlaylist.m3u8", @"video-player://v.redd.it/abc/HLSPlaylist.m3u8?a=1&v=1",
                                @"https://example.com/live.M3U8"]) {
            AVPlayerItem *item = Item(url);
            CHECK(ApolloVideoStartBufferLimit(item), "%s not limited", url.UTF8String);
            CHECK(item.preferredForwardBufferDuration == kApolloVideoStartBufferSeconds, "%s wrong value", url.UTF8String);
            CHECK(!ApolloVideoStartBufferLimit(item), "%s limited twice", url.UTF8String);
        }
        for (NSString *url in @[@"https://v.redd.it/abc/CMAF_720.mp4", @"https://i.imgur.com/abc.mp4", @"https://example.com/m3u8"]) {
            AVPlayerItem *item = Item(url);
            CHECK(!ApolloVideoStartBufferLimit(item), "%s must be left alone", url.UTF8String);
            CHECK(item.preferredForwardBufferDuration == 0, "%s value changed", url.UTF8String);
        }
        AVPlayerItem *composed = [AVPlayerItem playerItemWithAsset:[AVMutableComposition composition]];
        CHECK(!ApolloVideoStartBufferLimit(composed), "composition must be left alone");
        CHECK(!ApolloVideoStartBufferLimit(nil), "nil item");
        ApolloVideoStartBufferPlaybackBegan(nil);

        // Lifting: only after playback began, only if the value is still ours.
        NSString *stream = @"https://v.redd.it/abc/HLSPlaylist.m3u8";
        AVPlayerItem *played = Item(stream), *waiting = Item(stream), *retuned = Item(stream), *preset = Item(stream), *untouched = Item(stream);
        preset.preferredForwardBufferDuration = 2;
        CHECK(!ApolloVideoStartBufferLimit(preset), "an existing choice must win");
        ApolloVideoStartBufferLimit(played); ApolloVideoStartBufferLimit(waiting); ApolloVideoStartBufferLimit(retuned);
        ApolloVideoStartBufferPlaybackBegan(played); ApolloVideoStartBufferPlaybackBegan(played);
        ApolloVideoStartBufferPlaybackBegan(retuned); ApolloVideoStartBufferPlaybackBegan(preset); ApolloVideoStartBufferPlaybackBegan(untouched);
        retuned.preferredForwardBufferDuration = 2;
        __weak AVPlayerItem *weakGone = nil;
        @autoreleasepool { AVPlayerItem *gone = Item(stream); ApolloVideoStartBufferLimit(gone); ApolloVideoStartBufferPlaybackBegan(gone); weakGone = gone; }
        Spin(kApolloVideoStartBufferLiftDelay - 1.5);
        CHECK(played.preferredForwardBufferDuration == kApolloVideoStartBufferSeconds, "lifted too early");
        CHECK(weakGone == nil, "the pending lift keeps a finished item alive");
        Spin(2.0);
        CHECK(played.preferredForwardBufferDuration == 0, "not lifted after playback began");
        CHECK(waiting.preferredForwardBufferDuration == kApolloVideoStartBufferSeconds, "lifted without playback");
        CHECK(retuned.preferredForwardBufferDuration == 2, "someone else's value was overwritten");
        CHECK(preset.preferredForwardBufferDuration == 2, "a preset value was overwritten");
        CHECK(untouched.preferredForwardBufferDuration == 0, "an unlimited item changed");

        printf(failures ? "video start buffer tests: %d FAILED\n" : "video start buffer tests: all passed\n", failures);
        return failures ? 1 : 0;
    }
}
