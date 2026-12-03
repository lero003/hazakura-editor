#!/usr/bin/env bash
set -euo pipefail
if (( $# != 0 )) || [[ "$(uname -s)" != Darwin ]]; then
    printf 'Run the synthetic APFS image probe on macOS with no arguments.\n' >&2
    exit 2
fi
project="$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
root="$project/.build"
[[ ! -L "$root" ]]
umask 077
mkdir -p "$root"
work="$(mktemp -d "$root/p0-local-media.XXXXXX")"
mount="$work/apfs"
image="$work/apfs.sparseimage"
mkdir "$mount" "$work/modules"
[[ "$(realpath "$mount")" == "$mount" && "$(realpath "$work")" == "$work" ]]

/usr/bin/xcrun --sdk macosx swiftc -swift-version 6 -strict-concurrency=complete -whole-module-optimization \
    -target "$(uname -m)-apple-macosx26.0" -package-name HazakuraP0Probe -module-cache-path "$work/modules" \
    "$project/Sources/HazakuraNextCore/"*.swift "$project/scripts/probe-local-image-file-access.swift" -o "$work/probe"
/usr/bin/hdiutil create -size 96m -type SPARSE -fs APFS -volname HazakuraProbeAPFS "$image"

active=0
unmount_fixture() {
    if (( active == 1 )); then
        # Check the recorded attachment still names the intended path and device.
        /usr/bin/hdiutil info -plist | /usr/bin/python3 -I -B -S -c '
import os, plistlib, sys
image, mount, original = sys.argv[1:]
with open(original, "rb") as f:
    attached = [r["dev-entry"] for r in plistlib.load(f)["system-entities"] if r.get("mount-point") == mount]
current = [r["dev-entry"] for x in plistlib.loads(sys.stdin.buffer.read())["images"] if x.get("image-path") == image
           for r in x["system-entities"] if r.get("mount-point") == mount]
assert len(attached) == 1 and attached == current and os.path.ismount(mount) and not os.path.islink(mount)
' "$image" "$mount" "$work/attach.plist" || return 1
        /usr/bin/hdiutil detach "$mount" || return 1
        active=0
    fi
}
trap 'rc=$?; if ! unmount_fixture; then printf "Could not safely detach the owned APFS test image.\n" >&2; rc=1; fi; exit "$rc"' EXIT
attach_fixture() {
    /usr/bin/hdiutil attach -plist -nobrowse -noautoopen -mountpoint "$mount" "$@" "$image" > "$work/attach.plist"
    active=1
    /usr/bin/python3 -I -B -S - "$work/attach.plist" "$mount" <<'PY'
import os, plistlib, sys
with open(sys.argv[1], 'rb') as f:
    points = [x['mount-point'] for x in plistlib.load(f)['system-entities'] if 'mount-point' in x]
assert points == [sys.argv[2]] and os.path.ismount(sys.argv[2]) and not os.path.islink(sys.argv[2])
PY
}

attach_fixture -owners on
printf '# Synthetic\n' > "$mount/selected.md"
printf '# Unselected\n' > "$mount/unselected.md"
unmount_fixture

run_probe() {
    /usr/bin/python3 -I -B -S - "$work/probe" "$1" "$mount" <<'PY'
import re, subprocess, sys
expected = {
    'apfs-ro': b'apfs-ro read=ok original=accessDenied first=accessDenied\n',
    'apfs-ignore-ownership': b'apfs-ignore-ownership read=ok original=shared-accessDenied first=accessDenied\n',
    'apfs-rw': b'apfs-rw read=ok original=saved first=saved\n',
}[sys.argv[2]]
try:
    result = subprocess.run(sys.argv[1:], stdin=subprocess.DEVNULL, capture_output=True, timeout=20, check=False)
except subprocess.TimeoutExpired:
    sys.exit('Synthetic APFS file access probe timed out.')
if result.returncode != 0 or result.stdout != expected or result.stderr:
    for payload in (result.stdout, result.stderr):
        if re.fullmatch(rb'[A-Za-z0-9= .:-]{1,160}\n', payload):
            print(payload.decode().strip(), file=sys.stderr)
    sys.exit('Synthetic APFS probe did not match the expected typed results.')
print(expected.decode().strip())
PY
}

attach_fixture -owners on -readonly
ro_original="$(/usr/bin/stat -f '%i:%m:%c:%z' "$mount/selected.md")"
ro_sibling="$(/usr/bin/stat -f '%i:%m:%c:%z' "$mount/unselected.md")"
run_probe apfs-ro
[[ "$(/usr/bin/stat -f '%i:%m:%c:%z' "$mount/selected.md")" == "$ro_original" ]]
[[ "$(/usr/bin/stat -f '%i:%m:%c:%z' "$mount/unselected.md")" == "$ro_sibling" ]]
cmp -s "$mount/selected.md" <(printf '# Synthetic\n')
cmp -s "$mount/unselected.md" <(printf '# Unselected\n')
[[ ! -e "$mount/copy.md" && ! -L "$mount/copy.md" ]]
unmount_fixture

attach_fixture -owners off
run_probe apfs-ignore-ownership
cmp -s "$mount/selected.md" <(printf '# Synthetic\n')
cmp -s "$mount/unselected.md" <(printf '# Unselected\n')
[[ ! -e "$mount/copy.md" && ! -L "$mount/copy.md" ]]
unmount_fixture

attach_fixture -owners on
run_probe apfs-rw
cmp -s "$mount/selected.md" <(printf '# Synthetic edited\n')
cmp -s "$mount/unselected.md" <(printf '# Unselected\n')
cmp -s "$mount/copy.md" <(printf '# First save\n')
unmount_fixture
