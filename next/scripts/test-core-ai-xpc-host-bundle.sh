#!/usr/bin/env bash
set -euo pipefail

if (( $# != 1 )) || [[ "$1" != /*.app || ! -d "$1" ]]; then
    printf 'Usage: %s /absolute/path/to/built/Core-AI-assembly.app\n' "$0" >&2
    exit 2
fi

project="$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
verifier="$project/scripts/verify-dev-bundles.swift"
app="$1"
host_id=dev.hazakura.editor.next.dev
codesign --verify --strict --deep "$app"
swift "$verifier" --core-ai-xpc-host "$app"

umask 077
fixtures="$(mktemp -d "${app%/*}/host-negative-fixtures.XXXXXX")"

check_rejection() {
    local copy="$1" expected="$2" output status=0
    codesign --verify --strict --deep "$copy"
    output="$(swift "$verifier" --core-ai-xpc-host "$copy" 2>&1 >/dev/null)" || status=$?
    if [[ "$status" != 1 || "$output" != "$expected" ]]; then
        printf 'Expected host rejection (status 1): %s\nActual (status %s): %s\n' "$expected" "$status" "$output" >&2
        exit 1
    fi
    printf 'Rejected: %s\n' "$expected"
}

wrong_signer="$fixtures/Wrong signer.app"
ditto "$app" "$wrong_signer"
codesign --force --sign - --identifier "$host_id.invalid" "$wrong_signer"
check_rejection "$wrong_signer" 'Core AI assembly host: expected the matching ad-hoc signature'

wrong_minimum="$fixtures/Wrong minimum.app"
ditto "$app" "$wrong_minimum"
plutil -replace LSMinimumSystemVersion -string 27.2 "$wrong_minimum/Contents/Info.plist"
codesign --force --sign - --identifier "$host_id" "$wrong_minimum"
check_rejection "$wrong_minimum" 'Core AI assembly host: expected the unconfigured macOS 26 host Info.plist'

no_service="$fixtures/No service.app"
mkdir -p "$no_service/Contents/MacOS" "$no_service/Contents/XPCServices"
install -m 644 "$app/Contents/Info.plist" "$no_service/Contents/Info.plist"
install -m 755 "$app/Contents/MacOS/HazakuraNext" "$no_service/Contents/MacOS/HazakuraNext"
codesign --force --sign - --identifier "$host_id" "$no_service"
check_rejection "$no_service" 'Core AI assembly host: expected exactly one embedded Core AI service'
