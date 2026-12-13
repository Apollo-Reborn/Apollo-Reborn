// Host-side lifetime checks for the feed video pre-warm builds
// (ApolloFeedVideoPrewarmStart and friends in src/ApolloFeedVideoScrolling.xm).
// The runner splices the shipping code in at the marker below; Texture's
// ASVideoNode and AVFoundation's asset, item and player are doubled here.
//
// Covers: a build and its asset are released after a successful attach, after
// a stalled build is superseded by its retry, and when the node goes away
// while a build is in flight. Also keeps the empty-result rules: an empty
// result waits while the other build for the asset is out, falls back to
// Texture's path once every build came back empty, and an empty result from an
// earlier round never clears the current one.
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <os/log.h>

static unsigned sChecks, sFailures;
static void Check(BOOL condition, NSString *message) {
    sChecks++;
    if (!condition) { sFailures++; fprintf(stderr, "FAIL: %s\n", message.UTF8String); }
}

static void ApolloLog(NSString *format, ...) { (void)format; }
static os_log_t ApolloFixLog(void) { return OS_LOG_DEFAULT; }
static CFTimeInterval CACurrentMediaTime(void) { return [NSProcessInfo processInfo].systemUptime; }
static id ApolloObjectIvar(id object, const char *name) {
    Ivar ivar = object ? class_getInstanceVariable(object_getClass(object), name) : NULL;
    return ivar ? object_getIvar(object, ivar) : nil;
}
#define APOLLO_SIM_BUILD 0

// MARK: - AVFoundation doubles

typedef NS_ENUM(NSInteger, FixtureKeyValueStatus) { FixtureKeyValueStatusLoading = 1, FixtureKeyValueStatusLoaded = 2 };
#define AVKeyValueStatusLoaded FixtureKeyValueStatusLoaded

@interface FixtureAsset : NSObject
- (FixtureKeyValueStatus)statusOfValueForKey:(NSString *)key error:(NSError **)error;
- (BOOL)isPlayable;
@end
@implementation FixtureAsset
- (FixtureKeyValueStatus)statusOfValueForKey:(NSString *)key error:(NSError **)error {
    (void)key; (void)error;
    return FixtureKeyValueStatusLoaded;
}
- (BOOL)isPlayable { return YES; }
@end

@interface FixturePlayerItem : NSObject
@property (nonatomic, strong) FixtureAsset *asset;
@end
@implementation FixturePlayerItem
@end

@interface FixturePlayer : NSObject
@property (nonatomic, strong) FixturePlayerItem *item;
+ (instancetype)playerWithPlayerItem:(FixturePlayerItem *)item;
@end
@implementation FixturePlayer
+ (instancetype)playerWithPlayerItem:(FixturePlayerItem *)item {
    FixturePlayer *player = [self new];
    player.item = item;
    return player;
}
@end

#define AVAsset FixtureAsset
#define AVPlayerItem FixturePlayerItem
#define AVPlayer FixturePlayer

// MARK: - Texture double

typedef NS_ENUM(NSInteger, FixtureBuild) {
    FixtureBuildPlayer,   // -constructPlayerItem returns an item
    FixtureBuildEmpty,    // -constructPlayerItem returns nil
};

// One -constructPlayerItem call. A gated call blocks its background thread
// until the test opens the gate, which is how a stalled build is modelled.
@interface FixtureBuildStep : NSObject
@property (nonatomic) FixtureBuild result;
@property (nonatomic, strong) dispatch_semaphore_t gate; // nil = returns at once
@end
@implementation FixtureBuildStep
@end

@interface ASVideoNode : NSObject {
@public
    id _player;
}
@property (nonatomic, strong) FixtureAsset *asset;
@property (nonatomic, strong) FixturePlayerItem *currentItem;
@property (nonatomic, weak) id delegate;
@property (nonatomic, strong) id image;
@property (nonatomic, strong) NSURL *URL;
@property (nonatomic) NSUInteger stockPathCalls;
@property (nonatomic) NSUInteger placeholderCalls;
@property (atomic, strong) NSMutableArray<FixtureBuildStep *> *steps;
- (id)player;
- (void)setPlayer:(id)player;
- (id)constructPlayerItem;
- (void)generatePlaceholderImage;
- (void)prepareToPlayAsset:(id)asset withKeys:(id)keys;
@end

@protocol ApolloVideoNodeDelegateProbe <NSObject>
@optional
- (void)videoNode:(id)videoNode didSetCurrentItem:(id)item;
@end

static BOOL sFeedVideoPrewarmAvailable = YES;
static const NSTimeInterval kApolloFeedVideoPrewarmTimeout = 0.05;
static dispatch_queue_t ApolloFeedVideoPrewarmQueue(void) {
    return dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0);
}

// INCLUDE_PRODUCTION_FEED_VIDEO_PREWARM

@implementation ASVideoNode
- (instancetype)init {
    if ((self = [super init])) _steps = [NSMutableArray array];
    return self;
}
- (id)player { return _player; }
- (void)setPlayer:(id)player { _player = player; }
- (id)constructPlayerItem {
    FixtureBuildStep *step = nil;
    @synchronized (self) {
        if (self.steps.count) {
            step = self.steps.firstObject;
            [self.steps removeObjectAtIndex:0];
        }
    }
    if (step.gate) dispatch_semaphore_wait(step.gate, DISPATCH_TIME_FOREVER);
    if (step && step.result == FixtureBuildEmpty) return nil;
    FixturePlayerItem *item = [FixturePlayerItem new];
    item.asset = self.asset;
    return item;
}
- (void)generatePlaceholderImage { self.placeholderCalls++; }
- (void)prepareToPlayAsset:(id)asset withKeys:(id)keys {
    (void)asset; (void)keys;
    // Only the pre-warm's fallback reaches the stock path in this harness.
    self.stockPathCalls++;
}
@end

// MARK: - Helpers

static void Pump(NSTimeInterval seconds, BOOL (^done)(void)) {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:seconds];
    while ([deadline timeIntervalSinceNow] > 0) {
        @autoreleasepool {
            if (done && done()) return;
            [[NSRunLoop mainRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.005]];
        }
    }
}

// Long enough for every timer the pre-warm armed (12 stall checks at most) to
// fire and drop what it captured.
static void PumpPastTimers(void) {
    Pump(kApolloFeedVideoPrewarmTimeout * (kApolloFeedVideoPrewarmMaxStallChecks + 4), nil);
}

static FixtureBuildStep *Step(FixtureBuild result, BOOL gated) {
    FixtureBuildStep *step = [FixtureBuildStep new];
    step.result = result;
    if (gated) step.gate = dispatch_semaphore_create(0);
    return step;
}

// objc_getAssociatedObject hands back an autoreleased reference, so every read
// here drains its own pool: a lifetime check must not be satisfied (or failed)
// by the harness's own autorelease.
static BOOL CurrentBuildIs(ASVideoNode *node, id build) {
    @autoreleasepool { return objc_getAssociatedObject(node, kApolloFeedVideoPrewarmAssetKey) == build; }
}
static void CaptureCurrentBuild(ASVideoNode *node, __weak id *slot) {
    @autoreleasepool { *slot = objc_getAssociatedObject(node, kApolloFeedVideoPrewarmAssetKey); }
}

static NSArray *const kKeys = @[ @"playable", @"tracks" ];

// MARK: - Tests

static void TestSuccessReleasesBuildAndAsset(void) {
    __weak FixtureAsset *weakAsset = nil;
    __weak id weakBuild = nil;
    __weak ASVideoNode *weakNode = nil;
    @autoreleasepool {
        ASVideoNode *node = [ASVideoNode new];
        FixtureAsset *asset = [FixtureAsset new];
        node.asset = asset;
        weakAsset = asset;
        weakNode = node;
        [node.steps addObject:Step(FixtureBuildPlayer, NO)];

        Check(ApolloFeedVideoPrewarmPlayer(node, asset, kKeys), @"success: pre-warm takes over the build");
        CaptureCurrentBuild(node, &weakBuild);
        Check(weakBuild != nil, @"success: the node records its build");
        Pump(2, ^BOOL { return node.player != nil; });
        Check(node.player != nil, @"success: the pre-warmed player attaches");
        Check(CurrentBuildIs(node, nil), @"success: the node stops waiting once attached");
        Check(node.stockPathCalls == 0, @"success: Texture's path is not run");
        PumpPastTimers();
        Check(weakBuild == nil, @"success: the finished build is released while the node lives");
        node = nil;
        asset = nil;
    }
    PumpPastTimers();
    Check(weakNode == nil, @"success: the node is released");
    Check(weakAsset == nil, @"success: the asset is released once the node is gone");
}

static void TestManySuccessesReleaseEveryAsset(void) {
    NSPointerArray *assets = [NSPointerArray weakObjectsPointerArray];
    @autoreleasepool {
        NSMutableArray *nodes = [NSMutableArray array];
        for (int i = 0; i < 100; i++) {
            ASVideoNode *node = [ASVideoNode new];
            FixtureAsset *asset = [FixtureAsset new];
            node.asset = asset;
            [node.steps addObject:Step(FixtureBuildPlayer, NO)];
            [assets addPointer:(__bridge void *)asset];
            ApolloFeedVideoPrewarmPlayer(node, asset, kKeys);
            [nodes addObject:node];
        }
        Pump(5, ^BOOL {
            for (ASVideoNode *node in nodes) if (!node.player) return NO;
            return YES;
        });
        NSUInteger attached = 0;
        for (ASVideoNode *node in nodes) if (node.player) attached++;
        Check(attached == 100, @"100 nodes: every pre-warmed player attaches");
        [nodes removeAllObjects];
    }
    PumpPastTimers();
    NSUInteger alive = 0; // count by hand: -compact skips zeroed weak entries
    for (NSUInteger i = 0; i < assets.count; i++) if ([assets pointerAtIndex:i]) alive++;
    Check(assets.count == 100 && alive == 0, [NSString stringWithFormat:@"100 nodes: every asset is released (%lu still alive)", (unsigned long)alive]);
}

static void TestSupersededBuildReleasesBuildsAndAsset(void) {
    __weak FixtureAsset *weakAsset = nil;
    __weak id weakFirst = nil, weakRetry = nil;
    @autoreleasepool {
        ASVideoNode *node = [ASVideoNode new];
        FixtureAsset *asset = [FixtureAsset new];
        node.asset = asset;
        weakAsset = asset;
        FixtureBuildStep *stalled = Step(FixtureBuildPlayer, YES);
        [node.steps addObject:stalled];
        [node.steps addObject:Step(FixtureBuildPlayer, NO)];

        ApolloFeedVideoPrewarmPlayer(node, asset, kKeys);
        CaptureCurrentBuild(node, &weakFirst);
        Pump(2, ^BOOL { return !CurrentBuildIs(node, weakFirst); });
        CaptureCurrentBuild(node, &weakRetry);
        Check(weakRetry != nil && weakRetry != weakFirst, @"supersession: a stall starts a retry");
        Pump(2, ^BOOL { return node.player != nil; });
        Check(node.player != nil, @"supersession: the retry's player attaches");
        id attached = node.player;

        dispatch_semaphore_signal(stalled.gate); // the stalled build finally returns
        PumpPastTimers();
        Check(node.player == attached, @"supersession: the late result is dropped, not attached");
        Check(node.stockPathCalls == 0, @"supersession: Texture's path is not run");
        Check(weakFirst == nil, @"supersession: the stalled build is released after its late result");
        Check(weakRetry == nil, @"supersession: the retry is released after it attached");
        node = nil;
        asset = nil;
    }
    PumpPastTimers();
    Check(weakAsset == nil, @"supersession: the asset is released once the node is gone");
}

static void TestDisappearingNodeReleasesBuildAndAsset(void) {
    __weak FixtureAsset *weakAsset = nil;
    __weak id weakBuild = nil;
    __weak ASVideoNode *weakNode = nil;
    FixtureBuildStep *stalled = Step(FixtureBuildPlayer, YES);
    @autoreleasepool {
        ASVideoNode *node = [ASVideoNode new];
        FixtureAsset *asset = [FixtureAsset new];
        node.asset = asset;
        weakAsset = asset;
        weakNode = node;
        [node.steps addObject:stalled];
        ApolloFeedVideoPrewarmPlayer(node, asset, kKeys);
        CaptureCurrentBuild(node, &weakBuild);
        Pump(0.01, nil); // the build is now blocked inside -constructPlayerItem
        node = nil;
        asset = nil;
    }
    dispatch_semaphore_signal(stalled.gate);
    PumpPastTimers();
    Check(weakNode == nil, @"disappearing node: the node is released");
    Check(weakBuild == nil, @"disappearing node: the build is released");
    Check(weakAsset == nil, @"disappearing node: the asset is released");
}

static void TestEmptyResultWaitsForTheOtherBuild(void) {
    __weak FixtureAsset *weakAsset = nil;
    @autoreleasepool {
        ASVideoNode *node = [ASVideoNode new];
        FixtureAsset *asset = [FixtureAsset new];
        node.asset = asset;
        weakAsset = asset;
        FixtureBuildStep *stalled = Step(FixtureBuildPlayer, YES);
        [node.steps addObject:stalled];
        [node.steps addObject:Step(FixtureBuildEmpty, NO)];
        ApolloFeedVideoPrewarmPlayer(node, asset, kKeys);
        __weak id first = nil;
        CaptureCurrentBuild(node, &first);
        Pump(2, ^BOOL { return !CurrentBuildIs(node, first); });
        Pump(4 * kApolloFeedVideoPrewarmTimeout, nil); // the retry comes back empty
        Check(node.stockPathCalls == 0, @"one empty result: keeps waiting while the other build is out");
        Check(!CurrentBuildIs(node, nil), @"one empty result: the node is still waiting");
        dispatch_semaphore_signal(stalled.gate);
        Pump(2, ^BOOL { return node.player != nil; });
        Check(node.player != nil, @"one empty result: the other build's player attaches");
        Check(node.stockPathCalls == 0, @"one empty result: Texture's path is not run");
        node = nil;
        asset = nil;
    }
    PumpPastTimers();
    Check(weakAsset == nil, @"one empty result: the asset is released");
}

static void TestEveryBuildEmptyFallsBack(void) {
    __weak FixtureAsset *weakAsset = nil;
    __weak id weakFirst = nil;
    @autoreleasepool {
        ASVideoNode *node = [ASVideoNode new];
        FixtureAsset *asset = [FixtureAsset new];
        node.asset = asset;
        weakAsset = asset;
        FixtureBuildStep *stalled = Step(FixtureBuildEmpty, YES);
        [node.steps addObject:stalled];
        [node.steps addObject:Step(FixtureBuildEmpty, NO)];
        ApolloFeedVideoPrewarmPlayer(node, asset, kKeys);
        CaptureCurrentBuild(node, &weakFirst);
        Pump(2, ^BOOL { return !CurrentBuildIs(node, weakFirst); });
        Pump(4 * kApolloFeedVideoPrewarmTimeout, nil);
        Check(node.stockPathCalls == 0, @"all empty: no fallback while a build is still out");
        dispatch_semaphore_signal(stalled.gate);
        Pump(2, ^BOOL { return node.stockPathCalls > 0; });
        Check(node.stockPathCalls == 1, @"all empty: Texture's path runs once");
        Check(CurrentBuildIs(node, nil), @"all empty: the node stops waiting");
        PumpPastTimers();
        Check(weakFirst == nil, @"all empty: the builds are released");
        node = nil;
        asset = nil;
    }
    PumpPastTimers();
    Check(weakAsset == nil, @"all empty: the asset is released");
}

static void TestEarlierRoundCannotClearCurrentRound(void) {
    __weak FixtureAsset *weakAsset = nil;
    __weak id weakOld = nil, weakNew = nil;
    @autoreleasepool {
        ASVideoNode *node = [ASVideoNode new];
        FixtureAsset *asset = [FixtureAsset new];
        node.asset = asset;
        weakAsset = asset;
        FixtureBuildStep *oldStep = Step(FixtureBuildEmpty, YES);
        FixtureBuildStep *newStep = Step(FixtureBuildPlayer, YES);
        [node.steps addObject:oldStep];
        ApolloFeedVideoPrewarmPlayer(node, asset, kKeys);
        CaptureCurrentBuild(node, &weakOld);

        // Texture attaches a player another way; the timer ends the first round.
        node->_player = [FixturePlayer new];
        Pump(2, ^BOOL { return CurrentBuildIs(node, nil); });
        Check(CurrentBuildIs(node, nil), @"rounds: the first round ends when Texture attaches");
        // The node later drops that player and asks for the same asset again.
        node->_player = nil;
        [node.steps addObject:newStep];
        Check(ApolloFeedVideoPrewarmPlayer(node, asset, kKeys), @"rounds: a second round starts");
        CaptureCurrentBuild(node, &weakNew);
        Check(weakNew != nil && weakNew != weakOld, @"rounds: the second round has its own build");

        // The first round's build comes back empty. Check before the second
        // round's own timer could start its retry.
        dispatch_semaphore_signal(oldStep.gate);
        Pump(0.6 * kApolloFeedVideoPrewarmTimeout, nil);
        Check(node.stockPathCalls == 0, @"rounds: an earlier round's empty result doesn't fall back");
        Check(CurrentBuildIs(node, weakNew), @"rounds: an earlier round's empty result doesn't clear the current one");

        dispatch_semaphore_signal(newStep.gate);
        Pump(2, ^BOOL { return node.player != nil; });
        Check(node.player != nil, @"rounds: the current round's player attaches");
        node = nil;
        asset = nil;
    }
    PumpPastTimers();
    Check(weakOld == nil && weakNew == nil, @"rounds: both rounds' builds are released");
    Check(weakAsset == nil, @"rounds: the asset is released");
}

int main(void) {
    @autoreleasepool {
        TestSuccessReleasesBuildAndAsset();
        TestManySuccessesReleaseEveryAsset();
        TestSupersededBuildReleasesBuildsAndAsset();
        TestDisappearingNodeReleasesBuildAndAsset();
        TestEmptyResultWaitsForTheOtherBuild();
        TestEveryBuildEmptyFallsBack();
        TestEarlierRoundCannotClearCurrentRound();
    }
    printf("feed video pre-warm lifetime: %u checks, %u failures\n", sChecks, sFailures);
    return sFailures ? 1 : 0;
}
