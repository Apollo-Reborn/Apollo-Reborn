#!/bin/sh

set -eu

# Build the UI text matching as a macOS Foundation executable, run it, and check
# every shipped catalog against the English list.
test_repo_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
test_build_dir=$(mktemp -d "${TMPDIR:-/tmp}/apollo-app-language-tests.XXXXXX")
test_binary="$test_build_dir/app_language_tests"
trap 'rm -f -- "$test_binary"; rmdir -- "$test_build_dir"' EXIT HUP INT TERM

xcrun --sdk macosx clang -fobjc-arc -fblocks -O1 -Wall -Wextra -Werror \
    -framework Foundation \
    -I "$test_repo_root/src" \
    "$test_repo_root/src/localization/ApolloUICatalog.m" \
    "$test_repo_root/tests/app_language_tests.m" \
    -o "$test_binary"

"$test_binary" "$test_repo_root/Resources"

# The picker's list of included languages has to match the files.
listed=$(sed -n '/^NSArray<NSString \*> \*ApolloAppLanguagesIncluded/,/^}/p' "$test_repo_root/src/localization/ApolloAppLanguage.m" |
    grep -oE '@"[A-Za-z-]+"' | tr -d '@"' | sort)
present=$(ls "$test_repo_root"/Resources/AppLanguage-*.json | sed 's/.*AppLanguage-//; s/\.json$//' | grep -vx en | sort)
if [ "$listed" != "$present" ]; then
    echo "ApolloAppLanguagesIncluded() lists: $(echo $listed)" >&2
    echo "Resources has: $(echo $present)" >&2
    exit 1
fi
