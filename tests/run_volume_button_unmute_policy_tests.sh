#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
output="$(mktemp "${TMPDIR:-/tmp}/volume-button-unmute-policy.XXXXXX")"
trap 'rm -f "$output"' EXIT

clang -std=c11 -Wall -Wextra -Werror \
    -I"$repo_root/src" \
    "$repo_root/tests/volume_button_unmute_policy_tests.c" \
    -o "$output"
"$output"

# The shipping PiP helper must decide through the tested policy, passing the
# card's live rate and buffering state (not just its mute flag), and the volume
# handler must consult that helper before it looks for an inline video.
python3 - "$repo_root/src/ApolloPictureInPicture.xm" "$repo_root/src/ApolloVideoUnmute.xm" <<'PY'
from pathlib import Path
import sys

pip_source = Path(sys.argv[1]).read_text()
unmute_source = Path(sys.argv[2]).read_text()

start = pip_source.index("BOOL ApolloPiP_CardIsPlayingWithSound(void) {")
body = pip_source[start:pip_source.index("\n}\n", start)]
for needle in ("ApolloPiPCardHoldsVolumePress(", "player.rate",
               "AVPlayerTimeControlStatusWaitingToPlayAtSpecifiedRate",
               "player.muted", "cardIsGifContent", "controller.active"):
    if needle not in body:
        raise SystemExit(f"ApolloPiP_CardIsPlayingWithSound no longer passes {needle}")

start = unmute_source.index("static void UnmuteInlineVideoForVolumeButton(void) {")
handler = unmute_source[start:unmute_source.index("static void HandleSystemVolumeChange(", start)]
gate = handler.index("ApolloPiP_CardIsPlayingWithSound()")
walk = handler.index("for (UIWindow *window in ApolloAllWindows())")
if gate > walk:
    raise SystemExit("the PiP gate must run before the inline video search")

# Gallery View's viewer (and the Duo post column that embeds it) is asked for
# its video inside the same walk, so the PiP and other-app gates cover it too.
viewer_ask = handler.find("[viewer volumeButtonPlayerLayer]")
if viewer_ask < walk:
    raise SystemExit("the volume handler no longer asks Gallery View viewers for their video inside the walk")
if "[chosenGalleryViewer unmuteForVolumeButton]" not in handler:
    raise SystemExit("the volume handler no longer unmutes a Gallery View viewer through its own mute state")
print("volume button unmute source checks passed")
PY

# The viewer's volume unmute records the mute button's choice but must not go
# through apollo_syncPlayback, which would start a paused video.
python3 - "$repo_root/src/ApolloGalleryImageViewer.m" <<'PY'
from pathlib import Path
import sys

source = Path(sys.argv[1]).read_text()
start = source.index("- (void)unmuteForVolumeButton {")
body = source[start:source.index("\n}\n", start)]
code = "\n".join(line.split("//")[0] for line in body.splitlines())
for needle in ("apollo_setVideosMutedOverride:NO", "ApolloGalleryViewerSetVideosMuted(NO)",
               "ApolloGalleryViewerActivateAudioSession(NO)", "player.muted = NO"):
    if needle not in code:
        raise SystemExit(f"unmuteForVolumeButton no longer does {needle}")
if "apollo_syncPlayback" in code or "playIfPossible" in code or " play]" in code:
    raise SystemExit("unmuteForVolumeButton must leave a paused video paused")
print("gallery viewer volume unmute source checks passed")
PY
