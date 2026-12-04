#!/usr/bin/env bash
# The macOS app-extension entry must land on Foundation's NSExtensionMain stub.
set -euo pipefail
binary=${1:?Supply the downloader executable}
read -r text_base entry_offset < <(xcrun otool -arch arm64 -l "$binary" | awk '
    $1 == "cmd" { segment = ""; command = $2 }
    command == "LC_SEGMENT_64" && $1 == "segname" { segment = $2 }
    segment == "__TEXT" && $1 == "vmaddr" { base = $2 }
    command == "LC_MAIN" && $1 == "entryoff" { entry = $2 }
    END { if (base && entry) print base, entry }
')
entry=$(printf '0x%016x' "$((text_base + entry_offset))")
if ! xcrun otool -arch arm64 -Iv "$binary" | awk -v entry="$entry" '
    $1 == entry && $NF == "_NSExtensionMain" { found = 1 }
    END { exit !found }
'; then
    echo 'Invalid downloader entry point. Expected the NSExtensionMain stub (90898).' >&2
    exit 1
fi
