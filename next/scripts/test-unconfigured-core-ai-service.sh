#!/usr/bin/env bash
set -euo pipefail

usage() {
    printf 'Usage: bash %s\nRequires arm64 macOS 27.2+, the macOS 27.2+ SDK, Apple Swift 6.4.2+, and /usr/bin/python3.\n' "$0"
}
fail() {
    printf 'error: %s\n' "$1" >&2
    exit 1
}
case "$#:${1:-}" in
    0:) ;;
    1:--help|1:-h) usage; exit 0 ;;
    *) usage >&2; exit 2 ;;
esac

version_at_least() {
    local actual="$1" major="$2" minor="$3" patch="$4"
    [[ "$actual" =~ ^([0-9]+)\.([0-9]+)(\.([0-9]+))?$ ]] || return 1
    local a=$((10#${BASH_REMATCH[1]})) b=$((10#${BASH_REMATCH[2]})) c=$((10#${BASH_REMATCH[4]:-0}))
    (( a > major || (a == major && (b > minor || (b == minor && c >= patch))) ))
}

[[ "$(/usr/bin/uname -s)" == Darwin && "$(/usr/bin/uname -m)" == arm64 ]] || fail 'Run on arm64 macOS.'
version_at_least "$(/usr/bin/sw_vers -productVersion)" 27 2 0 || fail 'macOS 27.2 or newer is required.'
xcrun=(/usr/bin/xcrun --sdk macosx --toolchain XcodeDefault)
sdk_version="$("${xcrun[@]}" --show-sdk-version)" || fail 'Select an installed Apple developer toolchain and macOS SDK.'
version_at_least "$sdk_version" 27 2 0 || fail 'The macOS 27.2 SDK or newer is required.'
sdk="$("${xcrun[@]}" --show-sdk-path)"
swiftc="$("${xcrun[@]}" --find swiftc)"
swift_version="$("$swiftc" --version 2>/dev/null)" || fail 'Could not determine the Apple Swift compiler version.'
if [[ ! "$swift_version" =~ ^Apple\ Swift\ version\ ([0-9.]+)[[:space:]] ]] ||
    ! version_at_least "${BASH_REMATCH[1]}" 6 4 2; then
    fail 'Apple Swift 6.4.2 or newer is required.'
fi
[[ -x /usr/bin/python3 ]] || fail '/usr/bin/python3 is required for the timeout watchdog.'

project="$(CDPATH= cd -- "$(/usr/bin/dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
root="$project/.build"
[[ ! -L "$root" ]] || fail 'next/.build must not be a symbolic link.'
umask 077
/bin/mkdir -p "$root"
work="$(/usr/bin/mktemp -d "$root/core-ai-unconfigured.XXXXXX")"
cd -- "$work"
/bin/mkdir home tmp raw

service=HazakuraNextCoreAIService
service_id=dev.hazakura.editor.next.core-ai.service.dev
bundle="$work/$service_id.xpc"
raw="$work/raw/$service"
bundled="$bundle/Contents/MacOS/$service"
/bin/mkdir -p "$bundle/Contents/MacOS"
plist="$bundle/Contents/Info.plist"
# A bundle identity fixture, not a launchd service or an app payload.
/usr/bin/plutil -create xml1 "$plist"
/usr/bin/plutil -insert CFBundleIdentifier -string "$service_id" "$plist"
/usr/bin/plutil -insert CFBundleExecutable -string "$service" "$plist"
/usr/bin/plutil -insert CFBundlePackageType -string 'XPC!' "$plist"

isolated=(/usr/bin/env -i "HOME=$work/home" "CFFIXED_USER_HOME=$work/home" "TMPDIR=$work/tmp")
python=("${isolated[@]}" /usr/bin/python3 -I -B -S)
"${python[@]}" -c 'import resource, subprocess, tempfile' || fail 'A working /usr/bin/python3 is required.'
compile=("${isolated[@]}" "$swiftc" -sdk "$sdk" -target arm64-apple-macos27.2 -swift-version 6
    -module-cache-path "$work/module-cache")

# Compile the real core sources directly: no package resolution, runtime,
# worker, assets or signing step. The package name enables Swift package access.
compile+=(-package-name HazakuraNextCoreAIRuntime)
"${compile[@]}" -parse-as-library -module-name HazakuraNextCore \
    -emit-module -emit-module-path HazakuraNextCore.swiftmodule \
    -emit-library -static -whole-module-optimization -o libHazakuraNextCore.a \
    "$project/Sources/HazakuraNextCore/"*.swift

# Check what Foundation sees at the exact two executable paths before testing main.
/bin/cat > BundleIdentity.swift <<'SWIFT'
import Foundation
import HazakuraNextCore

let expected = CommandLine.arguments[1]
let identifier = Bundle.main.bundleIdentifier
let matches = expected.isEmpty
    ? identifier == nil
    : identifier == expected && expected == AssistCoreAIXPCServiceListener.serviceID
exit(matches ? 0 : 1)
SWIFT
"${compile[@]}" -I "$work" BundleIdentity.swift libHazakuraNextCore.a -o "$raw"
/bin/cp "$raw" "$bundled"
/bin/cat > check-exit.py <<'PY'
import os
import resource
import subprocess
import sys
import tempfile

mode, raw, bundled, service_id = sys.argv[1:]
# Bound even unexpected output; report only its size, not its contents.
resource.setrlimit(resource.RLIMIT_FSIZE, (4096, 4096))


def check(label, argv, expected_status, extra_env=None):
    env = dict(os.environ)  # The watchdog itself starts with only the scratch home and temp paths.
    env.update(extra_env or {})
    with tempfile.TemporaryFile() as stdout, tempfile.TemporaryFile() as stderr:
        try:
            result = subprocess.run(argv, env=env, stdin=subprocess.DEVNULL, stdout=stdout,
                                    stderr=stderr, timeout=5)
        except subprocess.TimeoutExpired:
            sys.exit(f"{label}: exact child killed at the 5-second timeout")
        out_size = os.fstat(stdout.fileno()).st_size
        err_size = os.fstat(stderr.fileno()).st_size
        if result.returncode != expected_status or out_size or err_size:
            sys.exit(f"{label}: expected exit {expected_status} and no output; "
                     f"got exit {result.returncode}, stdout={out_size} B, stderr={err_size} B")


if mode == "identity":
    check("bare Foundation bundle identity", [raw, ""], 0)
    check("fixture Foundation bundle identity", [bundled, service_id], 0)
else:
    # These are untrusted inputs only; no paths or objects are provisioned.
    missing_stage = os.path.join(os.getcwd(), "missing-stage")
    check("bare service", [raw], 78)
    check("matching .xpc bundle", [bundled], 78)
    check("matching .xpc bundle with bogus configuration",
          [bundled, "--asset-pack-id", "test.invalid", "--expected-version", "1",
           "--private-stage-parent", missing_stage], 78,
          {"HAZAKURA_NEXT_CORE_AI_SERVICE_ASSEMBLY": "1",
           "HAZAKURA_NEXT_CORE_AI_ASSET_PACK_ID": "test.invalid",
           "HAZAKURA_NEXT_CORE_AI_EXPECTED_VERSION": "1",
           "HAZAKURA_NEXT_CORE_AI_PRIVATE_STAGE_PARENT": missing_stage})
PY
"${python[@]}" check-exit.py identity "$raw" "$bundled" "$service_id"

"${compile[@]}" -parse-as-library -module-name "$service" -I "$work" -o "$raw" \
    "$project/Sources/$service/CoreAIServiceMain.swift" libHazakuraNextCore.a
/bin/cp "$raw" "$bundled"
"${python[@]}" check-exit.py service "$raw" "$bundled" "$service_id"
printf 'Unconfigured Core AI service: EX_CONFIG (78) with no output in all 3 direct launches.\n'
