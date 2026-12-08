// ApolloPiPPolicy: every sound decision the in-app PiP card makes, as pure
// functions. Foundation only (no UIKit, no Apollo headers) so the logic compiles
// into the host-side harness: tests/run_pip_policy_tests.sh.
//
// Design reference: docs/pip-sound-and-return-design.md.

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

// Design doc, "Settings" > 1. "When Another Video Gets Sound": a card holds the
// sound when it is active, unmuted, playing and not GIF content.
FOUNDATION_EXPORT BOOL ApolloPiPCardHoldsSound(BOOL active, BOOL muted, BOOL playing, BOOL gifContent);

// Design doc, "Settings" > 1 and "Sound rules in detail" > "Tapping the speaker
// on another video while the card has sound": the action for a request.
FOUNDATION_EXPORT ApolloPiPConflictAction ApolloPiPConflictActionFor(ApolloPiPSoundConflict mode, ApolloPiPSoundRequest request, BOOL cardHoldsSound);

// Design doc, "Settings" > 2. "Unmute When Opened".
FOUNDATION_EXPORT BOOL ApolloPiPShouldUnmuteOnOpen(ApolloPiPUnmuteOnOpen mode, BOOL explicitEntry, BOOL gifContent);

// Design doc, "Sound rules in detail" > "Remember: your taps count, automatic
// changes don't".
FOUNDATION_EXPORT BOOL ApolloPiPTapCountsTowardFeedRemember(ApolloPiPCardOrigin origin);

// Design doc, "Sound rules in detail" > "Closing the card" (comments-origin).
// unmuteCommentsMode is sUnmuteCommentsVideos: 0 Default, 1 Remember from Full
// Screen, 2 Always.
FOUNDATION_EXPORT BOOL ApolloPiPHeaderMutedAfterCardClose(NSInteger unmuteCommentsMode, BOOL cardMuted);

// PiP return-to-post design: whether the card holds (stays up) while its home
// video is visible. A comments-header video never holds unless it is the card's
// own home node; otherwise it holds when the pinned home is still on screen, or
// (unpinned) only without return-to-post.
FOUNDATION_EXPORT BOOL ApolloPiPShouldHoldOverVisibleHome(BOOL returnToPost, BOOL pinnedHomeStillOnScreen, BOOL inCommentsHeader, BOOL isCardsOwnHomeNode);

// Fullscreen -> card hand-off: whether a deferred fixup (scheduled with the
// card's playback decision count) may still repair play state. A deliberate
// play/pause tap or a PiP Keeps Sound pause since then (count changed, or
// paused for another video) must stick, so the repair is skipped. Mute taps are
// counted separately and do not cancel the repair.
FOUNDATION_EXPORT BOOL ApolloPiPFullscreenRepairMayRun(NSUInteger scheduledDecisionCount, NSUInteger currentDecisionCount, BOOL pausedForOtherVideo);

// Fullscreen -> card hand-off: whether the fixup may still make the card
// audible. YES only when the card's sound decision count (speaker taps, the
// session-back mute) is unchanged since scheduling and no other video has taken
// the sound; otherwise the card must never be unmuted by the fixup.
FOUNDATION_EXPORT BOOL ApolloPiPFullscreenAudibleRestoreMayRun(NSUInteger scheduledSoundDecisionCount, NSUInteger currentSoundDecisionCount, BOOL otherVideoHasSound);

// Design doc, "Settings" > 1 and 2: stored value -> enum, out of range -> default (2).
FOUNDATION_EXPORT ApolloPiPSoundConflict ApolloPiPSoundConflictFromStored(NSInteger stored);
FOUNDATION_EXPORT ApolloPiPUnmuteOnOpen ApolloPiPUnmuteOnOpenFromStored(NSInteger stored);

NS_ASSUME_NONNULL_END
