#!/usr/bin/env bash
set -euo pipefail

if (( $# != 0 )); then
    printf 'Usage: %s\n' "$0" >&2
    exit 2
fi

project="$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
app="$(bash "$project/scripts/build-core-ai-xpc-probe.sh")"
# Only make changes in fresh copies of the generated, unlaunched probe.
fixtures="$(mktemp -d "${app%/*}/negative-fixtures.XXXXXX")"
host_id=dev.hazakura.editor.next.core-ai-probe.dev
service_id=dev.hazakura.editor.next.core-ai-probe.service.dev
sandbox_only="$project/Resources/CoreAIProbe.entitlements"

check_signed_rejection() {
    local bundle="$1" expected="$2" output status=0
    output="$(swift "$project/scripts/verify-dev-bundles.swift" --signed-core-ai-xpc-probe "$bundle" 2>&1)" || status=$?
    if [[ "$status" != 1 || "$output" != "$expected" ]]; then
        printf 'Expected a signed probe preflight rejection: %s\n%s\n' "$expected" "$output" >&2
        exit 1
    fi
    printf 'Rejected: %s\n' "$expected"
}

# The valid ad-hoc control is still not eligible for the signed launch test.
codesign --verify --strict --deep "$app"
check_signed_rejection "$app" 'Core AI probe host: expected a non-ad-hoc signature with a Team'

# The location check must precede any walk or signature check of linked code.
linked_dir="$fixtures/Linked XPCServices.app"
mkdir -p "$linked_dir/Contents"
ln -s "$app/Contents/XPCServices" "$linked_dir/Contents/XPCServices"
check_signed_rejection "$linked_dir" 'Core AI probe: expected a non-symlink XPCServices directory'

linked_service="$fixtures/Linked service.app"
mkdir -p "$linked_service/Contents/XPCServices"
ln -s "$app/Contents/XPCServices/$service_id.xpc" "$linked_service/Contents/XPCServices/$service_id.xpc"
check_signed_rejection "$linked_service" 'Core AI probe: expected a non-symlink embedded service directory'

check_rejection() {
    local bundle="$1" expected="$2" output status=0
    # A broken signature is not evidence that the probe-specific rule works.
    codesign --verify --strict --deep "$bundle"
    output="$(swift "$project/scripts/verify-dev-bundles.swift" --core-ai-xpc-probe "$bundle" 2>&1 >/dev/null)" || status=$?
    if [[ "$status" != 1 || "$output" != "$expected" ]]; then
        printf 'Expected a probe-specific rejection: %s\n%s\n' "$expected" "$output" >&2
        exit 1
    fi
    printf 'Rejected: %s\n' "$expected"
}

sign_fixture() {
    local bundle="$1" service="$2" service_entitlements="$3"
    codesign --force --sign - --identifier "$service_id" --entitlements "$service_entitlements" "$service"
    codesign --force --sign - --identifier "$host_id" --entitlements "$sandbox_only" "$bundle"
}

writable="$fixtures/Extra Entitlement.app"
ditto "$app" "$writable"
service="$writable/Contents/XPCServices/$service_id.xpc"
# Reuse the separate file-picker test lane's existing read/write declaration.
sign_fixture "$writable" "$service" "$project/Resources/SandboxPreview.entitlements"
check_rejection "$writable" 'Core AI probe service: unexpected signed entitlements'

user_scoped="$fixtures/User Scoped Service.app"
ditto "$app" "$user_scoped"
service="$user_scoped/Contents/XPCServices/$service_id.xpc"
plutil -replace XPCService.ServiceType -string User "$service/Contents/Info.plist"
sign_fixture "$user_scoped" "$service" "$sandbox_only"
check_rejection "$user_scoped" 'Core AI probe service: expected an application-scoped XPC service'
