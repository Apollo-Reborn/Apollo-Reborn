#import <Foundation/Foundation.h>
#import "ApolloPiPPolicy.h"

static int sFailures = 0;
static int sChecks = 0;

#define CHECK(cond, name) do { \
    sChecks++; \
    if (!(cond)) { sFailures++; fprintf(stderr, "FAIL %s:%d: %s\n", __FILE__, __LINE__, (name)); } \
} while (0)

// Does a card hold the sound? Unmuted + playing + not a GIF + active.
static void TestCardHoldsSound(void) {
    CHECK(ApolloPiPCardHoldsSound(YES, NO, YES, NO), "audible playing card holds");
    CHECK(!ApolloPiPCardHoldsSound(YES, YES, YES, NO), "muted card does not");
    CHECK(!ApolloPiPCardHoldsSound(YES, NO, NO, NO), "paused or ended card does not");
    CHECK(!ApolloPiPCardHoldsSound(YES, NO, YES, YES), "GIF card does not");
    CHECK(!ApolloPiPCardHoldsSound(NO, NO, YES, NO), "inactive card does not");
}

// Pins every cell of mode (3) x request (3) x cardHoldsSound (2) = 18.
// Every mode is a no-op (Allow) when the card does not hold the sound; Close
// PiP closes the card for every request kind only when it does.
static void TestConflictTable(void) {
    typedef struct {
        ApolloPiPSoundConflict mode;
        ApolloPiPSoundRequest request;
        ApolloPiPConflictAction holding;    // expected when the card holds sound
        ApolloPiPConflictAction silent;     // expected when it does not
    } Cell;
    static const Cell cells[] = {
        { ApolloPiPSoundConflictKeepSound,       ApolloPiPSoundRequestAutomatic,  ApolloPiPConflictActionHoldBack,  ApolloPiPConflictActionAllow },
        { ApolloPiPSoundConflictKeepSound,       ApolloPiPSoundRequestManualTap,  ApolloPiPConflictActionPauseCard, ApolloPiPConflictActionAllow },
        { ApolloPiPSoundConflictKeepSound,       ApolloPiPSoundRequestFullscreen, ApolloPiPConflictActionPauseCard, ApolloPiPConflictActionAllow },
        { ApolloPiPSoundConflictOtherTakesSound, ApolloPiPSoundRequestAutomatic,  ApolloPiPConflictActionMuteCard,  ApolloPiPConflictActionAllow },
        { ApolloPiPSoundConflictOtherTakesSound, ApolloPiPSoundRequestManualTap,  ApolloPiPConflictActionMuteCard,  ApolloPiPConflictActionAllow },
        { ApolloPiPSoundConflictOtherTakesSound, ApolloPiPSoundRequestFullscreen, ApolloPiPConflictActionMuteCard,  ApolloPiPConflictActionAllow },
        { ApolloPiPSoundConflictClosePiP,        ApolloPiPSoundRequestAutomatic,  ApolloPiPConflictActionCloseCard, ApolloPiPConflictActionAllow },
        { ApolloPiPSoundConflictClosePiP,        ApolloPiPSoundRequestManualTap,  ApolloPiPConflictActionCloseCard, ApolloPiPConflictActionAllow },
        { ApolloPiPSoundConflictClosePiP,        ApolloPiPSoundRequestFullscreen, ApolloPiPConflictActionCloseCard, ApolloPiPConflictActionAllow },
    };
    for (size_t i = 0; i < sizeof(cells) / sizeof(cells[0]); i++) {
        for (int holds = 1; holds >= 0; holds--) {
            ApolloPiPConflictAction expected = holds ? cells[i].holding : cells[i].silent;
            ApolloPiPConflictAction actual = ApolloPiPConflictActionFor(cells[i].mode, cells[i].request, holds ? YES : NO);
            char name[160];
            snprintf(name, sizeof(name), "conflict cell mode=%ld request=%ld cardHoldsSound=%d: expected action %ld, got %ld",
                     (long)cells[i].mode, (long)cells[i].request, holds, (long)expected, (long)actual);
            CHECK(actual == expected, name);
        }
    }
}

static void TestUnmuteOnOpen(void) {
    CHECK(ApolloPiPShouldUnmuteOnOpen(ApolloPiPUnmuteOnOpenAlways, NO, NO, NO), "always: scroll-away card unmutes");
    CHECK(ApolloPiPShouldUnmuteOnOpen(ApolloPiPUnmuteOnOpenExplicitOnly, YES, NO, NO), "explicit: long-press/button unmutes");
    CHECK(!ApolloPiPShouldUnmuteOnOpen(ApolloPiPUnmuteOnOpenExplicitOnly, NO, NO, NO), "explicit: scroll-away keeps state");
    CHECK(!ApolloPiPShouldUnmuteOnOpen(ApolloPiPUnmuteOnOpenNever, YES, NO, NO), "never");
    CHECK(!ApolloPiPShouldUnmuteOnOpen(ApolloPiPUnmuteOnOpenAlways, YES, YES, NO), "GIF never unmutes");
    // Another app is playing.
    CHECK(!ApolloPiPShouldUnmuteOnOpen(ApolloPiPUnmuteOnOpenAlways, NO, NO, YES), "always: scroll-away card leaves music alone");
    CHECK(ApolloPiPShouldUnmuteOnOpen(ApolloPiPUnmuteOnOpenAlways, YES, NO, YES), "always: a card the user opened gets its sound");
    CHECK(ApolloPiPShouldUnmuteOnOpen(ApolloPiPUnmuteOnOpenExplicitOnly, YES, NO, YES), "explicit: a card the user opened gets its sound");
    CHECK(!ApolloPiPShouldUnmuteOnOpen(ApolloPiPUnmuteOnOpenNever, YES, NO, YES), "never, with music");
}

static void TestResumeWithSound(void) {
    CHECK(ApolloPiPMayResumeWithSound(YES, NO), "back in the app: plays on with sound");
    CHECK(!ApolloPiPMayResumeWithSound(YES, YES), "back in the app: never over another app's audio");
    CHECK(ApolloPiPMayResumeWithSound(NO, YES), "back in the app: a silent video plays on beside music");
    CHECK(ApolloPiPMayResumeWithSound(NO, NO), "back in the app: a silent video plays on");
}

static void TestRemember(void) {
    CHECK(ApolloPiPTapCountsTowardFeedRemember(ApolloPiPCardOriginFeed), "feed-origin taps count");
    CHECK(!ApolloPiPTapCountsTowardFeedRemember(ApolloPiPCardOriginComments), "comments-origin taps don't");
    CHECK(!ApolloPiPTapCountsTowardFeedRemember(ApolloPiPCardOriginFullscreen), "fullscreen-origin taps don't");
}

// Comments header mute state after a comments-origin card closes.
static void TestHeaderAfterCardClose(void) {
    CHECK(ApolloPiPHeaderMutedAfterCardClose(0, NO), "Default: muted");
    CHECK(!ApolloPiPHeaderMutedAfterCardClose(2, YES), "Always: unmuted");
    CHECK(ApolloPiPHeaderMutedAfterCardClose(1, YES) && !ApolloPiPHeaderMutedAfterCardClose(1, NO), "Remember from Full Screen: copies the card");
}

static void TestStoredValues(void) {
    CHECK(ApolloPiPSoundConflictFromStored(0) == ApolloPiPSoundConflictKeepSound, "stored 0 → Keep Sound");
    CHECK(ApolloPiPSoundConflictFromStored(1) == ApolloPiPSoundConflictOtherTakesSound, "stored 1 → Other Takes Sound");
    CHECK(ApolloPiPSoundConflictFromStored(2) == ApolloPiPSoundConflictClosePiP, "stored 2 → Close PiP");
    CHECK(ApolloPiPUnmuteOnOpenFromStored(0) == ApolloPiPUnmuteOnOpenAlways, "stored 0 → Always");
    CHECK(ApolloPiPUnmuteOnOpenFromStored(1) == ApolloPiPUnmuteOnOpenExplicitOnly, "stored 1 → Explicit Only");
    CHECK(ApolloPiPUnmuteOnOpenFromStored(2) == ApolloPiPUnmuteOnOpenNever, "stored 2 → Never");
    CHECK(ApolloPiPUnmuteOnOpenFromStored(-1) == ApolloPiPUnmuteOnOpenNever, "negative unmute value → default");
    CHECK(ApolloPiPSoundConflictFromStored(7) == ApolloPiPSoundConflictClosePiP && ApolloPiPSoundConflictFromStored(-1) == ApolloPiPSoundConflictClosePiP, "bad conflict value → default");
    CHECK(ApolloPiPUnmuteOnOpenFromStored(9) == ApolloPiPUnmuteOnOpenNever, "bad unmute value → default");
}

// Does the card hold over a visible home video? Args: returnToPost,
// pinnedHomeStillOnScreen, inCommentsHeader, isCardsOwnHomeNode.
static void TestShouldHoldOverVisibleHome(void) {
    CHECK(ApolloPiPShouldHoldOverVisibleHome(YES, YES, NO, YES), "return-to-post, pinned home on screen: holds");
    CHECK(ApolloPiPShouldHoldOverVisibleHome(NO, YES, NO, YES), "no return-to-post, pinned home on screen: holds");
    CHECK(!ApolloPiPShouldHoldOverVisibleHome(YES, NO, NO, YES), "return-to-post, pinned home gone: returns, does not hold");
    CHECK(!ApolloPiPShouldHoldOverVisibleHome(YES, NO, YES, YES), "return-to-post, comments header, own home node: does not hold");
    CHECK(ApolloPiPShouldHoldOverVisibleHome(NO, NO, NO, NO), "no return-to-post, not a comments header: holds");
    CHECK(ApolloPiPShouldHoldOverVisibleHome(NO, NO, NO, YES), "no return-to-post, feed cell that is the card's own node: holds");
    CHECK(ApolloPiPShouldHoldOverVisibleHome(NO, NO, YES, YES), "no return-to-post, comments header but the card's own home node: holds");
    CHECK(!ApolloPiPShouldHoldOverVisibleHome(NO, NO, YES, NO), "no return-to-post, comments header of another node: does not hold");
    CHECK(!ApolloPiPShouldHoldOverVisibleHome(NO, YES, YES, NO), "pinned, new header, OFF: returns");
    CHECK(!ApolloPiPShouldHoldOverVisibleHome(YES, YES, YES, NO), "pinned, new header, ON: returns");
    CHECK(ApolloPiPShouldHoldOverVisibleHome(YES, YES, YES, YES), "pinned, own header, ON: holds");
}

// Hand-off play/pause: args are wasPlaying, playDecidedSince, latest is play.
static void TestHandoffShouldPlay(void) {
    CHECK(ApolloPiPHandoffShouldPlay(YES, NO, NO), "no decision, was playing: plays");
    CHECK(!ApolloPiPHandoffShouldPlay(NO, NO, YES), "no decision, was paused: stays paused");
    CHECK(!ApolloPiPHandoffShouldPlay(YES, YES, NO), "pause decided since, was playing: stays paused");
    CHECK(!ApolloPiPHandoffShouldPlay(NO, YES, NO), "pause decided since, was paused: stays paused");
    CHECK(ApolloPiPHandoffShouldPlay(YES, YES, YES), "play decided since, was playing: plays");
    CHECK(ApolloPiPHandoffShouldPlay(NO, YES, YES), "play decided since, was paused: plays");
}

// Hand-off sound: args are wasAudible, soundDecidedSince, latest is audible.
static void TestHandoffShouldBeAudible(void) {
    CHECK(ApolloPiPHandoffShouldBeAudible(YES, NO, NO), "no decision, was audible: audible");
    CHECK(!ApolloPiPHandoffShouldBeAudible(NO, NO, YES), "no decision, was muted: muted");
    CHECK(!ApolloPiPHandoffShouldBeAudible(YES, YES, NO), "silence decided since, was audible: silent");
    CHECK(!ApolloPiPHandoffShouldBeAudible(NO, YES, NO), "silence decided since, was muted: silent");
    CHECK(ApolloPiPHandoffShouldBeAudible(YES, YES, YES), "audible decided since, was audible: audible");
    CHECK(ApolloPiPHandoffShouldBeAudible(NO, YES, YES), "audible decided since, was muted: audible");
}

// A YouTube video playing in its post, scrolled away. Args: cardEnabled, inComments, muted, unmutedOnly.
static void TestYouTubeMovesToCard(void) {
    CHECK(ApolloPiPYouTubeMovesToCard(YES, YES, NO, YES), "comments, with sound: card");
    CHECK(ApolloPiPYouTubeMovesToCard(YES, YES, YES, NO), "comments, muted, All Videos: card");
    CHECK(!ApolloPiPYouTubeMovesToCard(YES, YES, YES, YES), "comments, muted, Unmuted Only: no card");
    CHECK(!ApolloPiPYouTubeMovesToCard(YES, NO, NO, NO), "feed, with sound: no card");
    CHECK(!ApolloPiPYouTubeMovesToCard(YES, NO, YES, NO), "feed, muted: no card");
    CHECK(!ApolloPiPYouTubeMovesToCard(NO, YES, NO, NO), "card off: no card");
}

// The same video when the app is left. Args: systemPiPEnabled, playing, muted, inFeed, unmutedOnly.
static void TestYouTubeGoesOnWhenLeaving(void) {
    CHECK(ApolloPiPYouTubeGoesOnWhenLeaving(YES, YES, NO, NO, YES), "comments, with sound: goes on");
    CHECK(ApolloPiPYouTubeGoesOnWhenLeaving(YES, YES, YES, NO, NO), "comments, muted, All Videos: goes on");
    CHECK(!ApolloPiPYouTubeGoesOnWhenLeaving(YES, YES, YES, NO, YES), "comments, muted, Unmuted Only: stops");
    CHECK(ApolloPiPYouTubeGoesOnWhenLeaving(YES, YES, NO, YES, NO), "feed, with sound: goes on");
    CHECK(!ApolloPiPYouTubeGoesOnWhenLeaving(YES, YES, YES, YES, NO), "feed, muted: stops, whatever Activate For says");
    CHECK(!ApolloPiPYouTubeGoesOnWhenLeaving(YES, NO, NO, NO, NO), "paused: nothing to go on with");
    CHECK(!ApolloPiPYouTubeGoesOnWhenLeaving(NO, YES, NO, NO, NO), "setting off: stops");
}

// deactivationReasons as seen on iOS 27.
static void TestFeedAppearanceIsGoingBack(void) {
    CHECK(ApolloPiPFeedAppearanceIsGoingBack(@YES, NO, NO), "Back from the comments");
    CHECK(ApolloPiPFeedAppearanceIsGoingBack(nil, NO, NO), "unknown counts as going back");
    CHECK(!ApolloPiPFeedAppearanceIsGoingBack(@NO, NO, NO), "a viewer over the feed closed, or a tab switch");
    CHECK(!ApolloPiPFeedAppearanceIsGoingBack(@YES, YES, NO), "Duo turned, the comments not beside the feed yet");
    CHECK(!ApolloPiPFeedAppearanceIsGoingBack(@YES, NO, YES), "the comments are beside the feed");
    CHECK(!ApolloPiPFeedAppearanceIsGoingBack(nil, YES, NO) && !ApolloPiPFeedAppearanceIsGoingBack(nil, NO, YES), "the same, unknown before");
}

static void TestIsLeavingApp(void) {
    CHECK(ApolloPiPIsLeavingApp(1, NO), "swipe up from the bottom edge");
    CHECK(ApolloPiPIsLeavingApp(1 | 32, NO), "the same swipe, further along");
    CHECK(ApolloPiPIsLeavingApp(32, YES), "Home button");
    CHECK(!ApolloPiPIsLeavingApp(32, NO), "no Home button: Notification Center or the lock screen on its way");
    CHECK(!ApolloPiPIsLeavingApp(2, NO) && !ApolloPiPIsLeavingApp(2 | 32, YES), "Notification Center");
    CHECK(!ApolloPiPIsLeavingApp(4, NO) && !ApolloPiPIsLeavingApp(4, YES), "Control Center");
    CHECK(!ApolloPiPIsLeavingApp(8, NO), "app switcher");
    CHECK(!ApolloPiPIsLeavingApp(0, NO) && !ApolloPiPIsLeavingApp(0, YES), "active, or unknown");
}

// YouTube PiP ownership: the reviewer's two-<video> scenario.
static void TestYouTubePiPOwnership(void) {
    NSString *owner = nil;
    CHECK(ApolloPiPYouTubeReportIsFromOwner(owner, @"A"), "no owner: A's play counts");
    owner = ApolloPiPYouTubeOwnerAfterModeReport(owner, @"A", @"picture-in-picture");
    CHECK([owner isEqualToString:@"A"], "A enters PiP: A owns");
    CHECK(!ApolloPiPYouTubeReportIsFromOwner(owner, @"B"), "B's pause rejected");
    CHECK(ApolloPiPYouTubeReportIsFromOwner(owner, @"A"), "A's pause accepted");
    owner = ApolloPiPYouTubeOwnerAfterModeReport(owner, @"B", @"inline");
    CHECK([owner isEqualToString:@"A"], "B inline: owner stays A");
    owner = ApolloPiPYouTubeOwnerAfterModeReport(owner, @"A", @"fullscreen");
    CHECK([owner isEqualToString:@"A"], "A restored to fullscreen: owner stays A");
    owner = ApolloPiPYouTubeOwnerAfterModeReport(owner, @"A", @"inline");
    CHECK(owner == nil, "A inline: owner cleared");
    CHECK(ApolloPiPYouTubeReportIsFromOwner(owner, @"B"), "owner cleared: B's reports accepted");

    owner = ApolloPiPYouTubeOwnerAfterModeReport(@"A", @"B", @"picture-in-picture");
    CHECK([owner isEqualToString:@"B"], "B enters PiP while A owns: B owns");
    CHECK(!ApolloPiPYouTubeReportIsFromOwner(@"A", nil), "nil key with an owner rejected");
    CHECK(ApolloPiPYouTubeReportIsFromOwner(nil, nil), "nil key without an owner accepted");
}

// YouTube PiP holds the sound only while it is heard: playing and unmuted, in
// PiP or restored from it to fullscreen.
static void TestYouTubeHoldsSound(void) {
    CHECK(ApolloPiPYouTubeHoldsSound(YES, YES, YES, NO), "playing, audible, in PiP: holds");
    CHECK(!ApolloPiPYouTubeHoldsSound(YES, NO, YES, NO), "playing muted in PiP: does not hold");
    CHECK(!ApolloPiPYouTubeHoldsSound(NO, YES, YES, NO), "paused in PiP: does not hold");
    CHECK(ApolloPiPYouTubeHoldsSound(YES, YES, NO, YES), "restored to fullscreen, audible: holds");
    CHECK(!ApolloPiPYouTubeHoldsSound(YES, NO, NO, YES), "restored to fullscreen, muted: does not hold");
    CHECK(!ApolloPiPYouTubeHoldsSound(YES, YES, NO, NO), "inline or plain fullscreen: does not hold");
}

int main(void) {
    @autoreleasepool {
        TestShouldHoldOverVisibleHome();
        TestCardHoldsSound();
        TestConflictTable();
        TestUnmuteOnOpen();
        TestResumeWithSound();
        TestRemember();
        TestHeaderAfterCardClose();
        TestStoredValues();
        TestHandoffShouldPlay();
        TestHandoffShouldBeAudible();
        TestYouTubeMovesToCard();
        TestYouTubeGoesOnWhenLeaving();
        TestFeedAppearanceIsGoingBack();
        TestIsLeavingApp();
        TestYouTubePiPOwnership();
        TestYouTubeHoldsSound();
    }
    if (sFailures) {
        fprintf(stderr, "pip_policy_tests: %d of %d check(s) failed\n", sFailures, sChecks);
        return 1;
    }
    printf("pip_policy_tests: all %d checks passed\n", sChecks);
    return 0;
}
