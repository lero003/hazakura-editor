#!/usr/bin/env bash
set -euo pipefail
umask 077

project="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
builder="$project/scripts/build-testflight.sh"
work="$(mktemp -d "${TMPDIR:-/tmp}/hazakura-testflight-tests.XXXXXXXX")"
tmp="$(cd -- "$(dirname -- "$work")" && pwd -P)"
work="$(cd -- "$work" && pwd -P)"
[[ "$work" == "$tmp/"hazakura-testflight-tests.* && -d "$work" && ! -L "$work" ]]
trap '/bin/rm -rf -- "$work"' EXIT

clean_env=(/usr/bin/env -u APPLE_SIGNING_IDENTITY -u APPLE_INSTALLER_SIGNING_IDENTITY -u HAZAKURA_NEXT_APP_STORE_PROFILE)
rejected() {
    local message="$1"
    shift
    if "$@" >"$work/rejection.log" 2>&1; then
        printf 'Unexpected success (expected %s)\n' "$message" >&2
        exit 1
    fi
    [[ "$(<"$work/rejection.log")" == *"$message"* ]] || {
        printf 'Unexpected rejection (expected %s):\n%s\n' "$message" "$(<"$work/rejection.log")" >&2
        exit 1
    }
}

out="$work/output with spaces"
mkdir "$out"
flags=(--build-number 105 --output-dir "$out")
rejected 'Usage:' bash "$builder" --adhoc-static-check --output-dir "$out"
rejected 'Usage:' bash "$builder" --adhoc-static-check --build-number 00 --output-dir "$out"
rejected 'Usage:' bash "$builder" --adhoc-static-check "${flags[@]}" --build-number 106
rejected 'Usage:' bash "$builder" --adhoc-static-check "${flags[@]}" --upload
rejected 'output directory must already exist' bash "$builder" --adhoc-static-check --build-number 105 --output-dir "$work/absent"
rejected 'explicit App Store application identity required' "${clean_env[@]}" bash "$builder" "${flags[@]}"
rejected 'explicit App Store application identity required' "${clean_env[@]}" APPLE_SIGNING_IDENTITY=- bash "$builder" "${flags[@]}"
rejected 'explicit Mac App Store installer identity for the same team required' "${clean_env[@]}" \
    APPLE_SIGNING_IDENTITY='Apple Distribution: Synthetic (A123456789)' \
    APPLE_INSTALLER_SIGNING_IDENTITY='3rd Party Mac Developer Installer: Synthetic (B123456789)' bash "$builder" "${flags[@]}"
identity_env=("${clean_env[@]}" 'APPLE_SIGNING_IDENTITY=Apple Distribution: Synthetic (A123456789)' \
    'APPLE_INSTALLER_SIGNING_IDENTITY=3rd Party Mac Developer Installer: Synthetic (A123456789)')
rejected 'explicit absolute path to a readable provisioning profile required' "${identity_env[@]}" bash "$builder" "${flags[@]}"
printf '%s\n' 'Synthetic malformed profile; no signing or keys involved' > "$work/profile.provisionprofile"
rejected 'unable to decode provisioning profile' "${identity_env[@]}" \
    HAZAKURA_NEXT_APP_STORE_PROFILE="$work/profile.provisionprofile" bash "$builder" "${flags[@]}"
shopt -s dotglob nullglob
entries=("$out"/*)
[[ ${#entries[@]} == 0 ]]

# Even inherited runtime graph toggles and unusable signing settings cannot affect static mode.
HAZAKURA_NEXT_CORE_AI_RUNTIME_BUILD=1 HAZAKURA_NEXT_CORE_AI_SERVICE_ASSEMBLY=1 HAZAKURA_NEXT_CORE_AI_SANDBOX_PROBE=1 \
    APPLE_SIGNING_IDENTITY=invalid APPLE_INSTALLER_SIGNING_IDENTITY=invalid HAZAKURA_NEXT_APP_STORE_PROFILE=invalid \
    bash "$builder" --adhoc-static-check "${flags[@]}"
app="$out/Hazakura Editor 5.0.0 Static Check.app"
entries=("$out"/*)
[[ ${#entries[@]} == 1 && "${entries[0]}" == "$app" ]]
/usr/bin/codesign --verify --deep --strict "$app"
plist="$app/Contents/Info.plist"
[[ $(plutil -extract CFBundleIdentifier raw -expect string "$plist") == dev.hazakura.editor ]]
[[ $(plutil -extract CFBundleShortVersionString raw -expect string "$plist") == 5.0.0 ]]
[[ $(plutil -extract CFBundleVersion raw -expect string "$plist") == 105 ]]
[[ $(plutil -extract ITSAppUsesNonExemptEncryption raw -expect bool "$plist") == false ]]
[[ $(plutil -extract LSMinimumSystemVersion raw -expect string "$plist") == 26.0 ]]
[[ $(plutil -extract CFBundleDocumentTypes.0.LSItemContentTypes.0 raw "$plist") == net.daringfireball.markdown ]]
[[ $(plutil -extract CFBundleDocumentTypes.1.LSItemContentTypes.0 raw "$plist") == public.plain-text ]]
[[ $(plutil -extract CFBundleDocumentTypes.2.CFBundleTypeRole raw "$plist") == Viewer ]]
[[ $(plutil -extract CFBundleDocumentTypes.3.LSItemContentTypes.0 raw "$plist") == public.text ]]
for index in 0 1 2 3; do
    [[ $(plutil -extract CFBundleDocumentTypes.$index.LSHandlerRank raw "$plist") == Alternate ]]
done
[[ $(xcrun lipo -archs "$app/Contents/MacOS/HazakuraNext") == arm64 ]]
[[ ! -e "$app/Contents/embedded.provisionprofile" && ! -e "$app/Contents/XPCServices" && ! -e "$app/Contents/PlugIns" ]]
for resource in LICENSE THIRD_PARTY_NOTICES.md Assets.car HazakuraEditor.icns PrivacyInfo.xcprivacy; do
    [[ -s "$app/Contents/Resources/$resource" ]]
done
cmp "$project/Resources/THIRD_PARTY_NOTICES.md" "$app/Contents/Resources/THIRD_PARTY_NOTICES.md"
rejected 'refusing to replace an existing artifact' bash "$builder" --adhoc-static-check "${flags[@]}"
/usr/bin/codesign --verify --deep --strict "$app"
# Use real package tooling without consuming a build number or using credentials.
checker="$project/scripts/check-testflight-payload-modes.sh"
# ITMS-91109 also applies to nested resources and directories. Preserve the source
# and unrelated metadata while cleaning the unsigned staging tree.
quarantine_fixture="$work/quarantine-source"
printf 'synthetic profile' > "$quarantine_fixture"
/usr/bin/xattr -w com.apple.quarantine '0082;65000001;Test;' "$quarantine_fixture"
/usr/bin/install -m 644 "$quarantine_fixture" "$app/Contents/embedded.provisionprofile"
/usr/bin/xattr -w com.apple.quarantine '0082;65000001;Test;' "$app/Contents/Resources"
/usr/bin/xattr -w com.example.fixture keep "$app/Contents/embedded.provisionprofile"
rejected 'com.apple.quarantine is not permitted' bash "$checker" --app "$app"
bash "$checker" --prepare-app "$app"
bash "$checker" --app "$app"
[[ "$(xattr -p com.example.fixture "$app/Contents/embedded.provisionprofile")" == keep ]]
xattr -p com.apple.quarantine "$quarantine_fixture" >/dev/null
/bin/rm "$app/Contents/embedded.provisionprofile"
/usr/bin/productbuild --component "$app" /Applications "$work/readable.pkg"
/usr/sbin/pkgutil --expand-full "$work/readable.pkg" "$work/readable-expanded"
component="$work/readable-expanded/dev.hazakura.editor.pkg"
bash "$checker" --bom "$component/Bom"
bash "$checker" --app "$component/Payload/${app##*/}"
[[ $(plutil -extract ITSAppUsesNonExemptEncryption raw -expect bool "$component/Payload/${app##*/}/Contents/Info.plist") == false ]]
/usr/bin/codesign --verify --deep --strict "$component/Payload/${app##*/}"

# Reproduce the shipped failure: the build user can still verify the same bytes.
chmod 700 "$app/Contents"
chmod 600 "$app/Contents/_CodeSignature/CodeResources"
/usr/bin/codesign --verify --deep --strict "$app"
rejected 'directory must allow read and search for other users (700)' bash "$checker" --app "$app"
chmod 755 "$app/Contents"
rejected 'file must allow read for other users (600)' bash "$checker" --app "$app"
chmod 700 "$app/Contents"
/usr/bin/productbuild --component "$app" /Applications "$work/restricted.pkg"
/usr/sbin/pkgutil --expand "$work/restricted.pkg" "$work/restricted-expanded"
rejected 'package BOM does not grant non-root access' bash "$checker" --bom "$work/restricted-expanded/dev.hazakura.editor.pkg/Bom"
printf '%s\n' 'TestFlight static bundle, rejection fixtures, quarantine and expanded package permissions passed; no app launched.'
