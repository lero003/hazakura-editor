#!/usr/bin/env bash
set -euo pipefail
umask 022

project="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
resources="$1"
mkdir -p "$resources"
xcrun actool "$project/Resources/HazakuraEditor.icon" --compile "$resources" \
    --platform macosx --target-device mac --minimum-deployment-target 26.0 \
    --app-icon HazakuraEditor --output-partial-info-plist /dev/null
[[ -s "$resources/HazakuraEditor.icns" && -s "$resources/Assets.car" ]]
