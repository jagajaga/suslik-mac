#!/usr/bin/env bash
# Rebuilds Localizable.xcstrings from the strings the compiler finds in the code (Text, Button, String(localized:)...).
# Fails, listing them, when a string has no Russian yet: add it to scripts/strings-ru.py and run this again.
set -euo pipefail
cd "$(dirname "$0")/.."
T="$(mktemp -d)"
# SwiftPM extracts them itself (the target has a String Catalog): *.stringsdata next to the object files.
swift build --build-path "$T/build" --product Suslik >/dev/null 2>&1
python3 - "$T/build" "$T/keys.json" <<'PY'
import glob, json, sys
keys = set()
for f in glob.glob(sys.argv[1] + "/**/*.stringsdata", recursive=True):
    if "Tests" in f or "SuslikCheck" in f: continue
    for arr in json.load(open(f, encoding="utf-8")).get("tables", {}).values():
        keys.update(e["key"] for e in arr)
json.dump(sorted(keys), open(sys.argv[2], "w", encoding="utf-8"), ensure_ascii=False)
print(len(keys), "strings in the code")
PY
python3 scripts/strings-ru.py "$T/keys.json" Sources/Suslik/Resources/Localizable.xcstrings
rm -rf "$T"
