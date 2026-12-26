#!/bin/sh
set -eu

query_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
query_source=${APOLLO_SEARCH_SOURCE:-"$query_root/src/ApolloSearchNativeBar.xm"}
query_build=$(mktemp -d "${TMPDIR:-/tmp}/apollo-native-search-live-query.XXXXXX")
trap 'rm -rf -- "$query_build"' EXIT HUP INT TERM

# Compile the production code that decides what happens to a feed's search bar
# while the feed still holds a query (#1984): the hold a returning feed takes,
# the scroll-away policy, the clear button on a restored query, and the cancel
# button of a search UI that closed while the feed moved. Point
# APOLLO_SEARCH_SOURCE at an older copy of the file to see which checks it fails.
python3 - "$query_root" "$query_source" "$query_build" <<'PY'
from pathlib import Path
import sys

root, source_path, build = map(Path, sys.argv[1:])
source = source_path.read_text()

def cut(start, end, begin=0):
    first = source.index(start, begin)
    return source[first:source.index(end, first) + len(end)]

policy = cut('static void NSBApplyScrollAwayPolicy(UIViewController *vc, UIScrollView *table) {', '\n}\n')
predicate = 'static BOOL NSBFeedHoldsQuery(UIViewController *vc) {'
if predicate in source:
    policy = cut(predicate, '\n}\n') + policy
clear = cut('- (void)searchBar:(UISearchBar *)searchBar textDidChange:(NSString *)searchText {', '\n}\n')
dismissed = ''
dismiss = '- (void)didDismissSearchController:(UISearchController *)searchController {'
if dismiss in source:
    resting = next(line for line in source.splitlines() if line.startswith('static const NSInteger kNSBSearchLayoutStateResting'))
    policy = resting + '\n' + policy
    dismissed = cut(dismiss, '\n}\n')
returning = cut('    UISearchController *reappearSC = navItem.searchController;', '\n    }\n')

fixture = (root / 'tests/native_search_live_query_tests.m').read_text()
for marker, code in (('// PRODUCTION_POLICY', policy), ('// PRODUCTION_CLEAR', clear),
                     ('// PRODUCTION_DISMISSED', dismissed),
                     ('// PRODUCTION_RETURN', returning)):
    assert fixture.count(marker) == 1, marker
    fixture = fixture.replace(marker, code)
(build / 'native_search_live_query_tests.m').write_text(fixture)
PY

xcrun --sdk macosx clang -fobjc-arc -fblocks -Wall -Wextra -Werror \
    -fsanitize=address,undefined -framework Foundation \
    "$query_build/native_search_live_query_tests.m" \
    -o "$query_build/native_search_live_query_tests"
"$query_build/native_search_live_query_tests"
