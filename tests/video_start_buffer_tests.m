// Host-side test of the start-of-stream read-ahead limit (#1950), run against
// the real AVPlayerItem. Nothing here touches the network.
#import "ApolloVideoStartBuffer.h"

static int failures = 0;
#define CHECK(cond, ...) do { if (!(cond)) { failures++; printf("FAIL line %d: ", __LINE__); printf(__VA_ARGS__); printf("\n"); } } while (0)

static AVPlayerItem *Item(NSString *url) {
    return [AVPlayerItem playerItemWithAsset:[AVURLAsset assetWithURL:[NSURL URLWithString:url]]];
}

// A player that says what the test tells it to. Playing = asked to play and running;
// waiting = asked to play, still loading (rate is above 0 in both).
@interface FakePlayer : AVPlayer
@property (nonatomic, strong) AVPlayerItem *fakeItem;
@property (nonatomic) float fakeRate;
@property (nonatomic) AVPlayerTimeControlStatus fakeStatus;
@end
@implementation FakePlayer
- (AVPlayerItem *)currentItem { return self.fakeItem; }
- (float)rate { return self.fakeRate; }
- (AVPlayerTimeControlStatus)timeControlStatus { return self.fakeStatus; }
@end

static void Set(FakePlayer *player, AVPlayerTimeControlStatus status) {
    player.fakeStatus = status;
    player.fakeRate = status == AVPlayerTimeControlStatusPaused ? 0 : 1;
    if (player.fakeRate > 0) ApolloVideoStartBufferPlaybackBegan(player); // what the rate notification does
}

static FakePlayer *Player(AVPlayerItem *item, AVPlayerTimeControlStatus status) {
    FakePlayer *player = [FakePlayer new];
    player.fakeItem = item;
    Set(player, status);
    return player;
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

        // Lifting: only after five seconds of real playback, only if the value is still ours.
        const AVPlayerTimeControlStatus kPlaying = AVPlayerTimeControlStatusPlaying, kPaused = AVPlayerTimeControlStatusPaused,
                                        kWaiting = AVPlayerTimeControlStatusWaitingToPlayAtSpecifiedRate;
        NSString *stream = @"https://v.redd.it/abc/HLSPlaylist.m3u8";
        AVPlayerItem *preset = Item(stream), *untouched = Item(stream), *neverPlayed = Item(stream);
        preset.preferredForwardBufferDuration = 2;
        CHECK(!ApolloVideoStartBufferLimit(preset), "an existing choice must win");
        NSMutableArray<AVPlayerItem *> *limited = [NSMutableArray array];
        for (int i = 0; i < 6; i++) { [limited addObject:Item(stream)]; ApolloVideoStartBufferLimit(limited[i]); }
        ApolloVideoStartBufferLimit(neverPlayed);
        AVPlayerItem *played = limited[0], *retuned = limited[1], *slowStart = limited[2], *pausedEarly = limited[3],
                     *swappedOut = limited[4], *halted = limited[5];
        FakePlayer *normal = Player(played, kPlaying), *slow = Player(slowStart, kWaiting), *pauser = Player(pausedEarly, kPlaying),
                   *swapper = Player(swappedOut, kPlaying), *staller = Player(halted, kPlaying);
        NSArray *others = @[Player(retuned, kPlaying), Player(preset, kPlaying), Player(untouched, kPlaying)];
        Set(normal, kPlaying); // a second start notification changes nothing
        retuned.preferredForwardBufferDuration = 2;
        __weak AVPlayerItem *weakGone = nil; __weak AVPlayer *weakGonePlayer = nil;
        @autoreleasepool {
            AVPlayerItem *gone = Item(stream); ApolloVideoStartBufferLimit(gone);
            FakePlayer *gonePlayer = Player(gone, kPlaying);
            weakGone = gone; weakGonePlayer = gonePlayer;
        }
        #define LIMITED(item) ((item).preferredForwardBufferDuration == kApolloVideoStartBufferSeconds)
        Spin(1.5);
        Set(pauser, kPaused);
        swapper.fakeItem = Item(stream);
        Set(staller, kWaiting); // runs dry after a second and never recovers
        Spin(kApolloVideoStartBufferLiftDelay - 3);
        CHECK(LIMITED(played), "lifted too early");
        CHECK(weakGone == nil && weakGonePlayer == nil, "the pending lift keeps a finished item or its player alive");
        Spin(2.5); // 6 s after the start
        CHECK(played.preferredForwardBufferDuration == 0, "not lifted after five seconds of playback");
        CHECK(LIMITED(neverPlayed), "lifted without playback");
        CHECK(LIMITED(slowStart), "lifted while the video was still loading (the freeze is back)");
        CHECK(LIMITED(halted), "time spent stalled counted as playback");
        CHECK(LIMITED(pausedEarly), "time spent paused counted as playback");
        CHECK(LIMITED(swappedOut), "lifted on another item's playback");
        CHECK(retuned.preferredForwardBufferDuration == 2, "someone else's value was overwritten");
        CHECK(preset.preferredForwardBufferDuration == 2, "a preset value was overwritten");
        CHECK(untouched.preferredForwardBufferDuration == 0, "an unlimited item changed");

        // Each of them gets its read-ahead back once it does play.
        Set(slow, kPlaying); Set(pauser, kPlaying); Set(staller, kPlaying);
        FakePlayer *second = Player(swappedOut, kPlaying);
        Spin(kApolloVideoStartBufferLiftDelay - 1.5);
        CHECK(LIMITED(slowStart) && LIMITED(pausedEarly) && LIMITED(swappedOut), "lifted too early after a late start");
        Spin(3);
        CHECK(slowStart.preferredForwardBufferDuration == 0, "never lifted after a slow start");
        CHECK(halted.preferredForwardBufferDuration == 0, "never lifted after a stall");
        CHECK(pausedEarly.preferredForwardBufferDuration == 0, "never lifted after a pause");
        CHECK(swappedOut.preferredForwardBufferDuration == 0, "never lifted in its second player");
        (void)others; (void)second;

        printf(failures ? "video start buffer tests: %d FAILED\n" : "video start buffer tests: all passed\n", failures);
        return failures ? 1 : 0;
    }
}
