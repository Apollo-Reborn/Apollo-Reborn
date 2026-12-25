#import <AVKit/AVKit.h>
#import <UIKit/UIKit.h>

__BEGIN_DECLS

// The iPhone's own fullscreen player inside a window WebKit made for a web
// video, or nil when the window is anything else.
AVPlayerViewController *ApolloYouTubeFullscreenPlayer(UIWindow *window);

// Puts "Open in YouTube" in that player's "..." menu, next to Playback Speed.
void ApolloYouTubeFullscreenAddOpenInYouTube(AVPlayerViewController *player, void (^handler)(void));

// Opens the video in the YouTube app at `seconds`. NO when the app isn't installed.
BOOL ApolloYouTubeOpenVideoInYouTubeApp(NSString *videoID, double seconds);

// The same, or on youtube.com when the app isn't installed.
void ApolloYouTubeOpenVideoInYouTube(NSString *videoID, double seconds);

__END_DECLS
