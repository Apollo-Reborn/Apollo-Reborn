#import <Foundation/Foundation.h>

// How YouTube videos open: the YouTube row in Settings > Open in App.
// Foundation-only, so the host tests compile it.
typedef NS_ENUM(NSInteger, ApolloYouTubeOpenMode) {
    ApolloYouTubeOpenModeClassic = 0,   // Apollo's own fullscreen player
    ApolloYouTubeOpenModeInPost = 1,    // plays in the post, then the PiP card (ApolloYouTubeInPost.xm)
    ApolloYouTubeOpenModeOff = 2,       // an ordinary web link
    ApolloYouTubeOpenModeYouTubeApp = 3,
};

// Apollo's own switch (UDKeyOpenVideosInYouTubeApp) still decides whether the
// YouTube app opens, so nobody's setting changes with the update. The player
// key only says what happens while that switch is off: missing means classic.
FOUNDATION_EXPORT ApolloYouTubeOpenMode ApolloYouTubeOpenModeFromStored(BOOL nativeSwitchOn, NSInteger storedPlayer);
// The current setting, read live from NSUserDefaults.
FOUNDATION_EXPORT ApolloYouTubeOpenMode ApolloYouTubeCurrentOpenMode(void);
FOUNDATION_EXPORT void ApolloYouTubeSetOpenMode(ApolloYouTubeOpenMode mode);

// The 11-character video id in a YouTube link (watch, youtu.be, shorts, live,
// embed, /v/), or nil for anything else: channels, playlists, other sites.
FOUNDATION_EXPORT NSString *ApolloYouTubeVideoIDFromURL(NSURL *url);
// Where the link says to start, in seconds: t=90, t=90s, t=1h2m3s, start=90. 0 without one.
FOUNDATION_EXPORT NSInteger ApolloYouTubeStartSecondsFromURL(NSURL *url);

// An error of YouTube's player that means it won't play this video outside YouTube:
// age-restricted or embedding turned off (101 and 150 are the same), private or
// removed (100). Another embedded player only gets the same answer.
FOUNDATION_EXPORT BOOL ApolloYouTubeErrorIsRefusal(NSInteger error);

// The address that opens a web link in one browser (a token of Apollo's "Open
// Links in"), by that browser's own scheme. nil for in-app Safari and unknown ones.
FOUNDATION_EXPORT NSURL *ApolloYouTubeURLForBrowser(NSURL *url, NSString *browserToken);
