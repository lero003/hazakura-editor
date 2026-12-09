#!/usr/bin/env bash
set -euo pipefail
umask 077
source "$(dirname -- "${BASH_SOURCE[0]}")/direct-release-common.sh"

channel="${HAZAKURA_DIRECT_CHANNEL:-stable}"
if [[ $# -ge 2 && "$1" == --channel ]]; then
    channel="$2"
    shift 2
fi
[[ $# == 5 ]] || fail 'usage: verify-direct-release.sh [--channel rc|stable] MODE APP_OR_DMG VERSION BUILD SOURCE_SHA'
mode="$1" artifact="$2" version="$3" build="$4" revision="$5"
validate_version "$version" "$build"
validate_channel "$channel"
[[ "$revision" =~ ^[0-9a-f]{40}$ ]] || fail 'expected the full source commit SHA'
team=''
case "$mode" in
    --adhoc-app|--adhoc-dmg) ;;
    --signed-app|--notarized-dmg)
        team="${HAZAKURA_DIRECT_TEAM_ID:-}"
        validate_team "$team"
        ;;
    *) fail 'select --adhoc-app, --adhoc-dmg, --signed-app, or --notarized-dmg' ;;
esac

work="$(/usr/bin/mktemp -d "${TMPDIR:-/tmp}/hazakura-direct-verify.XXXXXXXX")"
mount_dir="$work/mount"
mounted=false
cleanup() {
    if [[ "$mounted" == true ]]; then
        /usr/bin/hdiutil detach "$mount_dir" >/dev/null || {
            printf 'Could not detach the read-only verification image: %s\n' "$mount_dir" >&2
            return
        }
    fi
    /bin/rm -rf -- "$work"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

check_developer_signature() {
    local code="$1" identifier="$2" requirement details
    requirement="$(developer_id_requirement "$team") and identifier \"$identifier\""
    /usr/bin/codesign --verify --deep --strict -R "=$requirement" "$code"
    details="$(/usr/bin/codesign -d --verbose=4 "$code" 2>&1)"
    /usr/bin/grep -Fxq "TeamIdentifier=$team" <<< "$details" || fail 'unexpected signature team'
    /usr/bin/grep -Eq '^Timestamp=.+$' <<< "$details" || fail 'secure timestamp required'
    [[ "${2}" != "$bundle_id" ]] ||
        /usr/bin/grep -Eq '^CodeDirectory .*flags=.*\([^)]*runtime[^)]*\)' <<< "$details" || fail 'Hardened Runtime required'
}

verify_app() {
    local app="$1" contents="$1/Contents" binary="$1/Contents/MacOS/$product"
    [[ -d "$app" && ! -L "$app" && "${app##*/}" == "$app_name" ]] || fail 'unexpected app name'
    # Enumerate every entry, then compare with the complete permitted tree.
    # Both extra helpers and unexpected resources (even dotfiles) fail.
    (
        cd -- "$app"
        [[ -z "$(/usr/bin/find . ! -type f ! -type d -print)" ]] || fail 'unexpected symlink or special file inside app'
        /usr/bin/find . -print | LC_ALL=C /usr/bin/sort > "$work/files"
    )
    {
        /bin/cat <<'FILES'
.
./Contents
./Contents/Info.plist
./Contents/MacOS
./Contents/MacOS/HazakuraNext
./Contents/Resources
./Contents/Resources/Assets.car
./Contents/Resources/HazakuraEditor.icns
./Contents/Resources/LICENSE
./Contents/Resources/OKF.js
./Contents/Resources/PrivacyInfo.xcprivacy
./Contents/Resources/THIRD_PARTY_NOTICES.md
./Contents/Resources/en.lproj
./Contents/Resources/en.lproj/InfoPlist.strings
./Contents/Resources/en.lproj/Localizable.strings
./Contents/Resources/ja.lproj
./Contents/Resources/ja.lproj/InfoPlist.strings
./Contents/Resources/ja.lproj/Kana.strings
./Contents/_CodeSignature
./Contents/_CodeSignature/CodeResources
FILES
        if [[ "$mode" == --notarized-dmg ]]; then
            # stapler writes a separate ticket from the signature's CodeResources.
            printf '%s\n' './Contents/CodeResources'
        fi
    } | LC_ALL=C /usr/bin/sort > "$work/expected-files"
    /usr/bin/cmp -s "$work/files" "$work/expected-files" || fail 'unexpected or missing app payload'
    [[ -x "$binary" ]] || fail 'main executable is not executable'
    if [[ "$mode" == --notarized-dmg ]]; then
        [[ -f "$contents/CodeResources" && -s "$contents/CodeResources" && ! -x "$contents/CodeResources" ]] ||
            fail 'expected a stapled notarization ticket in the mounted app'
    fi
    local resource
    for resource in Assets.car HazakuraEditor.icns LICENSE OKF.js PrivacyInfo.xcprivacy THIRD_PARTY_NOTICES.md \
                    en.lproj/InfoPlist.strings en.lproj/Localizable.strings ja.lproj/InfoPlist.strings ja.lproj/Kana.strings; do
        [[ -f "$contents/Resources/$resource" && -s "$contents/Resources/$resource" &&
           ! -x "$contents/Resources/$resource" ]] || fail "unexpected resource type or mode: $resource"
    done
    /usr/bin/cmp -s "$project/../LICENSE" "$contents/Resources/LICENSE" || fail 'license differs from source'
    for resource in OKF.js PrivacyInfo.xcprivacy THIRD_PARTY_NOTICES.md en.lproj/{InfoPlist,Localizable}.strings ja.lproj/{InfoPlist,Kana}.strings; do
        /usr/bin/cmp -s "$project/Resources/$resource" "$contents/Resources/$resource" || fail "resource differs from source: $resource"
    done
    /usr/bin/plutil -lint -s "$contents/Resources/PrivacyInfo.xcprivacy"
    write_direct_info "$work/expected-info.plist" "$version" "$build" "$team" "$revision" "$channel"
    /usr/bin/cmp -s "$contents/Info.plist" "$work/expected-info.plist" || fail 'app metadata differs from direct release configuration'
    [[ "$(/usr/bin/xcrun lipo -archs "$binary")" == arm64 ]] || fail 'main executable must be arm64 only'
    /usr/bin/xcrun vtool -show-build "$binary" | /usr/bin/awk '
        $1 == "platform" && $2 == "MACOS" { macos++ }
        $1 == "minos" && ($2 == "26.0" || $2 == "26.0.0") { minimum++ }
        END { exit !(macos == 1 && minimum == 1) }
    ' || fail "expected a macOS $minimum_os deployment target"
    /usr/bin/xcrun otool -L "$binary" > "$work/libraries"
    if /usr/bin/grep -Eq '/(FoundationModels|BackgroundAssets|StoreKit)\.framework/|CoreAIKit' "$work/libraries"; then
        fail 'unexpected AI or Store library linked into the editor'
    fi
    /usr/bin/xcrun nm -pa "$binary" | /usr/bin/awk '$5 == "OSO" { debugMap = 1 } END { exit debugMap }' ||
        fail 'debug map contains object paths'
    /usr/bin/strings -a "$binary" > "$work/binary-strings"
    if /usr/bin/grep -Eq '/(Users/|home/|private/var/folders/|var/folders/)' "$work/binary-strings"; then
        fail 'executable contains a local build path'
    fi

    if [[ -n "$team" ]]; then
        check_developer_signature "$app" "$bundle_id"
    else
        /usr/bin/codesign --verify --deep --strict "$app"
        /usr/bin/codesign -d --verbose=4 "$app" > "$work/signature" 2>&1
        /usr/bin/grep -Fxq 'Signature=adhoc' "$work/signature" || fail 'expected an ad-hoc signature'
    fi
    /usr/bin/codesign -d --xml --entitlements - "$app" > "$work/entitlements" 2>/dev/null
    /usr/bin/plutil -lint -s "$work/entitlements"
    local key count
    for key in 'com\.apple\.security\.app-sandbox' 'com\.apple\.security\.files\.user-selected\.read-write' \
               'com\.apple\.security\.files\.bookmarks\.app-scope' 'com\.apple\.security\.network\.client'; do
        require_value "$key" bool "$work/entitlements" true
    done
    count="$(/usr/bin/plutil -convert xml1 -o - "$work/entitlements" | /usr/bin/awk '/^[[:space:]]*<key>/{n++} END {print n+0}')"
    [[ "$count" == 4 ]] || fail 'unexpected signed entitlements'
}

case "$mode" in
    --adhoc-app|--signed-app) verify_app "$artifact" ;;
    --adhoc-dmg|--notarized-dmg)
        [[ -f "$artifact" && ! -L "$artifact" ]] || fail 'expected a regular DMG file'
        /usr/bin/hdiutil verify -quiet "$artifact"
        if [[ "$mode" == --notarized-dmg ]]; then
            check_developer_signature "$artifact" "$bundle_id.dmg"
            /usr/bin/xcrun stapler validate "$artifact"
            /usr/sbin/spctl --assess --type open --context context:primary-signature --verbose=4 "$artifact"
        fi
        /bin/mkdir "$mount_dir"
        /usr/bin/hdiutil attach -quiet -readonly -nobrowse -noautoopen -mountpoint "$mount_dir" "$artifact"
        mounted=true
        [[ -L "$mount_dir/Applications" && "$(/usr/bin/readlink "$mount_dir/Applications")" == /Applications ]] ||
            fail 'missing Applications shortcut'
        # macOS may add hidden volume metadata. Permit only the known Finder/icon markers, as plain files.
        for path in "$mount_dir/"* "$mount_dir/".[!.]* "$mount_dir/"..?*; do
            [[ -e "$path" || -L "$path" ]] || continue
            case "${path##*/}" in
                "$app_name"|Applications) ;;
                .DS_Store|.VolumeIcon.icns) [[ -f "$path" && ! -L "$path" ]] || fail 'unexpected volume metadata' ;;
                *) fail 'unexpected entry in disk image' ;;
            esac
        done
        verify_app "$mount_dir/$app_name"
        if [[ "$mode" == --notarized-dmg ]]; then
            /usr/bin/xcrun stapler validate "$mount_dir/$app_name"
            /usr/bin/syspolicy_check distribution "$mount_dir/$app_name"
            /usr/sbin/spctl --assess --type execute --verbose=4 "$mount_dir/$app_name"
        fi
        /usr/bin/hdiutil detach "$mount_dir" >/dev/null
        mounted=false
        ;;
esac
printf 'Direct release verification passed (%s).\n' "$mode"
