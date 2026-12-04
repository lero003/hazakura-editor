"""Collect redistribution notices from the checkouts used for the signed Core AI worker."""
import json
from pathlib import Path
import sys

lock, checkouts = map(Path, sys.argv[1:])
packages = {path.name.lower(): path for path in checkouts.iterdir() if path.is_dir()}
print("Core AI — ライセンスと謝辞 / Licenses and acknowledgements")
print("Gemma 4 E4B is based on Google DeepMind's Gemma 4, licensed under Apache 2.0.")
print("The downloaded model pack includes its own license and conversion notice.")
print("Hazakura Editor includes local modifications to CoreAIKit for on-device inference.")
for pin in json.loads(lock.read_text())["pins"]:
    name = pin["identity"]
    package = packages[name]
    licenses = sorted(path for path in package.iterdir()
                      if path.is_file() and path.stem.upper() in {"LICENSE", "COPYING"})
    if not licenses:
        raise SystemExit(f"Missing license for {name}")
    files = licenses + sorted(path for path in package.iterdir()
                              if path.is_file() and path.stem.upper() == "NOTICE")
    if name == "xgrammar":
        files += [package / "3rdparty/dlpack/LICENSE", package / "3rdparty/picojson/picojson.h"]
    print(f"\n{name} — {pin['state']['revision']}\n{pin['location']}")
    for path in files:
        content = path.read_text()
        if path.name == "picojson.h":
            content = content[:content.index("*/") + 2]
        print(f"\n{path.relative_to(package)}\n\n{content.strip()}")
