// ApolloWhatsNewNewYear — New Year's look for the 4.3.1 What's New sheet: the
// fireworks screen effect from Messages, with its sound and haptics. See
// ApolloWhatsNewNewYear.h for when it applies and how to remove it.
//
// This plays iOS's own effect instead of imitating it. How Messages does it
// (ChatKit, -[CKTranscriptCollectionViewController effectManager:didStartEffect:]),
// which this follows:
//   1. Each screen effect is a plug-in under /System/Library/Messages/
//      iMessageEffects. Its principal class (a CKFullScreenEffect) names the
//      view to show (effectViewClass), how long it runs (duration), the color
//      the transcript dims to (backgroundColor) and its sound
//      (soundEffectFileURL).
//   2. The effect view is laid over the transcript and sent startAnimation. For
//      fireworks it owns a transparent SKView and the scene.
//   3. In the same breath the sound file goes to a plain AVPlayer. The haptics
//      are a second track in that file, which AVPlayer plays by itself on a
//      phone with a Taptic Engine.
// Here the view goes behind the sheet's text. The sound plays through Apollo's
// audio session as it stands (Ambient, unless a video was unmuted), so it
// mixes with music instead of stopping it and stays quiet when the ringer is
// switched off.
//
// Loading the plug-in loads ChatKit into Apollo, so it happens off the main
// thread, only when this sheet is about to show fireworks. Everything read from
// the plug-in is checked before use and the calls into it are wrapped in @try:
// if a future iOS changes its shape, the sheet shows without fireworks.

#import "ApolloWhatsNewNewYear.h"

#import <AVFoundation/AVFoundation.h>

#import "ApolloCommon.h"
#import "ApolloDuoRail.h"

// The New Year's release (January 2027).
static NSArray<NSString *> *ApolloWhatsNewNewYearVersions(void) {
    return @[ @"4.3.1" ];
}

BOOL ApolloWhatsNewNewYearWantedForVersion(NSString *version) {
    return [ApolloWhatsNewNewYearVersions() containsObject:version];
}

// Where iOS keeps the plug-in. A simulator process sees the Mac's file system,
// where this path is macOS's own copy of the effect (which can't load into an
// iOS process), so sim builds look under the simulator runtime's root.
static NSString *ApolloFireworksBundlePath(void) {
    NSString *path = @"/System/Library/Messages/iMessageEffects/CKFireworksEffect.bundle";
#if APOLLO_SIM_BUILD
    const char *root = getenv("IPHONE_SIMULATOR_ROOT");
    if (root && *root) path = [@(root) stringByAppendingPathComponent:path];
#endif
    return path;
}

// The night sky fades in as the first rocket goes up, and the whole show
// fades out at the end.
static const NSTimeInterval kApolloFireworksFadeIn = 0.5;
static const NSTimeInterval kApolloFireworksFadeOut = 0.8;
// If the effect doesn't say how long it runs. Fireworks says 6.
static const NSTimeInterval kApolloFireworksFallbackDuration = 6.0;

// The parts of ChatKit's CKFullScreenEffect and CKFullscreenEffectView used
// here. Each is checked with respondsToSelector before it's called.
@protocol ApolloMessagesScreenEffect <NSObject>
- (Class)effectViewClass;
- (NSTimeInterval)duration;
- (UIColor *)backgroundColor;
- (NSURL *)soundEffectFileURL;
@end

@protocol ApolloMessagesScreenEffectView <NSObject>
- (void)startAnimation;
- (void)stopAnimation;
@end

BOOL ApolloWhatsNewFireworksAvailable(void) {
    if (UIAccessibilityIsReduceMotionEnabled()) return NO;
    BOOL isDirectory = NO;
    return [NSFileManager.defaultManager fileExistsAtPath:ApolloFireworksBundlePath() isDirectory:&isDirectory] && isDirectory;
}

// Loads the plug-in, and ChatKit with it, and returns its principal class (the
// effect). Nil if iOS doesn't have it or won't let Apollo load it.
static Class ApolloFireworksLoadEffectClass(void) {
    NSString *path = ApolloFireworksBundlePath();
    NSBundle *bundle = [NSBundle bundleWithPath:path];
    NSError *error = nil;
    if (![bundle loadAndReturnError:&error]) {
        ApolloLog(@"[WhatsNew] Fireworks: couldn't load %@ (%@)", path.lastPathComponent,
                  error.localizedDescription ?: @"no bundle there");
        return Nil;
    }
    return bundle.principalClass;
}

// Cut off mid-bang (the sheet was dismissed), the sound dies away over a moment
// instead of stopping dead. The blocks keep the player alive until it's paused.
static void ApolloFireworksFadeOutAndStop(AVPlayer *player) {
    if (!player || player.rate == 0.0f) return;
    static const int kSteps = 6;
    static const NSTimeInterval kFade = 0.3;
    float startVolume = player.volume;
    for (int step = 1; step <= kSteps; step++) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kFade * step / kSteps * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            player.volume = startVolume * (1.0f - (float)step / kSteps);
            if (step == kSteps) [player pause];
        });
    }
}

@interface ApolloWhatsNewFireworksView : UIView
- (void)apollo_startAfterDelay:(NSTimeInterval)delay;
@end

@implementation ApolloWhatsNewFireworksView {
    BOOL _requested;   // ApolloWhatsNewStartFireworks was called
    BOOL _started;     // the rockets are going up
    BOOL _finished;    // the show ended or was called off; nothing more starts
    id<ApolloMessagesScreenEffect> _effect;
    UIView<ApolloMessagesScreenEffectView> *_effectView;
    AVPlayer *_soundPlayer;   // the bangs, and the haptic track that rides along
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = UIColor.clearColor;
        self.userInteractionEnabled = NO;
        self.clipsToBounds = YES;
        self.isAccessibilityElement = NO;
        self.accessibilityElementsHidden = YES;
        self.alpha = 0.0;   // until the show starts
        NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
        [center addObserver:self selector:@selector(apollo_reduceMotionChanged:)
                       name:UIAccessibilityReduceMotionStatusDidChangeNotification object:nil];
        // The bangs shouldn't carry on under Control Center or another app.
        [center addObserver:self selector:@selector(apollo_appWillResignActive:)
                       name:UIApplicationWillResignActiveNotification object:nil];
        // A fold or unfold moves the sheet to the Duo's other display, where
        // the effect stops drawing while its sound plays on.
        [center addObserver:self selector:@selector(apollo_hingeChanged:)
                       name:ApolloDuoHingeStatusDidChangeNotification object:nil];
    }
    return self;
}

- (void)dealloc {
    [NSNotificationCenter.defaultCenter removeObserver:self];
}

- (void)apollo_startAfterDelay:(NSTimeInterval)delay {
    if (_requested) return;
    _requested = YES;
    if (!ApolloWhatsNewFireworksAvailable()) {
        [self apollo_finishWithReason:UIAccessibilityIsReduceMotionEnabled() ? @"Reduce Motion" : @"iOS has no fireworks plug-in"];
        return;
    }
    // The load and the delay run together, so the show starts `delay` after the
    // sheet lands unless the load takes longer than that.
    CFTimeInterval requestedAt = CACurrentMediaTime();
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        Class effectClass = ApolloFireworksLoadEffectClass();
        CFTimeInterval loadTime = CACurrentMediaTime() - requestedAt;
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakSelf apollo_prepareWithEffectClass:effectClass loadTime:loadTime remainingDelay:MAX(0.0, delay - loadTime)];
        });
    });
}

// Builds the effect and readies its sound ahead of time, as Messages does
// (prepareSoundEffect), so the first bang isn't late.
- (void)apollo_prepareWithEffectClass:(Class)effectClass loadTime:(CFTimeInterval)loadTime remainingDelay:(NSTimeInterval)remainingDelay {
    if (_finished) return;
    if (!effectClass) {
        [self apollo_finishWithReason:@"the plug-in didn't load"];
        return;
    }
    @try {
        id<ApolloMessagesScreenEffect> effect = [[effectClass alloc] init];
        Class viewClass = [effect respondsToSelector:@selector(effectViewClass)] ? [effect effectViewClass] : Nil;
        if (![viewClass isSubclassOfClass:[UIView class]] || ![viewClass instancesRespondToSelector:@selector(startAnimation)]) {
            [self apollo_finishWithReason:[NSString stringWithFormat:@"%@ has no effect view Apollo can use", NSStringFromClass(effectClass)]];
            return;
        }
        _effect = effect;
        NSURL *soundURL = [effect respondsToSelector:@selector(soundEffectFileURL)] ? [effect soundEffectFileURL] : nil;
        [self apollo_prepareSoundWithURL:soundURL];
        ApolloLog(@"[WhatsNew] Fireworks: %@ loaded in %.0f ms (view %@, sound %@), starting in %.2fs",
                  NSStringFromClass(effectClass), loadTime * 1000.0, NSStringFromClass(viewClass),
                  _soundPlayer ? @"ready" : @"none", remainingDelay);
    } @catch (NSException *exception) {
        [self apollo_finishWithReason:[NSString stringWithFormat:@"the plug-in threw %@ while loading", exception.name]];
        return;
    }
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(remainingDelay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [weakSelf apollo_begin];
    });
}

// The effect's sound, which carries its haptics as a second track. Messages
// hands the same file to an AVPlayer (CKInternalAudioPlayer); the haptics come
// from the player, not from ChatKit. Apollo's audio session is left as it is.
- (void)apollo_prepareSoundWithURL:(NSURL *)soundURL {
    if (!soundURL.isFileURL) return;
    AVURLAsset *asset = [AVURLAsset URLAssetWithURL:soundURL options:nil];
    NSMutableArray<NSString *> *trackTypes = [NSMutableArray array];
    for (AVAssetTrack *track in asset.tracks) [trackTypes addObject:track.mediaType];
    _soundPlayer = [AVPlayer playerWithPlayerItem:[AVPlayerItem playerItemWithAsset:asset]];
    _soundPlayer.allowsExternalPlayback = NO;
    ApolloLog(@"[WhatsNew] Fireworks: sound from %@, tracks [%@]", soundURL.lastPathComponent, [trackTypes componentsJoinedByString:@", "]);
}

- (void)apollo_begin {
    if (_finished || _started) return;
    if (!self.window) {
        [self apollo_finishWithReason:@"the sheet went away first"];
        return;
    }
    if (UIAccessibilityIsReduceMotionEnabled()) {
        [self apollo_finishWithReason:@"Reduce Motion"];
        return;
    }
    NSTimeInterval duration = kApolloFireworksFallbackDuration;
    @try {
        Class viewClass = [_effect effectViewClass];
        UIView<ApolloMessagesScreenEffectView> *effectView = [[viewClass alloc] initWithFrame:self.bounds];
        effectView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        effectView.userInteractionEnabled = NO;
        [self addSubview:effectView];
        _effectView = effectView;
        // The color Messages dims the transcript to while the effect plays.
        UIColor *sky = [_effect respondsToSelector:@selector(backgroundColor)] ? [_effect backgroundColor] : nil;
        self.backgroundColor = sky ?: UIColor.blackColor;
        if ([_effect respondsToSelector:@selector(duration)] && [_effect duration] > 0.5) duration = [_effect duration];
        [effectView startAnimation];
    } @catch (NSException *exception) {
        [self apollo_finishWithReason:[NSString stringWithFormat:@"the plug-in threw %@ while starting", exception.name]];
        return;
    }
    _started = YES;
    [_soundPlayer play];
    [UIView animateWithDuration:kApolloFireworksFadeIn animations:^{ self.alpha = 1.0; }];
    ApolloLog(@"[WhatsNew] Fireworks started across %.0fx%.0f for %.1fs", CGRectGetWidth(self.bounds), CGRectGetHeight(self.bounds), duration);

    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(duration * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [weakSelf apollo_fadeOut];
    });
}

- (void)apollo_fadeOut {
    if (_finished) return;
    [UIView animateWithDuration:kApolloFireworksFadeOut animations:^{
        self.alpha = 0.0;
    } completion:^(BOOL finished) {
        [self apollo_finishWithReason:@"the show is over"];
    }];
}

// Stops the sound, the haptics and the scene, and takes the view out. Safe to
// call twice.
- (void)apollo_finishWithReason:(NSString *)reason {
    if (_finished) return;
    _finished = YES;
    AVPlayerItem *item = _soundPlayer.currentItem;
    if (_started && item) {
        ApolloLog(@"[WhatsNew] Fireworks: sound ended at %.1fs (item status %ld%@)", CMTimeGetSeconds(_soundPlayer.currentTime),
                  (long)item.status, item.error ? [@", " stringByAppendingString:item.error.localizedDescription] : @"");
    }
    ApolloFireworksFadeOutAndStop(_soundPlayer);
    _soundPlayer = nil;
    @try {
        if ([_effectView respondsToSelector:@selector(stopAnimation)]) [_effectView stopAnimation];
    } @catch (NSException *exception) {
        ApolloLog(@"[WhatsNew] Fireworks: the plug-in threw %@ while stopping", exception.name);
    }
    [_effectView removeFromSuperview];
    _effectView = nil;
    _effect = nil;
    ApolloLog(@"[WhatsNew] Fireworks %@ (%@)", _started ? @"done" : @"skipped", reason);
    [self removeFromSuperview];
}

- (void)didMoveToWindow {
    [super didMoveToWindow];
    // The sheet was dismissed mid-show.
    if (!self.window && _requested && !_finished) {
        [self apollo_finishWithReason:@"the sheet went away"];
    }
}

- (void)apollo_reduceMotionChanged:(NSNotification *)note {
    if (UIAccessibilityIsReduceMotionEnabled() && _requested) [self apollo_finishWithReason:@"Reduce Motion turned on"];
}

- (void)apollo_appWillResignActive:(NSNotification *)note {
    if (_requested) [self apollo_finishWithReason:@"Apollo left the foreground"];
}

- (void)apollo_hingeChanged:(NSNotification *)note {
    if (_requested && note.object == self.window) [self apollo_finishWithReason:@"the Duo folded or unfolded"];
}

@end

UIView *ApolloWhatsNewMakeFireworksView(void) {
    return [[ApolloWhatsNewFireworksView alloc] initWithFrame:CGRectZero];
}

void ApolloWhatsNewStartFireworks(UIView *fireworksView, NSTimeInterval delay) {
    if ([fireworksView isKindOfClass:[ApolloWhatsNewFireworksView class]]) {
        [(ApolloWhatsNewFireworksView *)fireworksView apollo_startAfterDelay:delay];
    }
}
