#!/bin/bash
set -euo pipefail

OUT_DIR=""

usage() {
    echo "Usage: $0 <dist/out>"
    echo ""
    echo "Checks that <dist/out> holds exactly the two shipped IPAs:"
    echo "  <name>.ipa (Apollo Reborn) and <name>-NOEXTENSIONS.ipa (No Extensions)"
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        -h|--help)
            usage
            exit 0
            ;;
        -*)
            echo "Error: unknown option: $1" >&2
            usage
            exit 1
            ;;
        *)
            if [[ -n "$OUT_DIR" ]]; then
                echo "Error: unexpected argument: $1" >&2
                usage
                exit 1
            fi
            OUT_DIR="$1"
            shift
            ;;
    esac
done
OUT_DIR="${OUT_DIR:-dist/out}"

if [[ ! -d "$OUT_DIR" ]]; then
    echo "Error: output directory not found: $OUT_DIR" >&2
    exit 1
fi

for tool in unzip grep plutil otool; do
    if ! command -v "$tool" >/dev/null 2>&1; then
        echo "Error: required tool '$tool' is not installed." >&2
        exit 1
    fi
done

# Releases upload every IPA in the directory, so anything besides the two
# shipped IPAs is an error.
find_main_ipa() {
    local all main

    all="$(find "$OUT_DIR" -maxdepth 1 -name '*.ipa' -type f | sort)"
    main="$(printf '%s\n' "$all" | grep -vE -- '-NOEXTENSIONS\.ipa$' || true)"

    if [[ "$(printf '%s\n' "$all" | sed '/^$/d' | wc -l | tr -d ' ')" != "2" ||
          "$(printf '%s\n' "$main" | sed '/^$/d' | wc -l | tr -d ' ')" != "1" ]]; then
        echo "Error: expected exactly one IPA and its -NOEXTENSIONS IPA, found:" >&2
        printf '%s\n' "$all" >&2
        exit 1
    fi

    printf '%s\n' "$main"
}

require_file() {
    local path="$1"
    local name="$2"

    if [[ ! -f "$path" ]]; then
        echo "Error: missing $name IPA: $path" >&2
        exit 1
    fi
}

contains_path() {
    local ipa="$1"
    local pattern="$2"

    # Not `grep -q`: it exits at the first match, unzip then dies of SIGPIPE on
    # a listing larger than the pipe buffer, and `pipefail` turns a hit into a
    # failure. Let grep drain the whole listing instead.
    unzip -Z1 "$ipa" | grep -E "$pattern" >/dev/null
}

require_widget_variant() {
    local ipa="$1"
    local name="$2"
    local work app_dir appex plist bundle_id executable ext_point

    if ! contains_path "$ipa" '^Payload/[^/]+\.app/PlugIns/ApolloRebornWidgets\.appex/'; then
        echo "Error: $name is missing ApolloRebornWidgets.appex" >&2
        exit 1
    fi

    if contains_path "$ipa" '^Payload/[^/]+\.app/PlugIns/AthenaWidgetExtension\.appex/'; then
        echo "Error: $name still contains stock AthenaWidgetExtension.appex" >&2
        exit 1
    fi

    work="$(mktemp -d)"
    unzip -q "$ipa" -d "$work"
    app_dir="$(find "$work/Payload" -maxdepth 1 -name '*.app' -type d -print -quit)"
    appex="$app_dir/PlugIns/ApolloRebornWidgets.appex"
    plist="$appex/Info.plist"
    executable="$appex/ApolloRebornWidgets"

    if [[ ! -f "$plist" || ! -f "$executable" ]]; then
        echo "Error: $name has an incomplete ApolloRebornWidgets.appex" >&2
        rm -rf "$work"
        exit 1
    fi

    bundle_id="$(plutil -extract CFBundleIdentifier raw -o - "$plist" 2>/dev/null || true)"
    ext_point="$(plutil -extract NSExtension.NSExtensionPointIdentifier raw -o - "$plist" 2>/dev/null || true)"
    if [[ "$bundle_id" != "com.christianselig.Apollo.RebornWidgets" ]]; then
        echo "Error: $name widget bundle id is '$bundle_id'" >&2
        rm -rf "$work"
        exit 1
    fi
    if [[ "$ext_point" != "com.apple.widgetkit-extension" ]]; then
        echo "Error: $name widget extension point is '$ext_point'" >&2
        rm -rf "$work"
        exit 1
    fi

    rm -rf "$work"
}

require_safari_extensions() {
    local ipa="$1"
    local name="$2"
    local work app_dir app_id manual legacy manual_id legacy_id manual_name legacy_name
    local legacy_utils legacy_script

    if ! contains_path "$ipa" '^Payload/[^/]+\.app/PlugIns/Apollofari\.appex/'; then
        echo "Error: $name is missing Apollofari.appex" >&2
        exit 1
    fi
    if ! contains_path "$ipa" '^Payload/[^/]+\.app/PlugIns/ApollofariLegacy\.appex/'; then
        echo "Error: $name is missing ApollofariLegacy.appex" >&2
        exit 1
    fi

    work="$(mktemp -d)"
    unzip -q "$ipa" -d "$work"
    app_dir="$(find "$work/Payload" -maxdepth 1 -name '*.app' -type d -print -quit)"
    manual="$app_dir/PlugIns/Apollofari.appex"
    legacy="$app_dir/PlugIns/ApollofariLegacy.appex"
    legacy_utils="$legacy/link-utils.js"
    legacy_script="$legacy/content.js"

    app_id="$(plutil -extract CFBundleIdentifier raw -o - "$app_dir/Info.plist" 2>/dev/null || true)"
    manual_id="$(plutil -extract CFBundleIdentifier raw -o - "$manual/Info.plist" 2>/dev/null || true)"
    legacy_id="$(plutil -extract CFBundleIdentifier raw -o - "$legacy/Info.plist" 2>/dev/null || true)"
    manual_name="$(plutil -extract CFBundleDisplayName raw -o - "$manual/Info.plist" 2>/dev/null || true)"
    legacy_name="$(plutil -extract CFBundleDisplayName raw -o - "$legacy/Info.plist" 2>/dev/null || true)"

    if [[ "$manual_id" != "${app_id}.Apollofari" ||
          "$legacy_id" != "${app_id}.ApollofariLegacy" ]]; then
        echo "Error: $name has invalid Safari extension bundle identifiers:" >&2
        echo "  app:    $app_id" >&2
        echo "  manual: $manual_id" >&2
        echo "  legacy: $legacy_id" >&2
        rm -rf "$work"
        exit 1
    fi
    if [[ "$manual_name" != "Open in Apollo (Manual Fallback)" ||
          "$legacy_name" != "Open in Apollo (Legacy)" ]]; then
        echo "Error: $name has invalid Safari extension display names:" >&2
        echo "  manual: $manual_name" >&2
        echo "  legacy: $legacy_name" >&2
        rm -rf "$work"
        exit 1
    fi
    if [[ ! -f "$legacy_utils" || ! -f "$legacy_script" ]] ||
       ! grep -F 'function toApolloURL' "$legacy_utils" >/dev/null ||
       ! grep -F 'links.toApolloURL(href)' "$legacy_script" >/dev/null ||
       grep -F 'links.toOpenerURL(href)' "$legacy_script" >/dev/null; then
        echo "Error: $name Legacy Safari extension does not use the direct Apollo URL scheme" >&2
        rm -rf "$work"
        exit 1
    fi

    rm -rf "$work"
}

require_no_extensions_variant() {
    local ipa="$1"
    local name="$2"

    if contains_path "$ipa" '^Payload/[^/]+\.app/PlugIns/[^/]+\.appex/'; then
        echo "Error: $name contains app extensions despite being a no-extensions variant" >&2
        unzip -Z1 "$ipa" | grep -E '^Payload/[^/]+\.app/PlugIns/[^/]+\.appex/' >&2
        exit 1
    fi
}

# The plain file names carried unpatched IPAs up to 4.2.0, so check the patch.
require_liquid_glass_binary() {
    local ipa="$1"
    local name="$2"
    local work app_dir executable sdk

    work="$(mktemp -d)"
    unzip -q "$ipa" 'Payload/*.app/Info.plist' -d "$work"
    app_dir="$(find "$work/Payload" -maxdepth 1 -name '*.app' -type d -print -quit)"
    executable="$(plutil -extract CFBundleExecutable raw -o - "$app_dir/Info.plist" 2>/dev/null || true)"
    unzip -q "$ipa" "Payload/$(basename "$app_dir")/${executable}" -d "$work"
    # awk reads to the end: exiting early can kill otool with SIGPIPE under pipefail.
    sdk="$(otool -l "$app_dir/$executable" | awk '/LC_BUILD_VERSION/ {found=1} found && $1 == "sdk" && sdk == "" {sdk=$2} END {print sdk}')"
    rm -rf "$work"

    if [[ -z "$sdk" || "${sdk%%.*}" -lt 26 ]]; then
        echo "Error: $name is missing the Liquid Glass patch (linked SDK ${sdk:-unknown})" >&2
        exit 1
    fi
}

# The in-app update prompt picks its download from this stamp.
require_build_variant() {
    local ipa="$1"
    local name="$2"
    local expected="$3"
    local plist value

    plist="$(mktemp)"
    unzip -p "$ipa" 'Payload/*.app/Info.plist' > "$plist" 2>/dev/null
    value="$(plutil -extract ARBuildVariant raw -o - "$plist" 2>/dev/null || true)"
    rm -f "$plist"

    if [[ "$value" != "$expected" ]]; then
        echo "Error: $name is stamped ARBuildVariant '${value:-missing}', expected '$expected'" >&2
        exit 1
    fi
}

require_promotion_enabled() {
    local ipa="$1"
    local name="$2"
    local plist value value_type

    plist="$(mktemp)"
    unzip -p "$ipa" 'Payload/*.app/Info.plist' > "$plist" 2>/dev/null
    value_type="$(plutil -type CADisableMinimumFrameDurationOnPhone "$plist" 2>/dev/null || true)"
    value="$(plutil -extract CADisableMinimumFrameDurationOnPhone raw -o - "$plist" 2>/dev/null || true)"
    rm -f "$plist"

    if [[ "$value_type" != "bool" || ( "$value" != "true" && "$value" != "1" ) ]]; then
        echo "Error: $name does not enable CADisableMinimumFrameDurationOnPhone as a Boolean (type: ${value_type:-missing}, value: ${value:-missing})" >&2
        exit 1
    fi
}

require_languages_declared() {
    local ipa="$1"
    local name="$2"
    local plist declared included

    plist="$(mktemp)"
    unzip -p "$ipa" 'Payload/*.app/Info.plist' > "$plist" 2>/dev/null
    declared="$(plutil -extract CFBundleLocalizations raw -o - "$plist" 2>/dev/null || echo 0)"
    rm -f "$plist"
    included="$(ls "$(dirname "${BASH_SOURCE[0]}")/../Resources"/AppLanguage-*.json | wc -l | tr -d ' ')"

    if [[ "$declared" != "$included" ]]; then
        echo "Error: $name declares $declared app languages, but $included are included" >&2
        exit 1
    fi
}

MAIN_IPA="$(find_main_ipa)"
NOEXT_IPA="${MAIN_IPA%.ipa}-NOEXTENSIONS.ipa"

require_file "$NOEXT_IPA" "Apollo Reborn No Extensions"

require_widget_variant "$MAIN_IPA" "Apollo Reborn"
require_safari_extensions "$MAIN_IPA" "Apollo Reborn"
require_no_extensions_variant "$NOEXT_IPA" "Apollo Reborn No Extensions"

require_liquid_glass_binary "$MAIN_IPA" "Apollo Reborn"
require_liquid_glass_binary "$NOEXT_IPA" "Apollo Reborn No Extensions"

# The stamps keep their Liquid Glass names, which installed builds and the
# release manifest already use.
require_build_variant "$MAIN_IPA" "Apollo Reborn" "glass"
require_build_variant "$NOEXT_IPA" "Apollo Reborn No Extensions" "glass-noext"

require_promotion_enabled "$MAIN_IPA" "Apollo Reborn"
require_promotion_enabled "$NOEXT_IPA" "Apollo Reborn No Extensions"

require_languages_declared "$MAIN_IPA" "Apollo Reborn"
require_languages_declared "$NOEXT_IPA" "Apollo Reborn No Extensions"

echo "IPA variant validation passed:"
for ipa in "$MAIN_IPA" "$NOEXT_IPA"; do
    printf '  %s\n' "$(basename "$ipa")"
done
