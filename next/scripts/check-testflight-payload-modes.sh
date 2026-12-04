#!/usr/bin/env bash
set -euo pipefail

# Check installed permissions, not the build user's access to the staging area.
fail() { printf 'TestFlight payload permissions: %s\n' "$1" >&2; exit 1; }
check_tree() {
    local path="$1" mode child attributes
    [[ ! -L "$path" ]] || fail "unexpected symbolic link: $path"
    attributes="$(/usr/bin/xattr -s "$path")" || fail "cannot inspect extended attributes: $path"
    if /usr/bin/grep -Fxq com.apple.quarantine <<< "$attributes"; then
        if [[ "$action" == --prepare-app ]]; then
            /usr/bin/xattr -sd com.apple.quarantine "$path" || fail "cannot remove staged quarantine: $path"
        else
            fail "com.apple.quarantine is not permitted in the package: $path"
        fi
    fi
    mode="$(/usr/bin/stat -f '%Lp' "$path")" || fail "cannot inspect: $path"
    if [[ -d "$path" ]]; then
        [[ "$mode" == *[57] ]] || fail "directory must allow read and search for other users ($mode): $path"
        for child in "$path"/*; do check_tree "$child"; done
    elif [[ -f "$path" ]]; then
        [[ "$mode" == *[4567] ]] || fail "file must allow read for other users ($mode): $path"
    else
        fail "unexpected payload entry: $path"
    fi
}

[[ $# == 2 ]] || fail 'expected --prepare-app APP, --app APP or --bom BOM'
action="$1"
case "$action" in
    --prepare-app|--app)
        [[ -d "$2" ]] || fail 'missing application directory'
        shopt -s dotglob nullglob
        check_tree "$2"
        ;;
    --bom)
        # Check the archived modes directly as well: extraction can change metadata.
        # The BOM root marker is not part of the installed .app.
        LC_ALL=C /usr/bin/lsbom -p fm "$2" | /usr/bin/awk -F '\t' '
            $1 == "." && $2 == "0" && NF == 2 { next }
            NF == 2 && ($2 ~ /^40[0-7][0-7][57]$/ || $2 ~ /^100[0-7][0-7][4567]$/) { count++; next }
            { print "TestFlight payload permissions: unreadable or unexpected BOM entry: " $0 > "/dev/stderr"; bad = 1 }
            END { exit (bad || !count) }
        ' || fail 'package BOM does not grant non-root access'
        ;;
    *) fail 'expected --prepare-app APP, --app APP or --bom BOM' ;;
esac
