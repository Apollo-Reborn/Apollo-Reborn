// ApolloPiPPolicy: every sound decision the in-app PiP card makes, as pure
// functions. Foundation only (no UIKit, no Apollo headers) so the logic compiles
// into the host-side harness: tests/run_pip_policy_tests.sh.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// Settings: "When Another Video Gets Sound". Stored values match the raw values.
// Default (and out-of-range fallback) is ClosePiP: the card closes only when it
// holds the sound; a silent card stays open beside the other video.
typedef NS_ENUM(NSInteger, ApolloPiPSoundConflict) {
    ApolloPiPSoundConflictKeepSound = 0,
    ApolloPiPSoundConflictOtherTakesSound = 1,
    ApolloPiPSoundConflictClosePiP = 2,
};

// Settings: "Unmute When Opened". Default (and fallback) is Never.
typedef NS_ENUM(NSInteger, ApolloPiPUnmuteOnOpen) {
    ApolloPiPUnmuteOnOpenAlways = 0,
    ApolloPiPUnmuteOnOpenExplicitOnly = 1,
    ApolloPiPUnmuteOnOpenNever = 2,
};

// Where the card's video came from.
typedef NS_ENUM(NSInteger, ApolloPiPCardOrigin) {
    ApolloPiPCardOriginFeed = 0,
    ApolloPiPCardOriginComments = 1,
    ApolloPiPCardOriginFullscreen = 2,
};

// What is asking for the sound while the card may hold it.
typedef NS_ENUM(NSInteger, ApolloPiPSoundRequest) {
    ApolloPiPSoundRequestAutomatic = 0,   // audio-follow-focus, auto-unmute on open
    ApolloPiPSoundRequestManualTap = 1,   // speaker tap on another video
    ApolloPiPSoundRequestFullscreen = 2,  // another video opened fullscreen
};

// What to do with the card (or the request) when a conflict arises.
typedef NS_ENUM(NSInteger, ApolloPiPConflictAction) {
    ApolloPiPConflictActionAllow = 0,      // nothing to resolve
    ApolloPiPConflictActionHoldBack = 1,   // refuse the other video's sound
    ApolloPiPConflictActionMuteCard = 2,   // card keeps playing, muted
    ApolloPiPConflictActionPauseCard = 3,  // card stays up but pauses
    ApolloPiPConflictActionCloseCard = 4,  // card closes
};

// "When Another Video Gets Sound": a card holds the sound when it is active, unmuted,
// playing and not GIF content.
FOUNDATION_EXPORT BOOL ApolloPiPCardHoldsSound(BOOL active, BOOL muted, BOOL playing, BOOL gifContent);

// "When Another Video Gets Sound": what happens to the card, and to the other
// video's request for the sound.
FOUNDATION_EXPORT ApolloPiPConflictAction ApolloPiPConflictActionFor(ApolloPiPSoundConflict mode, ApolloPiPSoundRequest request, BOOL cardHoldsSound);

// "Unmute When Opened". otherAppAudio: another app is playing (music, a podcast).
// Sound would stop it, so then only a card the user opened gets it.
FOUNDATION_EXPORT BOOL ApolloPiPShouldUnmuteOnOpen(ApolloPiPUnmuteOnOpen mode, BOOL explicitEntry, BOOL gifContent, BOOL otherAppAudio);

// Back in the app: whether a video paused on leaving may play on with its sound.
// Not over audio the user started in another app meanwhile.
FOUNDATION_EXPORT BOOL ApolloPiPMayResumeWithSound(BOOL hadSound, BOOL otherAppAudio);

// "Remember" follows the user's taps, never an automatic change: whether a tap on
// this card counts.
FOUNDATION_EXPORT BOOL ApolloPiPTapCountsTowardFeedRemember(ApolloPiPCardOrigin origin);

// A comments card closed: whether its header ends up muted.
// unmuteCommentsMode is sUnmuteCommentsVideos: 0 Default, 1 Remember from Full
// Screen, 2 Always.
FOUNDATION_EXPORT BOOL ApolloPiPHeaderMutedAfterCardClose(NSInteger unmuteCommentsMode, BOOL cardMuted);

// PiP return-to-post design: whether the card holds (stays up) while its home
// video is visible. A comments-header video never holds unless it is the card's
// own home node; otherwise it holds when the pinned home is still on screen, or
// (unpinned) only without return-to-post.
FOUNDATION_EXPORT BOOL ApolloPiPShouldHoldOverVisibleHome(BOOL returnToPost, BOOL pinnedHomeStillOnScreen, BOOL inCommentsHeader, BOOL isCardsOwnHomeNode);

// Fullscreen -> card hand-off: the latest play/pause decision made since a
// deferred repair was scheduled wins; with none, the repair restores the
// playback the fullscreen viewer had.
FOUNDATION_EXPORT BOOL ApolloPiPHandoffShouldPlay(BOOL wasPlaying, BOOL playDecidedSince, BOOL latestPlayDecisionIsPlay);

// Same for the card's sound: the latest sound decision since scheduling (the
// user's speaker tap or play-to-reclaim, the session-back mute, another video
// taking the sound) wins; with none, the fullscreen viewer's sound is restored.
FOUNDATION_EXPORT BOOL ApolloPiPHandoffShouldBeAudible(BOOL wasAudible, BOOL soundDecidedSince, BOOL latestSoundDecisionIsAudible);

// YouTube PiP: every page-script report carries the sending <video>'s key. The
// PiP owner after a presentation-mode report: entering picture-in-picture makes
// the reporter the owner (only one video can be in PiP, so the newest entrant
// wins, which also recovers from a lost exit report); fullscreen from the owner
// keeps it (a restore from PiP keeps the hold); any other mode from the owner
// clears it; a report from a non-owner leaves the owner unchanged.
FOUNDATION_EXPORT NSString *_Nullable ApolloPiPYouTubeOwnerAfterModeReport(NSString *_Nullable owner, NSString *_Nullable reportKey, NSString *mode);

// YouTube PiP: whether it has the sound, which holds back Apollo's automatic
// unmutes, makes an audible card yield and lets an Apollo video that takes the
// sound pause it. Playing is not enough: a muted video (or one at volume 0) in
// PiP has nothing to protect. Only in PiP, or in fullscreen restored from PiP.
FOUNDATION_EXPORT BOOL ApolloPiPYouTubeHoldsSound(BOOL playing, BOOL audible, BOOL inPiP, BOOL restoredToFullscreen);

// YouTube PiP: whether a report counts. With no owner (no PiP session) every
// report does; with one, only the owner's. A nil key with an owner set is NO.
FOUNDATION_EXPORT BOOL ApolloPiPYouTubeReportIsFromOwner(NSString *_Nullable owner, NSString *_Nullable reportKey);

// A YouTube video playing in its post, scrolled away: whether the in-app card
// takes it. Only in the comments, as for a Reddit video: a feed's video pauses.
FOUNDATION_EXPORT BOOL ApolloPiPYouTubeMovesToCard(BOOL cardEnabled, BOOL inComments, BOOL muted, BOOL unmutedOnly);

// The same video when the user leaves the app: whether it goes on in system PiP.
// "Activate For" decides, and in a feed its sound has to be on, as the setting says.
FOUNDATION_EXPORT BOOL ApolloPiPYouTubeGoesOnWhenLeaving(BOOL systemPiPEnabled, BOOL playing, BOOL muted, BOOL inFeed, BOOL unmutedOnly);

// Whether the app is losing focus because the user leaves it, from the reasons iOS
// gives its scene. Seen on iOS 27: 1 the swipe up from the bottom edge, 2
// Notification Center, 4 Control Center, 8 the app switcher, 32 any other system
// animation: the Home button, but also Notification Center or the lock screen on
// its way. So 32 counts only on a phone with a Home button.
FOUNDATION_EXPORT BOOL ApolloPiPIsLeavingApp(NSUInteger deactivationReasons, BOOL hasHomeButton);

// A feed page appeared while a card is up: whether the user went back to it, which
// is when a card without a place in it closes. coveredByPush: a page had been pushed
// over the feed when it left the screen (nil: unknown, counts as yes). Folding or
// turning a Duo (duoResizing), or its layout buttons, can put that page beside the
// feed instead (pageBeside): then nobody went back.
FOUNDATION_EXPORT BOOL ApolloPiPFeedAppearanceIsGoingBack(NSNumber *_Nullable coveredByPush, BOOL duoResizing, BOOL pageBeside);

// Stored value -> enum, out of range -> default (2).
FOUNDATION_EXPORT ApolloPiPSoundConflict ApolloPiPSoundConflictFromStored(NSInteger stored);
FOUNDATION_EXPORT ApolloPiPUnmuteOnOpen ApolloPiPUnmuteOnOpenFromStored(NSInteger stored);

NS_ASSUME_NONNULL_END
