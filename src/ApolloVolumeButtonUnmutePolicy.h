#ifndef APOLLO_VOLUME_BUTTON_UNMUTE_POLICY_H
#define APOLLO_VOLUME_BUTTON_UNMUTE_POLICY_H

#include <math.h>
#include <stdbool.h>

// Pure policy for the volume-button unmute (ApolloVideoUnmute.xm), shared with
// ApolloPictureInPicture.xm and its host-side tests
// (tests/run_volume_button_unmute_policy_tests.sh).

// YES when the PiP card keeps a volume press for itself: it is up, holds a
// player, and is playing a video with sound. The card's play/pause button
// pauses without muting, and with Loop Videos off a finished card parks at its
// end paused, so `muted` alone would keep claiming presses for a card that is
// silent. "Playing" matches the card's own play/pause test (rate != 0), plus a
// card still buffering toward playback (waitingToPlay), which resumes with
// sound. A GIF card never has sound.
static inline bool ApolloPiPCardHoldsVolumePress(bool cardActive,
                                                 bool hasPlayer,
                                                 bool playerMuted,
                                                 bool gifContent,
                                                 float rate,
                                                 bool waitingToPlay) {
    if (!cardActive || !hasPlayer || playerMuted || gifContent) return false;
    bool playing = (isfinite(rate) && rate != 0.0f) || waitingToPlay;
    return playing;
}

#endif
