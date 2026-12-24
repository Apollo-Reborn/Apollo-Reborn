#!/bin/sh

set -eu

# Build the UI text matching as a macOS Foundation executable, run it, and check
# every shipped catalog against the English list.
test_repo_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
test_build_dir=$(mktemp -d "${TMPDIR:-/tmp}/apollo-app-language-tests.XXXXXX")
test_binary="$test_build_dir/app_language_tests"
trap 'rm -rf -- "$test_build_dir"' EXIT HUP INT TERM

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

# The language choice and the on-demand download, with every request to Google
# answered in the test (ApolloCommon.h brings in UIKit, hence Mac Catalyst). A
# HOME of its own keeps its preferences and files out of the Mac's.
download_binary="$test_build_dir/app_language_download_tests"
test_sdk=$(xcrun --sdk macosx --show-sdk-path)
xcrun --sdk macosx clang -target arm64-apple-ios17.0-macabi -fobjc-arc -fblocks -Wall -Wextra \
    -iframework "$test_sdk/System/iOSSupport/System/Library/Frameworks" -framework UIKit \
    -DNSSearchPathForDirectoriesInDomains=TestSearchPath \
    -include "$test_repo_root/tests/app_language_test_paths.h" \
    -I "$test_repo_root/src" \
    "$test_repo_root/src/localization/ApolloUICatalog.m" \
    "$test_repo_root/src/localization/ApolloAppLanguage.m" \
    "$test_repo_root/src/localization/ApolloAppLanguageDownload.m" \
    "$test_repo_root/tests/app_language_download_tests.m" \
    -o "$download_binary"
export APOLLO_TEST_RESOURCES="$test_repo_root/Resources" APOLLO_TEST_SUPPORT="$test_build_dir/support" CFFIXED_USER_HOME="$test_build_dir"
"$download_binary"

# phone's languages, then the one Apollo starts in
while read -r phone wanted; do
    got=$("$download_binary" resolve -AppleLanguages "($phone)")
    if [ "$got" != "$wanted" ]; then
        echo "a phone in $phone starts in $got, not $wanted" >&2
        exit 1
    fi
done <<'CASES'
en-CA en
de-CH de
es-MX es
zh-TW zh-Hant
zh-Hans-CN zh-Hans
pt-PT pt-BR
uk-UA en
uk-UA,ru-UA ru
sv-SE,de-DE de
ar-SA en
CASES

# phone's language, the one picked in Apollo, then what iOS gives the app and what
# posts are translated into: picking a language must not change the last one
while read -r phone picked wanted; do
    [ "$picked" = - ] && picked=
    got=$("$download_binary" device -AppleLanguages "($phone)" -ApolloAppLanguage "$picked")
    if [ "$got" != "$wanted" ]; then
        echo "a phone in $phone with '$picked' picked gives '$got', not '$wanted'" >&2
        exit 1
    fi
done <<'CASES'
de-DE en en de-DE
en-US zh-Hans zh-Hans en-US
de-DE - de-DE de-DE
CASES

# Google Search asks for the page's own text in the app's language. Everything else
# that follows the iPhone has to leave out the language picked for the app.
readers=$(cd "$test_repo_root" && grep -rnE 'Locale(\.| )preferredLanguages' src |
    grep -vE '^src/(localization/ApolloAppLanguage\.[hm]|ApolloGoogleSearch(ViewController)?\.m):' || true)
if [ -n "$readers" ]; then
    echo "use ApolloAppLanguageDeviceLanguages() here, or the language picked for the app counts as the iPhone's:" >&2
    echo "$readers" >&2
    exit 1
fi
echo "language choice tests passed"
