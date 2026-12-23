#import "ApolloPiPPolicy.h"

// The card holds the sound only while it is the active card, unmuted, playing, and has an audio track worth protecting (GIFs
// have none). A muted, paused or finished card lets the feed behave normally.
BOOL ApolloPiPCardHoldsSound(BOOL active, BOOL muted, BOOL playing, BOOL gifContent) {
    return active && !muted && playing && !gifContent;
}

// What another video's request for the sound does, per "When Another Video Gets Sound".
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
            // kind. A muted, paused or finished card stays up.
            return cardHoldsSound ? ApolloPiPConflictActionCloseCard : ApolloPiPConflictActionAllow;
    }
}

// GIFs have no sound and no mute button, so never. A card that opened by itself
// never stops another app's audio.
BOOL ApolloPiPShouldUnmuteOnOpen(ApolloPiPUnmuteOnOpen mode, BOOL explicitEntry, BOOL gifContent, BOOL otherAppAudio) {
    if (gifContent) return NO;
    if (otherAppAudio && !explicitEntry) return NO;
    switch (mode) {
        case ApolloPiPUnmuteOnOpenAlways: return YES;
        case ApolloPiPUnmuteOnOpenExplicitOnly: return explicitEntry;
        case ApolloPiPUnmuteOnOpenNever:
        default: return NO;
    }
}

// A video that made no sound takes nothing from the other app.
BOOL ApolloPiPMayResumeWithSound(BOOL hadSound, BOOL otherAppAudio) {
    return !hadSound || !otherAppAudio;
}

// Only feed-origin cards write the feed's "Remember" memory; comments- and fullscreen-origin taps do not.
BOOL ApolloPiPTapCountsTowardFeedRemember(ApolloPiPCardOrigin origin) {
    return origin == ApolloPiPCardOriginFeed;
}

// 2 Always -> unmuted, 1 Remember from Full
// Screen -> copy the card's mute state, 0 Default (and anything else) -> muted.
BOOL ApolloPiPHeaderMutedAfterCardClose(NSInteger unmuteCommentsMode, BOOL cardMuted) {
    switch (unmuteCommentsMode) {
        case 2: return NO;
        case 1: return cardMuted;
        case 0:
        default: return YES;
    }
}

// "Return Video to Post": a comments-header video only counts if it is the card's
// own home node (tapping into comments moves the video into the header
// with either setting); otherwise a still-visible pinned home always holds, and
// an unpinned card holds only when not returning to the post.
BOOL ApolloPiPShouldHoldOverVisibleHome(BOOL returnToPost, BOOL pinnedHomeStillOnScreen, BOOL inCommentsHeader, BOOL isCardsOwnHomeNode) {
    return (!inCommentsHeader || isCardsOwnHomeNode) && (pinnedHomeStillOnScreen || !returnToPost);
}

// Fullscreen -> card hand-off: the latest play/pause decision made since a
// deferred repair was scheduled wins; with none, the repair restores the
// playback the fullscreen viewer had.
BOOL ApolloPiPHandoffShouldPlay(BOOL wasPlaying, BOOL playDecidedSince, BOOL latestPlayDecisionIsPlay) {
    return playDecidedSince ? latestPlayDecisionIsPlay : wasPlaying;
}

// Same for the card's sound: the latest sound decision since scheduling (the
// user's speaker tap or play-to-reclaim, the session-back mute, another video
// taking the sound) wins; with none, the fullscreen viewer's sound is restored.
BOOL ApolloPiPHandoffShouldBeAudible(BOOL wasAudible, BOOL soundDecidedSince, BOOL latestSoundDecisionIsAudible) {
    return soundDecidedSince ? latestSoundDecisionIsAudible : wasAudible;
}

// YouTube PiP ownership: see the header. A nil reportKey never becomes owner.
NSString *_Nullable ApolloPiPYouTubeOwnerAfterModeReport(NSString *_Nullable owner, NSString *_Nullable reportKey, NSString *mode) {
    if ([mode isEqualToString:@"picture-in-picture"]) return reportKey ?: owner;
    if (!ApolloPiPYouTubeReportIsFromOwner(owner, reportKey)) return owner;
    if (owner && [mode isEqualToString:@"fullscreen"]) return owner;
    return nil;
}

BOOL ApolloPiPYouTubeHoldsSound(BOOL playing, BOOL audible, BOOL inPiP, BOOL restoredToFullscreen) {
    return playing && audible && (inPiP || restoredToFullscreen);
}

BOOL ApolloPiPYouTubeReportIsFromOwner(NSString *_Nullable owner, NSString *_Nullable reportKey) {
    return !owner || [owner isEqualToString:reportKey];
}

BOOL ApolloPiPYouTubeMovesToCard(BOOL cardEnabled, BOOL inComments, BOOL muted, BOOL unmutedOnly) {
    return cardEnabled && inComments && !(muted && unmutedOnly);
}

BOOL ApolloPiPYouTubeGoesOnWhenLeaving(BOOL systemPiPEnabled, BOOL playing, BOOL muted, BOOL inFeed, BOOL unmutedOnly) {
    return systemPiPEnabled && playing && !(muted && (inFeed || unmutedOnly));
}

BOOL ApolloPiPIsLeavingApp(NSUInteger deactivationReasons, BOOL hasHomeButton) {
    const NSUInteger edgeSwipe = 1, systemAnimation = 32;
    return (deactivationReasons & edgeSwipe) != 0 || (hasHomeButton && deactivationReasons == systemAnimation);
}

// Stored 0/1 map to their case, anything else (including negatives) falls back to the default, Close PiP.
BOOL ApolloPiPFeedAppearanceIsGoingBack(NSNumber *coveredByPush, BOOL duoResizing, BOOL pageBeside) {
    if (duoResizing || pageBeside) return NO;
    return coveredByPush ? coveredByPush.boolValue : YES;
}

ApolloPiPSoundConflict ApolloPiPSoundConflictFromStored(NSInteger stored) {
    return (stored == 0 || stored == 1) ? (ApolloPiPSoundConflict)stored : ApolloPiPSoundConflictClosePiP;
}

// Same shape, default is Never.
ApolloPiPUnmuteOnOpen ApolloPiPUnmuteOnOpenFromStored(NSInteger stored) {
    return (stored == 0 || stored == 1) ? (ApolloPiPUnmuteOnOpen)stored : ApolloPiPUnmuteOnOpenNever;
}
