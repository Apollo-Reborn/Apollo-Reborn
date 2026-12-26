#!/bin/sh
set -eu

band_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
band_source=${APOLLO_SEARCH_SOURCE:-"$band_root/src/ApolloSearchNativeBar.xm"}
band_build=$(mktemp -d "${TMPDIR:-/tmp}/apollo-native-search-landscape-band.XXXXXX")
trap 'rm -rf -- "$band_build"' EXIT HUP INT TERM

# Compile the production code that turns Apollo's top inset writes into room
# under the native search bar, and check the bare 45pt band Apollo sends while
# a search is on in a page wider than it is tall. Point APOLLO_SEARCH_SOURCE at
# an older copy of the file to see which checks it fails.
python3 - "$band_root" "$band_source" "$band_build" <<'PY'
from pathlib import Path
import re
import sys

root, source_path, build = map(Path, sys.argv[1:])
source = source_path.read_text()

def cut(start, end):
    first = source.index(start)
    return source[first:source.index(end, first) + len(end)]

reader = cut('static BOOL ApolloNSBReadBoolIvar(id object, const char *name, BOOL *outValue) {', '\n}\n')
slack = re.search(r'^static const CGFloat kNSBBandSlack = [^;]+;\n', source, re.M).group(0)
convert = cut('static void NSBRelativizeInset(UIScrollView *sv, UIEdgeInsets *inset) {', '\n}\n')
band = 'static const CGFloat kNSBBareSearchBand'
if band in source:
    convert = reader + cut(band, '\n}\n') + convert

fixture = (root / 'tests/native_search_landscape_band_tests.m').read_text()
marker = '// PRODUCTION_CONVERSION'
assert fixture.count(marker) == 1
fixture = fixture.replace(marker, slack + convert)
(build / 'native_search_landscape_band_tests.m').write_text(fixture)
PY

xcrun --sdk macosx clang -fobjc-arc -fblocks -Wall -Wextra -Werror \
    -fsanitize=address,undefined -framework Foundation \
    "$band_build/native_search_landscape_band_tests.m" \
    -o "$band_build/native_search_landscape_band_tests"
"$band_build/native_search_landscape_band_tests"
