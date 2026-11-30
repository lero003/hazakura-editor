#!/usr/bin/env bash
set -euo pipefail

runtime=HazakuraNextCoreAIRuntime
worker=HazakuraNextCoreAIWorker
target=$runtime
mode=build
probe_root=
usage() {
    printf 'Usage: %s [--target %s|%s | --test | --test-local-model /absolute/private/model-directory]\n' "$0" "$runtime" "$worker"
}
fail() {
    printf 'error: %s\n' "$1" >&2
    exit 1
}
case "$#:${1:-}" in
    0:) ;;
    1:--help|1:-h) usage; exit 0 ;;
    1:--test) mode=test ;;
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
if [[ "$mode" != build ]] && ! version_at_least "$(sw_vers -productVersion)" 27 2 0; then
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

swift package "${swiftpm[@]}" resolve
checkout="$scratch/checkouts/coreai-kit"
if [[ ! -d "$checkout/.git" || "$(CDPATH= cd -- "$checkout" && pwd -P)" != "$checkout" ]]; then
    fail 'Expected the resolved CoreAIKit checkout inside the isolated scratch directory.'
fi
"$repo/scripts/apply-core-ai-kit-provider-patch.sh" "$checkout"
for patch in "${patches[@]}"; do
    git -C "$checkout" apply --check "$patch"
    git -C "$checkout" apply "$patch"
done

case "$mode" in
    test)
        # Do not opt into real inference through the inherited environment.
        unset HAZAKURA_NEXT_CORE_AI_PROBE_ROOT
        swift test "${swiftpm[@]}"
        ;;
    probe)
        unset HAZAKURA_NEXT_CORE_AI_PROBE_ROOT
        test_ids=(
            LocalGemmaRewriteProbeTests/rewritesTheFixedFixtureUsingLocalWeights
            LocalGemmaRewriteProbeTests/rejectsTheFixedFixtureCutOffAtOneToken
            LocalGemmaRewriteProbeTests/retriesInAFreshProcessAfterObservingCancellationProbeExit
            LocalGemmaRewriteJobTests/rewritesATypedJobWithFixedLocalWeights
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
            HAZAKURA_NEXT_CORE_AI_PROBE_ROOT="$probe_root" swift test "${swiftpm[@]}" --skip-build \
                --filter "^HazakuraNextCoreAIRuntimeTests\\.$test_id"'\(\)/'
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
