#!/usr/bin/env bash
set -euo pipefail

if (( $# != 0 )) || [[ "$(uname -s)" != Darwin ]]; then
    printf 'Run the synthetic OS document probe on macOS with no arguments.\n' >&2
    exit 2
fi

project="$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
root="$project/.build"
[[ ! -L "$root" ]]
umask 077
mkdir -p "$root"
work="$(mktemp -d "$root/system-document-sandbox.XXXXXX")"
app="$work/DocumentProbe.app"
bin="$app/Contents/MacOS/DocumentProbe"
plist="$app/Contents/Info.plist"
id=dev.hazakura.editor.next.os-document-probe.dev
mkdir -p "$app/Contents/MacOS" "$work/modules" "$work/files"

/usr/bin/xcrun --sdk macosx swiftc -swift-version 6 -strict-concurrency=complete -whole-module-optimization \
    -target "$(uname -m)-apple-macosx26.0" -package-name HazakuraP0Probe -module-cache-path "$work/modules" \
    "$project/Sources/HazakuraNextCore/"*.swift \
    "$project/scripts/probe-system-document-sandbox.swift" -o "$bin"
/usr/bin/plutil -create xml1 "$plist"
/usr/bin/plutil -insert CFBundleIdentifier -string "$id" "$plist"
/usr/bin/plutil -insert CFBundleExecutable -string DocumentProbe "$plist"
/usr/bin/plutil -insert CFBundlePackageType -string APPL "$plist"
/usr/bin/plutil -insert LSBackgroundOnly -bool YES "$plist"
cat > "$work/probe.entitlements" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>com.apple.security.app-sandbox</key><true/>
<key>com.apple.security.files.user-selected.read-write</key><true/>
</dict></plist>
PLIST
/usr/bin/codesign --force --sign - --identifier "$id" --entitlements "$work/probe.entitlements" "$app"
/usr/bin/codesign --verify --strict -R="identifier \"$id\"" "$app"
/usr/bin/codesign --display --entitlements :- "$app" > "$work/signed-entitlements.plist" 2>/dev/null

printf '# Synthetic\n' > "$work/files/selected.md"
printf '# Never selected\n' > "$work/files/unselected.md"
/usr/bin/python3 -I -B -S - "$work" "$app" <<'PY'
from pathlib import Path
import plistlib
import re
import stat
import subprocess
import sys

work, app = map(Path, sys.argv[1:])
selected = work / 'files' / 'selected.md'
unselected = work / 'files' / 'unselected.md'
stdout, stderr = work / 'stdout', work / 'stderr'
assert plistlib.loads((work / 'signed-entitlements.plist').read_bytes()) == {
    'com.apple.security.app-sandbox': True, 'com.apple.security.files.user-selected.read-write': True,
}

def observations():
    assert sorted(p.name for p in selected.parent.iterdir()) == ['selected.md', 'unselected.md']
    assert stat.S_IMODE(selected.parent.stat().st_mode) == 0o700
    result = []
    for item, expected in [(selected, b'# Synthetic\n'), (unselected, b'# Never selected\n')]:
        info = item.lstat()
        assert stat.S_ISREG(info.st_mode) and stat.S_IMODE(info.st_mode) == 0o600 and info.st_nlink == 1
        assert item.read_bytes() == expected
        result.append((info.st_dev, info.st_ino, info.st_ctime_ns, info.st_mtime_ns))
    return result

before = observations()
# Same signed app and same target before the OS has delivered a document event.
try:
    control = subprocess.run([str(app / 'Contents/MacOS/DocumentProbe'), '--deny-control'], env={},
                             stdin=subprocess.DEVNULL, capture_output=True, timeout=8, check=False)
except subprocess.TimeoutExpired:
    sys.exit('Unselected document sandbox control timed out.')
if control.returncode != 0 or control.stdout != b'Unselected document sandbox control passed.\n' or control.stderr:
    sys.exit('Unselected document sandbox control did not confirm access denial.')
# LaunchServices submits only the selected document to this background synthetic app.
# The process has its own shorter watchdog; -W waits for that same app to quit.
try:
    run = subprocess.run(['/usr/bin/open', '-n', '-g', '-j', '-W', '-a', str(app),
                          '--stdout', str(stdout), '--stderr', str(stderr), str(selected)],
                         stdin=subprocess.DEVNULL, capture_output=True, timeout=20, check=False)
except subprocess.TimeoutExpired:
    sys.exit('System document sandbox probe timed out.')
after = observations()
# OS delivery can touch the selected file's ctime. Require stable identity,
# modification time, and bytes for it, and all fields for the unselected sibling.
if before[0][:2] != after[0][:2] or before[0][3] != after[0][3] or before[1] != after[1]:
    sys.exit('System document sandbox probe changed a synthetic file or its metadata.')
expected = b'System document sandbox probe passed.\n'
if run.returncode != 0 or not stdout.is_file() or stdout.read_bytes() != expected:
    reason = stderr.read_bytes() if stderr.is_file() else b''
    if re.fullmatch(rb'System document sandbox probe failed: [a-zA-Z0-9-]{1,40}\.\n', reason):
        sys.exit(reason.decode().strip())
    sys.exit('System document sandbox probe did not confirm the document event.')
print(expected.decode().strip())
PY
