// ApolloGalleryImageViewer.h
//
// Gallery View's fullscreen pager: one picture at a time, swipe left/right for
// the neighbours, pinch to zoom, swipe up or down to flick it away, tap to
// toggle the chrome (post title / u/author / r/subreddit bottom-left, position
// counter top-right, share top-right, Done top-left).
//
// It reads directly from the live ApolloGalleryFeed rather than a snapshot, so
// paging past the last loaded picture pulls the next batch in place and the
// counter's total grows — the same feed the grid behind it is showing, so the
// two never disagree about what has been loaded.

#import <UIKit/UIKit.h>
#import <AVFoundation/AVFoundation.h>
#import <CoreMedia/CoreMedia.h>

@class ApolloGalleryFeed;
@class ApolloGalleryImageViewer;

NS_ASSUME_NONNULL_BEGIN

@protocol ApolloGalleryImageViewerDelegate <NSObject>
@optional
// The viewer pulled another batch out of the shared feed; the grid should pick
// the new items up. `addedRange` indexes into the feed's `items`.
- (void)galleryViewer:(ApolloGalleryImageViewer *)viewer didAppendItemsInRange:(NSRange)addedRange;
// Closing on `index` — the grid scrolls that tile into view so the user lands
// back where they left off.
- (void)galleryViewer:(ApolloGalleryImageViewer *)viewer willDismissAtIndex:(NSInteger)index;
// The same, for a delegate that needs a moment to show the right thing (a
// paused video seeking): it calls `ready` once it does, and Done's fade waits
// for that, 0.15s at most. Implement one or the other.
- (void)galleryViewer:(ApolloGalleryImageViewer *)viewer willDismissAtIndex:(NSInteger)index ready:(dispatch_block_t)ready;
// The dismissal has completed; the retained grid can resume playback.
- (void)galleryViewerDidDismiss:(ApolloGalleryImageViewer *)viewer;
@end

@interface ApolloGalleryImageViewer : UIViewController

- (instancetype)initWithFeed:(ApolloGalleryFeed *)feed initialIndex:(NSInteger)initialIndex NS_DESIGNATED_INITIALIZER;
- (instancetype)initWithNibName:(nullable NSString *)nibName bundle:(nullable NSBundle *)bundle NS_UNAVAILABLE;
- (instancetype)initWithCoder:(NSCoder *)coder NS_UNAVAILABLE;

@property (nonatomic, weak, nullable) id<ApolloGalleryImageViewerDelegate> galleryDelegate;
// Shown inside another screen (the Duo's post split) instead of presented:
// no Done button, no swipe to close, no post card and no rotation offer, but a
// Full Screen button that opens the pages in a presented viewer, and the mute
// button in the video bar. That viewer also has mute in its video bar and no
// rotation offer. Set before the view loads.
@property (nonatomic) BOOL embedded;
// Index of the picture currently on screen.
@property (nonatomic, readonly) NSInteger currentIndex;

// Called by the grid when IT loaded more, so the pager picks up the same items
// without a second request.
- (void)feedDidAppendItems;

// Pauses the page's video, for an embedded viewer the screen around it hides.
- (void)pausePlayback;

// Embedded: the hold menu for the page on screen when the screen around the
// viewer has its own (the feed's), in place of Gallery View's; the Share
// button opens it too, as does a full screen viewer opened from this one.
// Returning nil keeps Gallery View's. `embeddedMenuDidEnd` runs with that menu
// once it closes, which can be after the next hold has asked for another. Set
// before the view loads.
@property (nonatomic, copy, nullable) UIMenu *_Nullable (^embeddedMenu)(NSInteger index, UIView *sourceView);
@property (nonatomic, copy, nullable) void (^embeddedMenuDidEnd)(UIMenu *menu);

// Embedded: whether a rightward drag starting at `point` (in the viewer's
// view) is the viewer's own (paging back, panning a zoomed picture, the video
// controls) rather than the screen's Back.
- (BOOL)ownsRightwardDragAtPoint:(CGPoint)point;

// Embedded: what the screen around the viewer already shows, so the viewer
// picks up from it. A picture shows on its item's page until the viewer's own
// full-size copy lands; the starting item's video starts at
// `initialPlaybackTime` (kCMTimeInvalid, the default, starts it from the top).
- (void)setPlaceholderImage:(UIImage *)image forItemAtIndex:(NSInteger)index;
@property (nonatomic) CMTime initialPlaybackTime;
// Embedded: whether videos start muted, in place of Gallery View's saved
// choice. The mute button toggles it for this viewer (and its full screen
// viewer) and reports it.
@property (nonatomic, strong, nullable) NSNumber *embeddedVideosMuted;
@property (nonatomic, copy, nullable) void (^embeddedMuteChanged)(BOOL muted);
// Where the video on screen is (kCMTimeInvalid without one).
@property (nonatomic, readonly) CMTime currentPlaybackTime;

// Volume buttons (ApolloVideoUnmute.xm). The layer showing the page's video
// when the page has a mute button (a video, not a picture or a GIF) and its
// player is built; nil otherwise, and while the viewer is being closed.
- (nullable AVPlayerLayer *)volumeButtonPlayerLayer;
// A volume press unmutes the viewer's videos the way its mute button does,
// without starting a paused one.
- (void)unmuteForVolumeButton;

@end

NS_ASSUME_NONNULL_END
