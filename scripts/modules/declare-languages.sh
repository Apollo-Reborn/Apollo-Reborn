#!/bin/bash
# declare_languages_in_app <app_bundle>
#
# Lists the languages Apollo Reborn includes (Resources/AppLanguage-*.json) in
# CFBundleLocalizations. Apollo itself only declares English, so without this
# iOS doesn't offer Settings > Apollo > Language. The text itself is translated
# by the tweak (src/localization/ApolloAppLanguage.h).

_declare_languages_module_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/modules/_plist-helpers.sh
source "${_declare_languages_module_dir}/_plist-helpers.sh"

declare_languages_in_app() {
    local app_bundle="$1"
    local plist="$app_bundle/Info.plist"
    local resources="${_declare_languages_module_dir}/../../Resources"
    local languages=(en) file code

    if [[ ! -f "$plist" ]]; then
        echo "Note: language list skipped (Info.plist not found: $plist)"
        return 0
    fi

    for file in "$resources"/AppLanguage-*.json; do
        [[ -f "$file" ]] || continue
        code="$(basename "$file" .json)"
        code="${code#AppLanguage-}"
        [[ "$code" == "en" ]] || languages+=("$code")
    done

    plist_replace_string_array "$plist" "CFBundleLocalizations" "${languages[@]}"
    rm -rf "$app_bundle/_CodeSignature"
    echo "Declared ${#languages[@]} app languages: ${languages[*]}"
}
