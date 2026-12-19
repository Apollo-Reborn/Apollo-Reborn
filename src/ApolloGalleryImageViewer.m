// ApolloGalleryImageViewer.m — see ApolloGalleryImageViewer.h.

#import "ApolloGalleryImageViewer.h"
#import "ApolloGalleryFeed.h"
#import "ApolloGalleryImageLoader.h"
#import "ApolloCommon.h"
#import "ApolloDeviceGeometry.h"
#import "ApolloGalleryVideoExport.h"
#import "ApolloGalleryMediaActions.h"
#import "ApolloNativeActionMenus.h"

#import <Photos/Photos.h>
#import <AVFoundation/AVFoundation.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import "ApolloClasses.h"
#import "ApolloSpelling.h"

// Pages either side of the current one kept warm with their FULL-SIZE image.
// Deliberately shallow — full-res warm-up is the expensive kind of prefetch on
// image-heavy subreddits — and it drops to 0 for the session after a memory
// warning (the poster/thumbnail still shows instantly; only the sharpening
// waits for the page to become current).
static NSInteger const kApolloGalleryViewerPrefetchRadius = 1;
// Vertical drag (points) or flick velocity that commits the dismissal.
static CGFloat const kApolloGalleryViewerDismissDistance = 120.0;
static CGFloat const kApolloGalleryViewerDismissVelocity = 850.0;
// Start pulling the next batch once the user is within this many pictures of
// the end, so paging rarely stalls on the network.
static NSInteger const kApolloGalleryViewerLoadAheadSlack = 4;
// On a video page a hold first arms hold-and-drag scrubbing; left still this
// much longer (seconds), it opens the actions menu instead. Pictures, which
// can't scrub, open it the moment the hold registers.
static NSTimeInterval const kApolloGalleryViewerHoldActionsDelay = 0.3;

static NSString *const kApolloGalleryViewerCellID = @"ApolloGalleryViewerCell";

// Pages display through FLAnimatedImageView — a UIImageView subclass out of
// Apollo's own bundled framework — so an animated GIF streams its frames
// instead of being held in RAM all at once (see ApolloGalleryImageLoader.h and
// issue #1000). Everything else about the page is unchanged: it is still a
// UIImageView, so contentMode, `image`, and the zoom geometry all behave.
// Resolved once; a nil result means GIFs fall back to their poster frame.
// FLAnimatedImageView goes on animating whatever it was last handed until the
// animation is cleared explicitly — its -setImage: only clears it when the new
// image is non-nil, so `imageView.image = nil` on a recycled cell would leave
// the previous GIF playing. Every path that changes what a page shows goes
// through here.
static void ApolloGalleryPageSetAnimation(UIImageView *imageView, id animatedImage) {
    if (![imageView respondsToSelector:@selector(setAnimatedImage:)]) return;
    ((void (*)(id, SEL, id))objc_msgSend)(imageView, @selector(setAnimatedImage:), animatedImage);
}

// Mute state is sticky across pages and launches: someone browsing a video
// subreddit in public wants it to stay off, and re-muting every clip by hand
// would be miserable.
static NSString *const kApolloGalleryViewerMutedKey = @"ApolloGalleryVideosMuted";

static BOOL ApolloGalleryViewerVideosMuted(void) {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    // Default to muted — audio starting unprompted in a scrolling gallery is
    // the worse surprise.
    id stored = [defaults objectForKey:kApolloGalleryViewerMutedKey];
    return stored ? [defaults boolForKey:kApolloGalleryViewerMutedKey] : YES;
}

static void ApolloGalleryViewerSetVideosMuted(BOOL muted) {
    [[NSUserDefaults standardUserDefaults] setBool:muted forKey:kApolloGalleryViewerMutedKey];
}

// (The post-info card's dismissal is deliberately NOT persisted — see
// `infoPanelHiddenForItem`: it belongs to the post it was dismissed on, so
// the next picture or video brings its own details back.)

// Apollo parks the shared session on Ambient, which is silenced by the ringer
// switch — so an unmuted clip would still play silently without this.
static void ApolloGalleryViewerActivateAudioSession(BOOL muted) {
    if (muted) return;
    AVAudioSession *session = [AVAudioSession sharedInstance];
    NSError *error = nil;
    if (![session setCategory:AVAudioSessionCategoryPlayback error:&error]) {
        ApolloLogError(@"[Gallery] audio session category failed: %@", error.localizedDescription);
        return;
    }
    [session setActive:YES error:NULL];
}

#pragma mark - Page cell

@interface ApolloGalleryViewerCell : UICollectionViewCell <UIScrollViewDelegate>
@property (nonatomic, strong) UIScrollView *zoomView;
// The zoomable content: the picture AND (for playables) the player layer both
// live on this one container, so pinch/double-tap zoom treats a video exactly
// like a photo — Apollo's own viewer does the same with its
// playerLayerContainerView inside the zoom scroll view.
@property (nonatomic, strong) UIView *mediaContainerView;
@property (nonatomic, strong) UIImageView *imageView;
@property (nonatomic, strong) UIActivityIndicatorView *spinner;
@property (nonatomic, strong, nullable) ApolloGalleryImageRequest *request;
@property (nonatomic, copy, nullable) NSURL *imageURL;
// Video side. The poster image stays underneath until the first frame is ready,
// so paging onto a clip never flashes black.
@property (nonatomic, strong, nullable) AVPlayer *player;
@property (nonatomic, strong, nullable) AVPlayerLayer *playerLayer;
@property (nonatomic, strong, nullable) id playerEndObserver;
@property (nonatomic, copy, nullable) NSURL *videoURL;
@property (nonatomic, readonly) BOOL hasVideo;
// The viewer's own mute choice (an embedded viewer's), in place of Gallery
// View's saved one.
@property (nonatomic, strong, nullable) NSNumber *mutedOverride;
// Where the next player built for this page starts (kCMTimeInvalid: the top).
@property (nonatomic) CMTime startTime;
// YES once the FULL-SIZE image is what's on screen. While it's NO, the image
// view is showing the grid's downsampled thumbnail as a placeholder — which
// Save/Share must never export.
@property (nonatomic) BOOL fullImageLoaded;
// Page size the zoom geometry was last computed for. The zoomView autoresizes
// with the cell, so comparing bounds against its frame can never detect a
// rotation — by the time layoutSubviews runs they already agree.
@property (nonatomic) CGSize zoomGeometrySize;
// Raised while a zoom is active so the pager and the dismiss pan stay out of
// the way (a zoomed page must pan its own content, not turn the page).
@property (nonatomic, readonly) BOOL isZoomed;
- (void)configureWithItem:(ApolloGalleryItem *)item;
- (void)replaceVideoURL:(nullable NSURL *)videoURL andPlay:(BOOL)play;
- (void)showPlaceholderImage:(UIImage *)image;
@end

@implementation ApolloGalleryViewerCell

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = UIColor.blackColor;
        self.contentView.backgroundColor = UIColor.blackColor;
        _startTime = kCMTimeInvalid;

        _zoomView = [[UIScrollView alloc] initWithFrame:self.contentView.bounds];
        _zoomView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        _zoomView.delegate = self;
        _zoomView.minimumZoomScale = 1.0;
        _zoomView.maximumZoomScale = 5.0;
        _zoomView.showsHorizontalScrollIndicator = NO;
        _zoomView.showsVerticalScrollIndicator = NO;
        _zoomView.backgroundColor = UIColor.blackColor;
        _zoomView.bouncesZoom = YES;
        // Panning is only meaningful once zoomed in; while at 1x the paging
        // scroll view and the dismiss gesture own the touch.
        _zoomView.panGestureRecognizer.enabled = NO;
        _zoomView.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
        [self.contentView addSubview:_zoomView];

        _mediaContainerView = [[UIView alloc] initWithFrame:_zoomView.bounds];
        _mediaContainerView.backgroundColor = UIColor.blackColor;
        [_zoomView addSubview:_mediaContainerView];

        _imageView = [[(ApolloClassFLAnimatedImageView ?: UIImageView.class) alloc] initWithFrame:_mediaContainerView.bounds];
        _imageView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        _imageView.contentMode = UIViewContentModeScaleAspectFit;
        _imageView.backgroundColor = UIColor.blackColor;
        [_mediaContainerView addSubview:_imageView];

        _spinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
        _spinner.color = UIColor.whiteColor;
        _spinner.hidesWhenStopped = YES;
        [self.contentView addSubview:_spinner];

        UITapGestureRecognizer *doubleTap = [[UITapGestureRecognizer alloc] initWithTarget:self
                                                                                    action:@selector(apollo_doubleTapped:)];
        doubleTap.numberOfTapsRequired = 2;
        [self.contentView addGestureRecognizer:doubleTap];
    }
    return self;
}

- (BOOL)isZoomed {
    return self.zoomView.zoomScale > self.zoomView.minimumZoomScale + 0.01;
}

- (BOOL)hasVideo {
    return self.player != nil;
}

// The one place a page's picture changes. `animation` non-nil streams a GIF;
// nil clears any previous one before showing the still.
- (void)apollo_displayImage:(UIImage *)image animation:(id)animation {
    BOOL canAnimate = [self.imageView respondsToSelector:@selector(setAnimatedImage:)];
    ApolloGalleryPageSetAnimation(self.imageView, animation);
    // Without FLAnimatedImageView there is nothing to hand the animation to, so
    // show its poster frame rather than leaving the page blank.
    if (!animation || !canAnimate) self.imageView.image = image;
}

- (void)prepareForReuse {
    [super prepareForReuse];
    [self.request cancel];
    self.request = nil;
    self.imageURL = nil;
    [self teardownPlayer];
    [self apollo_displayImage:nil animation:nil];
    self.fullImageLoaded = NO;
    self.startTime = kCMTimeInvalid;
    self.zoomGeometrySize = CGSizeZero;
    self.zoomView.zoomScale = 1.0;
    self.zoomView.contentInset = UIEdgeInsetsZero;
    self.zoomView.panGestureRecognizer.enabled = NO;
    [self.spinner stopAnimating];
}

- (void)dealloc {
    [self teardownPlayer];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGRect bounds = self.contentView.bounds;
    BOOL boundsChanged = !CGSizeEqualToSize(bounds.size, self.zoomGeometrySize);
    self.zoomView.frame = bounds;
    self.spinner.center = CGPointMake(CGRectGetMidX(bounds), CGRectGetMidY(bounds));
    // A bounds change (rotation, first layout) invalidates the zoom geometry.
    if (boundsChanged) [self apollo_resetZoomGeometry];
}

// The zoom view's content is the PICTURE, not the page. Sizing the container
// to the whole page instead would make the letterbox bars zoomable too, so a
// zoomed-in drag could pan off the photo into empty black.
- (void)apollo_resetZoomGeometry {
    UIImage *image = self.imageView.image;
    CGSize bounds = self.zoomView.bounds.size;
    if (bounds.width <= 0.0 || bounds.height <= 0.0) return;
    self.zoomGeometrySize = bounds;

    self.zoomView.zoomScale = 1.0;
    CGSize fitted = bounds;
    if (image && image.size.width > 0.0 && image.size.height > 0.0) {
        CGFloat scale = MIN(bounds.width / image.size.width, bounds.height / image.size.height);
        fitted = CGSizeMake(floor(image.size.width * scale), floor(image.size.height * scale));
        self.zoomView.panGestureRecognizer.enabled = NO;
    }
    self.mediaContainerView.frame = CGRectMake(0.0, 0.0, fitted.width, fitted.height);
    self.zoomView.contentSize = fitted;
    [self apollo_syncPlayerLayerFrame];
    [self apollo_centerContent];
}

// The player layer rides the media container (so zoom transforms carry it);
// only genuine container-bounds changes need an explicit frame sync, and those
// happen without animation so rotation doesn't rubber-band the video.
- (void)apollo_syncPlayerLayerFrame {
    if (!self.playerLayer) return;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.playerLayer.frame = self.mediaContainerView.bounds;
    [CATransaction commit];
}

// Centres the picture with insets rather than by moving its frame, so the
// scroll view's own content bounds stay honest and panning clamps to the edges.
- (void)apollo_centerContent {
    CGSize bounds = self.zoomView.bounds.size;
    CGSize content = self.zoomView.contentSize;
    CGFloat vertical = MAX(0.0, (bounds.height - content.height) / 2.0);
    CGFloat horizontal = MAX(0.0, (bounds.width - content.width) / 2.0);
    self.zoomView.contentInset = UIEdgeInsetsMake(vertical, horizontal, vertical, horizontal);
}

// Setting up / tearing down playback ----------------------------------------

- (void)teardownPlayer {
    if (self.playerEndObserver) {
        [[NSNotificationCenter defaultCenter] removeObserver:self.playerEndObserver];
        self.playerEndObserver = nil;
    }
    [self.player pause];
    [self.playerLayer removeFromSuperlayer];
    self.playerLayer = nil;
    self.player = nil;
    self.videoURL = nil;
}

- (void)prepareVideo:(NSURL *)url {
    if (!url) return;
    self.videoURL = url;

    AVPlayer *player = [AVPlayer playerWithURL:url];
    player.muted = [self apollo_videosMuted];
    if (CMTIME_IS_VALID(self.startTime)) {
        [player seekToTime:self.startTime toleranceBefore:kCMTimeZero toleranceAfter:kCMTimeZero];
        self.startTime = kCMTimeInvalid;
    }
    // Clips are short and usually watched more than once; looping is what a
    // gallery reader expects and matches how Apollo plays GIF-ish media.
    __weak typeof(self) weakSelf = self;
    self.playerEndObserver =
        [[NSNotificationCenter defaultCenter] addObserverForName:AVPlayerItemDidPlayToEndTimeNotification
                                                          object:player.currentItem
                                                           queue:[NSOperationQueue mainQueue]
                                                      usingBlock:^(NSNotification *note) {
        [weakSelf.player seekToTime:kCMTimeZero];
        [weakSelf.player play];
    }];

    AVPlayerLayer *layer = [AVPlayerLayer playerLayerWithPlayer:player];
    layer.videoGravity = AVLayerVideoGravityResizeAspect;
    // On the zoomable container, over the poster: pinching a playing video
    // zooms it exactly like a photo.
    layer.frame = self.mediaContainerView.bounds;
    [self.mediaContainerView.layer addSublayer:layer];

    self.player = player;
    self.playerLayer = layer;
}

- (void)playIfPossible {
    // Players are created LAZILY, for the current page only: adjacent pages a
    // paging collection view keeps materialized show their poster frame and
    // cost no AVPlayer, no buffering, no decoder session. The player appears
    // the moment its page becomes current (this method) and disappears with
    // cell reuse.
    [self preparePlayer];
    if (!self.player) return;
    // Playback needs the session on a category that isn't silenced by the
    // ringer switch; Apollo parks it on Ambient, which mutes everything.
    BOOL muted = [self apollo_videosMuted];
    ApolloGalleryViewerActivateAudioSession(muted);
    self.player.muted = muted;
    [self.player play];
}

// The current page's player, built but not started.
- (void)preparePlayer {
    if (!self.player && self.videoURL) [self prepareVideo:self.videoURL];
}

- (BOOL)apollo_videosMuted {
    return self.mutedOverride ? self.mutedOverride.boolValue : ApolloGalleryViewerVideosMuted();
}

// A picture from the screen the viewer is embedded in, until the full-size one
// lands; Save and Share still wait for that one (fullImageLoaded stays NO).
- (void)showPlaceholderImage:(UIImage *)image {
    if (!image || self.fullImageLoaded) return;
    [self apollo_displayImage:image animation:nil];
    [self apollo_resetZoomGeometry];
}

- (void)pausePlayback {
    [self.player pause];
}

- (void)configureWithItem:(ApolloGalleryItem *)item {
    NSURL *url = item.imageURL;
    self.imageURL = url;
    // Stash the stream URL only; playIfPossible builds the player when this
    // page actually becomes current.
    // A hosted post deliberately waits on its original MP4 instead of starting
    // Reddit's silent preview while the host lookup is in flight.
    self.videoURL = (item.playsAsVideo && !item.needsHostedVideoResolution)
        ? item.videoURL : nil;

    // A grid thumbnail for this post is usually already decoded — show it
    // immediately so the page is never a black rectangle, then swap in the
    // full-size version when it lands.
    UIImage *placeholder = item.thumbnailURL ? [[ApolloGalleryImageLoader sharedLoader] cachedThumbnailForURL:item.thumbnailURL] : nil;
    ApolloGalleryDecodedImage *full = url ? [[ApolloGalleryImageLoader sharedLoader] cachedImageForURL:url] : nil;
    [self apollo_displayImage:(full.image ?: placeholder) animation:full.animatedImage];
    self.fullImageLoaded = (full != nil);
    // The fit rect depends on the image's proportions, so re-derive it whenever
    // the displayed image changes — including the placeholder→full swap, which
    // can have a different aspect if Reddit's preview was cropped.
    [self apollo_resetZoomGeometry];

    if (full || !url) {
        [self.spinner stopAnimating];
        return;
    }
    [self.spinner startAnimating];

    __weak typeof(self) weakSelf = self;
    self.request = [[ApolloGalleryImageLoader sharedLoader] loadImageAtURL:url
                                                                  progress:nil
                                                                completion:^(ApolloGalleryDecodedImage *decoded, NSData *data) {
        typeof(self) strongSelf = weakSelf;
        if (!strongSelf) return;
        // The cell may have been recycled onto a different picture while this
        // download was in flight.
        if (![strongSelf.imageURL isEqual:url]) return;
        [strongSelf.spinner stopAnimating];
        if (decoded) {
            [strongSelf apollo_displayImage:decoded.image animation:decoded.animatedImage];
            strongSelf.fullImageLoaded = YES;
            [strongSelf apollo_resetZoomGeometry];
        }
        (void)data;
    }];
}

- (void)replaceVideoURL:(NSURL *)videoURL andPlay:(BOOL)play {
    if ([self.videoURL isEqual:videoURL]) {
        if (play) [self playIfPossible];
        return;
    }
    [self teardownPlayer];
    self.videoURL = videoURL;
    if (play) [self playIfPossible];
}

- (void)apollo_doubleTapped:(UITapGestureRecognizer *)recognizer {
    if (self.isZoomed) {
        [self.zoomView setZoomScale:self.zoomView.minimumZoomScale animated:YES];
        return;
    }
    CGPoint point = [recognizer locationInView:self.imageView];
    CGFloat scale = MIN(self.zoomView.maximumZoomScale, 3.0);
    CGSize size = self.zoomView.bounds.size;
    CGRect target = CGRectMake(point.x - (size.width / scale) / 2.0,
                               point.y - (size.height / scale) / 2.0,
                               size.width / scale,
                               size.height / scale);
    [self.zoomView zoomToRect:target animated:YES];
}

#pragma mark UIScrollViewDelegate

- (UIView *)viewForZoomingInScrollView:(UIScrollView *)scrollView {
    return self.mediaContainerView;
}

- (void)scrollViewDidZoom:(UIScrollView *)scrollView {
    scrollView.panGestureRecognizer.enabled = self.isZoomed;
    [self apollo_centerContent];
}

@end

// Chrome glyphs at a fixed point size. Left unconfigured, an SF Symbol scales
// to the button's font and filled the capsule edge to edge — which is what made
// the share button look cramped and off-centre (its arrow overshoots the glyph
// box, so tight bounds read as badly aligned rather than merely tight).
static UIImage *ApolloGalleryChromeSymbol(NSString *name) {
    UIImageSymbolConfiguration *configuration =
        [UIImageSymbolConfiguration configurationWithPointSize:15.0 weight:UIImageSymbolWeightSemibold];
    return [UIImage systemImageNamed:name withConfiguration:configuration];
}

// A chrome capsule: the material underneath, one content view (label or button)
// filling it.
//
// It lays out by frame rather than Auto Layout on purpose. These pills are
// frame-positioned from -apollo_layoutChrome and some start hidden, and
// constraints inside that subtree proved unreliable — a button pinned to all
// four edges stayed 0x0, so its symbol never drew.
//
// A container is also why the material isn't just inserted into the control:
//   • UILabel draws text into its own layer contents, which any subview covers;
//   • UIButton re-orders its subviews during layout on iOS 26, so a backdrop
//     inserted at index 0 ends up ON TOP of the image, leaving a blurred ghost
//     (the title escapes, which makes the bug look inconsistent).
@interface ApolloGalleryChromePillView : UIView
@property (nonatomic, strong, nullable) UIView *materialView;
@property (nonatomic, strong) UIView *pillContentView;
@end

@implementation ApolloGalleryChromePillView
- (void)layoutSubviews {
    [super layoutSubviews];
    self.materialView.frame = self.bounds;
    self.pillContentView.frame = self.bounds;
    // Fully rounded, always: that makes a square icon button a circle and a
    // text pill a capsule, which is the shape Apple's own glass controls use.
    // A fixed radius on a 40x32 rect is what made these read as "tight boxes"
    // rather than iOS 26 controls.
    self.layer.cornerRadius = MIN(CGRectGetWidth(self.bounds), CGRectGetHeight(self.bounds)) / 2.0;
}
@end

// Builds a capsule around `content`. On Liquid Glass builds the backing is a
// real UIGlassEffect, so the viewer's controls match the rest of the iOS 26 app
// instead of reading as flat pre-26 pills; older builds keep translucent black,
// which is what stays legible over an arbitrary photo.
static ApolloGalleryChromePillView *ApolloGalleryChromePill(UIView *content, CGFloat legacyAlpha) {
    ApolloGalleryChromePillView *pill = [[ApolloGalleryChromePillView alloc] initWithFrame:CGRectZero];
    pill.clipsToBounds = YES;

    Class glassClass = ApolloClassUIGlassEffect;
    if (IsLiquidGlass() && glassClass) {
        pill.backgroundColor = UIColor.clearColor;
        id effect = [[glassClass alloc] init];
        // Interactive glass is what gives Apple's controls their press
        // response; without it the capsule is inert decoration.
        if ([effect respondsToSelector:@selector(setInteractive:)]) {
            ((void (*)(id, SEL, BOOL))objc_msgSend)(effect, @selector(setInteractive:), YES);
        }
        UIVisualEffectView *glass = [[UIVisualEffectView alloc] initWithEffect:(UIVisualEffect *)effect];
        glass.userInteractionEnabled = NO;
        [pill addSubview:glass];
        pill.materialView = glass;
    } else {
        pill.backgroundColor = [UIColor colorWithWhite:0.0 alpha:legacyAlpha];
    }

    content.backgroundColor = UIColor.clearColor;
    [pill addSubview:content];
    pill.pillContentView = content;
    return pill;
}

// Builds a chrome button and the view that should be positioned for it.
//
// On Liquid Glass we hand the whole job to UIKit's own glass button
// configuration rather than wrapping our own capsule around a plain button.
// That's what gets Apple's metrics — UIKit sizes the glass around the glyph, so
// the symbol is padded and optically centred instead of us guessing — and it's
// also what lets a button-attached UIMenu play the iOS 26 morph, since the
// button itself becomes the morph source. Elsewhere we fall back to the
// hand-rolled pill.
//
// Returns the button; `outHost` is what -apollo_layoutChrome should position
// (the button itself on glass, its pill otherwise).
static UIButton *ApolloGalleryChromeButton(UIImage *symbol, NSString *title, UIView *__strong *outHost) {
    if (IsLiquidGlass()) {
        if (@available(iOS 26.0, *)) {
            UIButtonConfiguration *configuration = [UIButtonConfiguration glassButtonConfiguration];
            configuration.image = symbol;
            configuration.title = title;
            configuration.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
            UIButton *button = [UIButton buttonWithConfiguration:configuration primaryAction:nil];
            button.tintColor = UIColor.whiteColor;
            if (outHost) *outHost = button;
            return button;
        }
    }

    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    button.tintColor = UIColor.whiteColor;
    if (symbol) [button setImage:symbol forState:UIControlStateNormal];
    if (title) {
        [button setTitle:title forState:UIControlStateNormal];
        button.titleLabel.font = [UIFont systemFontOfSize:16.0 weight:UIFontWeightSemibold];
    }
    ApolloGalleryChromePillView *pill = ApolloGalleryChromePill(button, 0.55);
    if (outHost) *outHost = pill;
    return button;
}

#pragma mark - Viewer

@interface ApolloGalleryImageViewer () <UICollectionViewDataSource, UICollectionViewDelegateFlowLayout,
                                        UIGestureRecognizerDelegate, ApolloGalleryImageViewerDelegate>
@property (nonatomic, strong) ApolloGalleryFeed *feed;
@property (nonatomic, strong) UICollectionView *collectionView;
@property (nonatomic, strong) UICollectionViewFlowLayout *layout;
@property (nonatomic) NSInteger currentIndex;
// Hosted items whose lookup this viewer is already waiting on, so repeated
// playback syncs register one completion per item, not one per sync.
@property (nonatomic, strong) NSMutableSet<ApolloGalleryItem *> *hostedLookupsAwaited;
// Applied in -viewDidLayoutSubviews once the collection view has a real size;
// setting the offset before that lands on the wrong page.
@property (nonatomic) BOOL hasAppliedInitialIndex;
@property (nonatomic) NSInteger pendingInitialIndex;

@property (nonatomic, strong) UIView *topChrome;
@property (nonatomic, strong) UIButton *doneButton;
@property (nonatomic, strong) UIView *doneHost;
@property (nonatomic, strong) UIButton *shareButton;
@property (nonatomic, strong) UIView *shareHost;
@property (nonatomic, strong) UIButton *muteButton;
@property (nonatomic, strong) UIView *muteHost;
@property (nonatomic, strong) UILabel *counterLabel;
@property (nonatomic, strong) ApolloGalleryChromePillView *counterPill;
// Embedded, the position reads like the feed's album badge instead.
@property (nonatomic, strong, nullable) UILabel *embeddedCounter;
// Embedded: opens the pages full screen in a viewer of their own, which hands
// its page, video time and mute back when it closes.
@property (nonatomic, strong, nullable) UIButton *fullScreenButton;
@property (nonatomic, strong, nullable) UIView *fullScreenHost;
// Embedded, and full screen from it: the mute control, in the transport bar
// after the duration.
@property (nonatomic, strong, nullable) UIButton *barMuteButton;
// Opened full screen from an embedded viewer: its pages are one post's, which
// the screen beneath already shows. No details card (its tap would open the
// post again), no counter for a lone picture, and no rotation offer.
@property (nonatomic) BOOL showsOnePost;
@property (nonatomic, strong) UIView *infoPanel;
@property (nonatomic, strong, nullable) UIView *infoPanelMaterial;
@property (nonatomic, strong) UITapGestureRecognizer *infoTap;
@property (nonatomic, strong) UIPanGestureRecognizer *infoPan;
// Dismissing the card gets you out of the way of THIS post, not every post:
// paging to another one (or reopening the viewer) shows its details again,
// since a new picture's title is new information rather than the thing you
// just chose to ignore.
@property (nonatomic) BOOL infoPanelHiddenForItem;
// A video's card also bows out on its own a few seconds after the chrome
// appears: you get the title, then an unobstructed picture with the transport
// still under your thumb. This is a FADE, not the layout-level dismissal
// above — tapping the chrome back on brings it straight back — and asking for
// it explicitly from the menu pins it for that post so it stops doing this.
@property (nonatomic) BOOL infoPanelAutoHidden;
@property (nonatomic) BOOL infoPanelPinnedForItem;
@property (nonatomic) NSUInteger infoPanelAutoHideGeneration;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *subtitleLabel;
@property (nonatomic, strong) UILabel *statusLabel;
@property (nonatomic, strong) ApolloGalleryChromePillView *statusPill;
@property (nonatomic, strong) UILabel *toastLabel;
@property (nonatomic, strong) ApolloGalleryChromePillView *toastPill;
@property (nonatomic) BOOL chromeVisible;

// Video transport bar — the same control set Apollo's own VideoControlsView
// gives a fullscreen video (play/pause, ±15s, scrubber, time labels), bound
// to whichever page's player is current. Apollo's actual VideoControlsView
// can't be reused here: it's a Swift view whose delegate protocol and player
// wiring are Swift-only, so the tweak rebuilds the same controls on its own
// chrome. Hidden on still-image pages.
@property (nonatomic, strong) UIView *videoBarContentView;
@property (nonatomic, strong) ApolloGalleryChromePillView *videoBarPill;
@property (nonatomic, strong) UIButton *playPauseButton;
@property (nonatomic, strong) UIButton *back15Button;
@property (nonatomic, strong) UIButton *forward15Button;
@property (nonatomic, strong) UISlider *videoSlider;
@property (nonatomic, strong) UILabel *currentTimeLabel;
@property (nonatomic, strong) UILabel *durationLabel;
// The player the periodic observer is attached to. Strong on purpose: cell
// reuse can tear the cell's player down while our token is still registered,
// and removeTimeObserver: must be sent to the exact player that handed the
// token out — so the bar keeps the player alive until it unbinds.
@property (nonatomic, strong, nullable) AVPlayer *observedPlayer;
@property (nonatomic, strong, nullable) id videoTimeObserverToken;
// While the user is dragging the slider the periodic observer must not fight
// the thumb (Apollo's doNotUpdateVideoPositionSlider, same idea).
@property (nonatomic) BOOL videoScrubbing;
@property (nonatomic) BOOL videoResumeAfterScrub;
// Scrub seeks are coalesced (Apple QA1820, Apollo's seekInProgress): at most
// one seek in flight, remembering only the LATEST finger position. Firing a
// seek per slider tick instead made fast drags queue up requests the player
// chewed through one keyframe at a time — the picture trailed the finger.
@property (nonatomic) BOOL videoSeekInFlight;
@property (nonatomic) BOOL videoHasPendingSeek;
@property (nonatomic) NSTimeInterval videoPendingSeekSeconds;
// Hold-and-drag scrubbing on the video itself (Apollo's MediaViewer has the
// same gesture as scrubPanGestureRecognizer): the long-press arms on a video
// page, and horizontal movement past a small slop turns it into a scrub. A
// press that stays still opens the actions menu instead — while the finger is
// still down, kApolloGalleryViewerHoldActionsDelay after arming, or on release
// if it lifts sooner.
// Keep the action target stable until UIKit finishes dismissing its menu.
@property (nonatomic, strong) ApolloGalleryMediaActions *mediaMenuSession;
// The hold, the one gesture that may start while a menu is closing.
@property (nonatomic, strong) UILongPressGestureRecognizer *holdPress;
@property (nonatomic) CGPoint mediaHoldPoint;
@property (nonatomic) BOOL gestureScrubArmed;
@property (nonatomic) BOOL gestureScrubActive;
@property (nonatomic) CGFloat gestureScrubStartX;
@property (nonatomic) NSTimeInterval gestureScrubStartTime;
@property (nonatomic) BOOL gestureScrubWasPlaying;
// Bumped by every hold that arms and every hold that ends, so the delayed
// hold-to-actions check only acts for the hold that scheduled it.
@property (nonatomic) NSUInteger gestureScrubHoldGeneration;

// Smart Rotation Lock (Apollo's `SmartRotationLockEnabled` setting): with
// iOS's own Portrait Orientation Lock on, UIKit will not auto-rotate no
// matter what mask we answer — so, exactly like Apollo's media viewer, we
// watch the PHYSICAL device orientation and offer a tap to rotate the media
// anyway. Nothing rotates without that tap, so an untouched orientation lock
// still behaves like an orientation lock.
@property (nonatomic, strong) UIButton *rotateOfferButton;
@property (nonatomic, strong) UIView *rotateOfferHost;
@property (nonatomic) UIInterfaceOrientation rotateOfferTargetOrientation;
@property (nonatomic) BOOL isForciblyRotated;
@property (nonatomic) NSUInteger rotateOfferGeneration;

@property (nonatomic, strong) UIPanGestureRecognizer *dismissPan;
@property (nonatomic) BOOL isDismissing;
// Full-res look-ahead: how deep (see kApolloGalleryViewerPrefetchRadius), and
// the outstanding warm-up handles keyed by item index so paging can cancel the
// ones that fell outside the window.
@property (nonatomic) NSInteger prefetchRadius;
@property (nonatomic, strong) NSMutableDictionary<NSNumber *, ApolloGalleryImageRequest *> *viewerPrefetches;
// The PAGER's size as of the last layout pass: one page, and what all the
// page math divides by. Deliberately the collection view's own bounds, not
// self.view's. UIKit snaps an autoresized subview to whole device pixels, so
// when a host gives the viewer a size that isn't on that grid the pager ends
// up a fraction of a point smaller than self.view for good. Comparing the two
// then never matched, so every page change was dropped and only the first
// video ever played (issue #1104: Gallery View shown on CarPlay through
// CarBridge/CarCast).
@property (nonatomic) CGSize lastLaidOutPageSize;
@property (nonatomic, strong, nullable) NSMutableDictionary<NSNumber *, UIImage *> *placeholderImages;
@property (nonatomic) BOOL initialPlaybackTimeUsed;
// The full-screen viewer this one opened was closing with its video paused,
// so this one comes back paused too.
@property (nonatomic) BOOL fullScreenLeftVideoPaused;
@end

@implementation ApolloGalleryImageViewer

- (instancetype)initWithFeed:(ApolloGalleryFeed *)feed initialIndex:(NSInteger)initialIndex {
    self = [super initWithNibName:nil bundle:nil];
    if (self) {
        _feed = feed;
        _initialPlaybackTime = kCMTimeInvalid;
        _pendingInitialIndex = MAX(0, MIN(initialIndex, (NSInteger)feed.items.count - 1));
        _currentIndex = _pendingInitialIndex;
        _chromeVisible = YES;
        _prefetchRadius = kApolloGalleryViewerPrefetchRadius;
        _viewerPrefetches = [NSMutableDictionary dictionary];
        // Keep the grid mounted beneath the viewer. Removing it (FullScreen)
        // left a black window behind a dragged/fading image until dismissal.
        self.modalPresentationStyle = UIModalPresentationOverFullScreen;
        self.modalPresentationCapturesStatusBarAppearance = YES;
    }
    return self;
}

- (BOOL)prefersStatusBarHidden {
    return YES;
}

- (BOOL)shouldAutorotate {
    return YES;
}

- (UIInterfaceOrientationMask)supportedInterfaceOrientations {
    return UIInterfaceOrientationMaskAllButUpsideDown;
}

#pragma mark Lifecycle

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.blackColor;
    self.view.accessibilityViewIsModal = !self.embedded;
    // The viewer is a black fullscreen surface with white text and icons, but
    // the APP is usually in light mode — so the iOS 26 glass pills first
    // resolved their LIGHT variant (white frost, unreadable white-on-white
    // labels) and only flipped dark once UIKit's adaptive glass sampled the
    // dark backdrop, a visible white→dark pop on every open. Pin the whole
    // hierarchy dark, like Apollo's own media viewer: glass renders its dark
    // variant from the first frame and the legacy translucent-black pills are
    // unaffected.
    self.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;

    self.layout = [[UICollectionViewFlowLayout alloc] init];
    self.layout.scrollDirection = UICollectionViewScrollDirectionHorizontal;
    self.layout.minimumLineSpacing = 0.0;
    self.layout.minimumInteritemSpacing = 0.0;
    self.layout.sectionInset = UIEdgeInsetsZero;

    self.collectionView = [[UICollectionView alloc] initWithFrame:self.view.bounds collectionViewLayout:self.layout];
    self.collectionView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.collectionView.dataSource = self;
    self.collectionView.delegate = self;
    self.collectionView.pagingEnabled = YES;
    self.collectionView.backgroundColor = UIColor.blackColor;
    self.collectionView.showsHorizontalScrollIndicator = NO;
    self.collectionView.alwaysBounceVertical = NO;
    self.collectionView.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    [self.collectionView registerClass:[ApolloGalleryViewerCell class] forCellWithReuseIdentifier:kApolloGalleryViewerCellID];
    [self.view addSubview:self.collectionView];

    [self apollo_buildChrome];

    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(apollo_singleTapped:)];
    tap.numberOfTapsRequired = 1;
    tap.delegate = self;
    [self.view addGestureRecognizer:tap];

    UILongPressGestureRecognizer *longPress = [[UILongPressGestureRecognizer alloc] initWithTarget:self
                                                                                            action:@selector(apollo_longPressed:)];
    longPress.delegate = self;
    [self.view addGestureRecognizer:longPress];
    self.holdPress = longPress;

    // Embedded, the screen around the viewer owns closing it.
    if (!self.embedded) {
        self.dismissPan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(apollo_dismissPanned:)];
        self.dismissPan.delegate = self;
        [self.view addGestureRecognizer:self.dismissPan];
    }

    [self apollo_updateChromeContent];
    if (self.embedded) return;

    // Physical device orientation keeps reporting while the INTERFACE is
    // locked, which is what makes the smart-rotation offer possible.
    [[UIDevice currentDevice] beginGeneratingDeviceOrientationNotifications];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(apollo_deviceOrientationChanged:)
                                                 name:UIDeviceOrientationDidChangeNotification
                                               object:nil];
}

// Presented on top of Apollo's portrait-locked stack, so the mask the
// container hierarchy answers only widens once ApolloGalleryOrientation sees
// THIS controller as the visible leaf. Poking on appear is what lets a wide
// video adopt the orientation the device is already being held at, instead of
// waiting for the next physical rotation.
- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    if (@available(iOS 16.0, *)) {
        [self setNeedsUpdateOfSupportedInterfaceOrientations];
    }
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    // A forced rotation belongs to the viewer only: hand the app back to
    // portrait on the way out, or the feed underneath is left sideways while
    // the user's orientation lock says otherwise. Guarded on isBeingDismissed
    // so presenting a share sheet over the viewer doesn't unrotate it.
    if (self.isForciblyRotated && (self.isBeingDismissed || self.isDismissing)) {
        self.isForciblyRotated = NO;
        [self apollo_requestInterfaceOrientation:UIInterfaceOrientationPortrait];
    }
    // Nothing should keep playing behind or after the viewer.
    [self pausePlayback];
}

- (void)pausePlayback {
    for (UICollectionViewCell *cell in self.collectionView.visibleCells) {
        if ([cell isMemberOfClass:[ApolloGalleryViewerCell class]]) {
            [(ApolloGalleryViewerCell *)cell pausePlayback];
        }
    }
}

- (void)dealloc {
    // The periodic transport observer must come off the exact player that
    // issued it before that player goes away.
    if (_observedPlayer && _videoTimeObserverToken) {
        [_observedPlayer removeTimeObserver:_videoTimeObserverToken];
    }
    [[NSNotificationCenter defaultCenter] removeObserver:self
                                                    name:UIDeviceOrientationDidChangeNotification
                                                  object:nil];
    // An embedded viewer never began them, and the count is shared app-wide.
    if (!_embedded) [[UIDevice currentDevice] endGeneratingDeviceOrientationNotifications];
}

- (void)didReceiveMemoryWarning {
    [super didReceiveMemoryWarning];
    // The loader is already dropping its caches; stop feeding it. Look-ahead
    // stays off for the rest of this viewer session — the current page still
    // loads full-res on demand, neighbours just wait until they're current.
    self.prefetchRadius = 0;
    for (ApolloGalleryImageRequest *request in self.viewerPrefetches.allValues) {
        [request cancel];
    }
    [self.viewerPrefetches removeAllObjects];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    // Page geometry comes from the pager itself (see lastLaidOutPageSize).
    // It has already followed self.view here: autoresizing runs as soon as
    // the view's bounds change, ahead of this layout pass.
    CGSize size = self.collectionView.bounds.size;
    if (size.width <= 0.0 || size.height <= 0.0) return;

    if (!CGSizeEqualToSize(size, self.lastLaidOutPageSize)) {
        ApolloLog(@"[Gallery] viewer page size %.3fx%.3f (view %.3fx%.3f)",
                  size.width, size.height, self.view.bounds.size.width, self.view.bounds.size.height);
        self.lastLaidOutPageSize = size;
        [self.layout invalidateLayout];
    }
    [self apollo_layoutChrome];

    // First real layout: jump to the tapped picture without an animation.
    if (!self.hasAppliedInitialIndex && self.feed.items.count > 0) {
        self.hasAppliedInitialIndex = YES;
        NSInteger index = MAX(0, MIN(self.pendingInitialIndex, (NSInteger)self.feed.items.count - 1));
        [self.collectionView layoutIfNeeded];
        [self.collectionView setContentOffset:CGPointMake(size.width * index, 0.0) animated:NO];
        self.currentIndex = index;
        [self apollo_updateChromeContent];
        // A video opens CLEAN — the clip is the point, and every control it
        // needs lives behind the same tap that toggles chrome everywhere
        // else. Still pictures keep the chrome up on arrival as before.
        if ([self apollo_currentItem].playsAsVideo && self.chromeVisible) {
            [self apollo_setChromeVisible:NO animated:NO];
        }
        [self apollo_syncPlayback];
        // That sync ran before the jumped-to page's cell existed (cells for
        // the new offset materialize on the NEXT layout pass), so a video
        // landing page had no player to start — the pass after the cells are
        // real is what actually begins playback on open.
        __weak typeof(self) weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakSelf apollo_syncPlayback];
        });
        [self apollo_prefetchAroundIndex:index];
    } else if (self.hasAppliedInitialIndex) {
        // Rotation moves the page boundaries; re-anchor on the current picture.
        CGFloat expected = size.width * self.currentIndex;
        if (fabs(self.collectionView.contentOffset.x - expected) > 1.0 && !self.collectionView.isDragging) {
            [self.collectionView setContentOffset:CGPointMake(expected, 0.0) animated:NO];
        }
    }
}

#pragma mark Chrome

// Every overlay control sits on a translucent black capsule so it stays legible
// over an arbitrary photo — the same treatment in Liquid Glass and legacy
// builds, since the backdrop here is the picture, not app chrome.
- (void)apollo_buildChrome {
    self.doneButton = ApolloGalleryChromeButton(nil, @"Done", &_doneHost);
    [self.doneButton addTarget:self action:@selector(apollo_donePressed) forControlEvents:UIControlEventTouchUpInside];
    self.doneHost.hidden = self.embedded;
    [self.view addSubview:self.doneHost];

    self.counterLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.counterLabel.textColor = UIColor.whiteColor;
    self.counterLabel.font = [UIFont monospacedDigitSystemFontOfSize:14.0 weight:UIFontWeightSemibold];
    self.counterLabel.textAlignment = NSTextAlignmentCenter;
    self.counterPill = ApolloGalleryChromePill(self.counterLabel, 0.55);
    [self.view addSubview:self.counterPill];

    self.shareButton = ApolloGalleryChromeButton(ApolloGalleryChromeSymbol(@"square.and.arrow.up"), nil, &_shareHost);
    // A button-attached UIMenu, NOT a presented action sheet. That's what plays
    // the iOS 26 morph out of the button; an alert-controller popover gets no
    // such animation, which is why this felt unlike the rest of the app. The
    // menu itself is rebuilt per page in -apollo_updateChromeContent.
    self.shareButton.showsMenuAsPrimaryAction = YES;
    self.shareButton.accessibilityLabel = @"Share";
    if (self.embeddedMenu) {
        // The screen around the viewer supplies the menu: the button opens
        // the one holding the media does.
        self.shareButton.showsMenuAsPrimaryAction = NO;
        [self.shareButton addTarget:self action:@selector(apollo_shareTapped) forControlEvents:UIControlEventTouchUpInside];
    }
    self.shareHost.hidden = self.embedded && !self.embeddedMenu;
    [self.view addSubview:self.shareHost];

    if (self.embedded) {
        self.fullScreenButton = ApolloGalleryChromeButton(ApolloGalleryChromeSymbol(@"arrow.up.left.and.arrow.down.right"),
                                                          nil, &_fullScreenHost);
        self.fullScreenButton.accessibilityLabel = @"Full Screen";
        [self.fullScreenButton addTarget:self action:@selector(apollo_fullScreenTapped)
                        forControlEvents:UIControlEventTouchUpInside];
        [self.view addSubview:self.fullScreenHost];

        // The feed's album badge (ApolloFeedGalleryCarousel), not a new one.
        UILabel *badge = [[UILabel alloc] initWithFrame:CGRectZero];
        badge.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.62];
        badge.textColor = UIColor.whiteColor;
        badge.font = [UIFont monospacedDigitSystemFontOfSize:12.0 weight:UIFontWeightSemibold];
        badge.textAlignment = NSTextAlignmentCenter;
        badge.layer.cornerRadius = 13.0;
        badge.clipsToBounds = YES;
        badge.hidden = YES;
        [self.view addSubview:badge];
        self.embeddedCounter = badge;
    }

    // Only shown while a video/GIF page is up; still images have nothing to mute.
    self.muteButton = ApolloGalleryChromeButton(ApolloGalleryChromeSymbol(@"speaker.slash.fill"), nil, &_muteHost);
    [self.muteButton addTarget:self action:@selector(apollo_muteTapped) forControlEvents:UIControlEventTouchUpInside];
    // Hidden until a page that can actually make noise is on screen.
    self.muteHost.hidden = YES;
    [self.view addSubview:self.muteHost];

    // Bottom-left post details. Tapping it leaves the gallery for the real post.
    // The info panel positions its own labels, so it gets the material directly
    // rather than through a pill; a plain UIView doesn't reorder subviews.
    self.infoPanel = [[UIView alloc] initWithFrame:CGRectZero];
    self.infoPanel.layer.cornerRadius = 14.0;
    self.infoPanel.layer.cornerCurve = kCACornerCurveContinuous;
    self.infoPanel.clipsToBounds = YES;
    {
        Class glassClass = ApolloClassUIGlassEffect;
        if (IsLiquidGlass() && glassClass) {
            self.infoPanel.backgroundColor = UIColor.clearColor;
            UIVisualEffectView *glass = [[UIVisualEffectView alloc] initWithEffect:[[glassClass alloc] init]];
            glass.userInteractionEnabled = NO;
            glass.frame = self.infoPanel.bounds;
            glass.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
            [self.infoPanel addSubview:glass];
            self.infoPanelMaterial = glass;
        } else {
            self.infoPanel.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.55];
        }
    }
    [self.view addSubview:self.infoPanel];

    // (material added above sits at index 0, behind these labels)
    self.titleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    ApolloSpellingSetExcluded(self.titleLabel, YES); // the post title keeps the author's spelling
    self.titleLabel.textColor = UIColor.whiteColor;
    self.titleLabel.font = [UIFont systemFontOfSize:14.0 weight:UIFontWeightSemibold];
    self.titleLabel.numberOfLines = 2;
    [self.infoPanel addSubview:self.titleLabel];

    self.subtitleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.subtitleLabel.textColor = [UIColor colorWithWhite:1.0 alpha:0.75];
    self.subtitleLabel.font = [UIFont systemFontOfSize:12.0 weight:UIFontWeightRegular];
    self.subtitleLabel.numberOfLines = 1;
    [self.infoPanel addSubview:self.subtitleLabel];

    self.infoTap = [[UITapGestureRecognizer alloc] initWithTarget:self
                                                           action:@selector(apollo_infoPanelTapped)];
    self.infoTap.delegate = self;
    [self.infoPanel addGestureRecognizer:self.infoTap];

    // Dismissing the card is what makes the transport usable on its own: the
    // title block is the tallest piece of chrome, and on a wide video it is
    // the part most likely to be in the way. It swipes away sideways rather
    // than carrying a close button — the card is small, and a permanent ×
    // both clutters it and eats the width the title needs. Vertical is spoken
    // for (that is the viewer's swipe-to-close), so this takes horizontal.
    self.infoPan = [[UIPanGestureRecognizer alloc] initWithTarget:self
                                                            action:@selector(apollo_infoPanelPanned:)];
    self.infoPan.delegate = self;
    [self.infoPanel addGestureRecognizer:self.infoPan];
    self.infoPanel.accessibilityHint = @"Swipe sideways to hide";

    self.statusLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.statusLabel.textColor = UIColor.whiteColor;
    self.statusLabel.font = [UIFont systemFontOfSize:12.0 weight:UIFontWeightSemibold];
    self.statusLabel.textAlignment = NSTextAlignmentCenter;
    self.statusPill = ApolloGalleryChromePill(self.statusLabel, 0.55);
    self.statusPill.alpha = 0.0;
    [self.view addSubview:self.statusPill];

    self.toastLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.toastLabel.textColor = UIColor.whiteColor;
    self.toastLabel.font = [UIFont systemFontOfSize:14.0 weight:UIFontWeightSemibold];
    self.toastLabel.textAlignment = NSTextAlignmentCenter;
    self.toastPill = ApolloGalleryChromePill(self.toastLabel, 0.7);
    self.toastPill.alpha = 0.0;
    [self.view addSubview:self.toastPill];

    [self apollo_buildVideoBar];

    self.rotateOfferButton = ApolloGalleryChromeButton(ApolloGalleryChromeSymbol(@"rotate.right"),
                                                       @"Tap to Rotate", &_rotateOfferHost);
    [self.rotateOfferButton addTarget:self action:@selector(apollo_rotateOfferTapped)
                     forControlEvents:UIControlEventTouchUpInside];
    self.rotateOfferHost.hidden = YES;
    [self.view addSubview:self.rotateOfferHost];
}

#pragma mark Smart Rotation Lock

// Apollo's own setting, read live so toggling it in Settings takes effect on
// the next page. Absent means on: that is how Apollo ships it.
static BOOL ApolloGallerySmartRotationLockEnabled(void) {
    id stored = [[NSUserDefaults standardUserDefaults] objectForKey:@"SmartRotationLockEnabled"];
    return stored ? [stored boolValue] : YES;
}

static UIInterfaceOrientation ApolloGalleryInterfaceOrientationForDevice(UIDeviceOrientation device) {
    // The landscape cases are deliberately crossed: a device rotated left
    // presents a right-hand-side-up interface.
    switch (device) {
        case UIDeviceOrientationLandscapeLeft:  return UIInterfaceOrientationLandscapeRight;
        case UIDeviceOrientationLandscapeRight: return UIInterfaceOrientationLandscapeLeft;
        case UIDeviceOrientationPortrait:       return UIInterfaceOrientationPortrait;
        default:                                return UIInterfaceOrientationUnknown;
    }
}

- (UIInterfaceOrientation)apollo_currentInterfaceOrientation {
    UIWindowScene *scene = self.view.window.windowScene;
    return scene ? scene.interfaceOrientation : UIInterfaceOrientationPortrait;
}

// Debounced: a physical turn passes through several intermediate readings
// (including face-up/face-down), and UIKit needs a beat to settle its own
// rotation when the lock is OFF — offering a button mid-turn would flash it
// on every unlocked rotation too.
- (void)apollo_deviceOrientationChanged:(NSNotification *)notification {
    NSUInteger generation = ++self.rotateOfferGeneration;
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.4 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        typeof(self) strongSelf = weakSelf;
        if (!strongSelf || strongSelf.rotateOfferGeneration != generation) return;
        [strongSelf apollo_updateRotationOffer];
    });
    (void)notification;
}

- (void)apollo_updateRotationOffer {
    if (self.isDismissing || self.embedded || self.showsOnePost || !ApolloGallerySmartRotationLockEnabled()) {
        [self apollo_hideRotationOffer];
        return;
    }

    UIInterfaceOrientation wanted = ApolloGalleryInterfaceOrientationForDevice(UIDevice.currentDevice.orientation);
    if (wanted == UIInterfaceOrientationUnknown) return;   // flat on a table: keep whatever is showing
    UIInterfaceOrientation current = [self apollo_currentInterfaceOrientation];
    // Already agreeing means the lock is off (UIKit rotated by itself) or the
    // user already accepted an offer — either way there is nothing to offer.
    if (wanted == current) {
        [self apollo_hideRotationOffer];
        return;
    }

    ApolloGalleryItem *item = [self apollo_currentItem];
    NSString *noun = @"Image";
    if (item.playsAsVideo) noun = @"Video";
    else if (item.kind == ApolloGalleryMediaKindGIF) noun = @"GIF";
    BOOL rotatingBack = UIInterfaceOrientationIsPortrait(wanted) && self.isForciblyRotated;
    NSString *title = rotatingBack ? @"Tap to Rotate Back"
                                   : [NSString stringWithFormat:@"Tap to Rotate %@", noun];

    self.rotateOfferTargetOrientation = wanted;
    [self.rotateOfferButton setTitle:title forState:UIControlStateNormal];
    if (@available(iOS 15.0, *)) {
        if (self.rotateOfferButton.configuration) {
            UIButtonConfiguration *configuration = self.rotateOfferButton.configuration;
            configuration.title = title;
            self.rotateOfferButton.configuration = configuration;
        }
    }
    if (self.rotateOfferHost.hidden) {
        self.rotateOfferHost.hidden = NO;
        self.rotateOfferHost.alpha = 0.0;
        [UIView animateWithDuration:0.2 animations:^{ self.rotateOfferHost.alpha = 1.0; }];
    }
    [self.view setNeedsLayout];
}

- (void)apollo_hideRotationOffer {
    if (self.rotateOfferHost.hidden) return;
    [UIView animateWithDuration:0.2 animations:^{
        self.rotateOfferHost.alpha = 0.0;
    } completion:^(BOOL finished) {
        self.rotateOfferHost.hidden = YES;
        (void)finished;
    }];
}

- (void)apollo_rotateOfferTapped {
    UIInterfaceOrientation target = self.rotateOfferTargetOrientation;
    if (target == UIInterfaceOrientationUnknown) return;
    [self apollo_hideRotationOffer];
    // Forcing geometry is the ONLY thing that moves a locked interface, which
    // is why this lives behind an explicit tap.
    self.isForciblyRotated = !UIInterfaceOrientationIsPortrait(target);
    [self apollo_requestInterfaceOrientation:target];
}

- (void)apollo_requestInterfaceOrientation:(UIInterfaceOrientation)orientation {
    if (@available(iOS 16.0, *)) {
        UIWindowScene *scene = self.view.window.windowScene;
        if (!scene) return;
        UIInterfaceOrientationMask mask;
        switch (orientation) {
            case UIInterfaceOrientationLandscapeLeft:  mask = UIInterfaceOrientationMaskLandscapeLeft; break;
            case UIInterfaceOrientationLandscapeRight: mask = UIInterfaceOrientationMaskLandscapeRight; break;
            default:                                   mask = UIInterfaceOrientationMaskPortrait; break;
        }
        [self setNeedsUpdateOfSupportedInterfaceOrientations];
        UIWindowSceneGeometryPreferencesIOS *preferences =
            [[UIWindowSceneGeometryPreferencesIOS alloc] initWithInterfaceOrientations:mask];
        [scene requestGeometryUpdateWithPreferences:preferences errorHandler:^(NSError *error) {
            ApolloLogError(@"[Gallery] rotate request failed: %@", error.localizedDescription);
        }];
    }
}

// One capsule holding the whole transport row; children are frame-positioned
// from -apollo_layoutChrome like every other chrome element (see the pill
// class comment for why Auto Layout is avoided in this subtree).
- (void)apollo_buildVideoBar {
    self.videoBarContentView = [[UIView alloc] initWithFrame:CGRectZero];

    UIButton * (^transportButton)(NSString *, SEL) = ^UIButton *(NSString *symbol, SEL action) {
        UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
        button.tintColor = UIColor.whiteColor;
        [button setImage:ApolloGalleryChromeSymbol(symbol) forState:UIControlStateNormal];
        [button addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
        [self.videoBarContentView addSubview:button];
        return button;
    };
    self.playPauseButton = transportButton(@"pause.fill", @selector(apollo_playPauseTapped));
    self.playPauseButton.accessibilityLabel = @"Pause";
    self.back15Button = transportButton(@"gobackward.15", @selector(apollo_back15Tapped));
    self.back15Button.accessibilityLabel = @"Back 15 seconds";
    self.forward15Button = transportButton(@"goforward.15", @selector(apollo_forward15Tapped));
    self.forward15Button.accessibilityLabel = @"Forward 15 seconds";
    if (self.embedded || self.showsOnePost) {
        self.barMuteButton = transportButton(@"speaker.slash.fill", @selector(apollo_muteTapped));
        self.barMuteButton.hidden = YES;
    }

    UILabel * (^timeLabel)(NSTextAlignment) = ^UILabel *(NSTextAlignment alignment) {
        UILabel *label = [[UILabel alloc] initWithFrame:CGRectZero];
        label.textColor = UIColor.whiteColor;
        label.font = [UIFont monospacedDigitSystemFontOfSize:11.0 weight:UIFontWeightSemibold];
        label.textAlignment = alignment;
        label.text = @"0:00";
        [self.videoBarContentView addSubview:label];
        return label;
    };
    self.currentTimeLabel = timeLabel(NSTextAlignmentRight);
    self.durationLabel = timeLabel(NSTextAlignmentLeft);

    self.videoSlider = [[UISlider alloc] initWithFrame:CGRectZero];
    self.videoSlider.minimumValue = 0.0;
    self.videoSlider.maximumValue = 1.0;
    self.videoSlider.minimumTrackTintColor = UIColor.whiteColor;
    self.videoSlider.maximumTrackTintColor = [UIColor colorWithWhite:1.0 alpha:0.35];
    [self.videoSlider addTarget:self action:@selector(apollo_sliderTouchedDown)
               forControlEvents:UIControlEventTouchDown];
    [self.videoSlider addTarget:self action:@selector(apollo_sliderValueChanged)
               forControlEvents:UIControlEventValueChanged];
    [self.videoSlider addTarget:self action:@selector(apollo_sliderTouchEnded)
               forControlEvents:(UIControlEventTouchUpInside | UIControlEventTouchUpOutside | UIControlEventTouchCancel)];
    [self.videoBarContentView addSubview:self.videoSlider];

    self.videoBarPill = ApolloGalleryChromePill(self.videoBarContentView, 0.55);
    self.videoBarPill.hidden = YES;
    [self.view addSubview:self.videoBarPill];
}

- (void)apollo_layoutChrome {
    CGRect bounds = self.view.bounds;
    UIEdgeInsets safe = ApolloDeviceChromeInsetsForView(self.view);

    CGFloat top = safe.top + 12.0;
    CGFloat side = MAX(16.0, safe.left + 16.0);
    CGFloat rightSide = MAX(16.0, safe.right + 16.0);

    // Icon buttons are SQUARE, so the capsule renders as a circle — the shape
    // Apple uses for single-glyph glass controls. The old 40x32 rect with a
    // fixed 16pt radius is what made them read as tight little boxes.
    CGFloat const controlHeight = 36.0;
    CGFloat const iconSize = controlHeight;
    CGFloat const controlGap = 8.0;

    self.doneHost.frame = CGRectMake(side, top, 74.0, controlHeight);
    self.shareHost.frame = CGRectMake(bounds.size.width - rightSide - iconSize, top, iconSize, controlHeight);
    CGFloat trailing = CGRectGetMinX(self.shareHost.frame);
    if (!self.muteHost.hidden) {
        self.muteHost.frame = CGRectMake(trailing - controlGap - iconSize, top, iconSize, controlHeight);
        trailing = CGRectGetMinX(self.muteHost.frame);
    }
    if (self.embedded) {
        // Full Screen at the top left; Share at the top right, with the
        // album's position beside it in the feed badge's style.
        self.fullScreenHost.frame = CGRectMake(side, top, iconSize, controlHeight);
        CGFloat badgeTrailing = self.shareHost.hidden ? bounds.size.width - rightSide
                                                      : CGRectGetMinX(self.shareHost.frame) - controlGap;
        self.embeddedCounter.frame = CGRectMake(badgeTrailing - 48.0, top + (controlHeight - 26.0) / 2.0, 48.0, 26.0);
    }
    CGFloat counterWidth = 88.0;
    self.counterPill.frame = CGRectMake(trailing - controlGap - counterWidth, top, counterWidth, controlHeight);
    self.statusPill.frame = CGRectMake((bounds.size.width - 156.0) / 2.0, CGRectGetMaxY(self.counterPill.frame) + 8.0, 156.0, 28.0);

    CGFloat bottom = safe.bottom + 16.0;
    // Two different widths on purpose. The info panel keeps a readable line
    // length, so it stays capped; the transport is a scrubber and takes the
    // whole width it can get — capping it too is what left the controls
    // huddled in the left half of a landscape screen.
    CGFloat availableWidth = MAX(0.0, bounds.size.width - side - rightSide);
    CGFloat panelWidth = MIN(availableWidth, 460.0);
    CGFloat videoBarWidth = availableWidth;
    CGFloat textWidth = panelWidth - 24.0;

    CGSize titleSize = CGSizeZero;
    if (self.titleLabel.text.length > 0) {
        titleSize = [self.titleLabel sizeThatFits:CGSizeMake(textWidth, CGFLOAT_MAX)];
        titleSize.width = textWidth;
    }
    CGSize subtitleSize = CGSizeZero;
    if (self.subtitleLabel.text.length > 0) {
        subtitleSize = [self.subtitleLabel sizeThatFits:CGSizeMake(textWidth, CGFLOAT_MAX)];
        subtitleSize.width = textWidth;
    }
    CGFloat gap = (titleSize.height > 0.0 && subtitleSize.height > 0.0) ? 3.0 : 0.0;
    CGFloat panelHeight = 20.0 + titleSize.height + gap + subtitleSize.height;
    // Embedded beside the post, its title and author are already on screen.
    BOOL showsInfo = (titleSize.height + subtitleSize.height) > 0.0 && !self.infoPanelHiddenForItem && !self.embedded
        && !self.showsOnePost;
    self.infoPanel.hidden = !showsInfo;
    self.titleLabel.frame = CGRectMake(12.0, 10.0, titleSize.width, titleSize.height);
    self.subtitleLabel.frame = CGRectMake(12.0, 10.0 + titleSize.height + gap, subtitleSize.width, subtitleSize.height);

    CGFloat const videoBarHeight = 44.0;
    BOOL showsBar = !self.videoBarPill.hidden;
    // The transport owns the bottom edge in both orientations — where a video
    // player's controls belong — with the post card stacked above it. On a
    // still image there is no transport, so the card takes the bottom itself.
    CGFloat barY = bounds.size.height - bottom - videoBarHeight;
    self.videoBarPill.frame = CGRectMake(side, barY, videoBarWidth, videoBarHeight);
    CGFloat infoBottom = showsBar ? (barY - 8.0) : (bounds.size.height - bottom);
    self.infoPanel.frame = CGRectMake(side, infoBottom - panelHeight, panelWidth, panelHeight);
    {
        CGFloat const buttonSize = 36.0;
        CGFloat const buttonGap = 2.0;
        CGFloat const edgePadding = 8.0;
        CGFloat const timeWidth = 44.0;
        CGFloat barMidY = videoBarHeight / 2.0;
        CGFloat x = edgePadding;
        self.playPauseButton.frame = CGRectMake(x, barMidY - buttonSize / 2.0, buttonSize, buttonSize);
        x = CGRectGetMaxX(self.playPauseButton.frame) + buttonGap;
        self.back15Button.frame = CGRectMake(x, barMidY - buttonSize / 2.0, buttonSize, buttonSize);
        x = CGRectGetMaxX(self.back15Button.frame) + buttonGap;
        self.forward15Button.frame = CGRectMake(x, barMidY - buttonSize / 2.0, buttonSize, buttonSize);

        CGFloat durationRight = videoBarWidth - edgePadding - 4.0;
        if (self.barMuteButton && !self.barMuteButton.hidden) {
            self.barMuteButton.frame = CGRectMake(videoBarWidth - edgePadding - buttonSize, barMidY - buttonSize / 2.0,
                                                  buttonSize, buttonSize);
            durationRight = CGRectGetMinX(self.barMuteButton.frame) - buttonGap;
        }
        self.durationLabel.frame = CGRectMake(durationRight - timeWidth, barMidY - 9.0, timeWidth, 18.0);
        // The Duo's post column at its narrowest leaves the scrubber no track:
        // drop the ±15 buttons before the scrubber gets shorter than 80pt.
        BOOL showsSkips = CGRectGetMinX(self.durationLabel.frame) - 6.0
            - (CGRectGetMaxX(self.forward15Button.frame) + 6.0 + timeWidth + 6.0) >= 80.0;
        self.back15Button.hidden = self.forward15Button.hidden = !showsSkips;
        UIView *lastButton = showsSkips ? self.forward15Button : self.playPauseButton;
        CGFloat sliderLeft = CGRectGetMaxX(lastButton.frame) + 6.0 + timeWidth + 6.0;
        self.currentTimeLabel.frame = CGRectMake(CGRectGetMaxX(lastButton.frame) + 6.0,
                                                 barMidY - 9.0, timeWidth, 18.0);
        CGFloat sliderRight = CGRectGetMinX(self.durationLabel.frame) - 6.0;
        self.videoSlider.frame = CGRectMake(sliderLeft, barMidY - 16.0,
                                            MAX(sliderRight - sliderLeft, 40.0), 32.0);
    }

    // Rotation offer: centered just under the top chrome, clear of the
    // controls at the bottom.
    if (!self.rotateOfferHost.hidden) {
        CGSize offerSize = [self.rotateOfferHost sizeThatFits:CGSizeMake(bounds.size.width - 2.0 * side, 44.0)];
        CGFloat offerWidth = MIN(MAX(offerSize.width, 180.0), bounds.size.width - 2.0 * side);
        self.rotateOfferHost.frame = CGRectMake((bounds.size.width - offerWidth) / 2.0,
                                                top + controlHeight + 12.0, offerWidth, 40.0);
    }

    // Above whichever bottom pill is highest, so the toast never lands on the
    // controls in either orientation.
    CGFloat toastAnchor = bounds.size.height - bottom;
    if (showsBar) toastAnchor = MIN(toastAnchor, CGRectGetMinY(self.videoBarPill.frame));
    if (showsInfo) toastAnchor = MIN(toastAnchor, CGRectGetMinY(self.infoPanel.frame));
    self.toastPill.frame = CGRectMake((bounds.size.width - 220.0) / 2.0,
                                       toastAnchor - 46.0,
                                       220.0, 32.0);
}

#pragma mark Video transport

static NSString *ApolloGalleryTimeString(NSTimeInterval seconds) {
    if (!isfinite(seconds) || seconds < 0.0) seconds = 0.0;
    NSInteger total = (NSInteger)llround(seconds);
    NSInteger hours = total / 3600;
    NSInteger minutes = (total % 3600) / 60;
    NSInteger secs = total % 60;
    if (hours > 0) return [NSString stringWithFormat:@"%ld:%02ld:%02ld", (long)hours, (long)minutes, (long)secs];
    return [NSString stringWithFormat:@"%ld:%02ld", (long)minutes, (long)secs];
}

// The duration the transport math should trust: the loaded item's own when
// it's known, else what Reddit reported for the post.
- (NSTimeInterval)apollo_currentVideoDuration {
    AVPlayerItem *item = self.observedPlayer.currentItem;
    CMTime duration = item ? item.duration : kCMTimeInvalid;
    if (CMTIME_IS_NUMERIC(duration) && CMTimeGetSeconds(duration) > 0.0) {
        return CMTimeGetSeconds(duration);
    }
    return [self apollo_currentItem].duration;
}

// Attach the transport to (exactly) the current page's player. Safe to call
// repeatedly — rebinding to the same player is a no-op, so the sync passes
// that fire on every page settle don't churn observers.
- (void)apollo_bindVideoBarToPlayer:(AVPlayer *)player {
    if (player == self.observedPlayer) {
        [self apollo_refreshVideoBarNow];
        return;
    }
    if (self.observedPlayer && self.videoTimeObserverToken) {
        [self.observedPlayer removeTimeObserver:self.videoTimeObserverToken];
    }
    self.videoTimeObserverToken = nil;
    self.observedPlayer = player;
    self.videoScrubbing = NO;
    if (!player) {
        [self apollo_refreshVideoBarNow];
        return;
    }

    __weak typeof(self) weakSelf = self;
    self.videoTimeObserverToken =
        [player addPeriodicTimeObserverForInterval:CMTimeMake(1, 4)
                                             queue:dispatch_get_main_queue()
                                        usingBlock:^(CMTime time) {
        [weakSelf apollo_refreshVideoBarNow];
        (void)time;
    }];
    [self apollo_refreshVideoBarNow];
}

- (void)apollo_refreshVideoBarNow {
    AVPlayer *player = self.observedPlayer;
    ApolloGalleryItem *item = [self apollo_currentItem];
    BOOL showsBar = item.playsAsVideo;
    self.videoBarPill.hidden = !showsBar;
    if (!showsBar) return;

    NSTimeInterval duration = [self apollo_currentVideoDuration];
    NSTimeInterval current = player ? CMTimeGetSeconds(player.currentTime) : 0.0;
    if (!isfinite(current) || current < 0.0) current = 0.0;
    if (duration > 0.0) current = MIN(current, duration);

    self.currentTimeLabel.text = ApolloGalleryTimeString(current);
    self.durationLabel.text = ApolloGalleryTimeString(duration);
    if (!self.videoScrubbing) {
        self.videoSlider.value = duration > 0.0 ? (float)(current / duration) : 0.0f;
    }
    self.videoSlider.enabled = (player != nil && duration > 0.0);
    self.back15Button.enabled = (player != nil);
    self.forward15Button.enabled = (player != nil);
    self.playPauseButton.enabled = (player != nil);

    BOOL playing = player && player.rate > 0.0f;
    [self.playPauseButton setImage:ApolloGalleryChromeSymbol(playing ? @"pause.fill" : @"play.fill")
                          forState:UIControlStateNormal];
    self.playPauseButton.accessibilityLabel = playing ? @"Pause" : @"Play";
}

// The one entry point for scrub-time seeks (slider and hold-drag both).
// Loose tolerance keeps the preview frame cheap; the coalescing keeps the
// player working on exactly one position — the newest — instead of a backlog.
- (void)apollo_scrubSeekToSeconds:(NSTimeInterval)target {
    AVPlayer *player = self.observedPlayer;
    if (!player) return;
    if (self.videoSeekInFlight) {
        self.videoPendingSeekSeconds = target;
        self.videoHasPendingSeek = YES;
        return;
    }
    self.videoSeekInFlight = YES;
    __weak typeof(self) weakSelf = self;
    [player seekToTime:CMTimeMakeWithSeconds(target, 600)
       toleranceBefore:kCMTimePositiveInfinity
        toleranceAfter:kCMTimePositiveInfinity
     completionHandler:^(BOOL finished) {
        dispatch_async(dispatch_get_main_queue(), ^{
            typeof(self) strongSelf = weakSelf;
            if (!strongSelf) return;
            strongSelf.videoSeekInFlight = NO;
            if (strongSelf.videoHasPendingSeek) {
                strongSelf.videoHasPendingSeek = NO;
                [strongSelf apollo_scrubSeekToSeconds:strongSelf.videoPendingSeekSeconds];
            }
        });
        (void)finished;
    }];
}

- (void)apollo_playPauseTapped {
    AVPlayer *player = self.observedPlayer;
    if (!player) return;
    if (player.rate > 0.0f) {
        [player pause];
    } else {
        // Play at the end restarts, like Apollo's own play button on a
        // finished clip (the loop normally hides this, but a paused-at-end
        // player can land here).
        NSTimeInterval duration = [self apollo_currentVideoDuration];
        NSTimeInterval current = CMTimeGetSeconds(player.currentTime);
        if (duration > 0.0 && current >= duration - 0.1) {
            [player seekToTime:kCMTimeZero];
        }
        [[self apollo_currentCell] playIfPossible];
    }
    [self apollo_refreshVideoBarNow];
}

- (void)apollo_seekRelative:(NSTimeInterval)delta {
    AVPlayer *player = self.observedPlayer;
    if (!player) return;
    NSTimeInterval duration = [self apollo_currentVideoDuration];
    NSTimeInterval target = CMTimeGetSeconds(player.currentTime) + delta;
    if (!isfinite(target)) return;
    target = MAX(0.0, duration > 0.0 ? MIN(target, MAX(duration - 0.1, 0.0)) : target);
    [player seekToTime:CMTimeMakeWithSeconds(target, 600)
       toleranceBefore:kCMTimeZero
        toleranceAfter:kCMTimeZero
     completionHandler:^(BOOL finished) { (void)finished; }];
    [self apollo_refreshVideoBarNow];
}

- (void)apollo_back15Tapped { [self apollo_seekRelative:-15.0]; }
- (void)apollo_forward15Tapped { [self apollo_seekRelative:15.0]; }

- (void)apollo_sliderTouchedDown {
    self.videoScrubbing = YES;
    AVPlayer *player = self.observedPlayer;
    self.videoResumeAfterScrub = (player.rate > 0.0f);
    [player pause];
}

- (void)apollo_sliderValueChanged {
    NSTimeInterval duration = [self apollo_currentVideoDuration];
    if (!self.observedPlayer || duration <= 0.0) return;
    NSTimeInterval target = self.videoSlider.value * duration;
    self.currentTimeLabel.text = ApolloGalleryTimeString(target);
    [self apollo_scrubSeekToSeconds:target];
}

- (void)apollo_sliderTouchEnded {
    AVPlayer *player = self.observedPlayer;
    NSTimeInterval duration = [self apollo_currentVideoDuration];
    if (player && duration > 0.0) {
        NSTimeInterval target = self.videoSlider.value * duration;
        // Landing exactly on the very end would fire the loop's
        // did-play-to-end and snap back to 0 — stop a whisker short instead.
        target = MIN(target, MAX(duration - 0.1, 0.0));
        // The precise landing seek supersedes anything still coalescing.
        self.videoHasPendingSeek = NO;
        __weak typeof(self) weakSelf = self;
        [player seekToTime:CMTimeMakeWithSeconds(target, 600)
           toleranceBefore:kCMTimeZero
            toleranceAfter:kCMTimeZero
         completionHandler:^(BOOL finished) {
            dispatch_async(dispatch_get_main_queue(), ^{
                typeof(self) strongSelf = weakSelf;
                if (!strongSelf) return;
                strongSelf.videoScrubbing = NO;
                if (strongSelf.videoResumeAfterScrub) {
                    [[strongSelf apollo_currentCell] playIfPossible];
                }
                [strongSelf apollo_refreshVideoBarNow];
            });
            (void)finished;
        }];
    } else {
        self.videoScrubbing = NO;
    }
}

- (void)apollo_updateChromeContent {
    NSArray<ApolloGalleryItem *> *items = self.feed.items;
    NSInteger total = (NSInteger)items.count;
    NSInteger index = MAX(0, MIN(self.currentIndex, total - 1));

    if (total > 0) {
        // Running position out of everything loaded so far. The total grows as
        // batches land, which is the honest read on "how much is there" — more
        // useful than restarting the count at every batch boundary.
        self.counterLabel.text = [NSString stringWithFormat:@"%ld / %ld", (long)index + 1, (long)total];
    } else {
        self.counterLabel.text = @"";
    }
    // Embedded on one post, the feed's badge shows the position, and a lone
    // picture needs none.
    self.counterPill.hidden = self.embedded || (self.showsOnePost && total < 2);
    self.embeddedCounter.text = [NSString stringWithFormat:@"%ld/%ld", (long)index + 1, (long)total];
    self.embeddedCounter.hidden = total < 2;

    ApolloGalleryItem *item = (index >= 0 && index < total) ? items[index] : nil;
    self.titleLabel.text = item.postTitle ?: @"";
    [self apollo_updateMuteButton];

    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    if (item.author.length > 0) [parts addObject:[@"u/" stringByAppendingString:item.author]];
    if (item.subreddit.length > 0) [parts addObject:[@"r/" stringByAppendingString:item.subreddit]];
    if (item.galleryCount > 1) {
        [parts addObject:[NSString stringWithFormat:@"%ld of %ld in post",
                          (long)item.galleryIndex + 1, (long)item.galleryCount]];
    }
    self.subtitleLabel.text = [parts componentsJoinedByString:@" · "];
    // The actions depend on the current item, so rebuild per page.
    if (!self.embeddedMenu) self.shareButton.menu = [self apollo_buildActionsMenu];

    [self.view setNeedsLayout];
}

- (void)apollo_setChromeVisible:(BOOL)visible animated:(BOOL)animated {
    self.chromeVisible = visible;
    CGFloat alpha = visible ? 1.0 : 0.0;
    void (^changes)(void) = ^{
        self.doneHost.alpha = alpha;
        self.fullScreenHost.alpha = alpha;
        self.shareHost.alpha = alpha;
        self.muteHost.alpha = alpha;
        self.counterPill.alpha = alpha;
        self.infoPanel.alpha = alpha;
        self.videoBarPill.alpha = alpha;
    };
    self.doneHost.userInteractionEnabled = visible;
    self.fullScreenHost.userInteractionEnabled = visible;
    self.shareHost.userInteractionEnabled = visible;
    self.muteHost.userInteractionEnabled = visible;
    self.infoPanel.userInteractionEnabled = visible;
    self.videoBarPill.userInteractionEnabled = visible;
    if (visible) self.infoPanelAutoHidden = NO;   // `changes` puts its alpha back
    if (animated) {
        [UIView animateWithDuration:0.22 animations:changes];
    } else {
        changes();
    }
    [self apollo_scheduleInfoPanelAutoHide];
}

- (void)apollo_setStatus:(NSString *)status {
    self.statusLabel.text = status;
    BOOL show = status.length > 0;
    [UIView animateWithDuration:0.2 animations:^{
        self.statusPill.alpha = show ? 1.0 : 0.0;
    }];
}

- (void)apollo_showToast:(NSString *)text {
    self.toastLabel.text = text;
    [self.view bringSubviewToFront:self.toastPill];
    [UIView animateWithDuration:0.2 animations:^{ self.toastPill.alpha = 1.0; }];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [UIView animateWithDuration:0.3 animations:^{ self.toastPill.alpha = 0.0; }];
    });
}

#pragma mark Data source

- (NSInteger)collectionView:(UICollectionView *)collectionView numberOfItemsInSection:(NSInteger)section {
    return (NSInteger)self.feed.items.count;
}

- (UICollectionViewCell *)collectionView:(UICollectionView *)collectionView
                  cellForItemAtIndexPath:(NSIndexPath *)indexPath {
    ApolloGalleryViewerCell *cell = [collectionView dequeueReusableCellWithReuseIdentifier:kApolloGalleryViewerCellID
                                                                             forIndexPath:indexPath];
    NSArray<ApolloGalleryItem *> *items = self.feed.items;
    if (indexPath.item < (NSInteger)items.count) {
        [cell configureWithItem:items[indexPath.item]];
    }
    cell.mutedOverride = self.embeddedVideosMuted;
    [cell showPlaceholderImage:self.placeholderImages[@(indexPath.item)]];
    // The starting page's video picks up where the screen around left it, once.
    if (indexPath.item == self.pendingInitialIndex && !self.initialPlaybackTimeUsed &&
        CMTIME_IS_VALID(self.initialPlaybackTime)) {
        cell.startTime = self.initialPlaybackTime;
        self.initialPlaybackTimeUsed = YES;
    }
    return cell;
}

- (void)setPlaceholderImage:(UIImage *)image forItemAtIndex:(NSInteger)index {
    if (!image || index < 0) return;
    if (!self.placeholderImages) self.placeholderImages = [NSMutableDictionary dictionary];
    self.placeholderImages[@(index)] = image;
}

- (CMTime)currentPlaybackTime {
    AVPlayer *player = [self apollo_currentCell].player;
    return player ? player.currentTime : kCMTimeInvalid;
}

- (BOOL)apollo_videosMuted {
    return self.embeddedVideosMuted ? self.embeddedVideosMuted.boolValue : ApolloGalleryViewerVideosMuted();
}

- (CGSize)collectionView:(UICollectionView *)collectionView
                  layout:(UICollectionViewLayout *)collectionViewLayout
  sizeForItemAtIndexPath:(NSIndexPath *)indexPath {
    // Exactly one page: the pager's own bounds, which is also the distance
    // pagingEnabled moves per swipe. Sized from self.view instead, each item
    // came out a fraction of a point wider than a page whenever the two
    // differ, so the pictures crept off-center a little more every swipe.
    CGSize size = collectionView.bounds.size;
    return CGSizeMake(MAX(size.width, 1.0), MAX(size.height, 1.0));
}

#pragma mark Paging

- (void)scrollViewDidScroll:(UIScrollView *)scrollView {
    if (scrollView != self.collectionView) return;
    // Mid-rotation this fires with transitional geometry — the old offset
    // divided by the new width — which lands on an unrelated page and clobbers
    // currentIndex before viewDidLayoutSubviews can re-anchor on it. Page math
    // is only meaningful once the pager's bounds match the page size the
    // layout was prepared for; until then, keep the page the user was on.
    // Both sides of this check are the pager's own bounds, so they can only
    // disagree between a resize and the layout pass that follows it.
    if (!CGSizeEqualToSize(scrollView.bounds.size, self.lastLaidOutPageSize)) return;
    CGFloat width = MAX(self.collectionView.bounds.size.width, 1.0);
    NSInteger page = (NSInteger)llround(scrollView.contentOffset.x / width);
    page = MAX(0, MIN(page, (NSInteger)self.feed.items.count - 1));
    if (page == self.currentIndex) return;
    self.currentIndex = page;
    // A different post carries different details, so it starts with its card
    // showing even if the last one's was dismissed.
    self.infoPanelHiddenForItem = NO;
    self.infoPanelPinnedForItem = NO;
    self.infoPanelAutoHidden = NO;
    self.infoPanel.transform = CGAffineTransformIdentity;
    self.infoPanel.alpha = self.chromeVisible ? 1.0 : 0.0;
    [self apollo_scheduleInfoPanelAutoHide];
    [self apollo_updateChromeContent];
    [self apollo_syncPlayback];
    [self apollo_prefetchAroundIndex:page];
    [self apollo_loadMoreIfNeeded];
}

- (void)apollo_syncPlayback {
    [self apollo_syncPlaybackPlayingCurrent:YES];
}

// Exactly one page plays at a time: every other visible cell (the neighbours a
// paging collection view keeps alive) gets paused, so audio can't stack up.
// `plays` NO readies the current page's video without starting it.
- (void)apollo_syncPlaybackPlayingCurrent:(BOOL)plays {
    ApolloGalleryItem *currentItem = [self apollo_currentItem];
    // Join a lookup that is already running too: the grid starts one for an
    // on-screen tile with nothing else to play, and the tap that opened this
    // viewer often lands while it is still in flight. Skipping it would leave
    // this page on its poster, since nothing else tells it when that lands.
    if (currentItem.needsHostedVideoResolution && ![self.hostedLookupsAwaited containsObject:currentItem]) {
        if (!self.hostedLookupsAwaited) self.hostedLookupsAwaited = [NSMutableSet set];
        [self.hostedLookupsAwaited addObject:currentItem];
        __weak typeof(self) weakSelf = self;
        [currentItem resolveHostedVideoWithCompletion:^(BOOL resolvedOriginal) {
            typeof(self) strongSelf = weakSelf;
            [strongSelf.hostedLookupsAwaited removeObject:currentItem];
            if (!strongSelf || [strongSelf apollo_currentItem] != currentItem) return;
            ApolloGalleryViewerCell *currentCell = [strongSelf apollo_currentCell];
            [currentCell replaceVideoURL:currentItem.videoURL andPlay:YES];
            [strongSelf apollo_updateChromeContent];
            // The resolution just swapped in a fresh player; repoint the
            // transport at it (the pre-resolution bind saw nil).
            [strongSelf apollo_bindVideoBarToPlayer:currentCell.player];
            if (!resolvedOriginal && !currentItem.videoURL) {
                [strongSelf apollo_showToast:@"Couldn't load video"];
            }
        }];
    }

    for (UICollectionViewCell *cell in self.collectionView.visibleCells) {
        if (![cell isMemberOfClass:[ApolloGalleryViewerCell class]]) continue;
        ApolloGalleryViewerCell *viewerCell = (ApolloGalleryViewerCell *)cell;
        NSIndexPath *indexPath = [self.collectionView indexPathForCell:cell];
        if (indexPath.item == self.currentIndex) {
            // A page configured while its host lookup was still running holds
            // no stream, and if the reader paged away before the lookup landed,
            // its completion skipped this page. Pick up what it produced.
            if (!viewerCell.videoURL && currentItem.playsAsVideo && !currentItem.needsHostedVideoResolution &&
                currentItem.videoURL) {
                [viewerCell replaceVideoURL:currentItem.videoURL andPlay:plays];
            } else if (plays) {
                [viewerCell playIfPossible];
            }
            // The transport binds below and needs a player even when paused.
            if (!plays) [viewerCell preparePlayer];
        } else {
            [viewerCell pausePlayback];
        }
    }
    [self apollo_updateMuteButton];
    // playIfPossible above is what lazily builds the current page's player,
    // so the transport can only bind after the loop. Nil player (still image,
    // or a hosted clip whose lookup is in flight) shows the bar disabled.
    [self apollo_bindVideoBarToPlayer:[self apollo_currentCell].player];
}

- (void)apollo_prefetchAroundIndex:(NSInteger)index {
    NSInteger radius = self.prefetchRadius;

    // Paging moved the window: transfers warming pages now outside it are
    // spent bandwidth and decode pressure, so stop them instead of letting
    // them run to completion behind the user.
    NSMutableArray<NSNumber *> *stale = [NSMutableArray array];
    [self.viewerPrefetches enumerateKeysAndObjectsUsingBlock:^(NSNumber *key, ApolloGalleryImageRequest *request, BOOL *stop) {
        if (llabs(key.integerValue - index) > radius) {
            [request cancel];
            [stale addObject:key];
        }
    }];
    [self.viewerPrefetches removeObjectsForKeys:stale];

    NSArray<ApolloGalleryItem *> *items = self.feed.items;
    for (NSInteger offset = -radius; offset <= radius; offset++) {
        NSInteger neighbour = index + offset;
        if (offset == 0 || neighbour < 0 || neighbour >= (NSInteger)items.count) continue;
        if (self.viewerPrefetches[@(neighbour)]) continue;
        ApolloGalleryImageRequest *request =
            [[ApolloGalleryImageLoader sharedLoader] prefetchImageAtURL:items[neighbour].imageURL];
        if (request) self.viewerPrefetches[@(neighbour)] = request;
    }
}

- (void)apollo_loadMoreIfNeeded {
    NSInteger total = (NSInteger)self.feed.items.count;
    if (self.feed.isExhausted || self.feed.isLoading) return;
    if (self.currentIndex < total - kApolloGalleryViewerLoadAheadSlack) return;

    [self apollo_setStatus:@"Loading more…"];
    __weak typeof(self) weakSelf = self;
    [self.feed loadNextBatchWithCompletion:^(NSRange addedRange, NSString *errorMessage) {
        typeof(self) strongSelf = weakSelf;
        if (!strongSelf) return;
        [strongSelf apollo_setStatus:nil];
        if (errorMessage.length > 0) {
            [strongSelf apollo_showToast:@"Couldn't load more"];
            return;
        }
        if (addedRange.length == 0) {
            if (strongSelf.feed.isExhausted) [strongSelf apollo_showToast:@"That's everything"];
            return;
        }
        [strongSelf feedDidAppendItems];
        id<ApolloGalleryImageViewerDelegate> delegate = strongSelf.galleryDelegate;
        if ([delegate respondsToSelector:@selector(galleryViewer:didAppendItemsInRange:)]) {
            [delegate galleryViewer:strongSelf didAppendItemsInRange:addedRange];
        }
    }];
}

// Appends are derived by diffing the collection view's committed count against
// the feed rather than trusting a callback range — the counts are the truth,
// and a stale range (a filter/sort change landing mid-batch) then can't be
// inserted. Appending past the end never disturbs the visible page's offset,
// so this is safe mid-swipe.
- (void)feedDidAppendItems {
    if (!self.isViewLoaded) return;
    NSInteger known = [self.collectionView numberOfItemsInSection:0];
    NSInteger total = (NSInteger)self.feed.items.count;
    if (total <= known) return;
    NSMutableArray<NSIndexPath *> *indexPaths = [NSMutableArray arrayWithCapacity:(NSUInteger)(total - known)];
    for (NSInteger i = known; i < total; i++) {
        [indexPaths addObject:[NSIndexPath indexPathForItem:i inSection:0]];
    }
    [self.collectionView performBatchUpdates:^{
        [self.collectionView insertItemsAtIndexPaths:indexPaths];
    } completion:nil];
    [self apollo_updateChromeContent];
}

#pragma mark Gestures

- (void)apollo_singleTapped:(UITapGestureRecognizer *)recognizer {
    if (recognizer.state != UIGestureRecognizerStateRecognized || self.mediaMenuSession) return;
    [self apollo_setChromeVisible:!self.chromeVisible animated:YES];
}

- (void)apollo_longPressed:(UILongPressGestureRecognizer *)recognizer {
    AVPlayer *player = self.observedPlayer;
    NSTimeInterval duration = [self apollo_currentVideoDuration];
    BOOL scrubbable = [self apollo_currentItem].playsAsVideo && player && duration > 0.0;

    switch (recognizer.state) {
        case UIGestureRecognizerStateBegan: {
            if (self.presentedViewController || self.isDismissing) return;
            // On iPhone with Liquid Glass, UIKit reports a menu closed only
            // 1-2 s after the tap that closes it. A hold in that time opens
            // the next menu, as a feed card's does, unless an action was
            // picked from the closing one (see
            // apollo_closingMenuBlocksGesture:). The closing menu still ends
            // its own session but leaves paging to this hold.
            if (self.mediaMenuSession) {
                ApolloLog(@"[Gallery] hold began while the last menu closes; opening the next one");
                self.mediaMenuSession = nil;
                self.collectionView.scrollEnabled = YES;
            }
            self.mediaHoldPoint = [recognizer locationInView:self.view];
            if (!scrubbable) {
                // Still pictures keep the original hold-for-actions.
                [self apollo_presentActionsFromView:self.collectionView];
                return;
            }
            // Arm, but don't commit: a hold that never moves is still the
            // actions menu, so the old gesture isn't lost.
            self.gestureScrubArmed = YES;
            self.gestureScrubActive = NO;
            self.gestureScrubStartX = [recognizer locationInView:self.view].x;
            self.gestureScrubStartTime = CMTimeGetSeconds(player.currentTime);
            if (!isfinite(self.gestureScrubStartTime) || self.gestureScrubStartTime < 0.0) {
                self.gestureScrubStartTime = 0.0;
            }
            // Same trick the dismiss pan uses: kills any paging drag UIKit
            // had started on this touch, so the horizontal scrub can't also
            // turn the page.
            self.collectionView.scrollEnabled = NO;
            // The menu opens while the finger is still down, like a
            // picture's hold and Apollo's own viewer, once the hold has
            // stayed still a moment past arming; that moment is the window
            // for starting a scrub. It used to wait for the lift (#1176).
            NSUInteger generation = ++self.gestureScrubHoldGeneration;
            __weak typeof(self) weakSelf = self;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kApolloGalleryViewerHoldActionsDelay * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                [weakSelf apollo_holdStayedStillForGeneration:generation];
            });
            break;
        }
        case UIGestureRecognizerStateChanged: {
            if (!self.gestureScrubArmed || !scrubbable) return;
            CGFloat deltaX = [recognizer locationInView:self.view].x - self.gestureScrubStartX;
            if (!self.gestureScrubActive) {
                if (fabs(deltaX) < 12.0) return;   // slop: not a scrub yet
                self.gestureScrubActive = YES;
                self.videoScrubbing = YES;         // periodic observer hands off
                self.gestureScrubWasPlaying = player.rate > 0.0f;
                [player pause];
            }
            // A full-width drag sweeps the whole clip, matching the slider's
            // scale, so the two ways of scrubbing feel like one control.
            CGFloat width = MAX(self.view.bounds.size.width, 1.0);
            NSTimeInterval target = self.gestureScrubStartTime + (deltaX / width) * duration;
            target = MAX(0.0, MIN(target, MAX(duration - 0.1, 0.0)));
            self.videoSlider.value = (float)(target / duration);
            self.currentTimeLabel.text = ApolloGalleryTimeString(target);
            [self apollo_scrubSeekToSeconds:target];
            break;
        }
        case UIGestureRecognizerStateEnded:
        case UIGestureRecognizerStateCancelled:
        case UIGestureRecognizerStateFailed: {
            BOOL wasArmed = self.gestureScrubArmed;
            BOOL wasActive = self.gestureScrubActive;
            self.gestureScrubArmed = NO;
            self.gestureScrubActive = NO;
            self.gestureScrubHoldGeneration += 1;   // this hold is over
            if (!wasArmed) return;
            self.collectionView.scrollEnabled = YES;
            if (!wasActive) {
                // Lifted without dragging before the menu opened on its own.
                if (recognizer.state == UIGestureRecognizerStateEnded) {
                    [self apollo_presentActionsFromView:self.collectionView];
                }
                return;
            }
            NSTimeInterval target = self.videoSlider.value * duration;
            target = MIN(target, MAX(duration - 0.1, 0.0));
            BOOL resume = self.gestureScrubWasPlaying;
            // The precise landing seek supersedes anything still coalescing.
            self.videoHasPendingSeek = NO;
            __weak typeof(self) weakSelf = self;
            [player seekToTime:CMTimeMakeWithSeconds(target, 600)
               toleranceBefore:kCMTimeZero
                toleranceAfter:kCMTimeZero
             completionHandler:^(BOOL finished) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    typeof(self) strongSelf = weakSelf;
                    if (!strongSelf) return;
                    strongSelf.videoScrubbing = NO;
                    if (resume) [[strongSelf apollo_currentCell] playIfPossible];
                    [strongSelf apollo_refreshVideoBarNow];
                });
                (void)finished;
            }];
            break;
        }
        default:
            break;
    }
}

// The delayed half of a video-page hold: still armed and never dragged, so it
// was a hold for the actions menu after all.
- (void)apollo_holdStayedStillForGeneration:(NSUInteger)generation {
    // A newer hold, or this one already lifted, was cancelled, or became a scrub.
    if (generation != self.gestureScrubHoldGeneration) return;
    if (!self.gestureScrubArmed || self.gestureScrubActive || self.presentedViewController) return;
    // Disarm before presenting: the rest of this touch belongs to the menu,
    // so a drag now can't start scrubbing and the lift can't open a second one.
    self.gestureScrubArmed = NO;
    self.collectionView.scrollEnabled = YES;
    ApolloLog(@"[Gallery] viewer hold stayed still; opening the actions menu");
    [self apollo_presentActionsFromView:self.collectionView];
}

- (ApolloGalleryViewerCell *)apollo_currentCell {
    NSIndexPath *indexPath = [NSIndexPath indexPathForItem:self.currentIndex inSection:0];
    UICollectionViewCell *cell = [self.collectionView cellForItemAtIndexPath:indexPath];
    return [cell isMemberOfClass:[ApolloGalleryViewerCell class]] ? (ApolloGalleryViewerCell *)cell : nil;
}

- (void)apollo_dismissPanned:(UIPanGestureRecognizer *)recognizer {
    CGPoint translation = [recognizer translationInView:self.view];
    switch (recognizer.state) {
        case UIGestureRecognizerStateBegan: {
            // Toggling scrollEnabled cancels any paging drag UIKit had started
            // on the same touch, so a diagonal flick can't page AND dismiss.
            self.collectionView.scrollEnabled = NO;
            // Reveal the current page's tile, even if the user paged away
            // from the image that originally opened the viewer.
            [self apollo_notifyWillDismiss];
            [UIView animateWithDuration:0.15 animations:^{
                self.doneHost.alpha = 0.0;
                self.shareHost.alpha = 0.0;
                self.muteHost.alpha = 0.0;
                self.counterPill.alpha = 0.0;
                self.infoPanel.alpha = 0.0;
                self.videoBarPill.alpha = 0.0;
            }];
            break;
        }
        case UIGestureRecognizerStateChanged: {
            CGFloat progress = MIN(fabs(translation.y) / 400.0, 1.0);
            self.collectionView.transform = CGAffineTransformMakeTranslation(0.0, translation.y);
            self.view.backgroundColor = [UIColor colorWithWhite:0.0 alpha:1.0 - progress * 0.65];
            break;
        }
        case UIGestureRecognizerStateEnded:
        case UIGestureRecognizerStateCancelled:
        case UIGestureRecognizerStateFailed: {
            CGFloat velocity = [recognizer velocityInView:self.view].y;
            BOOL commit = recognizer.state == UIGestureRecognizerStateEnded &&
                          (fabs(translation.y) > kApolloGalleryViewerDismissDistance ||
                           fabs(velocity) > kApolloGalleryViewerDismissVelocity);
            if (commit) {
                // Keep the original slide-away motion, revealing the retained
                // grid with only a brief backdrop fade near the end.
                CGFloat direction = (translation.y != 0.0 ? translation.y : velocity) < 0.0 ? -1.0 : 1.0;
                [self apollo_dismissToGalleryWithFlickDirection:direction completion:nil];
            } else {
                self.collectionView.scrollEnabled = YES;
                [UIView animateWithDuration:0.28
                                      delay:0.0
                     usingSpringWithDamping:0.85
                      initialSpringVelocity:0.0
                                    options:UIViewAnimationOptionAllowUserInteraction
                                 animations:^{
                    self.collectionView.transform = CGAffineTransformIdentity;
                    self.view.backgroundColor = UIColor.blackColor;
                } completion:nil];
                [self apollo_setChromeVisible:self.chromeVisible animated:YES];
            }
            break;
        }
        default:
            break;
    }
}

// Keep the destination mounted throughout the original fly-away animation.
// The backdrop clears only near the end, so it reveals the grid rather than
// leaving a black window while UIKit restores a removed presenting view.
- (void)apollo_dismissToGalleryWithFlickDirection:(CGFloat)direction completion:(dispatch_block_t)completion {
    if (self.isDismissing || self.mediaMenuSession) return;
    self.isDismissing = YES;
    self.view.userInteractionEnabled = NO;
    void (^finish)(BOOL) = ^(BOOL finished) {
        [self dismissViewControllerAnimated:NO completion:^{
            // Route Open Post first so playback cannot restart behind it.
            if (completion) completion();
            id<ApolloGalleryImageViewerDelegate> delegate = self.galleryDelegate;
            if ([delegate respondsToSelector:@selector(galleryViewerDidDismiss:)]) {
                [delegate galleryViewerDidDismiss:self];
            }
        }];
    };
    if (direction != 0.0 && !UIAccessibilityIsReduceMotionEnabled()) {
        [self apollo_notifyWillDismiss];
        CGFloat offscreen = direction * (self.view.bounds.size.height + 80.0);
        [UIView animateKeyframesWithDuration:0.22 delay:0.0 options:0 animations:^{
            [UIView addKeyframeWithRelativeStartTime:0.0 relativeDuration:1.0 animations:^{
                self.collectionView.transform = CGAffineTransformMakeTranslation(0.0, offscreen);
            }];
            [UIView addKeyframeWithRelativeStartTime:0.45 relativeDuration:0.55 animations:^{
                self.view.backgroundColor = UIColor.clearColor;
            }];
        } completion:finish];
    } else {
        // Done has no drag direction; a short fade also honors Reduce Motion.
        // The fade shows what's underneath from its first frame, so it waits
        // until that is ready, 0.15s at most.
        __block BOOL fading = NO;
        CFTimeInterval asked = CACurrentMediaTime();
        dispatch_block_t fade = ^{
            if (fading) return;
            fading = YES;
            ApolloLog(@"[Gallery] closing fade starts after %.0f ms", (CACurrentMediaTime() - asked) * 1000.0);
            [UIView animateWithDuration:0.16 animations:^{ self.view.alpha = 0.0; } completion:finish];
        };
        [self apollo_notifyWillDismissThen:fade];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.15 * NSEC_PER_SEC)), dispatch_get_main_queue(), fade);
    }
}

- (void)apollo_notifyWillDismiss {
    [self apollo_notifyWillDismissThen:nil];
}

// `ready` runs on the main queue once the delegate shows what closing reveals.
- (void)apollo_notifyWillDismissThen:(nullable dispatch_block_t)ready {
    id<ApolloGalleryImageViewerDelegate> delegate = self.galleryDelegate;
    if ([delegate respondsToSelector:@selector(galleryViewer:willDismissAtIndex:ready:)]) {
        [delegate galleryViewer:self willDismissAtIndex:self.currentIndex ready:ready ?: ^{}];
        return;
    }
    if ([delegate respondsToSelector:@selector(galleryViewer:willDismissAtIndex:)]) {
        [delegate galleryViewer:self willDismissAtIndex:self.currentIndex];
    }
    if (ready) ready();
}

- (void)apollo_donePressed {
    [self apollo_dismissToGalleryWithFlickDirection:0.0 completion:nil];
}

#pragma mark UIGestureRecognizerDelegate

// Until UIKit reports the menu closed, only a hold may start, and only if
// nothing was picked: a picked action runs when the menu ends and must not
// land on a new menu.
- (BOOL)apollo_closingMenuBlocksGesture:(UIGestureRecognizer *)gestureRecognizer {
    ApolloGalleryMediaActions *session = self.mediaMenuSession;
    return session && (gestureRecognizer != self.holdPress || session.selectionTaken);
}

- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)gestureRecognizer {
    if ([self apollo_closingMenuBlocksGesture:gestureRecognizer]) return NO;
    // The card's swipe is horizontal-only, so it and the viewer's vertical
    // swipe-to-close can never both claim the same drag.
    if (gestureRecognizer == self.infoPan) {
        CGPoint velocity = [self.infoPan velocityInView:self.view];
        return fabs(velocity.x) > fabs(velocity.y);
    }
    if (gestureRecognizer != self.dismissPan) return YES;
    // A share sheet also owns presentation: swiping underneath it must not
    // dismiss the child instead of the viewer and leave Done in a stuck state.
    if (self.presentedViewController) return NO;
    // A zoomed-in page pans its own content instead.
    if ([self apollo_currentCell].isZoomed) return NO;
    // A hold-scrub in progress owns the drag; a stray vertical drift must not
    // start dismissing (which would cancel the scrub mid-gesture).
    if (self.gestureScrubArmed || self.gestureScrubActive) return NO;
    CGPoint velocity = [self.dismissPan velocityInView:self.view];
    return fabs(velocity.y) > fabs(velocity.x);
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer
shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)otherGestureRecognizer {
    return YES;
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer
       shouldReceiveTouch:(UITouch *)touch {
    if ([self apollo_closingMenuBlocksGesture:gestureRecognizer]) return NO;
    // The card's own tap (open post) must not fire when the touch is on its
    // × — that button dismisses the card instead.
    if (gestureRecognizer == self.infoTap || gestureRecognizer == self.infoPan) return YES;
    // Let the info panel's own tap handle taps that land on it.
    if ([touch.view isDescendantOfView:self.infoPanel] && self.chromeVisible) {
        return ![gestureRecognizer isKindOfClass:[UITapGestureRecognizer class]];
    }
    // The transport bar owns every touch that starts on it: a scrub must
    // never toggle the chrome, page, or start the dismiss pan (which would
    // cancel the slider's tracking mid-drag).
    if ([touch.view isDescendantOfView:self.videoBarPill] && self.chromeVisible) {
        return NO;
    }
    return YES;
}

#pragma mark Actions

- (ApolloGalleryItem *)apollo_currentItem {
    NSArray<ApolloGalleryItem *> *items = self.feed.items;
    if (self.currentIndex < 0 || self.currentIndex >= (NSInteger)items.count) return nil;
    return items[self.currentIndex];
}

// The mute control only makes sense on a page that can make noise.
- (void)apollo_updateMuteButton {
    ApolloGalleryItem *item = [self apollo_currentItem];
    BOOL showsMute = item.playsAsVideo && item.kind == ApolloGalleryMediaKindVideo;
    // Embedded and full screen from it, it sits in the transport bar after the
    // duration.
    UIButton *button = self.barMuteButton ?: self.muteButton;
    self.muteHost.hidden = !showsMute || self.barMuteButton;
    self.barMuteButton.hidden = !showsMute;
    if (showsMute) {
        BOOL muted = [self apollo_videosMuted];
        [button setImage:ApolloGalleryChromeSymbol(muted ? @"speaker.slash.fill" : @"speaker.wave.2.fill")
                forState:UIControlStateNormal];
        button.accessibilityLabel = muted ? @"Unmute" : @"Mute";
        if (!self.barMuteButton) self.muteHost.alpha = self.chromeVisible ? 1.0 : 0.0;
    }
    [self.view setNeedsLayout];
}

- (void)apollo_muteTapped {
    BOOL muted = ![self apollo_videosMuted];
    if (self.embeddedVideosMuted) {
        [self apollo_setVideosMutedOverride:muted];
    } else {
        ApolloGalleryViewerSetVideosMuted(muted);
    }
    [self apollo_syncPlayback];
}

- (void)apollo_setVideosMutedOverride:(BOOL)muted {
    self.embeddedVideosMuted = @(muted);
    for (UICollectionViewCell *cell in self.collectionView.visibleCells) {
        if ([cell isMemberOfClass:[ApolloGalleryViewerCell class]])
            ((ApolloGalleryViewerCell *)cell).mutedOverride = self.embeddedVideosMuted;
    }
    if (self.embeddedMuteChanged) self.embeddedMuteChanged(muted);
}

#pragma mark Volume buttons

// ApolloVideoUnmute.xm listens for volume presses app-wide; Apollo's own
// viewer is the only other listener, and it never sees this one. These two
// are what it asks of a viewer on screen.
- (AVPlayerLayer *)volumeButtonPlayerLayer {
    if (self.isDismissing || self.isBeingDismissed) return nil;
    // Pages with a mute button only (apollo_updateMuteButton): a GIF plays
    // Reddit's silent rendition.
    ApolloGalleryItem *item = [self apollo_currentItem];
    if (!item.playsAsVideo || item.kind != ApolloGalleryMediaKindVideo) return nil;
    ApolloGalleryViewerCell *cell = [self apollo_currentCell];
    return cell.player ? cell.playerLayer : nil;
}

- (void)unmuteForVolumeButton {
    // The same choice the mute button records: Gallery View's saved one, or
    // an embedded viewer's own (handed back to the Duo's post column).
    if (self.embeddedVideosMuted) {
        [self apollo_setVideosMutedOverride:NO];
    } else {
        ApolloGalleryViewerSetVideosMuted(NO);
    }
    // The button's tap goes on to apollo_syncPlayback, which also plays the
    // page. Apollo's viewer leaves a paused video paused on a volume press,
    // and so does this: sound on, playback as it was.
    AVPlayer *player = [self apollo_currentCell].player;
    ApolloGalleryViewerActivateAudioSession(NO);
    player.muted = NO;
    [self apollo_updateMuteButton];
    ApolloLog(@"[Gallery] volume button unmuted page %ld (%@, %@)", (long)self.currentIndex,
              self.embedded ? @"embedded" : (self.showsOnePost ? @"full screen from embedded" : @"Gallery View"),
              player.rate > 0.0f ? @"playing" : @"paused");
}

- (void)apollo_infoPanelTapped {
    [self apollo_openCurrentPost];
}

// Slide the card out under the finger; past a short distance (or a flick) it
// goes, otherwise it springs back. Either direction works — whichever way the
// user pushed it is the way it leaves.
- (void)apollo_infoPanelPanned:(UIPanGestureRecognizer *)recognizer {
    CGFloat translation = [recognizer translationInView:self.view].x;
    CGFloat width = MAX(CGRectGetWidth(self.infoPanel.bounds), 1.0);

    switch (recognizer.state) {
        case UIGestureRecognizerStateBegan:
            self.infoPanelAutoHideGeneration++;   // no fading mid-drag
            break;
        case UIGestureRecognizerStateChanged: {
            self.infoPanel.transform = CGAffineTransformMakeTranslation(translation, 0.0);
            self.infoPanel.alpha = MAX(0.15, 1.0 - fabs(translation) / width);
            break;
        }
        case UIGestureRecognizerStateEnded:
        case UIGestureRecognizerStateCancelled:
        case UIGestureRecognizerStateFailed: {
            CGFloat velocity = [recognizer velocityInView:self.view].x;
            BOOL commit = recognizer.state == UIGestureRecognizerStateEnded &&
                          (fabs(translation) > 64.0 || fabs(velocity) > 600.0);
            if (commit) {
                CGFloat direction = (translation != 0.0 ? translation : velocity) < 0.0 ? -1.0 : 1.0;
                [UIView animateWithDuration:0.2 delay:0.0 options:UIViewAnimationOptionCurveEaseOut animations:^{
                    self.infoPanel.transform = CGAffineTransformMakeTranslation(direction * (width + 40.0), 0.0);
                    self.infoPanel.alpha = 0.0;
                } completion:^(BOOL finished) {
                    // Reset underneath the hidden card so a later "Show Post
                    // Info" doesn't restore it mid-flight off screen.
                    self.infoPanel.transform = CGAffineTransformIdentity;
                    self.infoPanel.alpha = self.chromeVisible ? 1.0 : 0.0;
                    [self apollo_setInfoPanelHidden:YES];
                    (void)finished;
                }];
            } else {
                [UIView animateWithDuration:0.25 delay:0.0 usingSpringWithDamping:0.85
                       initialSpringVelocity:0.0 options:0 animations:^{
                    self.infoPanel.transform = CGAffineTransformIdentity;
                    self.infoPanel.alpha = 1.0;
                } completion:nil];
                [self apollo_scheduleInfoPanelAutoHide];
            }
            break;
        }
        default:
            break;
    }
}

// Still images keep their card: there is no transport competing for the
// space, and a photo's title is the only context on screen.
- (void)apollo_scheduleInfoPanelAutoHide {
    NSUInteger generation = ++self.infoPanelAutoHideGeneration;   // cancels any pending pass
    if (!self.chromeVisible || self.infoPanelHiddenForItem || self.infoPanelPinnedForItem) return;
    if (![self apollo_currentItem].playsAsVideo) return;
    ApolloLog(@"[Gallery] info card auto-hide armed (page %ld)", (long)self.currentIndex);

    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(4.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        typeof(self) strongSelf = weakSelf;
        if (!strongSelf || strongSelf.infoPanelAutoHideGeneration != generation) return;
        if (!strongSelf.chromeVisible || strongSelf.infoPanelHiddenForItem || strongSelf.infoPanelPinnedForItem) return;
        if (![strongSelf apollo_currentItem].playsAsVideo) return;
        strongSelf.infoPanelAutoHidden = YES;
        ApolloLog(@"[Gallery] info card auto-hidden (alpha was %.2f)", strongSelf.infoPanel.alpha);
        [UIView animateWithDuration:0.3 animations:^{ strongSelf.infoPanel.alpha = 0.0; }];
    });
}

- (void)apollo_setInfoPanelHidden:(BOOL)hidden {
    if (self.infoPanelHiddenForItem == hidden) return;
    self.infoPanelHiddenForItem = hidden;
    if (!hidden) {
        // Asked for it back by name: stop fading it out from under them.
        self.infoPanelPinnedForItem = YES;
        self.infoPanelAutoHidden = NO;
        self.infoPanel.transform = CGAffineTransformIdentity;
        self.infoPanel.alpha = self.chromeVisible ? 1.0 : 0.0;
    }
    // Rebuilds the share menu so its row reads the other way round now.
    [self apollo_updateChromeContent];
    [UIView animateWithDuration:0.2 animations:^{
        [self.view layoutIfNeeded];
    }];
}

// The share button keeps its media actions and viewer-specific info toggle.
// UIKit animates this menu from the button; media holds are anchored separately
// at the finger so they also leave room for hold-and-drag video scrubbing.
- (UIMenu *)apollo_buildActionsMenu {
    ApolloGalleryItem *item = [self apollo_currentItem];
    if (!item) return [UIMenu menuWithTitle:@"" children:@[]];

    __weak typeof(self) weakSelf = self;
    NSMutableArray<UIMenuElement *> *children = [NSMutableArray array];

    if (item.playsAsVideo) {
        if (item.videoDownloadURL) {
            [children addObject:[UIAction actionWithTitle:@"Save Video"
                                                    image:[UIImage systemImageNamed:@"arrow.down.to.line"]
                                               identifier:nil
                                                  handler:^(__kindof UIAction *a) { [weakSelf apollo_saveCurrentVideo]; }]];
        }
        NSURL *shareURL = item.videoURL ?: item.hostedVideoPageURL;
        if (shareURL) {
            [children addObject:[UIAction actionWithTitle:@"Share Video Link"
                                                    image:[UIImage systemImageNamed:@"square.and.arrow.up"]
                                               identifier:nil
                                                  handler:^(__kindof UIAction *a) {
                [weakSelf apollo_presentActivityWithItems:@[shareURL] fromView:weakSelf.shareButton];
            }]];
        }
    } else {
        [children addObject:[UIAction actionWithTitle:@"Save Image"
                                                image:[UIImage systemImageNamed:@"arrow.down.to.line"]
                                           identifier:nil
                                              handler:^(__kindof UIAction *a) { [weakSelf apollo_saveCurrentImage]; }]];
        [children addObject:[UIAction actionWithTitle:@"Share Image"
                                                image:[UIImage systemImageNamed:@"square.and.arrow.up"]
                                           identifier:nil
                                              handler:^(__kindof UIAction *a) {
            [weakSelf apollo_shareCurrentImageFromView:weakSelf.shareButton];
        }]];
    }
    if (item.postURL) {
        [children addObject:[UIAction actionWithTitle:@"Share Post Link"
                                                image:[UIImage systemImageNamed:@"link"]
                                           identifier:nil
                                              handler:^(__kindof UIAction *a) {
            [weakSelf apollo_sharePostLinkFromView:weakSelf.shareButton];
        }]];
        [children addObject:[UIAction actionWithTitle:@"Open Post"
                                                image:[UIImage systemImageNamed:@"arrow.up.right.square"]
                                           identifier:nil
                                              handler:^(__kindof UIAction *a) { [weakSelf apollo_openCurrentPost]; }]];
    }
    // The way back from the card's × (and the way to dismiss it without
    // hunting for that button).
    BOOL infoHidden = self.infoPanelHiddenForItem;
    [children addObject:[UIAction actionWithTitle:(infoHidden ? @"Show Post Info" : @"Hide Post Info")
                                            image:[UIImage systemImageNamed:(infoHidden ? @"info.circle" : @"info.circle.fill")]
                                       identifier:nil
                                          handler:^(__kindof UIAction *a) {
        [weakSelf apollo_setInfoPanelHidden:!infoHidden];
    }]];
    return [UIMenu menuWithTitle:item.postTitle ?: @"" children:children];
}

- (void)apollo_presentActionsFromView:(UIView *)sourceView {
    [self apollo_presentActionsFromView:sourceView atHold:YES];
}

// The share button beside the screen's own menu: the same menu, from the button.
- (void)apollo_shareTapped {
    [self apollo_presentActionsFromView:self.shareButton atHold:NO];
}

// `atHold`: from the finger (mediaHoldPoint) with the hold's preview feedback,
// rather than from the middle of `sourceView`.
- (void)apollo_presentActionsFromView:(UIView *)sourceView atHold:(BOOL)atHold {
    UIGestureRecognizerState dismissState = self.dismissPan.state;
    if (self.isDismissing || self.mediaMenuSession || self.presentedViewController ||
        dismissState == UIGestureRecognizerStateBegan || dismissState == UIGestureRecognizerStateChanged) return;
    ApolloGalleryItem *item = [self apollo_currentItem];
    if (!item) return;

    ApolloGalleryMediaActions *session = [[ApolloGalleryMediaActions alloc] initWithItem:item
                                                                              presenter:self
                                                                             sourceView:sourceView];
    NSURL *postURL = session.item.postURL;
    __weak typeof(self) weakSelf = self;
    session.openPostHandler = ^{ [weakSelf apollo_openPostURL:postURL]; };
    self.mediaMenuSession = session;
    // Native context menus do not present a child view controller. Explicitly
    // hold the pager and dismiss gestures until UIKit's dismissal completes.
    self.collectionView.scrollEnabled = NO;
    // The source must be inside this controller's root view. A proxy beside
    // the root lands in UIKit's modal transition container, whose responder
    // chain cannot resolve the viewer as the menu's presentation owner.
    CGPoint point = [self.view convertPoint:self.mediaHoldPoint toView:sourceView];
    // The screen around the viewer (or the one it opened full screen from)
    // may supply the feed's own menu.
    UIMenu *menu = self.embeddedMenu ? self.embeddedMenu(self.currentIndex, sourceView) : nil;
    void (^embeddedMenuDidEnd)(UIMenu *) = menu ? self.embeddedMenuDidEnd : nil;
    dispatch_block_t embeddedDidEnd = embeddedMenuDidEnd ? ^{ embeddedMenuDidEnd(menu); } : nil;
    dispatch_block_t didEnd = ^{
        typeof(self) strongSelf = weakSelf;
        if (strongSelf.mediaMenuSession == session) {
            strongSelf.mediaMenuSession = nil;
            strongSelf.collectionView.scrollEnabled = YES;
        }
        [session menuDidEnd];
        if (embeddedDidEnd) embeddedDidEnd();
    };
    BOOL presented = atHold
        ? ApolloNativeActionMenuPresentCapturedAtPoint(menu ?: [session menu], sourceView, point, session, didEnd)
        : ApolloNativeActionMenuPresentCaptured(menu ?: [session menu], sourceView, session, didEnd);
    if (presented) {
        if (atHold) ApolloNativeActionMenuPreviewFeedback(sourceView, point);
        ApolloLog(@"[Gallery] opened native media menu (page %ld)", (long)self.currentIndex);
    } else {
        self.mediaMenuSession = nil;
        self.collectionView.scrollEnabled = YES;
        if (embeddedDidEnd) embeddedDidEnd();
        ApolloLog(@"[Gallery] native media menu could not open");
    }
}

- (BOOL)ownsRightwardDragAtPoint:(CGPoint)point {
    if (self.currentIndex > 0 || [self apollo_currentCell].isZoomed) return YES;
    for (UIView *control in @[self.videoBarPill ?: UIView.new, self.muteHost ?: UIView.new]) {
        if (!control.hidden && control.alpha > 0.01 && CGRectContainsPoint(control.frame, point)) return YES;
    }
    return NO;
}

#pragma mark Full screen

// Embedded: the same pages in a viewer of their own over the whole screen,
// from the page on screen and its video's place, with the same mute and menu.
// Closing it brings this viewer to the page it ended on, and its video on from
// where that one was, playing or paused as that one was.
- (void)apollo_fullScreenTapped {
    if (!self.embedded || self.presentedViewController || self.mediaMenuSession) return;
    ApolloGalleryImageViewer *full = [[ApolloGalleryImageViewer alloc] initWithFeed:self.feed initialIndex:self.currentIndex];
    full.galleryDelegate = self;
    full.showsOnePost = YES;
    full.initialPlaybackTime = self.currentPlaybackTime;
    full.embeddedMenu = self.embeddedMenu;
    full.embeddedMenuDidEnd = self.embeddedMenuDidEnd;
    if (self.embeddedVideosMuted) {
        full.embeddedVideosMuted = self.embeddedVideosMuted;
        __weak typeof(self) weakSelf = self;
        full.embeddedMuteChanged = ^(BOOL muted) { [weakSelf apollo_setVideosMutedOverride:muted]; };
    }
    UIImage *shown = [self apollo_currentCell].imageView.image;
    if (shown) [full setPlaceholderImage:shown forItemAtIndex:self.currentIndex];
    full.modalTransitionStyle = UIModalTransitionStyleCrossDissolve;
    self.fullScreenLeftVideoPaused = NO;
    [self pausePlayback];
    ApolloLog(@"[Gallery] embedded viewer opening page %ld full screen", (long)self.currentIndex);
    [self presentViewController:full animated:YES completion:nil];
}

- (void)galleryViewer:(ApolloGalleryImageViewer *)viewer willDismissAtIndex:(NSInteger)index ready:(dispatch_block_t)ready {
    // Read before the full-screen viewer stops its video on the way out.
    AVPlayer *fullScreenPlayer = [viewer apollo_currentCell].player;
    self.fullScreenLeftVideoPaused = fullScreenPlayer && fullScreenPlayer.rate == 0.0f;
    if (index < 0 || index >= (NSInteger)self.feed.items.count) {
        ready();
        return;
    }
    if (index != self.currentIndex) {
        self.currentIndex = index;
        CGFloat width = MAX(self.collectionView.bounds.size.width, 1.0);
        [self.collectionView setContentOffset:CGPointMake(width * index, 0.0) animated:NO];
        [self apollo_updateChromeContent];
        [self.collectionView layoutIfNeeded];
    }
    // The full-screen viewer fades out once this paused video has seeked to
    // where that one is, so the fade never shows the frame this one paused on.
    CMTime time = viewer.currentPlaybackTime;
    AVPlayer *player = [self apollo_currentCell].player;
    if (!CMTIME_IS_VALID(time) || !player) {
        ready();
        return;
    }
    // A seek with a completion handler throws until the item is ready to play.
    if (player.currentItem.status != AVPlayerItemStatusReadyToPlay) {
        [player seekToTime:time toleranceBefore:kCMTimeZero toleranceAfter:kCMTimeZero];
        ready();
        return;
    }
    [player seekToTime:time toleranceBefore:kCMTimeZero toleranceAfter:kCMTimeZero completionHandler:^(BOOL finished) {
        dispatch_async(dispatch_get_main_queue(), ready);
    }];
}

- (void)galleryViewerDidDismiss:(ApolloGalleryImageViewer *)viewer {
    [self.collectionView layoutIfNeeded];
    CMTime time = viewer.currentIndex == self.currentIndex ? viewer.currentPlaybackTime : kCMTimeInvalid;
    ApolloGalleryViewerCell *cell = [self apollo_currentCell];
    if (CMTIME_IS_VALID(time)) {
        if (cell.player) [cell.player seekToTime:time toleranceBefore:kCMTimeZero toleranceAfter:kCMTimeZero];
        else cell.startTime = time;
    }
    [self apollo_updateMuteButton];
    // The screen around this viewer may have taken it away meanwhile (a fold,
    // a rotation, Back): then its video stays paused.
    BOOL onScreen = self.viewIfLoaded.window != nil;
    BOOL plays = !self.fullScreenLeftVideoPaused;
    if (onScreen) [self apollo_syncPlaybackPlayingCurrent:plays];
    ApolloLog(@"[Gallery] embedded viewer back from full screen on page %ld (%@)", (long)self.currentIndex,
              !onScreen ? @"off screen, stays paused" : plays ? @"resumed" : @"paused, as full screen was");
}

// Original bytes when we still have them (a GIF stays animated), otherwise a
// PNG re-encode of the on-screen image — but ONLY once the full-size image is
// the thing on screen. While the full load is still in flight the image view
// is showing the grid's downsampled thumbnail, and exporting that would
// silently save a low-res copy; returning nil instead routes the action to
// the "Still loading" toast.
- (NSData *)apollo_dataForCurrentItem {
    ApolloGalleryItem *item = [self apollo_currentItem];
    if (!item) return nil;
    NSData *data = [[ApolloGalleryImageLoader sharedLoader] cachedDataForURL:item.imageURL];
    if (data.length > 0) return data;
    ApolloGalleryViewerCell *cell = [self apollo_currentCell];
    if (!cell.fullImageLoaded) return nil;
    UIImage *image = cell.imageView.image;
    return image ? UIImagePNGRepresentation(image) : nil;
}

- (void)apollo_saveCurrentImage {
    NSData *data = [self apollo_dataForCurrentItem];
    if (data.length == 0) {
        [self apollo_showToast:@"Still loading"];
        return;
    }

    __weak typeof(self) weakSelf = self;
    void (^performSave)(void) = ^{
        [[PHPhotoLibrary sharedPhotoLibrary] performChanges:^{
            PHAssetCreationRequest *request = [PHAssetCreationRequest creationRequestForAsset];
            [request addResourceWithType:PHAssetResourceTypePhoto data:data options:nil];
        } completionHandler:^(BOOL success, NSError *error) {
            dispatch_async(dispatch_get_main_queue(), ^{
                if (success) {
                    [weakSelf apollo_showToast:@"Saved"];
                } else {
                    ApolloLogError(@"[Gallery] save failed: %@", error.localizedDescription);
                    [weakSelf apollo_showToast:@"Save failed"];
                }
            });
        }];
    };

    PHAuthorizationStatus status = [PHPhotoLibrary authorizationStatusForAccessLevel:PHAccessLevelAddOnly];
    if (status == PHAuthorizationStatusNotDetermined) {
        [PHPhotoLibrary requestAuthorizationForAccessLevel:PHAccessLevelAddOnly handler:^(PHAuthorizationStatus newStatus) {
            dispatch_async(dispatch_get_main_queue(), ^{
                if (newStatus == PHAuthorizationStatusAuthorized || newStatus == PHAuthorizationStatusLimited) {
                    performSave();
                } else {
                    [weakSelf apollo_showToast:@"Photos access denied"];
                }
            });
        }];
    } else if (status == PHAuthorizationStatusAuthorized || status == PHAuthorizationStatusLimited) {
        performSave();
    } else {
        [self apollo_showToast:@"Photos access denied"];
    }
}

// Handed off to ApolloGalleryVideoExport, which knows that a v.redd.it save
// needs the separate DASH audio muxed back in before it's worth keeping.
- (void)apollo_saveCurrentVideo {
    NSURL *source = [self apollo_currentItem].videoDownloadURL;
    if (!source) return;

    __weak typeof(self) weakSelf = self;
    ApolloGallerySaveVideoToPhotos(source, ^(NSString *text) {
        [weakSelf apollo_showToast:text];
    }, ^(BOOL success, NSString *message) {
        [weakSelf apollo_showToast:message];
    });
}

- (void)apollo_shareCurrentImageFromView:(UIView *)sourceView {
    ApolloGalleryItem *item = [self apollo_currentItem];
    NSData *data = [self apollo_dataForCurrentItem];
    NSArray *activityItems = nil;

    if (data.length > 0) {
        // Write with the source filename so the receiving app sees a real .gif
        // / .jpg rather than a generic blob.
        NSString *name = item.imageURL.lastPathComponent.length > 0
            ? item.imageURL.lastPathComponent
            : [NSString stringWithFormat:@"image-%ld.jpg", (long)self.currentIndex + 1];
        NSURL *fileURL = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:name]
                                    isDirectory:NO];
        if ([data writeToURL:fileURL atomically:YES]) activityItems = @[fileURL];
    }
    if (!activityItems && item.imageURL) activityItems = @[item.imageURL];
    if (!activityItems) {
        [self apollo_showToast:@"Still loading"];
        return;
    }
    [self apollo_presentActivityWithItems:activityItems fromView:sourceView];
}

- (void)apollo_sharePostLinkFromView:(UIView *)sourceView {
    NSURL *postURL = [self apollo_currentItem].postURL;
    if (!postURL) return;
    [self apollo_presentActivityWithItems:@[postURL] fromView:sourceView];
}

- (void)apollo_presentActivityWithItems:(NSArray *)activityItems fromView:(UIView *)sourceView {
    UIActivityViewController *activity = [[UIActivityViewController alloc] initWithActivityItems:activityItems
                                                                           applicationActivities:nil];
    UIPopoverPresentationController *popover = activity.popoverPresentationController;
    if (popover) {
        popover.sourceView = sourceView ?: self.view;
        popover.sourceRect = (sourceView && sourceView != self.view)
            ? sourceView.bounds
            : CGRectMake(CGRectGetMidX(self.view.bounds), CGRectGetMidY(self.view.bounds), 1.0, 1.0);
    }
    [self presentViewController:activity animated:YES completion:nil];
}

// Hand off to Apollo's own post view. The viewer has to get out of the way
// first: routing a URL while a fullscreen modal is up would push the post
// behind it.
- (void)apollo_openCurrentPost {
    [self apollo_openPostURL:[self apollo_currentItem].postURL];
}

- (void)apollo_openPostURL:(NSURL *)postURL {
    UIWindowScene *originatingScene = self.viewIfLoaded.window.windowScene;
    if (!postURL || !originatingScene || self.isDismissing || self.mediaMenuSession) return;
    [self apollo_dismissToGalleryWithFlickDirection:0.0 completion:^{
        // Apollo's URL handler only acts on apollo:// URLs — handing it the raw
        // https reddit.com link is silently ignored. The scheme conversion is
        // what every other in-app route in the tweak goes through.
        NSURL *nativeURL = ApolloURLByConvertingResolvedURLToApolloScheme(postURL) ?: postURL;
        if (!ApolloRouteURLThroughAppInScene(nativeURL, originatingScene)) {
            ApolloLog(@"[Gallery] native post route unavailable");
        }
    }];
}

@end
