#!/usr/bin/env bash
set -euo pipefail

runtime=HazakuraNextCoreAIRuntime
worker=HazakuraNextCoreAIWorker
service=HazakuraNextCoreAIService
target=$runtime
mode=build
configuration=debug
probe_root=
usage() {
    printf 'Usage: %s [--target %s|%s | --build-xpc-service | --build-release-xpc-service | --test | --test-local-model /absolute/private/model-directory]\n' "$0" "$runtime" "$worker"
}
fail() {
    printf 'error: %s\n' "$1" >&2
    exit 1
}
case "$#:${1:-}" in
    0:) ;;
    1:--help|1:-h) usage; exit 0 ;;
    1:--test) mode=test ;;
    1:--build-xpc-service) mode=bundle ;;
    1:--build-release-xpc-service) mode=bundle; configuration=release ;;
    2:--test-local-model)
        mode=probe
        probe_root="$2"
        [[ "$probe_root" == /* && -d "$probe_root" ]] || fail 'Supply an absolute path to an expanded local model directory.'
        ;;
    2:--target)
        case "$2" in
            "$runtime"|"$worker") target="$2" ;;
            *) usage >&2; exit 2 ;;
        esac
        ;;
    *) usage >&2; exit 2 ;;
esac

version_at_least() {
    local actual="$1" major="$2" minor="$3" patch="$4"
    [[ "$actual" =~ ^([0-9]+)\.([0-9]+)(\.([0-9]+))?$ ]] || return 1
    local actual_major=$((10#${BASH_REMATCH[1]}))
    local actual_minor=$((10#${BASH_REMATCH[2]}))
    local actual_patch=$((10#${BASH_REMATCH[4]:-0}))
    (( actual_major > major ||
        (actual_major == major && (actual_minor > minor ||
            (actual_minor == minor && actual_patch >= patch))) ))
}

if [[ "$(uname -s)" != Darwin || "$(uname -m)" != arm64 ]]; then
    fail 'Core AI runtime validation requires Apple Silicon macOS.'
fi
sdk="$(xcrun --sdk macosx --show-sdk-version)"
if ! version_at_least "$sdk" 27 2 0; then
    fail 'Core AI runtime validation requires the macOS 27.2 SDK or newer.'
fi
if [[ "$mode" == test || "$mode" == probe ]] && ! version_at_least "$(sw_vers -productVersion)" 27 2 0; then
    fail 'Running Core AI runtime tests requires macOS 27.2 or newer.'
fi

project="$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
repo="${project%/*}"
lock="$repo/src-helpers/apple-assist/CoreAIProduction.Package.resolved"
patches=(
    "$project/scripts/patches/core-ai-kit-local-gemma-tokenizer.patch"
    "$project/scripts/patches/core-ai-kit-gemma-stop-token.patch"
)
build_root="$project/.build"

for patch in "${patches[@]}"; do
    if [[ ! -f "$patch" || -L "$patch" ||
        "$(CDPATH= cd -- "${patch%/*}" && pwd -P)" != "${patch%/*}" ]]; then
        fail 'Expected the fixed Gemma patches in next/scripts/patches.'
    fi
done

# Keep the copied lockfile, checkouts, configuration and patched sources out of
# both the editor workspace and the first-generation helper. Never reuse a run.
umask 077
[[ ! -L "$build_root" ]] || fail 'next/.build must not be a symbolic link.'
mkdir -p "$build_root"
run="$(mktemp -d "$build_root/core-ai-runtime.XXXXXX")"
printf 'Core AI runtime build workspace: %s\n' "$run" >&2

# An older compiler can silently compile out the managed staged SDK path.
swift_version="$(CDPATH= cd -- "$run" && swift --version)" || fail 'Could not determine the Swift compiler version.'
if [[ ! "$swift_version" =~ ^Apple\ Swift\ version\ ([0-9.]+)[[:space:]] ]] ||
    ! version_at_least "${BASH_REMATCH[1]}" 6 4 2; then
    fail 'Core AI runtime validation requires Apple Swift 6.4.2 or newer.'
fi

package="$run/package"
scratch="$run/scratch"
mkdir -p "$package/Sources" "$package/Tests"
cp "$project/Package.swift" "$package/Package.swift"
cp "$lock" "$package/Package.resolved"
cp -RP "$project/Sources/HazakuraNextCore" "$project/Sources/$runtime" "$project/Sources/$worker" "$package/Sources/"
cp -RP "$project/Tests/${runtime}Tests" "$package/Tests/"

unset HAZAKURA_NEXT_CORE_AI_SERVICE_ASSEMBLY
if [[ "$mode" == bundle ]]; then
    cp -RP "$project/Sources/$service" "$package/Sources/"
    export HAZAKURA_NEXT_CORE_AI_SERVICE_ASSEMBLY=1
fi
export HAZAKURA_NEXT_CORE_AI_RUNTIME_BUILD=1
export CLANG_MODULE_CACHE_PATH="$run/clang-module-cache"
export SWIFTPM_MODULECACHE_OVERRIDE="$run/swiftpm-module-cache"
swiftpm=(
    --package-path "$package"
    --scratch-path "$scratch"
    --cache-path "$run/cache"
    --config-path "$run/config"
    --security-path "$run/security"
    --manifest-cache local
    --disable-dependency-cache
    --force-resolved-versions
)

prepare_runtime() {
    local checkout="$scratch/checkouts/coreai-kit" patch
    swift package "${swiftpm[@]}" resolve
    if [[ ! -d "$checkout/.git" || "$(CDPATH= cd -- "$checkout" && pwd -P)" != "$checkout" ]]; then
        fail 'Expected the resolved CoreAIKit checkout inside the isolated scratch directory.'
    fi
    "$repo/scripts/apply-core-ai-kit-provider-patch.sh" "$checkout"
    for patch in "${patches[@]}"; do
        git -C "$checkout" apply --check "$patch"
        git -C "$checkout" apply "$patch"
    done
}

if [[ "$mode" == bundle ]]; then
    prepare_runtime >&2
else
    prepare_runtime
fi

# SwiftPM adds a scratch-only PackageFrameworks search path. Remove that one
# from the copied executable before sealing it; verification rejects other
# non-relocatable paths and any non-system linked libraries.
strip_build_rpaths() {
    local binary="$1" commands paths rpath
    commands="$(xcrun otool -l "$binary")"
    paths="$(awk '$1 == "cmd" { rpath = ($2 == "LC_RPATH") }
        rpath && $1 == "path" {
            sub(/^[[:space:]]*path /, ""); sub(/ \(offset [0-9]+\)$/, ""); print
        }' <<< "$commands")"
    while IFS= read -r rpath; do
        if [[ "$rpath" == "$scratch/"*'/PackageFrameworks' ]]; then
            xcrun install_name_tool -delete_rpath "$rpath" "$binary"
        fi
    done <<< "$paths"
}

assemble_service() {
    local bin_dir bundle macos
    local service_id=dev.hazakura.editor.next.core-ai.service.dev
    {
        swift build "${swiftpm[@]}" -c "$configuration" --product "$service"
        swift build "${swiftpm[@]}" -c "$configuration" --product "$worker"
        bin_dir="$(swift build "${swiftpm[@]}" -c "$configuration" --show-bin-path)"
        [[ "$bin_dir" == "$scratch/"* && -d "$bin_dir" ]] || fail 'Unexpected isolated SwiftPM bin path.'
        bundle="$run/$service_id.xpc"
        macos="$bundle/Contents/MacOS"
        mkdir -p "$macos"
        install -m 644 "$project/Resources/CoreAIService-Info.plist" "$bundle/Contents/Info.plist"
        install -m 755 "$bin_dir/$service" "$macos/$service"
        install -m 755 "$bin_dir/$worker" "$macos/$worker"
        strip_build_rpaths "$macos/$service"
        strip_build_rpaths "$macos/$worker"
        codesign --force --sign - --identifier dev.hazakura.editor.next.core-ai.worker.dev \
            --entitlements "$project/Resources/CoreAIWorker.entitlements" "$macos/$worker"
        codesign --force --sign - --identifier "$service_id" \
            --entitlements "$project/Resources/CoreAIProbe.entitlements" "$bundle"
        codesign --verify --strict --deep "$bundle"
        python3 "$project/scripts/core-ai-notices.py" "$lock" "$scratch/checkouts" > "$run/CoreAI-Notices.txt"
        swift "$project/scripts/verify-dev-bundles.swift" --core-ai-xpc-service "$bundle"
    } >&2
    printf '%s\n' "$bundle"
}

case "$mode" in
    bundle)
        assemble_service
        ;;
    test)
        # Do not opt into real inference through the inherited environment.
        unset HAZAKURA_NEXT_CORE_AI_PROBE_ROOT HAZAKURA_NEXT_CORE_AI_PROBE_EXTERNAL_STAGE
        swift test "${swiftpm[@]}"
        ;;
    probe)
        unset HAZAKURA_NEXT_CORE_AI_PROBE_ROOT HAZAKURA_NEXT_CORE_AI_PROBE_EXTERNAL_STAGE
        swift build "${swiftpm[@]}" --product "$worker"
        external_probe=ExternalGemmaWorkerTests/runsRealWorkerFromExternalPrivateStage
        test_ids=(
            LocalGemmaRewriteProbeTests/rewritesTheFixedFixtureUsingLocalWeights
            LocalGemmaRewriteProbeTests/rejectsTheFixedFixtureCutOffAtOneToken
            LocalGemmaRewriteProbeTests/retriesInAFreshProcessAfterObservingCancellationProbeExit
            LocalGemmaRewriteJobTests/rewritesATypedJobWithFixedLocalWeights
            "$external_probe"
        )
        discovered="$(swift test "${swiftpm[@]}" list)"
        for test_id in "${test_ids[@]}"; do
            if ! awk -v expected="HazakuraNextCoreAIRuntimeTests.$test_id()" '
                $0 == expected { found++ }
                END { exit found != 1 }
            ' <<< "$discovered"; then
                fail "Expected exactly one fixed local model probe: $test_id."
            fi
        done
        # Use separate test processes. SDK return or stream termination does
        # not establish producer quiescence. Keep assets until all have exited.
        # The runner's test ID has a source-location suffix after "()/".
        for test_id in "${test_ids[@]}"; do
            external_stage=0
            if [[ "$test_id" == "$external_probe" ]]; then external_stage=1; fi
            if ! result="$(NO_COLOR=1 HAZAKURA_NEXT_CORE_AI_PROBE_ROOT="$probe_root" \
                HAZAKURA_NEXT_CORE_AI_PROBE_EXTERNAL_STAGE="$external_stage" \
                swift test "${swiftpm[@]}" --skip-build --filter "^HazakuraNextCoreAIRuntimeTests\\.$test_id"'\(\)/' 2>&1)"; then
                printf '%s\n' "$result" >&2
                fail "Fixed local model probe failed: $test_id."
            fi
            printf '%s\n' "$result"
            if ! awk -v test="${test_id#*/}" '
                index($0, "Test " test "() passed after ") { passed++ }
                /Test run with 1 test in 1 suite passed after / { summary++ }
                END { exit (passed != 1 || summary != 1) }
            ' <<< "$result"; then
                fail "Expected one executed and successful fixed local model probe: $test_id."
            fi
        done
        ;;
    build)
        if [[ "$target" == "$worker" ]]; then
            swift build "${swiftpm[@]}" --product "$worker"
        else
            swift build "${swiftpm[@]}" --target "$runtime"
        fi
        ;;
esac
