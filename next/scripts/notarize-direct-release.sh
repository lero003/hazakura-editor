#!/usr/bin/env bash
set -euo pipefail
set +x
umask 077
source "$(dirname -- "${BASH_SOURCE[0]}")/direct-release-common.sh"

[[ $# == 6 ]] || fail 'usage: notarize-direct-release.sh rc|stable SIGNED_APP VERSION BUILD SOURCE_SHA OUTPUT_DIR'
channel="$1" app="$2" version="$3" build="$4" revision="$5"
validate_version "$version" "$build"
case "$channel" in
    rc) asset="HazakuraEditor-$version-rc-build$build-macos-arm64.dmg" ;;
    stable) asset="HazakuraEditor-$version-build$build-macos-arm64.dmg" ;;
    *) fail 'select rc or stable' ;;
esac
identity="${HAZAKURA_DIRECT_SIGNING_IDENTITY:-}"
profile="${HAZAKURA_DIRECT_NOTARY_PROFILE:-}"
validate_identity "$identity" "${HAZAKURA_DIRECT_TEAM_ID:-}"
[[ -n "$profile" ]] || fail 'set HAZAKURA_DIRECT_NOTARY_PROFILE to a configured Keychain profile'
verify="$project/scripts/verify-direct-release.sh"
/bin/bash "$verify" --channel "$channel" --signed-app "$app" "$version" "$build" "$revision"
output="$(cd -- "$6" && pwd -P)" || fail 'OUTPUT_DIR must already exist'
[[ "$output" != / ]] || fail 'choose a dedicated output directory'
work="$(/usr/bin/mktemp -d "$output/.hazakura-direct-notary.XXXXXXXX")"
records="$(/usr/bin/mktemp -d "$output/Hazakura-Direct-Notary-Records.XXXXXXXX")"
result=''
complete=false
cleanup() {
    /bin/rm -rf -- "$work"
    if [[ -n "$result" && "$complete" == false ]]; then /bin/rm -rf -- "$result"; fi
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
printf 'Private notarization records: %s\n' "$records" >&2

notarize() {
    local artifact="$1" label="$2" result_json="$records/$2-submission.json" submission
    local status=0
    /usr/bin/xcrun notarytool submit "$artifact" --keychain-profile "$profile" --wait \
        --output-format json > "$result_json" || status=$?
    submission="$(plist_value id string "$result_json")" || fail "no $label submission ID; inspect the private submission record"
    [[ "$submission" =~ ^[A-Fa-f0-9-]{36}$ ]] || fail "invalid $label submission ID"
    /usr/bin/xcrun notarytool log "$submission" --keychain-profile "$profile" "$records/$label-log.json"
    [[ "$status" == 0 ]] || fail "$label submission failed; see the private log"
    require_value status string "$result_json" Accepted
    require_value status string "$records/$label-log.json" Accepted
}

stapled="$work/$app_name"
/usr/bin/ditto "$app" "$stapled"
/bin/bash "$verify" --channel "$channel" --signed-app "$stapled" "$version" "$build" "$revision"
/usr/bin/ditto -c -k --keepParent "$stapled" "$work/application.zip"
notarize "$work/application.zip" app
/usr/bin/xcrun stapler staple "$stapled"
/usr/bin/xcrun stapler validate "$stapled"
/usr/bin/syspolicy_check distribution "$stapled"
dmg="$work/$asset"
create_direct_dmg "$stapled" "$work/image" "$dmg" 'Hazakura Editor (GitHub)'
/usr/bin/codesign --sign "$identity" --timestamp --identifier "$bundle_id.dmg" "$dmg"
notarize "$dmg" dmg
/usr/bin/xcrun stapler staple "$dmg"
/bin/bash "$verify" --channel "$channel" --notarized-dmg "$dmg" "$version" "$build" "$revision"
(
    cd -- "$work"
    /usr/bin/shasum -a 256 "$asset" > SHA256SUMS.txt
    /usr/bin/shasum -a 256 -c SHA256SUMS.txt
)
{
    printf 'Source commit: %s\nVersion/build: %s (%s)\nTeam: %s\n' "$revision" "$version" "$build" "$HAZAKURA_DIRECT_TEAM_ID"
    /usr/bin/xcrun vtool -show-build "$stapled/Contents/MacOS/$product"
    /bin/cat "$work/SHA256SUMS.txt"
} > "$records/release-verification.txt"
result="$(/usr/bin/mktemp -d "$output/Hazakura-Direct-Verified-DMG.XXXXXXXX")"
/bin/mv "$dmg" "$work/SHA256SUMS.txt" "$result/"
complete=true
printf 'Verified DMG and checksum: %s\n' "$result"
