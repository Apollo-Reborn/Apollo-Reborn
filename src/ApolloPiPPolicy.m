#import "ApolloPiPPolicy.h"

// Design doc "Settings" > 1: the card holds the sound only while it is the
// active card, unmuted, playing, and has an audio track worth protecting (GIFs
// have none). A muted, paused or finished card lets the feed behave normally.
BOOL ApolloPiPCardHoldsSound(BOOL active, BOOL muted, BOOL playing, BOOL gifContent) {
    return active && !muted && playing && !gifContent;
}

// Design doc "Settings" > 1 and "Tapping the speaker on another video...".
ApolloPiPConflictAction ApolloPiPConflictActionFor(ApolloPiPSoundConflict mode, ApolloPiPSoundRequest request, BOOL cardHoldsSound) {
    switch (mode) {
        case ApolloPiPSoundConflictKeepSound:
            if (!cardHoldsSound) return ApolloPiPConflictActionAllow;
            // Automatic unmutes are held back; a deliberate tap or fullscreen
            // open takes the sound and the card pauses (play takes it back).
            return request == ApolloPiPSoundRequestAutomatic ? ApolloPiPConflictActionHoldBack
                                                             : ApolloPiPConflictActionPauseCard;
        case ApolloPiPSoundConflictOtherTakesSound:
            // The card keeps playing but gives up its sound, for every request kind.
            return cardHoldsSound ? ApolloPiPConflictActionMuteCard : ApolloPiPConflictActionAllow;
        case ApolloPiPSoundConflictClosePiP:
        default:
            // The card closes only when it holds the sound, for every request
            // kind (design doc: "This only applies while the card holds the
            // sound"). A muted, paused or finished card stays up.
            return cardHoldsSound ? ApolloPiPConflictActionCloseCard : ApolloPiPConflictActionAllow;
    }
}

// Design doc "Settings" > 2. GIFs have no sound and no mute button, so never.
BOOL ApolloPiPShouldUnmuteOnOpen(ApolloPiPUnmuteOnOpen mode, BOOL explicitEntry, BOOL gifContent) {
    if (gifContent) return NO;
    switch (mode) {
        case ApolloPiPUnmuteOnOpenAlways: return YES;
        case ApolloPiPUnmuteOnOpenExplicitOnly: return explicitEntry;
        case ApolloPiPUnmuteOnOpenNever:
        default: return NO;
    }
}

// Design doc "Remember: your taps count...": only feed-origin cards write the
// feed memory; comments- and fullscreen-origin taps do not.
BOOL ApolloPiPTapCountsTowardFeedRemember(ApolloPiPCardOrigin origin) {
    return origin == ApolloPiPCardOriginFeed;
}

// Design doc "Closing the card": 2 Always -> unmuted, 1 Remember from Full
// Screen -> copy the card's mute state, 0 Default (and anything else) -> muted.
BOOL ApolloPiPHeaderMutedAfterCardClose(NSInteger unmuteCommentsMode, BOOL cardMuted) {
    switch (unmuteCommentsMode) {
        case 2: return NO;
        case 1: return cardMuted;
        case 0:
        default: return YES;
    }
}

// Design doc "Settings" > 3, "Return Video to Post When Scrolled Back"
// (docs/pip-sound-and-return-design.md): a comments-header video only counts if it is the
// card's own home node (tapping into comments moves the video into the header
// with either setting); otherwise a still-visible pinned home always holds, and
// an unpinned card holds only when not returning to the post.
BOOL ApolloPiPShouldHoldOverVisibleHome(BOOL returnToPost, BOOL pinnedHomeStillOnScreen, BOOL inCommentsHeader, BOOL isCardsOwnHomeNode) {
    return (!inCommentsHeader || isCardsOwnHomeNode) && (pinnedHomeStillOnScreen || !returnToPost);
}

// Fullscreen -> card hand-off: a deferred fixup only repairs state nobody has
// decided since it was scheduled. Any change in the playback decision count
// (play/pause tap, PiP Keeps Sound pause, backgrounding) or a pause for another
// video wins. Mute decisions are NOT covered here: they are counted separately
// (see ApolloPiPFullscreenAudibleRestoreMayRun) so a mute never cancels the
// rate repair that keeps a silent card playing.
BOOL ApolloPiPFullscreenRepairMayRun(NSUInteger scheduledDecisionCount, NSUInteger currentDecisionCount, BOOL pausedForOtherVideo) {
    return scheduledDecisionCount == currentDecisionCount && !pausedForOtherVideo;
}

// The audible half of the fixup (unmute + claim the session) may only run when
// nobody decided the card's sound since scheduling (a speaker tap either way,
// the session-back mute) and no other video took the sound meanwhile.
BOOL ApolloPiPFullscreenAudibleRestoreMayRun(NSUInteger scheduledSoundDecisionCount, NSUInteger currentSoundDecisionCount, BOOL otherVideoHasSound) {
    return scheduledSoundDecisionCount == currentSoundDecisionCount && !otherVideoHasSound;
}

// Design doc "Settings" > 1: stored 0/1 map to their case, anything else
// (including negatives) falls back to the default, Close PiP.
ApolloPiPSoundConflict ApolloPiPSoundConflictFromStored(NSInteger stored) {
    return (stored == 0 || stored == 1) ? (ApolloPiPSoundConflict)stored : ApolloPiPSoundConflictClosePiP;
}

// Design doc "Settings" > 2: same shape, default is Never.
ApolloPiPUnmuteOnOpen ApolloPiPUnmuteOnOpenFromStored(NSInteger stored) {
    return (stored == 0 || stored == 1) ? (ApolloPiPUnmuteOnOpen)stored : ApolloPiPUnmuteOnOpenNever;
}
