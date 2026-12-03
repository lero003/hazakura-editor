#!/usr/bin/env bash
set -euo pipefail

if (( $# != 0 )); then
    printf 'Usage: %s\n' "$0" >&2
    exit 2
fi

project="$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
host_product=HazakuraNextCoreAIProbeHost
service_product=HazakuraNextCoreAIProbeService
host_id=dev.hazakura.editor.next.core-ai-probe.dev
service_id=dev.hazakura.editor.next.core-ai-probe.service.dev
entitlements="$project/Resources/CoreAIProbe.entitlements"

{
    swift build --package-path "$project" --product "$host_product"
    swift build --package-path "$project" --product "$service_product"
    bin_dir="$(swift build --package-path "$project" --show-bin-path)"
    if [[ "$bin_dir" != /* || "$bin_dir" == / || ! -d "$bin_dir" ]]; then
        printf 'Invalid SwiftPM bin path.\n' >&2
        exit 1
    fi

    # Use a fresh directory so no existing bundle needs to be replaced or cleaned up.
    staging="$(mktemp -d "$bin_dir/core-ai-xpc-probe.XXXXXX")"
    app="$staging/Hazakura Next Core AI Probe.app"
    service="$app/Contents/XPCServices/$service_id.xpc"
    mkdir -p "$app/Contents/MacOS" "$service/Contents/MacOS"
    install -m 644 "$project/Resources/CoreAIProbeHost-Info.plist" "$app/Contents/Info.plist"
    install -m 644 "$project/Resources/CoreAIProbeService-Info.plist" "$service/Contents/Info.plist"
    install -m 755 "$bin_dir/$host_product" "$app/Contents/MacOS/$host_product"
    install -m 755 "$bin_dir/$service_product" "$service/Contents/MacOS/$service_product"

    # Seal the service before the host. Ad-hoc signing is not proof of peer authentication.
    codesign --force --sign - --identifier "$service_id" --entitlements "$entitlements" "$service"
    codesign --force --sign - --identifier "$host_id" --entitlements "$entitlements" "$app"
    codesign --verify --strict --deep "$app"
    swift "$project/scripts/verify-dev-bundles.swift" --core-ai-xpc-probe "$app"
} >&2

printf '%s\n' "$app"
