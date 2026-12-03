#!/usr/bin/env bash
set -euo pipefail

if (( $# != 1 )) || [[ -z "$1" ]]; then
    printf 'Usage: %s <built Core AI service .xpc>\n' "$0" >&2
    exit 2
fi

project="$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
service_id=dev.hazakura.editor.next.core-ai.service.dev
worker_id=dev.hazakura.editor.next.core-ai.worker.dev
bundle="$(CDPATH= cd -- "$(dirname -- "$1")" && pwd -P)/$(basename -- "$1")"
worker_name=HazakuraNextCoreAIWorker
verifier="$project/scripts/verify-dev-bundles.swift"

swift "$verifier" --core-ai-xpc-service "$bundle"
# Never modify or launch the supplied bundle. Keep the copies beside the build output.
fixtures="$(mktemp -d "${bundle%/*}/service-negative-fixtures.XXXXXX")"
sandbox_only="$fixtures/sandbox-only.plist"
printf '%s\n' '<?xml version="1.0" encoding="UTF-8"?>' \
    '<plist version="1.0"><dict><key>com.apple.security.app-sandbox</key><true/></dict></plist>' > "$sandbox_only"

sign_fixture() {
    local copy="$1" worker_entitlements="$2"
    local worker="$copy/Contents/MacOS/$worker_name"
    codesign --force --sign - --identifier "$worker_id" --entitlements "$worker_entitlements" "$worker"
    codesign --verify --strict "$worker"
    codesign --force --sign - --identifier "$service_id" --entitlements "$sandbox_only" "$copy"
}

check_rejection() {
    local copy="$1" expected="$2" output status=0
    # A broken signature would not exercise the intended failure condition.
    codesign --verify --strict --deep "$copy"
    output="$(swift "$verifier" --core-ai-xpc-service "$copy" 2>&1)" || status=$?
    if [[ "$status" != 1 || "$output" != "$expected" ]]; then
        printf 'Expected a Core AI service rejection (status 1): %s\nActual (status %s): %s\n' \
            "$expected" "$status" "$output" >&2
        exit 1
    fi
    printf 'Rejected: %s\n' "$expected"
}

missing_inherit="$fixtures/missing-inherit/$service_id.xpc"
ditto "$bundle" "$missing_inherit"
sign_fixture "$missing_inherit" "$sandbox_only"
check_rejection "$missing_inherit" 'Core AI worker: unexpected signed entitlements'

extra_file="$fixtures/extra-file/$service_id.xpc"
ditto "$bundle" "$extra_file"
mkdir "$extra_file/Contents/Resources"
printf 'Synthetic unexpected resource\n' > "$extra_file/Contents/Resources/fixture.txt"
codesign --force --sign - --identifier "$service_id" --entitlements "$sandbox_only" "$extra_file"
check_rejection "$extra_file" 'Core AI service: unexpected entries in Contents: Resources'

build_rpath="$fixtures/build-rpath/$service_id.xpc"
ditto "$bundle" "$build_rpath"
xcrun install_name_tool -add_rpath /hazakura-test/build-only "$build_rpath/Contents/MacOS/$worker_name"
sign_fixture "$build_rpath" "$project/Resources/CoreAIWorker.entitlements"
check_rejection "$build_rpath" 'HazakuraNextCoreAIWorker: unexpected LC_RPATH "/hazakura-test/build-only"'

non_system_dylib="$fixtures/non-system-dylib/$service_id.xpc"
ditto "$bundle" "$non_system_dylib"
xcrun install_name_tool -change /usr/lib/libSystem.B.dylib @rpath/libFixture.dylib \
    "$non_system_dylib/Contents/MacOS/$worker_name"
sign_fixture "$non_system_dylib" "$project/Resources/CoreAIWorker.entitlements"
check_rejection "$non_system_dylib" 'HazakuraNextCoreAIWorker: non-system dylib "@rpath/libFixture.dylib"'
