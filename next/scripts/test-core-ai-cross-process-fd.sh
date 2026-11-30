#!/usr/bin/env bash
set -euo pipefail

if (( $# != 0 )) || [[ "$(uname -m)" != arm64 ]]; then
    printf 'Run with no arguments on Apple Silicon macOS.\n' >&2
    exit 2
fi

project="$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
root="$project/.build"
[[ ! -L "$root" ]]
umask 077
mkdir -p "$root"
work="$(mktemp -d "$root/core-ai-fd-sandbox.XXXXXX")"
app="$work/Hazakura Next Core AI FD Sandbox Probe.app"
host_id=dev.hazakura.editor.next.fd-sandbox-probe.dev
service_id=dev.hazakura.editor.next.fd-sandbox-probe.service.dev
service="$app/Contents/XPCServices/$service_id.xpc"
executable=CoreAIFDSandboxProbe
host="$app/Contents/MacOS/$executable"

# No product targets, model dependencies, or distribution identities.
mkdir -p "$app/Contents/MacOS" "$service/Contents/MacOS"
for role in host service; do
    if [[ "$role" == host ]]; then
        plist="$app/Contents/Info.plist"
        identifier="$host_id"
        type=APPL
    else
        plist="$service/Contents/Info.plist"
        identifier="$service_id"
        type='XPC!'
    fi
    plutil -create xml1 "$plist"
    plutil -insert CFBundleIdentifier -string "$identifier" "$plist"
    plutil -insert CFBundleExecutable -string "$executable" "$plist"
    plutil -insert CFBundlePackageType -string "$type" "$plist"
    if [[ "$role" == host ]]; then
        plutil -insert LSBackgroundOnly -bool YES "$plist"
    else
        plutil -insert XPCService -xml '<dict><key>ServiceType</key><string>Application</string></dict>' "$plist"
    fi
done

xcrun swiftc -swift-version 6 -parse-as-library -target arm64-apple-macos26.0 \
    "$project/scripts/core-ai-fd-sandbox-probe.swift" -o "$host"
install -m 755 "$host" "$service/Contents/MacOS/$executable"
entitlements="$project/Resources/CoreAIProbe.entitlements"
codesign --force --sign - --identifier "$service_id" --entitlements "$entitlements" "$service" >&2
codesign --force --sign - --identifier "$host_id" --entitlements "$entitlements" "$app" >&2
codesign --verify --strict --deep "$app"
for role in host service; do
    if [[ "$role" == host ]]; then
        bundle="$app"
        identifier="$host_id"
    else
        bundle="$service"
        identifier="$service_id"
    fi
    codesign --verify --strict -R="identifier \"$identifier\"" "$bundle"
    codesign --display --entitlements :- "$bundle" 2>/dev/null | python3 -c '
import plistlib
import sys
value = plistlib.loads(sys.stdin.buffer.read())
if value.keys() != {"com.apple.security.app-sandbox"} or value["com.apple.security.app-sandbox"] is not True:
    sys.exit("Unexpected sandbox probe entitlements.")'
done

# Run only the dedicated fixture host. This does not launch the editor or use user documents.
python3 - "$host" <<'PY'
import subprocess
import sys

try:
    result = subprocess.run([sys.argv[1]], env={}, capture_output=True, timeout=15)
except subprocess.TimeoutExpired:
    sys.exit("Core AI cross-process FD probe timed out.")
expected = b"Core AI cross-process sandbox FD probe passed.\n"
if result.returncode != 0 or result.stdout != expected:
    sys.stderr.buffer.write(result.stderr)
    sys.exit("Core AI cross-process FD probe did not confirm both access boundaries.")
sys.stdout.buffer.write(expected)
PY
