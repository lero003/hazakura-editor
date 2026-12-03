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
mkdir -p "$app/Contents/MacOS" "$work/modules" "$work/files" "$work/folder-files"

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

# Each mode gets fresh files; a document event can itself touch metadata.
for folder in files folder-files; do
    printf '# Synthetic\n' > "$work/$folder/selected.md"
    printf '# Never selected\n' > "$work/$folder/unselected.md"
done
printf '# Outside the delivered folder\n' > "$work/outside.md"
/usr/bin/python3 -I -B -S - "$work" "$app" <<'PY'
from pathlib import Path
import plistlib
import re
import stat
import subprocess
import sys

work, app = map(Path, sys.argv[1:])
selected = work / 'files' / 'selected.md'
folder_parent = work / 'folder-files'
stdout, stderr = work / 'stdout', work / 'stderr'
assert plistlib.loads((work / 'signed-entitlements.plist').read_bytes()) == {
    'com.apple.security.app-sandbox': True, 'com.apple.security.files.user-selected.read-write': True,
}

def observations(parent=selected.parent, selected_bytes=b'# Synthetic\n'):
    assert sorted(p.name for p in parent.iterdir()) == ['selected.md', 'unselected.md']
    assert stat.S_IMODE(parent.stat().st_mode) == 0o700
    result = []
    for item, expected in [(parent / 'selected.md', selected_bytes), (parent / 'unselected.md', b'# Never selected\n'),
                           (work / 'outside.md', b'# Outside the delivered folder\n')]:
        info = item.lstat()
        assert stat.S_ISREG(info.st_mode) and stat.S_IMODE(info.st_mode) == 0o600 and info.st_nlink == 1
        assert item.read_bytes() == expected
        result.append((info.st_dev, info.st_ino, info.st_ctime_ns, info.st_mtime_ns))
    return result

def require_denied_without_delivery(mode='--deny-control'):
    try:
        control = subprocess.run([str(app / 'Contents/MacOS/DocumentProbe'), mode], env={},
                                 stdin=subprocess.DEVNULL, capture_output=True, timeout=8, check=False)
    except subprocess.TimeoutExpired:
        sys.exit('Unselected document sandbox control timed out.')
    if control.returncode != 0 or control.stdout != b'Unselected document sandbox control passed.\n' or control.stderr:
        sys.exit('Unselected document sandbox control did not confirm access denial.')

before = observations()
# Same signed app and same target before the OS has delivered a document event.
require_denied_without_delivery()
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
if before[0][:2] != after[0][:2] or before[0][3] != after[0][3] or before[1:] != after[1:]:
    sys.exit('System document sandbox probe changed a synthetic file or its metadata.')
expected = b'System document sandbox probe passed.\n'
if run.returncode != 0 or not stdout.is_file() or stdout.read_bytes() != expected:
    reason = stderr.read_bytes() if stderr.is_file() else b''
    if re.fullmatch(rb'System document sandbox probe failed: [a-zA-Z0-9-]{1,40}\.\n', reason):
        sys.exit(reason.decode().strip())
    sys.exit('System document sandbox probe did not confirm the document event.')
print(expected.decode().strip())

# Use a second process with an explicit directory delivery, not a broader entitlement.
folder_stdout, folder_stderr = work / 'folder.stdout', work / 'folder.stderr'
folder_before = observations(folder_parent)
require_denied_without_delivery('--deny-parent-control')
try:
    run = subprocess.run(['/usr/bin/open', '-n', '-g', '-j', '-W', '-a', str(app),
                          '--stdout', str(folder_stdout), '--stderr', str(folder_stderr),
                          str(folder_parent), '--args', '--folder-control'],
                         stdin=subprocess.DEVNULL, capture_output=True, timeout=20, check=False)
except subprocess.TimeoutExpired:
    sys.exit('System parent folder sandbox probe timed out.')
folder_expected = b'System parent folder sandbox probe passed.\n'
if run.returncode != 0 or not folder_stdout.is_file() or folder_stdout.read_bytes() != folder_expected:
    reason = folder_stderr.read_bytes() if folder_stderr.is_file() else b''
    if re.fullmatch(rb'System document sandbox probe failed: [a-zA-Z0-9-]{1,40}\.\n', reason):
        sys.exit(reason.decode().strip())
    sys.exit('System parent folder sandbox probe did not verify an original save.')
final = observations(folder_parent, b'# Synthetic edited\n')
if final[0][:2] == folder_before[0][:2] or final[1:] != folder_before[1:] or observations() != after:
    sys.exit('System parent folder sandbox probe did not isolate the replacement.')
# A fresh direct launch still has no access merely because the prior process saved.
require_denied_without_delivery('--deny-parent-control')
print(folder_expected.decode().strip())
PY
