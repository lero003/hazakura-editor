#!/usr/bin/env bash
set -eu
src="$(cd -- "$(dirname -- "$0")/../Resources" && pwd -P)"
dest="${1:?Pass the app Resources directory}"
install -d -m 755 "$dest" "$dest/ja.lproj" "$dest/en.lproj"
install -m 644 "$src/OKF.js" "$dest/"
for locale in ja en; do
    install -m 644 "$src/$locale.lproj/"*.strings "$dest/$locale.lproj/"
done
