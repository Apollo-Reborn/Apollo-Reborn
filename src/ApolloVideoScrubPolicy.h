// ApolloVideoScrubPolicy: who a drag over a fullscreen video belongs to, once it has
// begun (#1785). Pure functions, Foundation only, so the logic compiles into
// tests/run_video_scrub_policy_tests.sh. The why is in ApolloVideoHoldSpeed.xm.

#import <Foundation/Foundation.h>

typedef NS_ENUM(NSInteger, ApolloVideoScrubOwner) {
    ApolloVideoScrubOwnerNone = 0,        // no .began seen
    ApolloVideoScrubOwnerViewer = 1,      // Apollo took it on .began: it scrubs the video
    ApolloVideoScrubOwnerControlBar = 2,  // it started on the visible control bar, which handles it
};

typedef NS_ENUM(NSInteger, ApolloVideoScrubAction) {
    ApolloVideoScrubActionPassOn = 0,       // Apollo's own answer is the right one
    ApolloVideoScrubActionKeepScrubbing = 1, // the bar appeared under it: Apollo must not see the bar
    ApolloVideoScrubActionKeepIgnoring = 2,  // the bar hid: Apollo must not get the drag at all
};

static inline ApolloVideoScrubOwner ApolloVideoScrubOwnerOnBegan(BOOL barUnderStartPoint) {
    return barUnderStartPoint ? ApolloVideoScrubOwnerControlBar : ApolloVideoScrubOwnerViewer;
}

// For every callback of the drag, .began included. barUnderStartPoint is Apollo's own
// question, asked again now: is the bar fully visible where the finger came down?
static inline ApolloVideoScrubAction ApolloVideoScrubActionFor(ApolloVideoScrubOwner owner, BOOL barUnderStartPoint) {
    if (owner == ApolloVideoScrubOwnerViewer && barUnderStartPoint) return ApolloVideoScrubActionKeepScrubbing;
    if (owner == ApolloVideoScrubOwnerControlBar && !barUnderStartPoint) return ApolloVideoScrubActionKeepIgnoring;
    return ApolloVideoScrubActionPassOn;
}
