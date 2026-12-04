#!/usr/bin/env bash
set -euo pipefail

if (( $# != 1 )) || [[ "$1" != /* || "$1" != */dev.hazakura.editor.next.core-ai.service.dev.xpc ]]; then
    printf 'Usage: %s /absolute/path/to/built/Core-AI-service.xpc\n' "$0" >&2
    exit 2
fi

project="$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
verifier="$project/scripts/verify-dev-bundles.swift"
service="$1"
root="$project/.build"
host_id=dev.hazakura.editor.next.dev
unset HAZAKURA_NEXT_CORE_AI_RUNTIME_BUILD HAZAKURA_NEXT_CORE_AI_SERVICE_ASSEMBLY
umask 077

{
    # This accepts a trusted local output from --build-xpc-service, not an artifact of unknown origin.
    swift "$verifier" --core-ai-xpc-service "$service"
    [[ ! -L "$root" ]] || { printf 'next/.build must not be a symbolic link.\n'; exit 1; }
    mkdir -p "$root"
    run="$(mktemp -d "$root/core-ai-xpc-host.XXXXXX")"
    scratch="$run/scratch"
    app="$run/Hazakura Editor Next Core AI Assembly.app"
    swiftpm=(--package-path "$project" --scratch-path "$scratch" --manifest-cache none)
    swift build "${swiftpm[@]}" --product HazakuraNext
    bin_dir="$(swift build "${swiftpm[@]}" --show-bin-path)"
    [[ "$bin_dir" == "$scratch/"* && -d "$bin_dir" ]]
    mkdir -p "$app/Contents/MacOS" "$app/Contents/XPCServices"
    install -m 644 "$project/Resources/Info.plist" "$app/Contents/Info.plist"
    # The isolated assembly host has no localized editor resources.
    plutil -remove CFBundleLocalizations "$app/Contents/Info.plist"
    plutil -replace CFBundleDisplayName -string 'Hazakura Editor Next (Core AI Assembly)' "$app/Contents/Info.plist"
    binary="$app/Contents/MacOS/HazakuraNext"
    install -m 755 "$bin_dir/HazakuraNext" "$binary"
    # Remove only the SwiftPM framework path for this isolated host build.
    paths="$(xcrun otool -l "$binary" | awk '$1 == "cmd" { rpath = ($2 == "LC_RPATH") }
        rpath && $1 == "path" {
            sub(/^[[:space:]]*path /, ""); sub(/ \(offset [0-9]+\)$/, ""); print
        }')"
    while IFS= read -r rpath; do
        if [[ "$rpath" == "$scratch/"*'/PackageFrameworks' ]]; then
            xcrun install_name_tool -delete_rpath "$rpath" "$binary"
        fi
    done <<< "$paths"
    ditto "$service" "$app/Contents/XPCServices/${service##*/}"
    codesign --force --sign - --identifier "$host_id" "$app"
    codesign --verify --strict --deep "$app"
    swift "$verifier" --core-ai-xpc-host "$app"
} >&2
printf '%s\n' "$app"
