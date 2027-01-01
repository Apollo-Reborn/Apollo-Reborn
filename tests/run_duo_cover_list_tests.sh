#!/bin/sh
# Which Settings and Inbox pages stay open when the Duo closes, on the real rule from ApolloDuoSplitView.xm.
set -eu
cover_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
cover_build=$(mktemp -d "${TMPDIR:-/tmp}/apollo-duo-cover.XXXXXX")
trap 'rm -rf -- "$cover_build"' EXIT HUP INT TERM
python3 - "$cover_root" "$cover_build" <<'PY'
from pathlib import Path
import sys
root, build = map(Path, sys.argv[1:])
source = (root / 'src/ApolloDuoSplitView.xm').read_text()
helpers = []
for signature in ['static void ApolloDuoSplitSetAutomaticDetail(',
                  'static BOOL ApolloDuoSplitDetailIsAutomatic(',
                  'static BOOL ApolloDuoSplitShowsListOnCover(',
                  'static void ApolloDuoSplitOpenDefault(']:
    start = source.index(signature)
    helpers.append(source[start:source.index('\n}', start) + 2])
close = source[source.index('\nstatic void ApolloDuoSplitClose(ApolloDuoSplitState *state, BOOL preserveDetail) {'):]
close = close[:close.index('\n}')]
if 'ApolloDuoSplitShowsListOnCover(state, detail)' not in close:
    sys.exit('FAIL: closing the split no longer asks ApolloDuoSplitShowsListOnCover')
fixture = (root / 'tests/duo_cover_list_tests.m').read_text()
(build / 'tests.m').write_text(fixture.replace('// INCLUDE_PRODUCTION_COVER_HELPERS', '\n'.join(helpers)))
PY
xcrun --sdk macosx clang -fobjc-arc -fblocks -Wall -Wextra -Werror \
    -fsanitize=address,undefined -framework Foundation \
    "$cover_build/tests.m" -o "$cover_build/tests"
"$cover_build/tests"
