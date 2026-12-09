#!/usr/bin/env bash
set -euo pipefail
export LC_ALL=C
source "$(dirname -- "${BASH_SOURCE[0]}")/direct-release-common.sh"

output="$(/usr/bin/mktemp -d "${TMPDIR:-/tmp}/hazakura-direct-test.XXXXXXXX")"
trap '/bin/rm -rf -- "$output"' EXIT
version=5.0.0
build=1
revision="$(git -C "$project" rev-parse --verify HEAD)"

# Deliberately pollute the caller's Store/Core AI flags. The direct assembly must ignore them.
folder="$(HAZAKURA_NEXT_CORE_AI_RUNTIME_BUILD=1 HAZAKURA_NEXT_CORE_AI_SERVICE_ASSEMBLY=1 \
    HAZAKURA_NEXT_CORE_AI_SANDBOX_PROBE=1 /bin/bash "$project/scripts/build-direct-release.sh" \
    --adhoc-check "$version" "$build" "$output")"
app="$folder/$app_name"
verify="$project/scripts/verify-direct-release.sh"
reject() {
    local expected="$1"
    shift
    if /bin/bash "$verify" "$@" > "$output/rejection.log" 2>&1; then
        fail "verification accepted an invalid artifact: $expected"
    fi
    if ! /usr/bin/grep -Fq "$expected" "$output/rejection.log"; then
        /bin/cat "$output/rejection.log" >&2
        fail "verification failed before reaching the expected check: $expected"
    fi
}

reject 'app metadata differs' --adhoc-app "$app" "$version" 2 "$revision"
reject 'app metadata differs' --channel rc --adhoc-app "$app" "$version" "$build" "$revision"

rc_folder="$(/bin/bash "$project/scripts/build-direct-release.sh" --channel rc --adhoc-check "$version" 9 "$output")"
rc_app="$rc_folder/$app_name"
require_value HazakuraDirectReleaseChannel string "$rc_app/Contents/Info.plist" rc
require_value HazakuraReleaseVersion string "$rc_app/Contents/Info.plist" "$version-rc.9"
reject 'app metadata differs' --channel stable --adhoc-app "$rc_app" "$version" 9 "$revision"

copy="$output/modified/$app_name"
/bin/mkdir "$output/modified"
/usr/bin/ditto "$app" "$copy"
/usr/bin/touch "$copy/Contents/embedded.provisionprofile"
reject 'unexpected or missing app payload' --adhoc-app "$copy" "$version" "$build" "$revision"
/bin/rm "$copy/Contents/embedded.provisionprofile"
/usr/bin/touch "$copy/Contents/CodeResources"
reject 'unexpected or missing app payload' --adhoc-app "$copy" "$version" "$build" "$revision"
/bin/rm "$copy/Contents/CodeResources"

entitlements="$output/extra.entitlements"
/bin/cp "$project/Resources/DirectRelease.entitlements" "$entitlements"
/usr/bin/plutil -insert 'com\.apple\.security\.network\.server' -bool true "$entitlements"
/usr/bin/codesign --force --sign - --entitlements "$entitlements" "$copy"
reject 'unexpected signed entitlements' --adhoc-app "$copy" "$version" "$build" "$revision"

/usr/bin/plutil -replace CFBundleIdentifier -string dev.hazakura.editor "$copy/Contents/Info.plist"
/usr/bin/codesign --force --sign - --entitlements "$project/Resources/DirectRelease.entitlements" "$copy"
reject 'app metadata differs' --adhoc-app "$copy" "$version" "$build" "$revision"

# Supply the correct metadata so rejection must come from the code requirement.
export HAZAKURA_DIRECT_TEAM_ID=AAAAAAAAAA
write_direct_info "$copy/Contents/Info.plist" "$version" "$build" "$HAZAKURA_DIRECT_TEAM_ID" "$revision" stable
/usr/bin/codesign --force --sign - --entitlements "$project/Resources/DirectRelease.entitlements" "$copy"
reject 'code failed to satisfy specified code requirement' --signed-app "$copy" "$version" "$build" "$revision"

printf '%s\n' 'Direct app and DMG structure plus rejection fixtures passed.'
