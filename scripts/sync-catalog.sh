#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Copies the server's generated extension catalogue into the app (one extension standard, section 7):
#
#   scripts/sync-catalog.sh SERVER_CHECKOUT          copy, then check
#   scripts/sync-catalog.sh --check SERVER_CHECKOUT  only check: the app's copies equal the server's
#
# What is copied (the server generates or owns each; never edit the app's copies by hand):
#   SERVER/connectors/catalog.json                              -> Sources/SuslikKit/Resources/connect/catalog.json
#   SERVER/connectors/enums.json                                -> Sources/SuslikKit/Resources/connect/enums.json
#   SERVER/tests/fixtures/extensions/api/extension.schema.json  -> Tests/SuslikKitTests/Fixtures/connect/extension.schema.json
#   SERVER/tests/fixtures/extensions/api/logins.json            -> Tests/SuslikKitTests/Fixtures/connect/logins.json
#
# It fails when a copy differs from the server's (--check), or when the copies are not what the Kit reads: catalogue
# version 1 with extensions, accounts and destinations; enums.json's sign-in kinds, facets, states and roles exactly
# the raw values of Extensions.swift's enums, in order (a new kind on the server needs its case, and its block in the
# apps, before the app takes the catalogue); the shape fixture's enums equal to enums.json.
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
check_only=0
if [ "${1:-}" = "--check" ]; then check_only=1; shift; fi
[ $# -eq 1 ] || { echo "usage: $0 [--check] SERVER_CHECKOUT" >&2; exit 2; }
SERVER=$1
KIT="$ROOT/Sources/SuslikKit/Resources/connect"
TEST="$ROOT/Tests/SuslikKitTests/Fixtures/connect"

pairs="connectors/catalog.json:$KIT/catalog.json
connectors/enums.json:$KIT/enums.json
tests/fixtures/extensions/api/extension.schema.json:$TEST/extension.schema.json
tests/fixtures/extensions/api/logins.json:$TEST/logins.json"

failed=0
for p in $pairs; do
  from="$SERVER/${p%%:*}" to="${p#*:}"
  [ -f "$from" ] || { echo "missing in the server checkout: ${p%%:*}" >&2; exit 2; }
  if [ "$check_only" = 1 ]; then
    if ! cmp -s "$from" "$to"; then echo "differs from the server's ${p%%:*}: ${to#"$ROOT"/}" >&2; failed=1; fi
  else
    mkdir -p "$(dirname "$to")"
    cp "$from" "$to"
    echo "copied ${p%%:*} -> ${to#"$ROOT"/}"
  fi
done

python3 - "$KIT/catalog.json" "$KIT/enums.json" "$TEST/extension.schema.json" "$ROOT/Sources/SuslikKit/Extensions.swift" <<'PY' || failed=1
import json, re, sys
catalog, enums, shape = (json.load(open(p)) for p in sys.argv[1:4])
src = open(sys.argv[4]).read()
bad = []
if catalog.get("v") != 1:
    bad.append(f"catalog.json: version {catalog.get('v')!r}, the app reads version 1")
for k in ("extensions", "accounts", "destinations"):
    if not isinstance(catalog.get(k), list):
        bad.append(f"catalog.json: no {k} list")

def raw_values(swift_enum):
    """The raw values of `enum <name>: String, WireKind` in its order, up to its `case unknown`."""
    m = re.search(r"enum " + swift_enum + r": String, WireKind \{(.*?)case unknown", src, re.S)
    if not m:
        return None
    out = []
    for line in re.findall(r"^\s*case (.+)$", m.group(1), re.M):
        for item in line.split(","):
            item = item.strip()
            if not item:
                continue
            explicit = re.match(r'`?(\w+)`?\s*=\s*"([^"]*)"$', item)
            out.append(explicit.group(2) if explicit else item.strip("`"))
    return out

for name, swift in (("authKind", "Kind"), ("facet", "Facet"), ("state", "ExtState"), ("role", "Role")):
    have = raw_values(swift)
    if have != enums.get(name):
        bad.append(f"enums.json {name} {enums.get(name)} is not Extensions.swift's {swift} {have}")
    if shape["$defs"][name]["enum"] != enums.get(name):
        bad.append(f"extension.schema.json {name} differs from enums.json")
for b in bad:
    print(b, file=sys.stderr)
sys.exit(1 if bad else 0)
PY
[ "$failed" = 0 ] && echo "catalogue: in step with the server"
exit "$failed"
