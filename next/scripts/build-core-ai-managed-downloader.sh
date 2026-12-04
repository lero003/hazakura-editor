#!/usr/bin/env bash
set -euo pipefail
export LC_ALL=C

usage() {
    printf 'Usage: bash %s PACK_VERSION HOST_RELEASE_VERSION HOST_BUILD_VERSION\n' "${0##*/}" >&2
    exit 2
}

[[ $# -eq 3 ]] || usage
pack_version=$1
release_version=$2
build_version=$3
# Canonical decimal, within Swift Int's positive range on arm64. Do not let
# shell arithmetic wrap or allow plutil to infer the type.
[[ "$pack_version" =~ ^[1-9][0-9]{0,18}$ ]] || usage
if [[ ${#pack_version} -eq 19 && "$pack_version" > 9223372036854775807 ]]; then usage; fi
[[ "$release_version" =~ ^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]] || usage
[[ "$build_version" =~ ^[1-9][0-9]*(\.(0|[1-9][0-9]*)){0,2}$ ]] || usage
[[ ${#release_version} -le 32 && ${#build_version} -le 32 ]] || usage

if [[ "$(/usr/bin/uname -s)" != Darwin || "$(/usr/bin/uname -m)" != arm64 ]]; then
    printf 'This work product requires Apple Silicon macOS.\n' >&2
    exit 1
fi
sdk_version=$(/usr/bin/xcrun --sdk macosx --show-sdk-version)
if [[ ! "$sdk_version" =~ ^([1-9][0-9]?)\.(0|[1-9][0-9]?)(\.[0-9]+)?$ ]] ||
   (( BASH_REMATCH[1] < 27 || (BASH_REMATCH[1] == 27 && BASH_REMATCH[2] < 2) )); then
    printf 'Select an installed macOS 27.2 or newer SDK.\n' >&2
    exit 1
fi
sdk=$(/usr/bin/xcrun --sdk macosx --show-sdk-path)
project="$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
source="$project/CoreAIManagedDownloader"
root="$project/.build"
[[ ! -L "$root" ]] || { printf 'next/.build must not be a symbolic link.\n' >&2; exit 1; }
umask 077

{
    /usr/bin/plutil -lint "$source/Info.plist" "$source/Downloader.entitlements"
    mkdir -p "$root"
    run=$(/usr/bin/mktemp -d "$root/core-ai-managed-downloader.XXXXXX")
    name=HazakuraNextBackgroundDownloader
    extension="$run/$name.appex"
    contents="$extension/Contents"
    mkdir -p "$contents/MacOS"
    /usr/bin/install -m 644 "$source/Info.plist" "$contents/Info.plist"
    /usr/bin/install -m 644 "$source/Downloader.entitlements" "$run/Downloader.entitlements"
    /usr/bin/plutil -insert HazakuraCoreAIManagedPackVersion -integer "$pack_version" "$contents/Info.plist"
    /usr/bin/plutil -insert CFBundleShortVersionString -string "$release_version" "$contents/Info.plist"
    /usr/bin/plutil -insert CFBundleVersion -string "$build_version" "$contents/Info.plist"
    /usr/bin/plutil -insert LSMinimumSystemVersion -string 27.2 "$contents/Info.plist"
    binary="$contents/MacOS/$name"
    /usr/bin/xcrun swiftc -sdk "$sdk" -target arm64-apple-macosx27.2 -swift-version 6 \
        -application-extension -parse-as-library -warnings-as-errors -module-cache-path "$run/modules" \
        -Xlinker -e -Xlinker _NSExtensionMain -Xlinker -no_adhoc_codesign "$source/DownloaderExtension.swift" -o "$binary"
    [[ "$(/usr/bin/lipo -archs "$binary")" == arm64 ]]
    bash "$project/scripts/check-downloader-entry.sh" "$binary"
    /usr/bin/xcrun otool -l "$binary" | awk '$1 == "cmd" && $2 == "LC_CODE_SIGNATURE" { signed = 1 } END { exit signed+0 }'
} >&2
# Only report the finished, unsigned component. Nothing is embedded or launched.
printf '%s\n' "$extension"
