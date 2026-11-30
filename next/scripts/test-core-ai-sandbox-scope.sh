#!/usr/bin/env bash
set -euo pipefail

if (( $# != 0 )) || [[ "$(uname -m)" != arm64 ]]; then
    printf 'Run with no arguments on Apple Silicon macOS.\n' >&2
    exit 2
fi

project="$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
product=HazakuraNextCoreAISandboxProbe
host_id=dev.hazakura.editor.next.core-ai.sandbox-probe.dev
worker_id="$host_id.worker"
root="$project/.build"
[[ ! -L "$root" ]]
umask 077
mkdir -p "$root"
work="$(mktemp -d "$root/core-ai-sandbox-scope.XXXXXX")"
app="$work/Hazakura Next Core AI Sandbox Probe.app"
host="$app/Contents/MacOS/$product"
worker="$app/Contents/MacOS/HazakuraNextCoreAIWorker"
outside="$work/outside.marker"
plist="$app/Contents/Info.plist"

# Separate graph and scratch area; neither the real model nor the editor is built.
unset HAZAKURA_NEXT_CORE_AI_RUNTIME_BUILD HAZAKURA_NEXT_CORE_AI_SERVICE_ASSEMBLY
export HAZAKURA_NEXT_CORE_AI_SANDBOX_PROBE=1
swiftpm=(--package-path "$project" --scratch-path "$work/scratch" --manifest-cache none)
swift build "${swiftpm[@]}" --product "$product" >&2
products="$(swift build "${swiftpm[@]}" --show-bin-path)"
[[ "$products" == "$work/scratch/"* && -f "$products/$product" ]]
mkdir -p "$app/Contents/MacOS"
install -m 755 "$products/$product" "$host"
install -m 755 "$products/$product" "$worker"
plutil -create xml1 "$plist"
plutil -insert CFBundleIdentifier -string "$host_id" "$plist"
plutil -insert CFBundleExecutable -string "$product" "$plist"
plutil -insert CFBundlePackageType -string APPL "$plist"
plutil -insert LSBackgroundOnly -bool YES "$plist"

codesign --force --sign - --identifier "$worker_id" \
    --entitlements "$project/Resources/CoreAIWorker.entitlements" "$worker" >&2
codesign --force --sign - --identifier "$host_id" \
    --entitlements "$project/Resources/CoreAIProbe.entitlements" "$app" >&2
codesign --verify --strict --deep "$app"
for item in host worker; do
    if [[ "$item" == host ]]; then
        binary="$app"
        identifier="$host_id"
    else
        binary="$worker"
        identifier="$worker_id"
    fi
    codesign --verify --strict -R="identifier \"$identifier\"" "$binary"
    codesign --display --entitlements :- "$binary" > "$work/$item-entitlements.plist" 2>/dev/null
    python3 - "$item" "$work/$item-entitlements.plist" <<'PY'
import plistlib
import sys

role, path = sys.argv[1:]
expected = {"com.apple.security.app-sandbox"}
if role == "worker":
    expected.add("com.apple.security.inherit")
with open(path, "rb") as stream:
    actual = plistlib.load(stream)
if actual.keys() != expected or any(value is not True for value in actual.values()):
    sys.exit("Unexpected sandbox probe entitlements.")
PY
done

# Positive control: the calling shell can read this regular same-UID marker.
printf '%s\n' 'outside synthetic marker' > "$outside"
cmp -s "$outside" <(printf '%s\n' 'outside synthetic marker')
# Launch only the compiled synthetic fixture, not the normal app or the XPC service.
# The fixture verifies its remapped sandbox home before writing a marker there.
output="$(/usr/bin/env -i "$host" "$outside")"
if [[ "$output" != 'Core AI sandbox scope probe passed.' ]]; then
    printf 'Unexpected result from the sandbox scope probe.\n' >&2
    exit 1
fi
cmp -s "$outside" <(printf '%s\n' 'outside synthetic marker')
printf '%s\n' "$output"
