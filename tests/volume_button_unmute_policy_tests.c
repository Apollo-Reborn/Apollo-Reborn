#include <assert.h>
#include <math.h>
#include <stdio.h>

#include "ApolloVolumeButtonUnmutePolicy.h"

// ApolloPiPCardHoldsVolumePress(cardActive, hasPlayer, playerMuted, gifContent,
//                               rate, waitingToPlay)
int main(void) {
    // Playing with sound: the press is the card's.
    assert(ApolloPiPCardHoldsVolumePress(true, true, false, false, 1.0f, false));
    assert(ApolloPiPCardHoldsVolumePress(true, true, false, false, 1.5f, false));
    // Buffering toward playback resumes with sound: still the card's.
    assert(ApolloPiPCardHoldsVolumePress(true, true, false, false, 0.0f, true));

    // Paused with its play/pause button (still unmuted): the press goes inline.
    assert(!ApolloPiPCardHoldsVolumePress(true, true, false, false, 0.0f, false));
    // Finished with Loop Videos off: parked at the end, paused, still unmuted.
    assert(!ApolloPiPCardHoldsVolumePress(true, true, false, false, 0.0f, false));
    // A rate AVPlayer never reports, defensively not "playing".
    assert(!ApolloPiPCardHoldsVolumePress(true, true, false, false, NAN, false));

    // No sound to hold the press for.
    assert(!ApolloPiPCardHoldsVolumePress(true, true, true, false, 1.0f, false));
    assert(!ApolloPiPCardHoldsVolumePress(true, true, false, true, 1.0f, false));
    // No card, or a card without a player.
    assert(!ApolloPiPCardHoldsVolumePress(false, true, false, false, 1.0f, false));
    assert(!ApolloPiPCardHoldsVolumePress(true, false, false, false, 1.0f, false));

    puts("volume_button_unmute_policy_tests passed");
    return 0;
}
