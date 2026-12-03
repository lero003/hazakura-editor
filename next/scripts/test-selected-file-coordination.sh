#!/usr/bin/env bash
set -euo pipefail

if (( $# != 0 )) || [[ "$(uname -s)" != Darwin ]]; then
    printf 'Run the local synthetic probe on macOS with no arguments.\n' >&2
    exit 2
fi

project="$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
root="$project/.build"
[[ ! -L "$root" ]]
umask 077
mkdir -p "$root"
work="$(mktemp -d "$root/selected-file-coordination.XXXXXX")"
app="$work/SelectedFileCoordinationProbe.app"
bin="$app/Contents/MacOS/SelectedFileCoordinationProbe"
plist="$app/Contents/Info.plist"
id=dev.hazakura.editor.next.coordinated-read-probe.dev
marker="$work/outside.marker"
mkdir -p "$app/Contents/MacOS" "$work/modules"

# Only the shared reader and the synthetic probe; no SwiftPM, providers, GUI, or credentials.
/usr/bin/xcrun --sdk macosx swiftc -swift-version 6 -strict-concurrency=complete \
    -target "$(uname -m)-apple-macosx26.0" -package-name HazakuraP0Probe -module-cache-path "$work/modules" \
    "$project/Sources/HazakuraNextCore/SelectedFileURL.swift" \
    "$project/Sources/HazakuraNextCore/SelectedFileBytes.swift" \
    "$project/Sources/HazakuraNextCore/SelectedTextFile.swift" \
    "$project/scripts/probe-selected-file-coordination.swift" -o "$bin"

/usr/bin/plutil -create xml1 "$plist"
/usr/bin/plutil -insert CFBundleIdentifier -string "$id" "$plist"
/usr/bin/plutil -insert CFBundleExecutable -string SelectedFileCoordinationProbe "$plist"
/usr/bin/plutil -insert CFBundlePackageType -string APPL "$plist"
/usr/bin/plutil -insert LSBackgroundOnly -bool YES "$plist"
cat > "$work/probe.entitlements" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>com.apple.security.app-sandbox</key><true/></dict></plist>
PLIST
/usr/bin/codesign --force --sign - --identifier "$id" --entitlements "$work/probe.entitlements" "$app"
/usr/bin/codesign --verify --strict -R="identifier \"$id\"" "$app"
/usr/bin/codesign --display --entitlements :- "$app" > "$work/signed-entitlements.plist" 2>/dev/null

printf 'P0 outside synthetic marker\n' > "$marker"
/usr/bin/python3 -I -B -S - "$bin" "$marker" "$work/signed-entitlements.plist" <<'PY'
from pathlib import Path
import plistlib
import subprocess
import sys

program, marker_path, entitlements = sys.argv[1:]
assert plistlib.loads(Path(entitlements).read_bytes()) == {'com.apple.security.app-sandbox': True}
marker = Path(marker_path)
assert marker.read_bytes() == b'P0 outside synthetic marker\n'
try:
    run = subprocess.run([program, marker_path], env={}, stdin=subprocess.DEVNULL,
                         capture_output=True, timeout=15, check=False)
except subprocess.TimeoutExpired:
    sys.exit('Selected coordinated-read probe timed out.')
expected = b'Selected coordinated-read probe passed.\n'
if run.returncode != 0 or run.stdout != expected or run.stderr:
    sys.exit(f'Selected coordinated-read probe failed (status {run.returncode}, '
             f'stdout {len(run.stdout)} B, stderr {len(run.stderr)} B).')
assert marker.read_bytes() == b'P0 outside synthetic marker\n'
print(expected.decode().strip())
PY
