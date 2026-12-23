#import <AVFoundation/AVFoundation.h>
#import <UIKit/UIKit.h>
#import <WebKit/WebKit.h>

NS_ASSUME_NONNULL_BEGIN

// A YouTube video playing in its post (Settings > Open in App > YouTube > Play
// in Post). See ApolloYouTubeInPost.xm.
//
// It is an AVPlayer to the rest of the tweak: rate, muted, seeking, the current
// item's time and their KVO all answer for the web page's video. That is what
// lets the in-app PiP card (ApolloPictureInPicture.xm) show it with the same
// controls, gestures and sound rules as a Reddit video. It never plays through
// AVFoundation, so anything that touches Apollo's audio session must leave it
// alone: WebKit plays YouTube on a session of its own.
@interface ApolloYouTubePostPlayer : AVPlayer

// The video playing in a post, its PiP card or its fullscreen player. One at a time.
@property (class, nonatomic, readonly, nullable) ApolloYouTubePostPlayer *current;

@property (nonatomic, readonly, copy) NSString *videoID;
@property (nonatomic, readonly) WKWebView *webView;
@property (nonatomic, readonly) id link;            // the post (RDKLink)
@property (nonatomic, readonly) UIView *videoView;  // the picture: moves between the post and the card
@property (nonatomic, readonly) CGFloat videoAspect;
@property (nonatomic, readonly) BOOL inCard;

- (void)openInYouTube;

// Whether it may play on without a tap (back on screen, back in the app). Not over
// audio the user started in another app while it was paused, nor over a PiP card
// that keeps the sound (PiP Keeps Sound).
- (BOOL)mayPlayOnByItself;

// The post is on screen, where the video can go back to.
- (BOOL)postIsOnScreen;
// The PiP card took the video, or let go of it. returnToPost NO ends playback.
- (void)cardTookVideo;
- (void)cardReleasedVideoReturningToPost:(BOOL)returnToPost;

@end

__BEGIN_DECLS

// A tap on a post's media. YES when the video now plays (or resumes) in the post.
BOOL ApolloYouTubeInPostPlay(id richMediaNode);
// Hands a post's video to Apollo's own player.
void ApolloYouTubeInPostOpenClassic(id richMediaNode);
// Ends the video in the post, e.g. because another YouTube player opens.
void ApolloYouTubeInPostStop(NSString *why);
// Playing in the post, or fullscreen from it, with its sound on: automatic
// unmutes are held back. The card reports its own sound.
BOOL ApolloYouTubeInPostHoldsSound(void);
// The same, wherever it plays: the card included.
BOOL ApolloYouTubeInPostIsHeard(void);
// Another video deliberately took the sound: the one in the post goes quiet.
void ApolloYouTubeInPostYieldSound(NSString *why);
// YES for the in-post player's web view.
BOOL ApolloYouTubeInPostOwnsWebView(id webView);

__END_DECLS

NS_ASSUME_NONNULL_END
