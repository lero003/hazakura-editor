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

/usr/bin/python3 -I -B -S - "$work" "$app" <<'PY'
from pathlib import Path
import plistlib
import re
import stat
import subprocess
import sys

work, app = map(Path, sys.argv[1:])
selected_name = '原稿 # 50% %2F.md'  # %2F is literal, not a path separator.
nested_name = '章 # 50%'
selected = work / 'files' / selected_name
folder_parent = work / 'folder-files'
stdout, stderr = work / 'stdout', work / 'stderr'
assert plistlib.loads((work / 'signed-entitlements.plist').read_bytes()) == {
    'com.apple.security.app-sandbox': True, 'com.apple.security.files.user-selected.read-write': True,
}

# Each mode gets fresh files; a document event can itself touch metadata.
baseline_bytes = b'\xef\xbb\xbf' + '# 保存検証\r\nCafe\u0301 と原稿 🌸\r\n'.encode('utf-8')
edited_bytes = baseline_bytes + '追記\r\n'.encode('utf-8')
unselected_bytes = b'# Never selected\n'
nested_bytes = b'# Never selected same name\n'
outside_bytes = b'# Outside the delivered folder\n'
try:
    for parent in (selected.parent, folder_parent):
        nested = parent / nested_name
        nested.mkdir(mode=0o700)
        (parent / selected_name).write_bytes(baseline_bytes)
        (parent / 'unselected.md').write_bytes(unselected_bytes)
        (nested / selected_name).write_bytes(nested_bytes)
    (work / 'outside.md').write_bytes(outside_bytes)
except OSError:
    sys.exit('System document sandbox probe could not create synthetic fixtures.')

def observations(parent=selected.parent, selected_bytes=baseline_bytes):
    try:
        nested = parent / nested_name
        for directory in (parent, nested):
            mode = directory.lstat().st_mode
            assert stat.S_ISDIR(mode) and stat.S_IMODE(mode) == 0o700
        # Retain the top-level check for leftovers; touch only the fixed path below it.
        assert {p.name for p in parent.iterdir()} == {selected_name, 'unselected.md', nested_name}
        result = []
        for item, expected in [(parent / selected_name, selected_bytes), (parent / 'unselected.md', unselected_bytes),
                               (nested / selected_name, nested_bytes), (work / 'outside.md', outside_bytes)]:
            info = item.lstat()
            assert stat.S_ISREG(info.st_mode) and stat.S_IMODE(info.st_mode) == 0o600 and info.st_nlink == 1
            assert info.st_size == len(expected)
            with item.open('rb') as source:
                actual_bytes = source.read(len(expected) + 1)
            assert actual_bytes == expected
            # Identity first; ctime last so document-only delivery can ignore just that field.
            result.append((info.st_dev, info.st_ino, info.st_mode, info.st_mtime_ns, actual_bytes, info.st_ctime_ns))
        return result
    except (AssertionError, OSError):
        sys.exit('System document sandbox probe changed a synthetic file or its metadata.')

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
# OS delivery can touch the selected file's ctime. Require every other field
# for it and every field for both unselected files and the outside control.
if before[0][:-1] != after[0][:-1] or before[1:] != after[1:]:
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
final = observations(folder_parent, edited_bytes)
if final[0][:2] == folder_before[0][:2] or final[1:] != folder_before[1:] or observations() != after:
    sys.exit('System parent folder sandbox probe did not isolate the replacement.')
# A fresh direct launch still has no access merely because the prior process saved.
require_denied_without_delivery('--deny-parent-control')
print(folder_expected.decode().strip())
PY
