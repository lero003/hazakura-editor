#!/usr/bin/env bash
set -euo pipefail
set +x
umask 022
source "$(dirname -- "${BASH_SOURCE[0]}")/direct-release-common.sh"

channel="${HAZAKURA_DIRECT_CHANNEL:-stable}"
if [[ $# -ge 2 && "$1" == --channel ]]; then
    channel="$2"
    shift 2
fi
[[ $# == 4 ]] || fail 'usage: build-direct-release.sh [--channel rc|stable] --adhoc-check|--developer-id VERSION BUILD OUTPUT_DIR'
mode="$1" version="$2" build="$3"
validate_version "$version" "$build"
validate_channel "$channel"
[[ "$(/usr/bin/uname -s)" == Darwin && "$(/usr/bin/uname -m)" == arm64 ]] || fail 'Apple Silicon macOS is required'
revision="$(git -C "$project" rev-parse --verify HEAD)"
sign_options=()
case "$mode" in
    --adhoc-check) identity=-; team='' ;;
    --developer-id)
        identity="${HAZAKURA_DIRECT_SIGNING_IDENTITY:-}"
        team="${HAZAKURA_DIRECT_TEAM_ID:-}"
        validate_identity "$identity" "$team"
        [[ -z "$(git -C "$project" status --porcelain)" ]] || fail 'Developer ID builds require a clean checkout'
        sign_options=(--options runtime --timestamp)
        ;;
    *) fail 'select --adhoc-check or --developer-id explicitly' ;;
esac

output="$(cd -- "$4" && pwd -P)" || fail 'OUTPUT_DIR must already exist'
[[ "$output" != / ]] || fail 'choose a dedicated output directory'
work="$(/usr/bin/mktemp -d "$output/.hazakura-direct-build.XXXXXXXX")"
result=''
complete=false
cleanup() {
    /bin/rm -rf -- "$work"
    if [[ -n "$result" && "$complete" == false ]]; then /bin/rm -rf -- "$result"; fi
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

swift_build=(/usr/bin/env -u HAZAKURA_NEXT_CORE_AI_RUNTIME_BUILD -u HAZAKURA_NEXT_CORE_AI_SERVICE_ASSEMBLY
    -u HAZAKURA_NEXT_CORE_AI_SANDBOX_PROBE -u MACOSX_DEPLOYMENT_TARGET
    HAZAKURA_NEXT_DIRECT_RELEASE_BUILD=1 /usr/bin/xcrun swift build --package-path "$project" --scratch-path "$work/swiftpm"
    --triple arm64-apple-macosx26.0 --configuration release --disable-automatic-resolution
    --product "$product" -Xlinker -dead_strip_dylibs)
"${swift_build[@]}" >&2
bin_dir="$("${swift_build[@]}" --show-bin-path)"

app="$work/$app_name"
contents="$app/Contents"
/bin/mkdir -p "$contents/MacOS" "$contents/Resources"
write_direct_info "$contents/Info.plist" "$version" "$build" "$team" "$revision" "$channel"
/usr/bin/install -m 755 "$bin_dir/$product" "$contents/MacOS/$product"
# SwiftPM release builds still contain a linker debug map with local object paths.
/usr/bin/xcrun strip -S "$contents/MacOS/$product"
/usr/bin/install -m 644 "$project/../LICENSE" "$project/Resources/THIRD_PARTY_NOTICES.md" \
    "$project/Resources/PrivacyInfo.xcprivacy" "$contents/Resources/"
/bin/bash "$project/scripts/install-editor-resources.sh" "$contents/Resources"
/bin/bash "$project/scripts/compile-app-icon.sh" "$contents/Resources" >&2
/usr/bin/codesign --force --sign "$identity" ${sign_options[@]+"${sign_options[@]}"} \
    --entitlements "$project/Resources/DirectRelease.entitlements" "$app" >&2

verify="$project/scripts/verify-direct-release.sh"
case "$mode" in
    --adhoc-check)
        /bin/bash "$verify" --channel "$channel" --adhoc-app "$app" "$version" "$build" "$revision" >&2
        dmg="$work/HazakuraEditor-Direct-Static-Check.dmg"
        create_direct_dmg "$app" "$work/image" "$dmg" 'Hazakura Editor Static Check'
        /bin/bash "$verify" --channel "$channel" --adhoc-dmg "$dmg" "$version" "$build" "$revision" >&2
        result="$(/usr/bin/mktemp -d "$output/Hazakura-Direct-Static-Check.XXXXXXXX")"
        /bin/mv "$dmg" "$result/"
        ;;
    --developer-id)
        /bin/bash "$verify" --channel "$channel" --signed-app "$app" "$version" "$build" "$revision" >&2
        [[ "$(git -C "$project" rev-parse --verify HEAD)" == "$revision" &&
           -z "$(git -C "$project" status --porcelain)" ]] || fail 'source changed during assembly'
        result="$(/usr/bin/mktemp -d "$output/Hazakura-Direct-Signed-App.XXXXXXXX")"
        ;;
esac
/bin/mv "$app" "$result/"
complete=true
printf '%s\n' "$result"
