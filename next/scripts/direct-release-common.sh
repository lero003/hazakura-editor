#!/usr/bin/env bash
# Shared metadata and staging operations for the direct distribution scripts.
project="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
bundle_id=dev.hazakura.editor.direct
app_name='Hazakura Editor (GitHub).app'
product=HazakuraNext
minimum_os=26.0

fail() { printf 'Direct release: %s\n' "$*" >&2; exit 1; }
plist_value() { /usr/bin/plutil -extract "$1" raw -expect "$2" -o - -- "$3"; }
require_value() {
    local value
    value="$(plist_value "$1" "$2" "$3")" && [[ "$value" == "$4" ]] || fail "unexpected $1"
}
validate_version() {
    [[ "$1" =~ ^(0|[1-9][0-9]{0,3})\.(0|[1-9][0-9]{0,3})\.(0|[1-9][0-9]{0,3})$ &&
       "$2" =~ ^[1-9][0-9]{0,8}$ ]] || fail 'expected a three-part version and a positive build number'
}
validate_channel() {
    [[ "$1" == rc || "$1" == stable ]] || fail 'expected release channel rc or stable'
}
direct_release_version() {
    local version="$1" build="$2" channel="$3"
    validate_version "$version" "$build"
    validate_channel "$channel"
    if [[ "$channel" == rc ]]; then
        printf '%s-rc.%s' "$version" "$build"
    else
        printf '%s' "$version"
    fi
}
validate_team() {
    [[ "$1" =~ ^[A-Z0-9]{10}$ ]] || fail 'set HAZAKURA_DIRECT_TEAM_ID to the expected Developer ID team'
}
validate_identity() {
    local pattern='^Developer ID Application: .+ \(([A-Z0-9]{10})\)$'
    validate_team "$2"
    [[ "$1" =~ $pattern && "${BASH_REMATCH[1]}" == "$2" ]] ||
        fail 'set HAZAKURA_DIRECT_SIGNING_IDENTITY to the Developer ID Application identity for that team'
}

write_direct_info() {
    local target="$1" version="$2" build="$3" team="$4" revision="$5" channel="${6:-stable}"
    local release_version
    release_version="$(direct_release_version "$version" "$build" "$channel")"
    # Share the existing app metadata and Alternate document registrations.
    /usr/bin/install -m 644 "$project/Resources/TestFlight-Info.plist" "$target"
    /usr/bin/plutil -replace CFBundleIdentifier -string "$bundle_id" "$target"
    /usr/bin/plutil -replace CFBundleShortVersionString -string "$version" "$target"
    /usr/bin/plutil -insert CFBundleVersion -string "$build" "$target"
    /usr/bin/plutil -remove ITSAppUsesNonExemptEncryption "$target"
    /usr/bin/plutil -insert HazakuraDirectTeamIdentifier -string "$team" "$target"
    /usr/bin/plutil -insert HazakuraSourceRevision -string "$revision" "$target"
    /usr/bin/plutil -insert HazakuraDirectReleaseChannel -string "$channel" "$target"
    /usr/bin/plutil -insert HazakuraReleaseVersion -string "$release_version" "$target"
}

# Apple-issued Developer ID Application leaf, including renewed certificates for the same team.
developer_id_requirement() {
    printf '%s' "anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists and certificate leaf[subject.OU] = \"$1\""
}

create_direct_dmg() {
    local app="$1" folder="$2" dmg="$3" volume="$4"
    /bin/mkdir -m 755 "$folder"
    /usr/bin/ditto "$app" "$folder/$app_name"
    /bin/ln -s /Applications "$folder/Applications"
    /usr/bin/hdiutil create -quiet -fs HFS+ -format UDZO -srcfolder "$folder" -volname "$volume" "$dmg"
}
