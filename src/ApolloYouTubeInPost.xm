// ApolloYouTubeInPost.xm
//
// "Play in Post" (Settings > Open in App > YouTube): a YouTube video plays where
// its thumbnail is, the way Reddit videos do, instead of in Apollo's black
// fullscreen player.
//
//   - A tap on the thumbnail starts it in place, with sound.
//   - A tap on the playing video opens WebKit's fullscreen player.
//   - Scrolled away in the comments, it moves to the in-app PiP card under the
//     card's own settings (on/off, Activate For, position, sound, Return Video to
//     Post...). With the card off, and always in a feed, it pauses until the post
//     is back, as a Reddit video does.
//   - Leaving the app, it goes on in system PiP under that setting (Enable PiP
//     When Leaving App), from the post or from the card.
//   - Small buttons on the video pause it, mute it and open it in YouTube.
//
// One video at a time. It belongs to a post (RDKLink), not to a cell: the same
// post can be on screen as a feed cell and as the header of its comments, and
// the video goes to whichever the user is looking at (-reconcile).
//
// The web view is our own, not Apollo's YouTubeWebView: Apollo's player is one
// controller with one fullscreen flow (inline playback off, a loading screen
// over the window). The hooks that prepare Apollo's web view for PiP and captions
// (ApolloYouTubePiP.xm, ApolloYouTubeCaptions.xm) take ours too.
//
// Logs: os_log subsystem "apollofix", tag [YTPost].

#import "ApolloYouTubeInPost.h"

#import <AVKit/AVKit.h>
#import <objc/message.h>
#import <objc/runtime.h>

#import "ApolloClasses.h"
#import "ApolloCommon.h"
#import "ApolloPiPPolicy.h"
#import "ApolloState.h"
#import "ApolloSwiftRuntime.h"
#import "ApolloThemeRuntime.h"
#import "ApolloVideoVisibility.h"
#import "ApolloYouTubeFullscreen.h"
#import "ApolloYouTubeLinks.h"
#import "ApolloYouTubePlayback.h"

// ApolloShareLinks.xm.
extern void ApolloOpenYouTubeLinkInBrowser(NSURL *url);
// ApolloVideoUnmute.xm / ApolloPictureInPicture.xm / ApolloYouTubePiP.xm.
extern BOOL ApolloVideoUnmute_IsNavigatingBack(void);
extern BOOL ApolloVideoUnmute_MediaViewerIsOpen(void);
extern void ApolloVideoUnmute_YouTubePiPTookSound(void);
extern void ApolloVideoUnmute_PiPReleasedSound(void);
extern BOOL ApolloPiP_CardHoldsSound(void);
extern BOOL ApolloPiP_HoldsBackAutomaticUnmute(void);
extern void ApolloPiP_YieldAudioToPlayer(AVPlayer *newAudiblePlayer, ApolloPiPSoundRequest request, BOOL cardHeldSound);
extern BOOL ApolloPiP_TakeOverYouTube(ApolloYouTubePostPlayer *player);
extern void ApolloPiP_ReturnYouTubeToPost(void);
extern void ApolloPiP_YouTubeAspectChanged(void);
extern void ApolloPiP_CloseYouTubeCard(void);
extern void ApolloPiP_SetYouTubeCardAway(BOOL away);
extern void ApolloPiP_PauseYouTubeCardInBackground(void);
extern void ApolloYTPiP_YieldSessionToYouTube(NSString *reason);
extern void ApolloYTPiP_InPostPlayerClosed(void);

static NSString *const kYTPostMessageName = @"apolloYouTubeInPost";

// How often a playing video checks where its post is. Scrolling reports at once
// (the cell hooks below); this covers what sends no event of its own: the end
// of a push, a pop or a tab switch.
static const NSTimeInterval kYTPostCheckInterval = 0.25;
// Folding an iPhone Duo, or rotating, takes the post out of the window and puts
// it back in the new layout. That is not leaving the screen.
static const CFTimeInterval kYTPostLayoutSettle = 1.0;
// A list that reloads (the comments do, once, as they load) leaves the post
// without a cell for a moment. That is not scrolling away either.
static const CFTimeInterval kYTPostCellGoneGrace = 0.2;
// A video whose post is nowhere on screen ends after this long.
static const CFTimeInterval kYTPostHiddenLimit = 120.0;
// How long after a pause other audio is not asked about (-mayPlayOnByItself).
static const CFTimeInterval kYTPostOwnAudioFade = 2.0;
// Still not playing this long after the page is ready: start the <video> itself.
static const NSTimeInterval kYTPostAutoplayRetry = 1.5;
// How often a video that has not started is checked for being stuck, and how many
// times its page is loaded again for it.
static const NSTimeInterval kYTPostStuckCheck = 1.5;
static const NSInteger kYTPostMaxReloads = 2;
// YouTube still out of reach by now (offline, blocked): hand over to the classic
// player, whose loading screen has Cancel and Open in Safari. When its page did
// load and only the video is slow, the spinner stays for as long again first.
static const NSTimeInterval kYTPostStartLimit = 30.0;
// WebKit pauses a video around the close of its fullscreen player, which is not
// the user's doing. The close button pauses and closes in one step, so the page
// reports both at once: a pause any earlier than this was the user's.
static const CFTimeInterval kYTPostPausedByClosing = 0.1;
// Another pause can follow once the player is gone (measured: 0.35 to 0.45 s).
static const CFTimeInterval kYTPostPauseAfterClosing = 0.7;
// In the background: system PiP has started by now, or won't.
static const NSTimeInterval kYTPostSystemPiPLimit = 1.5;
// The page answers a play or a pause a little later. Until then its reports can
// still describe the state before it.
static const CFTimeInterval kYTPostCommandSettle = 0.5;
// A web view draws nothing for a moment after it changes places. Its last frame
// covers it for this long.
static const NSTimeInterval kYTPostMoveCover = 0.35;

#pragma mark - Page

// Runs in YouTube's player frame and reports on its <video>. The end of the
// video comes from YouTube's API instead: an ad ends in the same element.
//
// The page can hold more than one <video> (a preview, or the old one while YouTube
// swaps it). Only the one -runOnVideo: acts on may speak: another one stopping, or
// a removed one, says nothing about ours. When a different one takes over, it
// reports where it stands.
//
// It also leaves only the video on show there, plus captions and ad notices.
// YouTube puts its title, share button and suggestions over a paused video, and
// they can't be tapped here: the post's own controls are on top. Told by
// visibility, which a child can take back from its parent, so it doesn't depend
// on how YouTube names the rest.
#define YTPOST_MAIN_VIDEO "(document.querySelector('video.html5-main-video') || document.querySelector('video'))"
static NSString *const kYTPostFrameScript = @""
"(function () {"
"  if (!/(^|\\.)youtube(-nocookie)?\\.com$/.test(location.hostname) || window.__apolloYTPost) { return; }"
"  window.__apolloYTPost = true;"
"  function post(k, v) { try { window.webkit.messageHandlers.apolloYouTubeInPost.postMessage({ k: k, v: v }); } catch (e) {} }"
"  var css = document.createElement('style');"
"  css.textContent = 'body * { visibility: hidden !important }'"
"    + ' video, [class*=\"caption\"], [class*=\"caption\"] *, [class*=\"ytp-ad\"], [class*=\"ytp-ad\"] * { visibility: visible !important }';"
"  (document.head || document.documentElement).appendChild(css);"
"  function main() { return " YTPOST_MAIN_VIDEO "; }"
"  var current = null;"
"  function wire(v) {"
"    if (v.__apolloYTPost) { return; }"
"    v.__apolloYTPost = true;"
"    var last = 0;"
"    function say(k, value) { if (v === main()) { post(k, value); } }"
"    function time(now) { var t = Date.now(); if (!now && t - last < 240) { return; } last = t; say('time', [v.currentTime || 0, isFinite(v.duration) ? v.duration : 0]); }"
"    function size() { if (v.videoWidth > 0 && v.videoHeight > 0) { say('size', [v.videoWidth, v.videoHeight]); } }"
"    function sound() { say('muted', (v.muted || v.volume === 0) ? 1 : 0); }"
"    v.addEventListener('playing', function () { size(); sound(); time(true); say('play', 1); });"
"    v.addEventListener('pause', function () { time(true); if (!v.ended) { say('play', 0); } });" // the end has its own report (state 0)
"    v.addEventListener('waiting', function () { say('wait', 1); });"
"    v.addEventListener('timeupdate', function () { time(false); });"
"    v.addEventListener('seeked', function () { time(true); });"
"    v.addEventListener('resize', size);"
"    v.addEventListener('volumechange', sound);"
"    v.addEventListener('webkitpresentationmodechanged', function () { say('mode', v.webkitPresentationMode); });"
"    v.__apolloYTPostTell = function (first) { size(); say('frame', 1); if (!v.paused) { sound(); say('play', 1); } else if (!first) { say('wait', 1); } };" // a new one is paused until YouTube starts it
"  }"
"  function scan() {"
"    var vs = document.getElementsByTagName('video'), v = main();"
"    for (var i = 0; i < vs.length; i++) { wire(vs[i]); }"
"    if (v && v !== current) { var first = !current; current = v; v.__apolloYTPostTell(first); }"
"  }"
"  new MutationObserver(scan).observe(document, { childList: true, subtree: true });"
"  scan();"
"})();";

// videoID is checked against YouTube's id alphabet (ApolloYouTubeVideoIDFromURL),
// so it can go into the page as is.
static NSString *ApolloYTPostPage(NSString *videoID, NSInteger start) {
    return [NSString stringWithFormat:@""
        "<!DOCTYPE html><html><head><meta name=\"viewport\" content=\"width=device-width,initial-scale=1,maximum-scale=1,user-scalable=no\">"
        "<style>html,body{margin:0;height:100%%;background:#000;overflow:hidden}#player{position:absolute;top:0;left:0;width:100%%;height:100%%}</style>"
        "</head><body><div id=\"player\"></div><script>"
        "function say(k, v) { try { window.webkit.messageHandlers.apolloYouTubeInPost.postMessage({ k: k, v: v }); } catch (e) {} }"
        "var player = null;"
        "function onYouTubeIframeAPIReady() {"
        "  player = new YT.Player('player', { width: '100%%', height: '100%%', videoId: '%@',"
        "    playerVars: { autoplay: 1, playsinline: 1, controls: 0, fs: 0, rel: 0, disablekb: 1, iv_load_policy: 3, start: %ld },"
        "    events: { onReady: function () { say('ready', 1); },"
        "              onStateChange: function (e) { say('state', e.data); },"
        "              onError: function (e) { say('error', e.data); } } });"
        "}"
        "</script><script src=\"https://www.youtube.com/iframe_api\" onerror=\"say('error', -1)\"></script></body></html>",
        videoID, (long)start];
}

#pragma mark - Views

@interface WKWebView (ApolloYTPostPrivate)
- (BOOL)_mayAutomaticallyShowVideoPictureInPicture;
@end

@interface ApolloYouTubePostWebView : WKWebView
@end

static BOOL ApolloYTPostIsLeavingInPiP(WKWebView *webView);

@implementation ApolloYouTubePostWebView
// YouTube stops its video in a page that is hidden, as a page is with its app in
// the background. WebKit keeps it visible while its video is in system PiP, and
// already before that if iOS may start PiP for its fullscreen player. The PiP this
// page asked for (-appWillResignActive) is started by iOS in the same way, so it
// gets the same answer.
- (BOOL)_mayAutomaticallyShowVideoPictureInPicture {
    if (ApolloYTPostIsLeavingInPiP(self)) return YES;
    return [WKWebView instancesRespondToSelector:_cmd] && [super _mayAutomaticallyShowVideoPictureInPicture];
}
@end

// The picture: the web view, with the post's thumbnail and a spinner over it
// until the video plays.
@interface ApolloYTPostVideoView : UIView
@property (nonatomic, strong) WKWebView *webView;
@property (nonatomic, strong) UIImageView *poster;
@property (nonatomic, strong) UIActivityIndicatorView *spinner;
// The video's current frame, to stand in for it. nil while it is off screen.
- (UIView *)still;
// Holds a still over the web view while it changes places.
- (void)coverMoveWithStill:(UIView *)still;
// Keeps the current frame over the web view until it plays again. iOS drops the
// web view's picture while the app is away, and a paused video does not redraw it.
- (void)holdFrame;
// The same with the thumbnail, for when the web view has no frame of its own.
- (void)holdThumbnail;
- (void)releaseFrame;
@end

@implementation ApolloYTPostVideoView {
    UIView *_cover;
    UIView *_heldFrame;
}

- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.backgroundColor = UIColor.blackColor;
        self.clipsToBounds = YES;
        self.userInteractionEnabled = NO; // the post's controls and the card take the touches
        self.isAccessibilityElement = YES;
        self.accessibilityLabel = @"YouTube video";
        self.accessibilityTraits = UIAccessibilityTraitButton;
        _poster = [[UIImageView alloc] initWithFrame:self.bounds];
        _poster.contentMode = UIViewContentModeScaleAspectFill;
        _poster.clipsToBounds = YES;
        _poster.backgroundColor = UIColor.blackColor;
        [self addSubview:_poster];
        _spinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleLarge];
        _spinner.color = UIColor.whiteColor;
        _spinner.hidesWhenStopped = YES;
        _spinner.layer.shadowColor = UIColor.blackColor.CGColor;
        _spinner.layer.shadowOpacity = 0.6;
        _spinner.layer.shadowRadius = 4;
        _spinner.layer.shadowOffset = CGSizeZero;
        [self addSubview:_spinner];
    }
    return self;
}

- (UIView *)still {
    if (!self.window || CGRectIsEmpty(self.bounds)) return nil;
    UIView *still = [self snapshotViewAfterScreenUpdates:NO];
    still.userInteractionEnabled = NO;
    return still;
}

- (void)coverMoveWithStill:(UIView *)still {
    if (!still) return;
    [_cover removeFromSuperview];
    _cover = still;
    still.frame = self.bounds;
    [self insertSubview:still belowSubview:self.poster];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kYTPostMoveCover * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [UIView animateWithDuration:0.1 animations:^{ still.alpha = 0; } completion:^(__unused BOOL finished) {
            [still removeFromSuperview];
        }];
    });
}

- (void)holdFrame { [self hold:[self still]]; }

- (void)holdThumbnail {
    UIImageView *thumbnail = [[UIImageView alloc] initWithImage:self.poster.image];
    thumbnail.contentMode = self.poster.contentMode;
    thumbnail.clipsToBounds = YES;
    thumbnail.backgroundColor = self.poster.backgroundColor;
    [self hold:thumbnail];
}

- (void)hold:(UIView *)still {
    if (!still) return;
    [_heldFrame removeFromSuperview];
    _heldFrame = still;
    still.frame = self.bounds;
    [self insertSubview:still belowSubview:self.poster];
}

- (void)releaseFrame {
    UIView *still = _heldFrame;
    if (!still) return;
    _heldFrame = nil;
    [UIView animateWithDuration:0.1 animations:^{ still.alpha = 0; } completion:^(__unused BOOL finished) {
        [still removeFromSuperview];
    }];
}

- (void)setWebView:(WKWebView *)webView {
    _webView = webView;
    [self insertSubview:webView atIndex:0];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    self.webView.frame = self.bounds;
    self.poster.frame = self.bounds;
    _cover.frame = self.bounds;
    _heldFrame.frame = self.bounds;
    self.spinner.center = CGPointMake(CGRectGetMidX(self.bounds), CGRectGetMidY(self.bounds));
}

@end

// What sits on the post while its video is there: the picture, and over it the
// speaker, pause, Open in YouTube and a progress bar, drawn like the ones Apollo
// puts on a Reddit video. A control, so a tap on the video is ours and not a tap on the
// post.
@interface ApolloYTPostHostView : UIControl
@property (nonatomic, strong) UIButton *muteButton;
@property (nonatomic, strong) UIButton *pauseButton;
@property (nonatomic, strong) UIButton *youTubeButton;
@property (nonatomic, strong) UIImageView *playIcon;
@property (nonatomic, strong) UIView *progressTrack;
@property (nonatomic, strong) UIView *progressFill;
@property (nonatomic, assign) CGFloat progress;
// Its cell left the window it was in (scrolled away, or the list reloaded).
@property (nonatomic, copy) void (^leftWindow)(UIWindow *window);
@end

// Measured on a Reddit video in the feed.
static const CGFloat kYTPostBadgeSize = 35.0;
static const CGFloat kYTPostBadgeInset = 4.0;
static const CGFloat kYTPostBadgeGap = 12.0; // the touch areas below meet in the middle
static const CGFloat kYTPostBadgeBottom = 11.0;
static const CGFloat kYTPostProgressHeight = 5.0;
static const CGFloat kYTPostTouchOutset = 6.0; // a badge is a little small to tap

@interface ApolloYTPostBadge : UIButton
@end

@implementation ApolloYTPostBadge

- (BOOL)pointInside:(CGPoint)point withEvent:(__unused UIEvent *)event {
    return CGRectContainsPoint(CGRectInset(self.bounds, -kYTPostTouchOutset, -kYTPostTouchOutset), point);
}

@end

@implementation ApolloYTPostHostView {
    __weak UIWindow *_lastWindow;
}

- (void)didMoveToWindow {
    [super didMoveToWindow];
    UIWindow *left = _lastWindow;
    _lastWindow = self.window;
    if (left && !self.window && self.leftWindow) self.leftWindow(left);
}

- (UIButton *)addBadge {
    ApolloYTPostBadge *badge = [ApolloYTPostBadge buttonWithType:UIButtonTypeCustom];
    badge.backgroundColor = [UIColor colorWithWhite:0.2 alpha:0.93];
    badge.layer.cornerRadius = 6;
    badge.tintColor = UIColor.whiteColor;
    [self addSubview:badge];
    return badge;
}

- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.clipsToBounds = YES;

        _playIcon = [UIImageView new];
        _playIcon.contentMode = UIViewContentModeCenter;
        _playIcon.hidden = YES;
        [self addSubview:_playIcon];

        _progressTrack = [UIView new];
        _progressTrack.backgroundColor = [UIColor colorWithWhite:0 alpha:0.6];
        _progressTrack.userInteractionEnabled = NO;
        [self addSubview:_progressTrack];
        _progressFill = [UIView new];
        [_progressTrack addSubview:_progressFill];

        _youTubeButton = [self addBadge];
        [_youTubeButton setImage:[UIImage systemImageNamed:@"play.rectangle.fill" withConfiguration:
            [UIImageSymbolConfiguration configurationWithPointSize:15 weight:UIImageSymbolWeightRegular]] forState:UIControlStateNormal];
        _youTubeButton.accessibilityLabel = @"Open in YouTube";
        _muteButton = [self addBadge];
        [self setMuted:NO];
        _pauseButton = [self addBadge];
        _pauseButton.hidden = YES; // until the video plays
        [self setPaused:NO];
    }
    return self;
}

- (void)setPaused:(BOOL)paused {
    [self.pauseButton setImage:[UIImage systemImageNamed:paused ? @"play.fill" : @"pause.fill" withConfiguration:
        [UIImageSymbolConfiguration configurationWithPointSize:15 weight:UIImageSymbolWeightRegular]] forState:UIControlStateNormal];
    self.pauseButton.accessibilityLabel = paused ? @"Play" : @"Pause";
}

// Apollo's own speaker images.
- (void)setMuted:(BOOL)muted {
    UIImage *image = [UIImage imageNamed:muted ? @"small-mute" : @"small-unmute"]
        ?: [UIImage systemImageNamed:muted ? @"speaker.slash.fill" : @"speaker.wave.2.fill"];
    [self.muteButton setImage:[image imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate] forState:UIControlStateNormal];
    self.muteButton.accessibilityLabel = muted ? @"Unmute" : @"Mute";
}

- (void)setProgress:(CGFloat)progress {
    _progress = MAX(0, MIN(1, progress));
    CGRect track = self.progressTrack.bounds;
    self.progressFill.frame = CGRectMake(0, 0, track.size.width * _progress, track.size.height);
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGSize size = self.bounds.size;
    self.playIcon.frame = self.bounds;
    self.progressTrack.frame = CGRectMake(0, size.height - kYTPostProgressHeight, size.width, kYTPostProgressHeight);
    CGFloat y = size.height - kYTPostBadgeBottom - kYTPostBadgeSize;
    self.youTubeButton.frame = CGRectMake(kYTPostBadgeInset, y, kYTPostBadgeSize, kYTPostBadgeSize);
    self.muteButton.frame = CGRectMake(size.width - kYTPostBadgeInset - kYTPostBadgeSize, y, kYTPostBadgeSize, kYTPostBadgeSize);
    self.pauseButton.frame = CGRectOffset(self.muteButton.frame, -(kYTPostBadgeSize + kYTPostBadgeGap), 0);
    self.progress = self.progress;
}

@end

#pragma mark - Player

@interface ApolloYouTubePostPlayer ()
@property (nonatomic, copy) NSString *videoID;
@property (nonatomic, strong) id link;
@property (nonatomic, strong) WKWebView *webView;
@property (nonatomic, strong) ApolloYTPostVideoView *picture;
@property (nonatomic, strong) ApolloYTPostHostView *host;
@property (nonatomic, assign) CGFloat videoAspect;
@property (nonatomic, assign) BOOL inCard;
- (void)handleReport:(NSString *)kind value:(id)value frame:(WKFrameInfo *)frame;
- (void)tappedIn:(id)richMediaNode;
- (void)noteCell:(id)richMediaNode inScrollView:(UIScrollView *)scrollView;
- (void)layoutInHome:(id)richMediaNode;
- (void)loadPageStartingAt:(NSInteger)start;
- (void)stop:(NSString *)why;
- (BOOL)holdsSound;
- (BOOL)isHeard;
- (BOOL)inSystemPiP;
- (BOOL)holdBackSystemPiP:(AVPictureInPictureController *)controller;
- (BOOL)isLeavingInPiPWith:(WKWebView *)webView;
- (instancetype)initWithVideoID:(NSString *)videoID start:(NSInteger)start richMediaNode:(id)richMediaNode;
@end

// The current item, as far as the PiP card reads one: the video's length, where
// it is, and its size. Never given to a real player.
@interface ApolloYouTubePostItem : AVPlayerItem
@property (nonatomic, assign) double seconds;
@property (nonatomic, assign) double length;
@property (nonatomic, assign) CGSize pixelSize;
@end

@implementation ApolloYouTubePostItem
- (CMTime)currentTime { return CMTimeMakeWithSeconds(self.seconds, 600); }
- (CMTime)duration { return self.length > 0 ? CMTimeMakeWithSeconds(self.length, 600) : kCMTimeIndefinite; }
- (AVPlayerItemStatus)status { return AVPlayerItemStatusReadyToPlay; }
- (CGSize)presentationSize { return self.pixelSize; }
@end

// The content controller keeps its handlers strongly, so the page reports to
// this one object and not to the player.
@interface ApolloYTPostMessages : NSObject <WKScriptMessageHandler>
@end

@implementation ApolloYTPostMessages
- (void)userContentController:(__unused WKUserContentController *)controller
      didReceiveScriptMessage:(WKScriptMessage *)message {
    ApolloYouTubePostPlayer *player = ApolloYouTubePostPlayer.current;
    NSDictionary *body = [message.body isKindOfClass:NSDictionary.class] ? message.body : nil;
    NSString *kind = [body[@"k"] isKindOfClass:NSString.class] ? body[@"k"] : nil;
    if (!kind || !player || message.webView != player.webView) return;
    [player handleReport:kind value:body[@"v"] frame:message.frameInfo];
}
@end

static ApolloYouTubePostPlayer *sYTPostCurrent;

static NSNumber *ApolloYTPostNumber(id value) {
    return [value isKindOfClass:NSNumber.class] ? value : nil;
}

static UIImage *ApolloYTPostNodeImage(id richMediaNode, const char *ivar) {
    id image = ApolloSendObject(ApolloObjectIvar(richMediaNode, ivar), @selector(image));
    return [image isKindOfClass:UIImage.class] ? image : nil;
}

// Why the app is no longer active, as iOS tells its scene (0: active, or unknown).
static NSUInteger ApolloYTPostDeactivationReasons(UIWindowScene *scene) {
    id settings = ApolloSendObject(ApolloSendObject(scene, NSSelectorFromString(@"_FBSScene")), NSSelectorFromString(@"settings"));
    SEL reasons = NSSelectorFromString(@"deactivationReasons");
    if (![settings respondsToSelector:reasons]) return 0;
    return ((NSUInteger (*)(id, SEL))objc_msgSend)(settings, reasons);
}

static BOOL ApolloYTPostSameLink(id a, id b) {
    return a && b && (a == b || [a isEqual:b]);
}

@implementation ApolloYouTubePostPlayer {
    ApolloYouTubePostItem *_item;
    // As AVPlayer means them: what was asked for (rate), and what the video does.
    float _rate;
    BOOL _muted;
    BOOL _stalled;
    AVPlayerTimeControlStatus _timeControlStatus;

    BOOL _started;    // it has played at least once
    BOOL _ended;
    BOOL _pageReady;  // YouTube's API takes commands
    NSInteger _startSecond;
    NSInteger _reloads;
    BOOL _stopped;
    WKFrameInfo *_playerFrame;
    NSString *_mode;  // the <video>'s presentation mode
    CFTimeInterval _commandAt;
    CFTimeInterval _pausedAt;
    CFTimeInterval _quietSince;    // last went from playing to paused
    BOOL _playsThroughClose;       // the fullscreen player closed on a playing video
    BOOL _askedPiP;                // system PiP was asked for as the app was left, not from fullscreen
    BOOL _leavingInPiP;            // the same, and iOS can still start it
    BOOL _closingPiP;              // we asked it to close
    NSUInteger _systemPiPCheck;    // the latest -checkSystemPiPSoon
    __weak AVPictureInPictureController *_heldPiP; // WebKit's, -holdBackSystemPiP:

    // Every place this post is on screen: rich media node -> the list it is in.
    // Both weak: a refreshed feed or a closed comments page drops out by itself.
    NSMapTable<id, UIScrollView *> *_homes;
    __weak id _home;               // where the video is, or was before it was hidden
    id _tappedPost;                // the post the user last started it in (-postAround:)
    UIView *_returnStill;          // in the feed's post while the comments slide off it
    __weak UIScrollView *_list;    // the list that place is in
    CFTimeInterval _cellGoneSince; // the list is there, the post's cell is not
    BOOL _resumeWhenVisible;       // paused by us because the post left the screen
    BOOL _backgroundPaused;
    CFTimeInterval _hiddenSince;
    BOOL _inHeader;                // that place is a comments page
    CGSize _sceneSize;
    CFTimeInterval _settlingUntil; // the scene changed size a moment ago
    CFTimeInterval _commentsMovedUntil; // the comments were moved to another column a moment ago
    BOOL _commentsMoving;
    NSTimer *_timer;
    BOOL _reportedSound;

    NSMutableDictionary<NSNumber *, void (^)(CMTime)> *_timeObservers;
    NSInteger _nextObserver;
}

+ (ApolloYouTubePostPlayer *)current { return sYTPostCurrent; }

// rate, muted and timeControlStatus are announced by hand below.
+ (BOOL)automaticallyNotifiesObserversForKey:(NSString *)key {
    if ([key isEqualToString:@"rate"] || [key isEqualToString:@"muted"] || [key isEqualToString:@"timeControlStatus"]) return NO;
    return [super automaticallyNotifiesObserversForKey:key];
}

- (instancetype)initWithVideoID:(NSString *)videoID start:(NSInteger)start richMediaNode:(id)richMediaNode {
    if (!(self = [super init])) return nil;
    _videoID = [videoID copy];
    _link = ApolloObjectIvar(richMediaNode, "link");
    _item = [[ApolloYouTubePostItem alloc] initWithAsset:[AVMutableComposition composition]];
    _item.seconds = start;
    _rate = 1;
    _timeControlStatus = AVPlayerTimeControlStatusWaitingToPlayAtSpecifiedRate;
    _mode = @"inline";
    _videoAspect = 16.0 / 9.0;
    _homes = [NSMapTable weakToWeakObjectsMapTable];
    _timeObservers = [NSMutableDictionary dictionary];

    _picture = [[ApolloYTPostVideoView alloc] initWithFrame:CGRectZero];
    _picture.poster.image = ApolloYTPostNodeImage(richMediaNode, "thumbnailNode");
    [_picture.spinner startAnimating];

    _host = [[ApolloYTPostHostView alloc] initWithFrame:CGRectZero];
    // The play button Apollo draws on the thumbnail, for a paused video.
    _host.playIcon.image = ApolloYTPostNodeImage(richMediaNode, "playheadIconNode")
        ?: [UIImage systemImageNamed:@"play.circle.fill"];
    [_host addTarget:self action:@selector(videoTapped) forControlEvents:UIControlEventTouchUpInside];
    [_host.muteButton addTarget:self action:@selector(muteTapped) forControlEvents:UIControlEventTouchUpInside];
    [_host.pauseButton addTarget:self action:@selector(pauseTapped) forControlEvents:UIControlEventTouchUpInside];
    [_host.youTubeButton addTarget:self action:@selector(openInYouTube) forControlEvents:UIControlEventTouchUpInside];

    __weak __typeof(self) weakSelf = self;
    _host.leftWindow = ^(UIWindow *window) { [weakSelf hostLeftWindow:window]; };

    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    [center addObserver:self selector:@selector(appWillResignActive) name:UIApplicationWillResignActiveNotification object:nil];
    [center addObserver:self selector:@selector(appDidEnterBackground) name:UIApplicationDidEnterBackgroundNotification object:nil];
    [center addObserver:self selector:@selector(appWillEnterForeground) name:UIApplicationWillEnterForegroundNotification object:nil];
    [center addObserver:self selector:@selector(appDidBecomeActive) name:UIApplicationDidBecomeActiveNotification object:nil];
    // WebKit's fullscreen player is a window of its own.
    [center addObserver:self selector:@selector(windowBecameVisible:) name:UIWindowDidBecomeVisibleNotification object:nil];
    [center addObserver:self selector:@selector(memoryWarning) name:UIApplicationDidReceiveMemoryWarningNotification object:nil];
    return self;
}

- (UIView *)videoView { return self.picture; }
- (BOOL)inSystemPiP { return [_mode isEqualToString:@"picture-in-picture"]; }

- (void)loadPageStartingAt:(NSInteger)start {
    if (_stopped) return;
    WKWebViewConfiguration *configuration = [WKWebViewConfiguration new];
    configuration.allowsInlineMediaPlayback = YES;
    configuration.mediaTypesRequiringUserActionForPlayback = WKAudiovisualMediaTypeNone;
    WKUserContentController *content = configuration.userContentController;
    [content addUserScript:[[WKUserScript alloc] initWithSource:kYTPostFrameScript
                                                  injectionTime:WKUserScriptInjectionTimeAtDocumentStart
                                               forMainFrameOnly:NO]];
    static ApolloYTPostMessages *messages;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ messages = [ApolloYTPostMessages new]; });
    [content addScriptMessageHandler:messages name:kYTPostMessageName];

    ApolloYouTubePostWebView *webView = [[ApolloYouTubePostWebView alloc] initWithFrame:self.picture.bounds configuration:configuration];
    webView.opaque = NO;
    webView.backgroundColor = UIColor.blackColor;
    webView.scrollView.scrollEnabled = NO;
    webView.scrollView.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    self.webView = webView;
    self.picture.webView = webView;
    _startSecond = start;
    [self loadPage];

    __weak __typeof(self) weakSelf = self;
    [self giveUpUnlessStartedLastTry:NO];
    _timer = [NSTimer timerWithTimeInterval:kYTPostCheckInterval repeats:YES block:^(__unused NSTimer *timer) {
        [weakSelf reconcile];
    }];
    [NSRunLoop.mainRunLoop addTimer:_timer forMode:NSRunLoopCommonModes];
}

- (void)loadPage {
    _pageReady = NO;
    _playerFrame = nil;
    // YouTube refuses an embed with no page address. This is the one Apollo's
    // own player gives it (FUN_10072f28c).
    NSURL *base = [NSURL URLWithString:[@"http://" stringByAppendingString:NSBundle.mainBundle.bundleIdentifier ?: @"apollo"]];
    [self.webView loadHTMLString:ApolloYTPostPage(self.videoID, _startSecond) baseURL:base];
}

- (void)giveUpUnlessStartedLastTry:(BOOL)lastTry {
    __weak __typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kYTPostStartLimit * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        ApolloYouTubePostPlayer *player = weakSelf;
        if (!player || player->_stopped || player->_started) return;
        if (!lastTry && player->_pageReady) {
            ApolloLog(@"[YTPost] slow to start; still waiting");
            if (player->_rate != 0) [player runOnVideo:@"v.play();" what:@"start"];
            [player giveUpUnlessStartedLastTry:YES];
            return;
        }
        [player handOverToClassicPlayer:@"nothing played in time"];
    });
}

- (void)stop:(NSString *)why {
    if (_stopped) return;
    _stopped = YES;
    ApolloLog(@"[YTPost] ended (%@)", why);
    [_timer invalidate];
    [NSObject cancelPreviousPerformRequestsWithTarget:self];
    [NSNotificationCenter.defaultCenter removeObserver:self];
    [self setRateValue:0];
    ApolloYTPiP_InPostPlayerClosed();
    [self.webView stopLoading];
    [self.webView.configuration.userContentController removeAllUserScripts];
    [self.webView.configuration.userContentController removeScriptMessageHandlerForName:kYTPostMessageName];
    // Letting go of the view is not enough: WebKit can keep the page playing for a moment.
    [self.webView loadHTMLString:@"" baseURL:nil];
    [self.webView removeFromSuperview];
    [self.picture removeFromSuperview];
    [self.host removeFromSuperview];
    [_returnStill removeFromSuperview];
    if (sYTPostCurrent == self) sYTPostCurrent = nil;
    [self reportSound];
}

// Ends the video so that something else can open it. YES when that may open now:
// only over the post the user is looking at, waiting for it. A video they paused or
// scrolled away from must not come back as a fullscreen player or another app.
- (BOOL)stopToOpenElsewhere:(NSString *)why {
    id home = _home;
    BOOL wanted = _rate != 0 && home && [self homeIsVisible:home];
    if (self.inCard) ApolloPiP_CloseYouTubeCard();
    [self stop:why];
    return wanted;
}

- (void)handOverToClassicPlayer:(NSString *)why {
    ApolloLog(@"[YTPost] %@; opening the classic player instead", why);
    id home = _home;
    if ([self stopToOpenElsewhere:@"handed to the classic player"]) ApolloYouTubeInPostOpenClassic(home);
}

// YouTube plays the video only itself (age-restricted, embedding turned off). The
// classic player embeds it too, so it would only add its loading and error screens
// before youtube.com. The YouTube app comes first: a sign-in there is what an
// age-restricted video needs. Without it, the page opens like any other link.
- (void)handOverToYouTube:(NSInteger)error {
    ApolloLog(@"[YTPost] YouTube error %ld: it won't play this video in a post", (long)error);
    NSURL *url = ApolloSendObject(_link, @selector(URL));
    if (![self stopToOpenElsewhere:@"YouTube only plays it itself"]) return;
    if (!ApolloYouTubeOpenVideoInYouTubeApp(self.videoID, _item.seconds)) ApolloOpenYouTubeLinkInBrowser(url);
}

#pragma mark Page reports

- (void)handleReport:(NSString *)kind value:(id)value frame:(WKFrameInfo *)frame {
    if (_stopped) return;
    WKSecurityOrigin *origin = frame.securityOrigin;
    BOOL fromPlayer = ApolloYouTubePlaybackIsPlayerFrame(frame.isMainFrame, origin.protocol, origin.host, origin.port);
    if (frame.isMainFrame) {
        // Our page, speaking for YouTube's API.
        NSInteger number = ApolloYTPostNumber(value).integerValue;
        if ([kind isEqualToString:@"ready"]) {
            _pageReady = YES;
            [self pushState];
            [self retryAutoplayIfNeeded];
        } else if ([kind isEqualToString:@"error"]) {
            if (ApolloYouTubeErrorIsRefusal(number)) [self handOverToYouTube:number];
            else [self handOverToClassicPlayer:[NSString stringWithFormat:@"YouTube error %ld", (long)number]];
        } else if ([kind isEqualToString:@"state"] && number == 0) {
            [self videoEnded];
        }
        return;
    }
    if (!fromPlayer) return;
    _playerFrame = frame;
    NSArray *pair = [value isKindOfClass:NSArray.class] && [value count] == 2 ? value : nil;
    double first = ApolloYTPostNumber(pair.firstObject).doubleValue, second = ApolloYTPostNumber(pair.lastObject).doubleValue;
    if ([kind isEqualToString:@"play"]) {
        [self videoIsPlaying:ApolloYTPostNumber(value).boolValue];
    } else if ([kind isEqualToString:@"wait"]) {
        _stalled = YES;
        [self updateTimeControlStatus];
    } else if ([kind isEqualToString:@"time"] && pair) {
        [self videoIsAt:first of:second];
        // It moves again. On the way to system PiP and in it, the frame stays: the
        // web view only has a notice there.
        if (_rate != 0 && !_leavingInPiP && ![self inSystemPiP]) [self.picture releaseFrame];
    } else if ([kind isEqualToString:@"size"] && pair && first > 0 && second > 0) {
        _item.pixelSize = CGSizeMake(first, second);
        CGFloat aspect = first / second;
        if (fabs(aspect - self.videoAspect) < 0.01) return;
        self.videoAspect = aspect;
        if (self.inCard) ApolloPiP_YouTubeAspectChanged();
    } else if ([kind isEqualToString:@"muted"]) {
        BOOL muted = ApolloYTPostNumber(value).boolValue;
        if (CACurrentMediaTime() - _commandAt > kYTPostCommandSettle) [self setMutedValue:muted];
        else if (muted != _muted) [self pushStateSoon]; // as for a play or a pause: make sure ours holds
    } else if ([kind isEqualToString:@"mode"] && [value isKindOfClass:NSString.class]) {
        [self modeChanged:value];
    }
}

- (void)videoIsPlaying:(BOOL)playing {
    if (playing) {
        _ended = NO;
        _stalled = NO;
        if (!_started) {
            _started = YES;
            ApolloLog(@"[YTPost] playing");
            [self showPicture];
        }
    } else {
        _pausedAt = CACurrentMediaTime();
    }
    BOOL wanted = _rate != 0;
    if (playing == wanted) {
        [self updateTimeControlStatus];
        [self reportSound];
        return;
    }
    if (!playing && [_mode isEqualToString:@"inline"] && _playsThroughClose) {
        // WebKit's own pause, just after its player closed.
        [self sendPlayCommand];
        return;
    }
    if (!playing && _leavingInPiP && [_mode isEqualToString:@"inline"] && UIApplication.sharedApplication.applicationState == UIApplicationStateBackground) {
        // iOS stopped it before system PiP could start.
        [self pauseForBackground];
        return;
    }
    if (CACurrentMediaTime() - _commandAt < kYTPostCommandSettle) {
        // The answer to an older command, or the page undoing ours: look again
        // once it has settled.
        [self pushStateSoon];
        return;
    }
    // The user paused or played it in the fullscreen player, or the system did.
    [self setRateValue:playing ? 1 : 0];
}

- (void)videoIsAt:(double)seconds of:(double)length {
    _item.seconds = seconds;
    _item.length = length;
    if (_stalled && _started) {
        _stalled = NO;
        [self updateTimeControlStatus];
    }
    if (!self.inCard) self.host.progress = length > 0 ? seconds / length : 0;
    CMTime time = _item.currentTime;
    for (void (^block)(CMTime) in _timeObservers.allValues) block(time);
}

- (void)videoEnded {
    if (_ended) return;
    _ended = YES;
    if (self.inCard && sPiPLoop) { // Loop Videos, a PiP setting
        ApolloLog(@"[YTPost] reached the end in the card; Loop Videos is on");
        [self play]; // from the start again
        return;
    }
    ApolloLog(@"[YTPost] reached the end");
    if (self.inCard) {
        // The card stays, on the thumbnail: play starts it over. YouTube would
        // show its suggestions there.
        [self setRateValue:0];
        self.picture.poster.alpha = 1;
        return;
    }
    // Fullscreen, the player shows its own end; the rest waits for it to close.
    if ([_mode isEqualToString:@"inline"]) [self stop:@"finished"];
    else [self setRateValue:0];
}

- (void)modeChanged:(NSString *)mode {
    if ([mode isEqualToString:_mode]) return;
    ApolloLog(@"[YTPost] %@ -> %@", _mode, mode);
    BOOL wasInPiP = [self inSystemPiP];
    BOOL inBackground = UIApplication.sharedApplication.applicationState == UIApplicationStateBackground;
    BOOL broughtBack = _closingPiP || _askedPiP;
    _closingPiP = NO;
    _mode = [mode copy];
    if ([self inSystemPiP]) {
        if (self.inCard && (!_askedPiP || inBackground)) ApolloPiP_SetYouTubeCardAway(YES);
        if (!_askedPiP) [self.picture holdThumbnail]; // from the fullscreen player, which had the video
        if (_askedPiP && !_leavingInPiP) [self closeSystemPiP]; // too late: back in the app, or given up on
        return;
    }
    _askedPiP = NO;
    _leavingInPiP = NO;
    if (self.inCard) ApolloPiP_SetYouTubeCardAway(NO);
    if (wasInPiP) [self releaseFrameSoon];
    if (![mode isEqualToString:@"inline"]) return;

    if (_ended && !self.inCard) { // in the card, its thumbnail stays up
        [self stop:@"finished"];
        return;
    }
    // Playing until the player closed: it goes on playing where it was. Paused by
    // the user before that, it stays paused. So does one whose system PiP the user
    // closed, or that stopped outside the app.
    BOOL pausedByClosing = _rate == 0 && CACurrentMediaTime() - _pausedAt < kYTPostPausedByClosing;
    if (!inBackground && (!wasInPiP || broughtBack) && !_ended && (_rate != 0 || pausedByClosing)) {
        _playsThroughClose = YES;
        if (pausedByClosing) [self play];
        __weak __typeof(self) weakSelf = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kYTPostPauseAfterClosing * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            ApolloYouTubePostPlayer *player = weakSelf;
            if (player) player->_playsThroughClose = NO;
        });
    }
    if (wasInPiP && inBackground) [self checkSystemPiPSoon];
    [self reconcile];
}

- (void)showPicture {
    [self.picture.spinner stopAnimating];
    [UIView animateWithDuration:0.2 animations:^{ self.picture.poster.alpha = 0; }];
}

#pragma mark Commands

- (void)run:(NSString *)script {
    if (_stopped || !_pageReady) return; // -pushState runs once the page is ready
    [self.webView evaluateJavaScript:[NSString stringWithFormat:@"try { %@ } catch (e) {} null;", script] completionHandler:nil];
}

- (void)sendPlayCommand {
    _commandAt = CACurrentMediaTime();
    [self run:@"player.playVideo();"];
}

// Puts the page in the state we hold: used when the page becomes ready, and when
// its reports and ours disagree after a command.
- (void)pushState {
    [self run:_rate != 0 ? @"player.playVideo();" : @"player.pauseVideo();"];
    [self run:_muted ? @"player.mute();" : @"player.unMute();"];
}

- (void)pushStateSoon {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(pushState) object:nil];
    [self performSelector:@selector(pushState) withObject:nil afterDelay:kYTPostCommandSettle inModes:@[ NSRunLoopCommonModes ]];
}

// Runs JavaScript on the <video> in YouTube's own frame. WebKit counts it as a
// tap there, which YouTube's API (a message to that frame) does not get.
- (void)runOnVideo:(NSString *)script what:(NSString *)what {
    WKFrameInfo *frame = _playerFrame;
    if (!frame || _stopped) return;
    NSString *body = [NSString stringWithFormat:@"var v = " YTPOST_MAIN_VIDEO "; if (!v) { return 'no video'; } try { %@ } catch (e) { return String(e); } return 'ok';", script];
    if (@available(iOS 14.0, *)) {
        [self.webView callAsyncJavaScript:body arguments:nil inFrame:frame inContentWorld:WKContentWorld.pageWorld
                        completionHandler:^(id result, NSError *error) {
            if (error || ![result isEqual:@"ok"]) ApolloLog(@"[YTPost] %@: %@", what, error.localizedDescription ?: result);
        }];
    }
}

// Now and then WebKit has the start of a video and never shows its first frame:
// it says it is playing, with metadata only, and play, pause, seeking or moving
// the view don't help (Apollo's own player can stick the same way). A fresh page
// does, so load it again instead of leaving the spinner up.
- (void)reloadIfStuck {
    __weak __typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kYTPostStuckCheck * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        ApolloYouTubePostPlayer *player = weakSelf;
        if (!player || player->_stopped || player->_started || player->_rate == 0 || !player->_playerFrame) return;
        if (player->_reloads >= kYTPostMaxReloads) return; // the start limit takes it from here
        if (@available(iOS 14.0, *)) {
            [player.webView callAsyncJavaScript:@"var v = " YTPOST_MAIN_VIDEO "; return !!v && !v.paused && v.readyState < 2 && v.buffered.length > 0 && v.buffered.end(0) - v.currentTime > 2;"
                                      arguments:nil inFrame:player->_playerFrame inContentWorld:WKContentWorld.pageWorld
                              completionHandler:^(id result, __unused NSError *error) {
                ApolloYouTubePostPlayer *player = weakSelf;
                if (!player || player->_stopped || player->_started) return;
                if (![result isKindOfClass:NSNumber.class] || ![result boolValue]) {
                    [player reloadIfStuck]; // still downloading
                    return;
                }
                player->_reloads++;
                ApolloLog(@"[YTPost] downloaded but no picture; loading the page again (%ld)", (long)player->_reloads);
                [player loadPage];
            }];
        }
    });
}

- (void)retryAutoplayIfNeeded {
    __weak __typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kYTPostAutoplayRetry * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        ApolloYouTubePostPlayer *player = weakSelf;
        if (!player || player->_stopped || player->_started || player->_rate == 0) return;
        ApolloLog(@"[YTPost] ready but not playing; starting the video itself");
        [player runOnVideo:@"v.play();" what:@"start"];
        [player reloadIfStuck];
    });
}

- (void)enterFullscreen {
    [self runOnVideo:@"v.webkitEnterFullscreen();" what:@"enter fullscreen"];
}

- (void)openInYouTube {
    NSInteger seconds = (NSInteger)_item.seconds;
    [self pause]; // or it would go on in PiP, or under the YouTube app
    _resumeWhenVisible = NO;
    ApolloYouTubeOpenVideoInYouTube(self.videoID, seconds);
}

- (void)windowBecameVisible:(NSNotification *)notification {
    if ([notification.object isKindOfClass:UIWindow.class]) [self addYouTubeItemToPlayerIn:notification.object attempts:20];
}

// The player joins its window a few turns after the window shows, and the page
// reports the change of mode about then. Without that report the window is some
// other web page's player.
- (void)addYouTubeItemToPlayerIn:(__weak UIWindow *)weakWindow attempts:(NSUInteger)attempts {
    UIWindow *window = weakWindow;
    if (!window || window.hidden || _stopped) return;
    AVPlayerViewController *player = ApolloYouTubeFullscreenPlayer(window);
    __weak __typeof(self) weakSelf = self;
    if (player && [_mode isEqualToString:@"fullscreen"]) {
        ApolloYouTubeFullscreenAddOpenInYouTube(player, ^{ [weakSelf openInYouTube]; });
        return;
    }
    if (attempts == 0) return; // a keyboard, an alert, another page's video
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.05 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [weakSelf addYouTubeItemToPlayerIn:weakWindow attempts:attempts - 1];
    });
}

#pragma mark Taps

- (void)videoTapped {
    if (_rate == 0) {
        _resumeWhenVisible = NO;
        [self play];
        return;
    }
    if (_started) [self enterFullscreen];
}

- (void)muteTapped {
    [self setMuted:!_muted];
}

- (void)pauseTapped {
    _resumeWhenVisible = NO;
    if (_rate != 0) [self pause];
    else [self play];
}

#pragma mark AVPlayer

- (AVPlayerItem *)currentItem { return _item; }
- (AVPlayerStatus)status { return AVPlayerStatusReadyToPlay; }
- (CMTime)currentTime { return _item.currentTime; }
- (float)rate { return _rate; }
- (BOOL)isMuted { return _muted; }
- (AVPlayerTimeControlStatus)timeControlStatus { return _timeControlStatus; }

- (void)updateTimeControlStatus {
    AVPlayerTimeControlStatus status = _rate == 0 ? AVPlayerTimeControlStatusPaused
        : (!_started || _stalled) ? AVPlayerTimeControlStatusWaitingToPlayAtSpecifiedRate
        : AVPlayerTimeControlStatusPlaying;
    if (status == AVPlayerTimeControlStatusWaitingToPlayAtSpecifiedRate) [self.picture.spinner startAnimating];
    else [self.picture.spinner stopAnimating];
    self.host.playIcon.hidden = status != AVPlayerTimeControlStatusPaused;
    self.host.pauseButton.hidden = !_started;
    [self.host setPaused:_rate == 0];
    if (status == _timeControlStatus) return;
    [self willChangeValueForKey:@"timeControlStatus"];
    _timeControlStatus = status;
    [self didChangeValueForKey:@"timeControlStatus"];
}

- (void)setRateValue:(float)rate {
    if (rate == 0 && _rate != 0) _quietSince = CACurrentMediaTime();
    if (rate != _rate) {
        [self willChangeValueForKey:@"rate"];
        _rate = rate;
        [self didChangeValueForKey:@"rate"];
    }
    [self updateTimeControlStatus];
    [self reportSound];
}

- (void)setMutedValue:(BOOL)muted {
    if (muted != _muted) {
        [self willChangeValueForKey:@"muted"];
        _muted = muted;
        [self didChangeValueForKey:@"muted"];
    }
    [self.host setMuted:_muted];
    [self reportSound];
}

- (void)play {
    if (_stopped) return;
    if (_ended) {
        _ended = NO;
        [self seekToSeconds:0];
        [UIView animateWithDuration:0.2 animations:^{ self.picture.poster.alpha = 0; }];
    }
    [self setRateValue:1];
    [self sendPlayCommand];
}

- (void)pause {
    [self setRateValue:0];
    _commandAt = CACurrentMediaTime();
    [self run:@"player.pauseVideo();"];
}

- (void)setRate:(float)rate {
    if (rate == 0) [self pause];
    else [self play];
}

- (void)setMuted:(BOOL)muted {
    _commandAt = CACurrentMediaTime();
    [self setMutedValue:muted];
    [self run:muted ? @"player.mute();" : @"player.unMute();"];
}

- (void)seekToSeconds:(double)seconds {
    if (!isfinite(seconds) || seconds < 0) seconds = 0;
    _item.seconds = seconds;
    [self.picture releaseFrame];
    [self run:[NSString stringWithFormat:@"player.seekTo(%.3f, true);", seconds]];
    [self videoIsAt:seconds of:_item.length];
}

- (void)seekToTime:(CMTime)time { [self seekToSeconds:CMTimeGetSeconds(time)]; }
- (void)seekToTime:(CMTime)time toleranceBefore:(__unused CMTime)before toleranceAfter:(__unused CMTime)after {
    [self seekToSeconds:CMTimeGetSeconds(time)];
}
- (void)seekToTime:(CMTime)time completionHandler:(void (^)(BOOL))completionHandler {
    [self seekToSeconds:CMTimeGetSeconds(time)];
    if (completionHandler) completionHandler(YES);
}
- (void)seekToTime:(CMTime)time toleranceBefore:(__unused CMTime)before toleranceAfter:(__unused CMTime)after
 completionHandler:(void (^)(BOOL))completionHandler {
    [self seekToTime:time completionHandler:completionHandler];
}

- (id)addPeriodicTimeObserverForInterval:(__unused CMTime)interval queue:(__unused dispatch_queue_t)queue usingBlock:(void (^)(CMTime))block {
    NSNumber *token = @(++_nextObserver); // the page reports four times a second
    _timeObservers[token] = [block copy];
    return token;
}

- (void)removeTimeObserver:(id)observer {
    if ([observer isKindOfClass:NSNumber.class]) [_timeObservers removeObjectForKey:observer];
}

#pragma mark Sound

- (BOOL)isHeard {
    return !_stopped && _started && _rate != 0 && !_muted;
}

- (BOOL)holdsSound {
    return !self.inCard && [self isHeard];
}

// Same rules as YouTube in system PiP (ApolloYouTubePiP.xm): it silences
// whatever Apollo video had the sound, and holds back automatic unmutes until it
// is paused, muted or gone.
- (void)reportSound {
    BOOL holds = [self holdsSound];
    if (holds == _reportedSound) return;
    _reportedSound = holds;
    if (holds) {
        ApolloLog(@"[YTPost] has the sound");
        // The user started this video, or turned it up. Playing on by itself asks
        // first (-mayPlayOnByItself).
        if (ApolloPiP_CardHoldsSound()) ApolloPiP_YieldAudioToPlayer(nil, ApolloPiPSoundRequestManualTap, YES);
        else ApolloVideoUnmute_YouTubePiPTookSound();
        ApolloYTPiP_YieldSessionToYouTube(@"YouTube playing in its post");
    } else if (!self.inCard && !ApolloPiP_CardHoldsSound()) { // the card reports for itself
        ApolloLog(@"[YTPost] let go of the sound");
        ApolloVideoUnmute_PiPReleasedSound();
    }
}

#pragma mark Where the post is

- (UIView *)viewOfHome:(id)home { return ApolloNodeView(home); }

- (BOOL)homeIsVisible:(id)home {
    UIView *view = [self viewOfHome:home];
    UIWindow *window = view.window;
    if (!window) return NO;
    // A list keeps the cells it isn't using in place, hidden, with the post in them.
    for (UIView *v = view; v; v = v.superview) {
        if (v.hidden) return NO;
    }
    CGRect rect = [view convertRect:[self frameInHome:home] toView:nil];
    return ApolloVideoPointIsVisibleInWindow(window, CGPointMake(CGRectGetMidX(rect), CGRectGetMidY(rect)));
}

// The top of a comments page: the video's own cell there, or for a crosspost the
// box in the page's header cell, which does not carry Apollo's flag.
- (BOOL)homeIsHeader:(id)home {
    if (ApolloReadBoolIvar(home, "isShownInCommentsHeader", NO)) return YES;
    if (!ApolloClassCommentsHeaderCellNode) return NO;
    id node = home;
    for (NSInteger depth = 0; node && depth < 5; depth++) {
        if ([node isKindOfClass:ApolloClassCommentsHeaderCellNode]) return YES;
        node = ApolloSendObject(node, @selector(supernode));
    }
    return NO;
}

// Where the thumbnail is in the post.
- (CGRect)frameInHome:(id)home {
    UIView *view = [self viewOfHome:home];
    UIView *thumbnail = ApolloNodeView(ApolloObjectIvar(home, "thumbnailNode"));
    if (thumbnail && [thumbnail isDescendantOfView:view] && thumbnail.bounds.size.height > 1) {
        return [thumbnail convertRect:thumbnail.bounds toView:view];
    }
    return view.bounds;
}

// The comments page wins over the feed it was opened from: both are on screen
// while it slides in, and side by side on a wide screen. With the page open but
// scrolled past the video there is no home at all, even if the feed next to it
// shows the post. A feed can show the post twice (it and a crosspost of it, or two
// crossposts): the video stays where it was tapped.
- (id)visibleHome {
    id feed = nil;
    BOOL feedIsTapped = NO, headerOpen = NO;
    for (id home in _homes.keyEnumerator.allObjects) {
        if (!ApolloYTPostSameLink(ApolloObjectIvar(home, "link"), self.link)) continue; // the cell shows another post now
        BOOL header = [self homeIsHeader:home];
        BOOL visible = [self homeIsVisible:home];
        if (header && visible) return home;
        if (header && [_homes objectForKey:home].window) headerOpen = YES;
        if (header || !visible) continue;
        BOOL tapped = ApolloYTPostSameLink([self postAround:home], _tappedPost);
        if (!feed || (tapped && !feedIsTapped) || (tapped == feedIsTapped && home == _home)) {
            feed = home;
            feedIsTapped = tapped;
        }
    }
    return headerOpen ? nil : feed;
}

- (BOOL)postIsOnScreen { return [self visibleHome] != nil; }

// The post a video is shown in: the video's own, or the crosspost around it. By
// the post and not the cell, which a list replaces when it reloads.
- (id)postAround:(id)richMediaNode {
    id node = richMediaNode;
    for (NSInteger depth = 0; node && depth < 5; depth++) {
        if ([node isKindOfClass:ApolloClassLargePostCellNode] || [node isKindOfClass:ApolloClassCommentsHeaderCellNode]) {
            return ApolloObjectIvar(node, "link");
        }
        node = ApolloSendObject(node, @selector(supernode));
    }
    return ApolloObjectIvar(richMediaNode, "link");
}

- (void)tappedIn:(id)richMediaNode { _tappedPost = [self postAround:richMediaNode]; }

- (void)noteCell:(id)richMediaNode inScrollView:(UIScrollView *)scrollView {
    if (!scrollView || !ApolloYTPostSameLink(ApolloObjectIvar(richMediaNode, "link"), self.link)) return;
    [_homes setObject:scrollView forKey:richMediaNode];
    [self reconcile];
}

- (void)layoutInHome:(id)richMediaNode {
    if (richMediaNode != _home || self.host.superview != [self viewOfHome:richMediaNode]) return;
    [self placeHost];
}

- (void)placeHost {
    UIView *view = [self viewOfHome:_home];
    if (!view) return;
    CGRect frame = [self frameInHome:_home];
    self.host.accessibilityElementsHidden = NO;
    if (self.host.superview != view) [view addSubview:self.host];
    else if (view.subviews.lastObject != self.host) [view bringSubviewToFront:self.host];
    if (!CGRectEqualToRect(self.host.frame, frame)) self.host.frame = frame;
}

// YouTube stops a video whose page is in no window, and that closes the
// fullscreen player (or system PiP) it is playing in. The list under the player
// can reload or drop the post's cell at any time, so the page then waits behind
// the app's own views until its post is there again or the player closes. The
// same in the post: a reload, a fold or a rotation takes its cell away for a
// moment, and -reconcile decides what comes next.
- (void)hostLeftWindow:(UIWindow *)window {
    if (_stopped || self.inCard) return;
    CGRect frame = self.host.frame;
    [window insertSubview:self.host atIndex:0];
    self.host.frame = frame;
    self.host.accessibilityElementsHidden = YES;
    ApolloLog(@"[YTPost] its cell went away (%@); kept in the window", _mode);
}

- (BOOL)layoutIsSettling {
    CGSize size = (self.host.window ?: ApolloKeyWindow()).windowScene.coordinateSpace.bounds.size;
    CFTimeInterval now = CACurrentMediaTime();
    if (!CGSizeEqualToSize(size, _sceneSize)) {
        if (!CGSizeEqualToSize(_sceneSize, CGSizeZero)) _settlingUntil = now + kYTPostLayoutSettle;
        _sceneSize = size;
    }
    return now < _settlingUntil;
}

// Hiding the feed column of an unfolded Duo moves the comments with no change of
// size: for a moment their list has no window, though their page is still on top. A
// tab switch looks the same, so this only keeps the video from going to the feed's
// post; it never puts off a pause.
- (BOOL)commentsAreMoving {
    BOOL moving = NO;
    for (id home in _homes.keyEnumerator.allObjects) {
        UIScrollView *list = [_homes objectForKey:home];
        if (!list || list.window || ![self homeIsHeader:home]) continue;
        UIResponder *page = list;
        while (page && ![page isKindOfClass:UIViewController.class]) page = page.nextResponder;
        if (page && ((UIViewController *)page).navigationController.topViewController == (id)page) moving = YES;
    }
    CFTimeInterval now = CACurrentMediaTime();
    if (moving && !_commentsMoving) _commentsMovedUntil = now + kYTPostLayoutSettle;
    _commentsMoving = moving;
    return now < _commentsMovedUntil;
}

- (void)followPostUnderPlayer {
    if (self.inCard) return;
    id home = [self visibleHome];
    if (!home || (home == _home && self.host.superview == [self viewOfHome:home])) return;
    _home = home;
    _list = [_homes objectForKey:home];
    _inHeader = [self homeIsHeader:home];
    [self placeHost];
}

// Swiping back from the comments: the video stays there until they are gone (the
// swipe can still be cancelled), and the post in the feed under them shows its
// current frame rather than the thumbnail.
- (void)showStillInFeedUnderComments {
    if (_returnStill || self.inCard || !_home || ![self homeIsHeader:_home]) return;
    for (id home in _homes.keyEnumerator.allObjects) {
        UIView *view = [self viewOfHome:home];
        if (home == _home || [self homeIsHeader:home] || !view.window
            || !ApolloYTPostSameLink(ApolloObjectIvar(home, "link"), self.link)) continue;
        _returnStill = [self.picture still];
        _returnStill.frame = [self frameInHome:home];
        if (_returnStill) [view addSubview:_returnStill];
        return;
    }
}

- (void)showInHome:(id)home {
    BOOL moved = home != _home || self.picture.superview != self.host;
    if (moved) {
        BOOL returned = _returnStill && _returnStill.superview == [self viewOfHome:home];
        [self.picture coverMoveWithStill:returned ? _returnStill : [self.picture still]];
        // The post it leaves keeps the frame while the next page slides over it.
        BOOL inPost = self.host.window && self.host.superview != self.host.window; // else it was waiting, -hostLeftWindow:
        UIView *left = home != _home && inPost ? [self.picture still] : nil;
        if (left) {
            left.frame = self.host.frame;
            [self.host.superview addSubview:left];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ [left removeFromSuperview]; });
        }
        if (returned) _returnStill = nil; // now the cover
    }
    [_returnStill removeFromSuperview]; // the swipe was cancelled
    _returnStill = nil;
    _home = home;
    _list = [_homes objectForKey:home];
    _inHeader = [self homeIsHeader:home];
    [self placeHost];
    self.host.progressFill.backgroundColor = ApolloThemeAccentColor() ?: self.host.tintColor;
    if (self.picture.superview != self.host) {
        self.picture.frame = self.host.bounds;
        self.picture.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [self.host insertSubview:self.picture atIndex:0];
    }
    if (moved) ApolloLog(@"[YTPost] in the %@", _inHeader ? @"comments header" : @"feed");
}

// Puts the video where it belongs right now. Cheap: called on every scroll step
// of the post's cell and four times a second.
- (void)reconcile {
    if (_stopped) return;
    if (![_mode isEqualToString:@"inline"]) { // fullscreen or system PiP
        [self followPostUnderPlayer];
        return;
    }
    if (UIApplication.sharedApplication.applicationState != UIApplicationStateActive) return;
    // Both pages move during a swipe back, and it can still be cancelled.
    if (ApolloVideoUnmute_IsNavigatingBack()) {
        [self showStillInFeedUnderComments];
        return;
    }

    BOOL settling = [self layoutIsSettling];
    BOOL commentsMoving = [self commentsAreMoving];
    id home = [self visibleHome];
    // While the layout is rebuilt the comments can be gone for a moment: the
    // feed's post, next to them or under them, is not where the video goes.
    if ((settling || commentsMoving) && home && ![self homeIsHeader:home] && (_inHeader || self.inCard)) return;
    if (self.inCard) {
        if (home && sPiPReturnToPost) ApolloPiP_ReturnYouTubeToPost();
        return;
    }
    // Apollo's media viewer covers the app: like the feed's own videos, wait.
    BOOL covered = home && ApolloVideoUnmute_MediaViewerIsOpen();
    if (home && !covered) {
        _hiddenSince = 0;
        _cellGoneSince = 0;
        [self showInHome:home];
        if (_resumeWhenVisible) {
            _resumeWhenVisible = NO;
            [self playOnByItself];
        }
        return;
    }

    if (settling && !covered && _hiddenSince == 0) return;

    // Off screen. Scrolled away means its list is still there; anything else
    // (another page, another tab) pauses it, as it does a Reddit video. So does
    // scrolling away in a feed, whatever its sound: the card is for the comments.
    BOOL scrolledAway = !covered && _hiddenSince == 0 && _list.window != nil;
    CFTimeInterval now = CACurrentMediaTime();
    if (scrolledAway && ![self viewOfHome:_home].window) {
        if (_cellGoneSince == 0) {
            _cellGoneSince = now;
            [self performSelector:@selector(reconcile) withObject:nil afterDelay:kYTPostCellGoneGrace inModes:@[ NSRunLoopCommonModes ]];
        }
        if (now - _cellGoneSince < kYTPostCellGoneGrace) return;
    }
    _cellGoneSince = 0;
    if (_hiddenSince == 0) _hiddenSince = now;
    if (_rate != 0) {
        if (scrolledAway && ApolloPiPYouTubeMovesToCard(sPiPEnabled, _inHeader, _muted, sPiPActivationMode == ApolloPiPActivationModeUnmutedOnly)
            && ApolloPiP_TakeOverYouTube(self)) {
            return;
        }
        ApolloLog(@"[YTPost] the post left the screen; paused until it is back");
        _resumeWhenVisible = YES;
        [self pause];
    } else if (now - _hiddenSince > kYTPostHiddenLimit) {
        [self stop:@"its post has been off screen for a while"];
    }
}

#pragma mark Card

- (void)cardTookVideo {
    [self.picture coverMoveWithStill:[self.picture still]];
    self.inCard = YES;
    _hiddenSince = 0;
    // The card reports the sound from here on (-noteSoundHoldingChanged).
    _reportedSound = NO;
    [self.host removeFromSuperview];
}

- (void)cardReleasedVideoReturningToPost:(BOOL)returnToPost {
    self.inCard = NO;
    if (!returnToPost) {
        [self stop:@"the card closed"];
        return;
    }
    [self reconcile];
    [self reportSound];
}

#pragma mark App state

// "Enable PiP When Leaving App". iOS starts system PiP by itself for a player that
// is ready for it as the app goes to the background. WebKit only makes one for its
// fullscreen player, or when the page asks for PiP, so for a video in its post or in
// the card the page asks here, at the first sign that the app is being left. Not for
// Control Center, an alert or a locked phone, which don't leave it.
- (void)appWillResignActive {
    if (_stopped || !_started || ![_mode isEqualToString:@"inline"]) return;
    if (!ApolloPiPYouTubeGoesOnWhenLeaving(sPiPNativeEnabled, _rate != 0, _muted, !self.inCard && !_inHeader,
                                           sPiPActivationMode == ApolloPiPActivationModeUnmutedOnly)) return;
    UIWindow *window = self.picture.window;
    NSUInteger reasons = ApolloYTPostDeactivationReasons(window.windowScene);
    if (!window || !ApolloPiPIsLeavingApp(reasons, window.safeAreaInsets.bottom <= 0)) return;
    if (![AVPictureInPictureController isPictureInPictureSupported]) return;
    ApolloLog(@"[YTPost] leaving the app (%lu); asking for system PiP", (unsigned long)reasons);
    _askedPiP = YES;
    _leavingInPiP = YES;
    _heldPiP = nil;
    [self.picture holdFrame];
    [self runOnVideo:@"if (!v.webkitSupportsPresentationMode || !v.webkitSupportsPresentationMode('picture-in-picture')) { return 'not available'; }"
                      "if (!v.paused && v.webkitPresentationMode === 'inline') { v.webkitSetPresentationMode('picture-in-picture'); }"
                what:@"system PiP"];
}

// WebKit, asked for PiP, tells AVKit to start it. AVKit refuses that for an app that
// is no longer active, and WebKit then takes its player down before iOS gets to
// start it by itself. So it isn't told; if iOS doesn't either, -closeSystemPiP
// passes the refusal on.
- (BOOL)holdBackSystemPiP:(AVPictureInPictureController *)controller {
    if (!_askedPiP || ![(id)controller.delegate isKindOfClass:AVPlayerViewController.class]) return NO;
    ApolloLog(@"[YTPost] system PiP is ready");
    _heldPiP = controller;
    if (!_leavingInPiP) dispatch_async(dispatch_get_main_queue(), ^{ [self closeSystemPiP]; });
    return YES;
}

- (BOOL)isLeavingInPiPWith:(WKWebView *)webView { return _leavingInPiP && !_stopped && webView == self.picture.webView; }

- (void)closeSystemPiP {
    AVPictureInPictureController *controller = _heldPiP;
    _leavingInPiP = NO;
    _closingPiP = YES;
    if (controller && !controller.pictureInPictureActive) { // it never started
        _heldPiP = nil;
        id<AVPictureInPictureControllerDelegate> delegate = controller.delegate;
        if ([delegate respondsToSelector:@selector(pictureInPictureController:failedToStartPictureInPictureWithError:)]) {
            [delegate pictureInPictureController:controller failedToStartPictureInPictureWithError:
                [NSError errorWithDomain:AVKitErrorDomain code:AVKitErrorPictureInPictureStartFailed userInfo:nil]];
            return;
        }
    }
    [self runOnVideo:@"if (v.webkitPresentationMode === 'picture-in-picture') { v.webkitSetPresentationMode('inline'); }" what:@"close system PiP"];
}

// Back in the app, the video goes on where it was, as a Reddit video does. A PiP
// the user started from the fullscreen player stays.
- (void)appDidBecomeActive {
    if (!_askedPiP) return;
    if ([self inSystemPiP]) {
        [self closeSystemPiP];
        return;
    }
    _leavingInPiP = NO; // WebKit is not that far yet, -modeChanged: closes it
    [self.picture releaseFrame];
}

- (void)releaseFrameSoon {
    __weak __typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kYTPostMoveCover * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        ApolloYouTubePostPlayer *player = weakSelf;
        if (player && ![player inSystemPiP] && UIApplication.sharedApplication.applicationState == UIApplicationStateActive) [player.picture releaseFrame];
    });
}

// In the background without a PiP window there is nothing to stop the video with.
// WebKit plays it in a process of its own, which goes on when the app is suspended,
// so the app stays awake for this.
- (void)checkSystemPiPSoon {
    UIApplication *app = UIApplication.sharedApplication;
    __block UIBackgroundTaskIdentifier task = UIBackgroundTaskInvalid;
    void (^done)(void) = ^{
        if (task != UIBackgroundTaskInvalid) [app endBackgroundTask:task];
        task = UIBackgroundTaskInvalid;
    };
    NSUInteger check = ++_systemPiPCheck;
    __weak __typeof(self) weakSelf = self;
    task = [app beginBackgroundTaskWithName:@"YouTube PiP" expirationHandler:^{
        [weakSelf checkSystemPiP:check];
        done();
    }];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kYTPostSystemPiPLimit * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [weakSelf checkSystemPiP:check];
        done();
    });
}

- (void)checkSystemPiP:(NSUInteger)check {
    if (check != _systemPiPCheck) return; // back in the app and out again since, with its own check
    if (_stopped || UIApplication.sharedApplication.applicationState != UIApplicationStateBackground) return;
    BOOL asked = _leavingInPiP;
    _leavingInPiP = NO;
    if (asked ? _heldPiP.pictureInPictureActive : ![_mode isEqualToString:@"inline"]) return;
    ApolloLog(@"[YTPost] in the background without system PiP");
    if (_rate != 0) [self pauseForBackground];
    if (asked) [self closeSystemPiP];
}

- (void)pauseForBackground {
    if (self.inCard) { // the card plays on by its own rule
        ApolloPiP_PauseYouTubeCardInBackground();
        return;
    }
    _backgroundPaused = YES;
    [self pause];
}

// WebKit pauses the page in the background and does not always start it again.
// Fullscreen is left alone: it can go to system PiP.
- (void)appDidEnterBackground {
    if (_leavingInPiP) {
        if (self.inCard && [self inSystemPiP]) ApolloPiP_SetYouTubeCardAway(YES);
        [self checkSystemPiPSoon];
        return;
    }
    if (![_mode isEqualToString:@"inline"]) return;
    [self.picture holdFrame];
    if (_rate != 0) [self pauseForBackground];
}

- (void)appWillEnterForeground {
    if (!_backgroundPaused) return;
    _backgroundPaused = NO;
    [self playOnByItself];
}

- (BOOL)mayPlayOnByItself {
    // The PiP card has the sound, and the user has it keep it.
    if (!_muted && !self.inCard && ApolloPiP_HoldsBackAutomaticUnmute()) return NO;
    // A video paused a moment ago may itself still count as other audio: WebKit
    // plays it in a process of its own.
    if (CACurrentMediaTime() - _quietSince < kYTPostOwnAudioFade) return YES;
    return ApolloPiPMayResumeWithSound(!_muted, [AVAudioSession sharedInstance].isOtherAudioPlaying);
}

- (void)playOnByItself {
    if ([self mayPlayOnByItself]) {
        [self play];
        return;
    }
    ApolloLog(@"[YTPost] another app or the PiP card has the sound; stays paused until it is tapped");
}

- (void)memoryWarning {
    if (_rate == 0 && !self.inCard && _hiddenSince > 0) [self stop:@"memory is low and it is off screen"];
}

@end

#pragma mark - Taps on a post

// Set while a tap goes through to Apollo's own player.
static BOOL sYTPostOpeningClassic = NO;
// The hooks below are in. Without them a video could not follow its post, so none
// starts and the classic player takes the tap.
static BOOL sYTPostHooksInstalled = NO;

void ApolloYouTubeInPostOpenClassic(id richMediaNode) {
    id sender = ApolloObjectIvar(richMediaNode, "thumbnailNode");
    if (![richMediaNode respondsToSelector:@selector(thumbnailTappedWithSender:)]) return;
    sYTPostOpeningClassic = YES;
    ((void (*)(id, SEL, id))objc_msgSend)(richMediaNode, @selector(thumbnailTappedWithSender:), sender);
    sYTPostOpeningClassic = NO;
}

BOOL ApolloYouTubeInPostPlay(id richMediaNode) {
    if (!sYTPostHooksInstalled || sYTPostOpeningClassic || ApolloYouTubeCurrentOpenMode() != ApolloYouTubeOpenModeInPost) return NO;
    id link = ApolloObjectIvar(richMediaNode, "link");
    NSURL *url = ApolloSendObject(link, @selector(URL));
    NSString *videoID = ApolloYouTubeVideoIDFromURL(url);
    UIView *view = ApolloNodeView(richMediaNode);
    // Scrolling, the card and the comments all go by the list the post is in. A
    // post shown outside one (a crosspost being written) keeps the classic player.
    UIView *list = view;
    while (list && ![list isKindOfClass:UITableView.class]) list = list.superview;
    if (!videoID || !view.window || !list) return NO;

    ApolloYouTubePostPlayer *player = sYTPostCurrent;
    BOOL same = player && ApolloYTPostSameLink(player.link, link) && [player.videoID isEqualToString:videoID];
    if (!same) {
        ApolloYouTubeInPostStop(@"another YouTube video started");
        NSInteger start = ApolloYouTubeStartSecondsFromURL(url);
        ApolloLog(@"[YTPost] starting a video in its post (from %lds)", (long)start);
        player = [[ApolloYouTubePostPlayer alloc] initWithVideoID:videoID start:start richMediaNode:richMediaNode];
        sYTPostCurrent = player;
        // On the next turn: making a web view can hold the main thread for a
        // moment, and the spinner should be up by then.
        dispatch_async(dispatch_get_main_queue(), ^{ [player loadPageStartingAt:start]; });
    }
    [player tappedIn:richMediaNode];
    [player noteCell:richMediaNode inScrollView:(UIScrollView *)list];
    if (same) {
        if (player.inCard) ApolloPiP_ReturnYouTubeToPost(); // the thumbnail under an open card
        [player play];
    }
    return YES;
}

void ApolloYouTubeInPostStop(NSString *why) {
    ApolloYouTubePostPlayer *player = sYTPostCurrent;
    if (!player) return;
    if (player.inCard) ApolloPiP_CloseYouTubeCard(); // ends the video with it
    [player stop:why];
}

BOOL ApolloYouTubeInPostHoldsSound(void) {
    return sYTPostCurrent && [sYTPostCurrent holdsSound];
}

BOOL ApolloYouTubeInPostIsHeard(void) {
    return sYTPostCurrent && [sYTPostCurrent isHeard];
}

void ApolloYouTubeInPostYieldSound(NSString *why) {
    // In system PiP it pauses instead (ApolloYTPiP_PauseForAppAudio).
    if (!ApolloYouTubeInPostHoldsSound() || sYTPostCurrent.inSystemPiP) return;
    ApolloLog(@"[YTPost] %@; muting the video in the post", why);
    [sYTPostCurrent setMuted:YES];
}

static BOOL ApolloYTPostIsLeavingInPiP(WKWebView *webView) { return [sYTPostCurrent isLeavingInPiPWith:webView]; }

BOOL ApolloYouTubeInPostOwnsWebView(id webView) {
    return [webView isKindOfClass:ApolloYouTubePostWebView.class];
}

#pragma mark - Hooks

%hook AVPictureInPictureController
- (void)startPictureInPicture {
    if ([sYTPostCurrent holdBackSystemPiP:self]) return;
    %orig;
}
%end

%hook RichMediaHeaderCellNode

- (void)cellNodeVisibilityEvent:(unsigned long long)event inScrollView:(id)scrollView withCellFrame:(CGRect)frame {
    if (sYTPostCurrent) [sYTPostCurrent noteCell:ApolloObjectIvar(self, "richMediaNode") inScrollView:scrollView];
    %orig;
}

%end

// A crosspost's comments page: its video is in the header cell's crosspost box.
%hook CommentsHeaderCellNode

- (void)cellNodeVisibilityEvent:(unsigned long long)event inScrollView:(id)scrollView withCellFrame:(CGRect)frame {
    if (sYTPostCurrent) {
        id media = ApolloObjectIvar(ApolloObjectIvar(self, "crosspostNode"), "richMediaNode");
        if (media) [sYTPostCurrent noteCell:media inScrollView:scrollView];
    }
    %orig;
}

%end

%hook LargePostCellNode

- (void)cellNodeVisibilityEvent:(unsigned long long)event inScrollView:(id)scrollView withCellFrame:(CGRect)frame {
    if (sYTPostCurrent) {
        id media = ApolloObjectIvar(self, "richMediaNode")
            ?: ApolloObjectIvar(ApolloObjectIvar(self, "crosspostNode"), "richMediaNode");
        [sYTPostCurrent noteCell:media inScrollView:scrollView];
    }
    %orig;
}

%end

%hook RichMediaNode

- (void)layout {
    %orig;
    if (sYTPostCurrent) [sYTPostCurrent layoutInHome:self];
}

%end

%ctor {
    if (!ApolloClassRichMediaNode || !ApolloClassRichMediaHeaderCellNode || !ApolloClassLargePostCellNode
        || !ApolloClassCommentsHeaderCellNode) {
        ApolloLog(@"[YTPost] post classes missing; hook NOT installed");
        return;
    }
    %init(RichMediaHeaderCellNode = ApolloClassRichMediaHeaderCellNode,
          LargePostCellNode = ApolloClassLargePostCellNode,
          CommentsHeaderCellNode = ApolloClassCommentsHeaderCellNode,
          RichMediaNode = ApolloClassRichMediaNode);
    sYTPostHooksInstalled = YES;
    ApolloLog(@"[YTPost] hook installed (YouTube videos can play in their post)");
}
