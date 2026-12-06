#!/usr/bin/env bash
set -euo pipefail
set +x
umask 077

project="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
bundle_id=dev.hazakura.editor
version=5.0.0
minimum_os=26.0
product=HazakuraNext
app_name='Hazakura Editor.app'
static=false
pack_version=''
build_number=''
output=''

fail() { printf 'TestFlight: %s\n' "$1" >&2; exit 1; }
usage() {
    printf '%s\n' 'Usage: bash next/scripts/build-testflight.sh [--adhoc-static-check] [--gemma-pack-version N] --build-number N --output-dir DIR' >&2
    printf '%s\n' 'Release mode requires explicit APPLE_SIGNING_IDENTITY, APPLE_INSTALLER_SIGNING_IDENTITY and HAZAKURA_NEXT_APP_STORE_PROFILE.' >&2
    printf '%s\n' 'DIR must already exist. No mode launches, installs, or uploads.' >&2
    exit 2
}
while (( $# > 0 )); do
    case "$1" in
        --adhoc-static-check) [[ "$static" == false ]] || usage; static=true; shift ;;
        --gemma-pack-version) (( $# > 1 )) && [[ -z "$pack_version" && "$2" =~ ^[1-9][0-9]{0,8}$ ]] || usage; pack_version="$2"; shift 2 ;;
        --build-number) (( $# > 1 )) && [[ -z "$build_number" && -n "$2" ]] || usage; build_number="$2"; shift 2 ;;
        --output-dir) (( $# > 1 )) && [[ -z "$output" && -n "$2" ]] || usage; output="$2"; shift 2 ;;
        *) usage ;;
    esac
done
# The signed Store lane ships the existing E4B internal-beta revision.
# The ad-hoc static lane exercises the macOS 26 editor without provisioning.
if [[ "$static" == false && -z "$pack_version" ]]; then pack_version=1; fi
# A canonical positive decimal, with no shell arithmetic or leading-zero ambiguity.
[[ "$build_number" =~ ^[1-9][0-9]{0,17}$ && -n "$output" ]] || usage
[[ "$(/usr/bin/uname -s)" == Darwin && "$(/usr/bin/uname -m)" == arm64 ]] || fail 'an Apple Silicon macOS build host is required'

app_identity='-'
app_certificate_sha1=''
installer_identity=''
profile=''
team=''
if [[ "$static" == false ]]; then
    app_identity="${APPLE_SIGNING_IDENTITY:-}"
    app_certificate_sha1="${HAZAKURA_NEXT_APP_SIGNING_CERT_SHA1:-}"
    [[ -z "$app_certificate_sha1" || "$app_certificate_sha1" =~ ^[0-9A-Fa-f]{40}$ ]] || fail 'invalid application certificate fingerprint'
    installer_identity="${APPLE_INSTALLER_SIGNING_IDENTITY:-}"
    profile="${HAZAKURA_NEXT_APP_STORE_PROFILE:-}"
    # Accept specific App Store certificate names, not auto-discovery, Developer ID, or ad hoc.
    app_pattern='^(Apple Distribution|3rd Party Mac Developer Application): .+ \(([A-Z0-9]{10})\)$'
    installer_pattern='^(Mac Installer Distribution|3rd Party Mac Developer Installer): .+ \(([A-Z0-9]{10})\)$'
    [[ "$app_identity" =~ $app_pattern ]] || fail 'explicit App Store application identity required'
    team="${BASH_REMATCH[2]}"
    [[ "$installer_identity" =~ $installer_pattern && "${BASH_REMATCH[2]}" == "$team" ]] || fail 'explicit Mac App Store installer identity for the same team required'
    [[ "$profile" == /* && -f "$profile" && ! -L "$profile" && -r "$profile" && -s "$profile" ]] || fail 'explicit absolute path to a readable provisioning profile required'
fi

output="$(cd -- "$output" && pwd -P)" || fail 'output directory must already exist'
[[ "$output" != / && ! -L "$output" ]] || fail 'invalid output directory'
pkg_name="HazakuraEditor-${version}-build${build_number}-TestFlight.pkg"
if [[ "$static" == true ]]; then
    artifact="$output/Hazakura Editor 5.0.0 Static Check.app"
else
    artifact="$output/$pkg_name"
fi
[[ ! -e "$artifact" && ! -L "$artifact" ]] || fail 'refusing to replace an existing artifact'
work="$(/usr/bin/mktemp -d "$output/.hazakura-next-testflight.XXXXXXXX")"
# Only remove this invocation's verified, newly created staging directory.
[[ "$work" == "$output/".hazakura-next-testflight.* && -d "$work" && ! -L "$work" ]] || fail 'unexpected staging path'
cleanup() { /bin/rm -rf -- "$work"; }
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

plist_value() { /usr/bin/plutil -extract "$1" raw -expect "$2" -o - -- "$3"; }
plist_has() { /usr/bin/plutil -type "$1" -- "$2" >/dev/null 2>&1; }
require_value() {
    local observed
    observed="$(plist_value "$1" "$2" "$3")" && [[ "$observed" == "$4" ]] || fail "unexpected value for $1"
}

entitlements="$work/expected.entitlements"
/usr/bin/install -m 600 "$project/Resources/ManuscriptEditor.entitlements" "$entitlements"
if [[ "$static" == false ]]; then
    /usr/bin/install -m 600 "$profile" "$work/embedded.provisionprofile"
    profile_plist="$work/profile.plist"
    # CMS decoding supplies metadata for local validation; this is not a claim
    # that App Store Connect recognizes or accepts the provisioning profile.
    /usr/bin/security cms -D -i "$work/embedded.provisionprofile" -o "$profile_plist" >/dev/null 2>&1 || fail 'unable to decode provisioning profile'
    require_value TeamIdentifier array "$profile_plist" 1
    require_value TeamIdentifier.0 string "$profile_plist" "$team"
    require_value Platform array "$profile_plist" 1
    require_value Platform.0 string "$profile_plist" OSX
    require_value 'Entitlements.com\.apple\.application-identifier' string "$profile_plist" "$team.$bundle_id"
    if plist_has 'Entitlements.com\.apple\.developer\.team-identifier' "$profile_plist"; then
        require_value 'Entitlements.com\.apple\.developer\.team-identifier' string "$profile_plist" "$team"
    fi
    if plist_has ProvisionedDevices "$profile_plist" || plist_has ProvisionsAllDevices "$profile_plist"; then
        fail 'device-limited or enterprise profile is not an App Store profile'
    fi
    for debug_key in 'Entitlements.get-task-allow' 'Entitlements.com\.apple\.security\.get-task-allow'; do
        if plist_has "$debug_key" "$profile_plist"; then require_value "$debug_key" bool "$profile_plist" false; fi
    done
    expiry="$(plist_value ExpirationDate date "$profile_plist")" || fail 'profile expiration is missing'
    expires_at="$(/bin/date -j -u -f '%Y-%m-%dT%H:%M:%SZ' "$expiry" '+%s' 2>/dev/null)" || fail 'unrecognized profile expiration'
    [[ "$expires_at" -gt "$(/bin/date +%s)" ]] || fail 'provisioning profile has expired'
    /usr/bin/plutil -insert 'com\.apple\.application-identifier' -string "$team.$bundle_id" "$entitlements"
    /usr/bin/plutil -insert 'com\.apple\.developer\.team-identifier' -string "$team" "$entitlements"
fi

license="$project/../LICENSE"
notices="$project/Resources/THIRD_PARTY_NOTICES.md"
privacy="$project/Resources/PrivacyInfo.xcprivacy"
for required in "$license" "$notices" "$privacy"; do
    [[ -f "$required" && ! -L "$required" && -s "$required" ]] || fail "missing bundle input: ${required##*/}"
done
/usr/bin/plutil -lint -s -- "$privacy"

# The normal package graph has no dependencies. Never enter a Core AI/probe graph or
# reuse development build products, even if the caller previously built those lanes.
swift_build=(/usr/bin/env -u HAZAKURA_NEXT_CORE_AI_RUNTIME_BUILD -u HAZAKURA_NEXT_CORE_AI_SERVICE_ASSEMBLY
    -u HAZAKURA_NEXT_CORE_AI_SANDBOX_PROBE -u HAZAKURA_NEXT_DIRECT_RELEASE_BUILD -u MACOSX_DEPLOYMENT_TARGET
    /usr/bin/xcrun swift build --package-path "$project" --scratch-path "$work/swiftpm"
    --triple arm64-apple-macosx26.0 --configuration release --disable-automatic-resolution --product "$product")
"${swift_build[@]}"
bin_dir="$("${swift_build[@]}" --show-bin-path)"

app="$work/$app_name"
contents="$app/Contents"
# The staging parent remains private. Only the installed bundle needs public read/search.
(umask 022; /bin/mkdir -p "$contents/MacOS" "$contents/Resources")
check_payload_modes="$project/scripts/check-testflight-payload-modes.sh"
plist="$contents/Info.plist"
/usr/bin/install -m 644 "$project/Resources/TestFlight-Info.plist" "$plist"
/usr/bin/plutil -insert CFBundleVersion -string "$build_number" "$plist"
/usr/bin/install -m 755 "$bin_dir/$product" "$contents/MacOS/$product"
/usr/bin/install -m 644 "$license" "$notices" "$privacy" "$contents/Resources/"
bash "$project/scripts/install-editor-resources.sh" "$contents/Resources"
bash "$project/scripts/compile-app-icon.sh" "$contents/Resources"
if [[ "$static" == false ]]; then
    /usr/bin/install -m 644 "$work/embedded.provisionprofile" "$contents/embedded.provisionprofile"
fi

if [[ -n "$pack_version" ]]; then
    # Only the registered Store identities can fetch the existing Apple-hosted pack.
    [[ "$static" == false ]] || fail 'managed pack assembly requires distribution signing'
    HAZAKURA_APP_STORE_MAIN_PROFILE="$profile" node "$project/../scripts/validate-app-store-profiles.mjs"
    /bin/bash "$project/scripts/embed-testflight-gemma.sh" "$contents" "$entitlements" "$work" "$pack_version" "$version" "$build_number" "$team"
fi

/usr/bin/plutil -lint -s -- "$plist"
require_value CFBundleIdentifier string "$plist" "$bundle_id"
require_value CFBundleShortVersionString string "$plist" "$version"
require_value CFBundleVersion string "$plist" "$build_number"
require_value ITSAppUsesNonExemptEncryption bool "$plist" false
require_value CFBundleExecutable string "$plist" "$product"
require_value CFBundlePackageType string "$plist" APPL
require_value LSMinimumSystemVersion string "$plist" "$minimum_os"
require_value CFBundleIconFile string "$plist" HazakuraEditor.icns
require_value CFBundleIconName string "$plist" HazakuraEditor
require_value LSMultipleInstancesProhibited bool "$plist" true
[[ "$(/usr/bin/xcrun lipo -archs "$contents/MacOS/$product")" == arm64 ]] || fail 'editor must be arm64 only'
/usr/bin/xcrun vtool -show-build "$contents/MacOS/$product" | /usr/bin/awk '
    $1 == "platform" && $2 == "MACOS" { macos++ }
    $1 == "minos" && ($2 == "26.0" || $2 == "26.0.0") { minimum++ }
    END { exit !(macos == 1 && minimum == 1) }
' || fail 'unexpected deployment target in editor executable'

# A certificate fingerprint disambiguates renewed certificates with the same display name.
# Signed-name, Team, and exact profile membership are still checked below.
sign_args=(--force --sign "${app_certificate_sha1:-$app_identity}" --entitlements "$entitlements")
if [[ "$static" == false ]]; then sign_args+=(--timestamp); fi
# Imported inputs (especially a downloaded provisioning profile) can carry
# quarantine. Prepare only this staging copy, then inspect both signed trees.
/bin/bash "$check_payload_modes" --prepare-app "$app"
# codesign creates _CodeSignature and CodeResources under the current umask.
(umask 022; /usr/bin/codesign "${sign_args[@]}" "$app")
/bin/bash "$check_payload_modes" --app "$app"
/usr/bin/codesign --verify --deep --strict "$app"
actual_entitlements="$work/actual.entitlements"
/usr/bin/codesign -d --xml --entitlements - "$app" > "$actual_entitlements" 2>/dev/null
require_value 'com\.apple\.security\.app-sandbox' bool "$actual_entitlements" true
require_value 'com\.apple\.security\.files\.user-selected\.read-write' bool "$actual_entitlements" true
require_value 'com\.apple\.security\.files\.bookmarks\.app-scope' bool "$actual_entitlements" true
require_value 'com\.apple\.security\.network\.client' bool "$actual_entitlements" true
if [[ "$static" == true ]]; then
    expected_count=4
    /usr/bin/codesign -dvv "$app" 2>&1 | /usr/bin/awk '/^Signature=adhoc$/ { found++ } END { exit !(found == 1) }' || fail 'expected ad-hoc signature'
else
    expected_count=6
    apple_requirement='anchor apple generic and identifier "dev.hazakura.editor"'
    /usr/bin/codesign --verify --deep --strict -R="$apple_requirement" "$app" || fail 'app is not Apple-anchored for the expected identifier'
    require_value 'com\.apple\.application-identifier' string "$actual_entitlements" "$team.$bundle_id"
    require_value 'com\.apple\.developer\.team-identifier' string "$actual_entitlements" "$team"
    /usr/bin/codesign -dvv "$app" 2>&1 | /usr/bin/awk -v team="$team" -v name="$app_identity" '
        $0 == "TeamIdentifier=" team { found_team++ }
        $0 == "Authority=" name { found_identity++ }
        END { exit !(found_team == 1 && found_identity == 1) }
    ' || fail 'app signature does not match the selected team and identity'
    /usr/bin/codesign -d --extract-certificates="$work/signer-" "$app" 2>/dev/null
    signer="$(/usr/bin/base64 -i "$work/signer-0" | /usr/bin/tr -d '\r\n')"
    cert_count="$(plist_value DeveloperCertificates array "$profile_plist")" || fail 'profile has no signing certificates'
    matching_cert=false
    for ((i=0; i<cert_count; i++)); do
        if [[ "$(plist_value "DeveloperCertificates.$i" data "$profile_plist")" == "$signer" ]]; then
            matching_cert=true
            break
        fi
    done
    [[ -n "$signer" && "$matching_cert" == true ]] || fail 'selected app signing certificate is not in the provisioning profile'
fi
if [[ -n "$pack_version" ]]; then
    ((expected_count += 1))
    require_value 'com\.apple\.security\.application-groups.0' string "$actual_entitlements" group.dev.hazakura.editor
fi
actual_count="$(/usr/bin/plutil -convert xml1 -o - -- "$actual_entitlements" | /usr/bin/awk '/^[[:space:]]*<key>/{ count++ } END {print count+0}')"
[[ "$actual_count" == "$expected_count" ]] || fail 'unexpected signed entitlements'

# Keep an exact top-level allowlist for the chosen distribution assembly.
shopt -s dotglob nullglob
bundle_entries=("$app"/*)
contents_entries=("$contents"/*)
macos_entries=("$contents/MacOS"/*)
resource_entries=("$contents/Resources"/*)
expected_contents=4 # Info.plist, MacOS, Resources, _CodeSignature
if [[ "$static" == false ]]; then ((expected_contents += 1)); fi
expected_resources=8
if [[ -n "$pack_version" ]]; then
    ((expected_contents += 2))
    ((expected_resources += 1))
    [[ -s "$contents/Resources/CoreAI-Notices.txt" ]] || fail 'missing Core AI notices'
fi
[[ ${#bundle_entries[@]} == 1 && ${#contents_entries[@]} == "$expected_contents" &&
   ${#macos_entries[@]} == 1 && ${#resource_entries[@]} == "$expected_resources" && -f "$contents/_CodeSignature/CodeResources" ]] || fail 'unexpected app bundle payload'
if [[ "$static" == true ]]; then
    [[ ! -e "$contents/embedded.provisionprofile" ]] || fail 'static bundle must not have a profile'
    # -n refuses replacement, and -h avoids following a concurrently created destination symlink.
    /bin/mv -nh -- "$app" "$artifact"
    [[ ! -e "$app" ]] || fail 'destination appeared before publication'
    printf 'STATIC_APP_PATH=%s\n' "$artifact"
    printf '%s\n' 'Ad-hoc static check only; do not launch beside the existing app with the same bundle ID.'
else
    staged_pkg="$work/$pkg_name"
    /usr/bin/productbuild --component "$app" /Applications --sign "$installer_identity" --timestamp "$staged_pkg"
    signature="$(LC_ALL=C /usr/sbin/pkgutil --check-signature "$staged_pkg")" || fail 'package signature verification failed'
    # pkgutil can label the legacy Mac App Store Installer chain "Development".
    # Accept that Apple-issued chain only together with the exact App Store installer leaf below.
    printf '%s\n' "$signature" | /usr/bin/awk -v identity="$installer_identity" '
        /^[[:space:]]*Status: signed by a certificate trusted by/ { trusted++ }
        /^[[:space:]]*Status: signed by a developer certificate issued by Apple \(Development\)$/ { trusted++ }
        { line=$0; sub(/^[[:space:]]*1\. /, "", line); if (line == identity) matching++ }
        END { exit !(trusted == 1 && matching == 1) }
    ' || fail 'package signature does not match the selected trusted installer identity'
    expanded="$work/expanded-package"
    /usr/sbin/pkgutil --expand-full "$staged_pkg" "$expanded" || fail 'could not expand the staged package'
    package_components=("$expanded"/*.pkg)
    component="$expanded/$bundle_id.pkg"
    [[ ${#package_components[@]} == 1 && "${package_components[0]}" == "$component" && -d "$component" && ! -L "$component" ]] || fail 'unexpected package components'
    /bin/bash "$check_payload_modes" --bom "$component/Bom"
    payload_entries=("$component/Payload"/*)
    payload_app="$component/Payload/$app_name"
    [[ ${#payload_entries[@]} == 1 && "${payload_entries[0]}" == "$payload_app" && -d "$payload_app" && ! -L "$payload_app" ]] || fail 'unexpected package payload'
    /bin/bash "$check_payload_modes" --app "$payload_app"
    /usr/bin/diff -qr "$app" "$payload_app" >/dev/null || fail 'expanded application differs from the verified input'
    /usr/bin/codesign --verify --deep --strict -R="$apple_requirement" "$payload_app" || fail 'expanded app signature did not survive packaging'
    digest="$(/usr/bin/shasum -a 256 "$staged_pkg")"
    /bin/ln -h -- "$staged_pkg" "$artifact"
    [[ "$artifact" -ef "$staged_pkg" ]] || fail 'package was not published at the expected path'
    printf 'PKG_PATH=%s\nPKG_SHA256=%s\nAPP_STORE_VERSION_BUILD=%s/%s\n' "$artifact" "${digest%% *}" "$version" "$build_number"
fi
