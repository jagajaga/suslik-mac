#!/usr/bin/env bash
# Copy circles' protocol vectors from jagajaga/suslik (frontdesk/vectors/*.json, the bytes every implementation agrees
# on: frontdesk/PROTOCOL.md) into Tests/CirclesCoreTests/Vectors, and pin each copy's SHA-256 in Vectors/SOURCE.
# CirclesVectorCopyTests fails when a copy differs from what SOURCE pins; --check fails when SOURCE differs from the
# server's branch. Commit the result with the change that needs it.
#   scripts/sync-circles-vectors.sh            fetch and write the copies and SOURCE
#   scripts/sync-circles-vectors.sh --check    only compare with the server's branch (exit 1 when different, 2 unreachable)
# Source: $SUSLIK_SERVER_DIR (a local jagajaga/suslik checkout's working tree), else `gh api`, else (no gh, as on CI's
# Mac runners, or SUSLIK_VECTORS_GIT=1) a blobless shallow clone of the public repository. Ref: $SUSLIK_VECTORS_REF
# (default experimental; several, space-separated, until the circles branches land).
set -u
cd "$(dirname "$0")/.."
REPO=jagajaga/suslik
REF=${SUSLIK_VECTORS_REF:-experimental}
DIR=${SUSLIK_SERVER_DIR:-}
OUT=Tests/CirclesCoreTests/Vectors
check=0; [ "${1:-}" = "--check" ] && check=1
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT

# Until the circles branches land on experimental, the vectors live on more than one: REF may list several, and a
# later ref's copy of a file wins.
commit=""
for ref in $REF; do
  if [ -n "$DIR" ]; then
    for n in $(cd "$DIR/frontdesk/vectors" && ls *.json); do cp "$DIR/frontdesk/vectors/$n" "$tmp/$n"; done
    for n in core_words.json plural_vectors.json; do [ -f "$DIR/frontdesk/$n" ] && cp "$DIR/frontdesk/$n" "$tmp/$n"; done
    commit="$commit $(git -C "$DIR" rev-parse HEAD 2>/dev/null || echo unknown)"
  elif [ -n "${SUSLIK_VECTORS_GIT:-}" ] || ! command -v gh >/dev/null 2>&1; then
    # jagajaga/suslik is public: no token; only the blobs read below are fetched
    g="$tmp/.git-$ref"
    git clone -q --depth 1 --filter=blob:none --no-checkout --branch "$ref" "https://github.com/$REPO.git" "$g" 2>/dev/null || exit 2
    names=$(git -C "$g" ls-tree --name-only HEAD frontdesk/vectors/ | sed -n 's|^frontdesk/vectors/\(.*\.json\)$|\1|p')
    [ -n "$names" ] || exit 2
    for n in $names; do git -C "$g" show "HEAD:frontdesk/vectors/$n" >"$tmp/$n" 2>/dev/null || exit 2; done
    for n in core_words.json plural_vectors.json; do
      git -C "$g" show "HEAD:frontdesk/$n" >"$tmp/$n.new" 2>/dev/null && mv "$tmp/$n.new" "$tmp/$n" || rm -f "$tmp/$n.new"
    done
    commit="$commit $ref@$(git -C "$g" rev-parse HEAD | cut -c1-12)"
    rm -rf "$g"
  else
    names=$(gh api "repos/$REPO/contents/frontdesk/vectors?ref=$ref" --jq '.[].name | select(endswith(".json"))' 2>/dev/null) || exit 2
    [ -n "$names" ] || exit 2
    for n in $names; do
      gh api -H 'Accept: application/vnd.github.raw' "repos/$REPO/contents/frontdesk/vectors/$n?ref=$ref" >"$tmp/$n" || exit 2
    done
    # desk-core's words for the owner's screens (every answer's "words"), which the demo server answers with, and the
    # plural forms its counted words pick by (lang, n) -> form
    for n in core_words.json plural_vectors.json; do
      gh api -H 'Accept: application/vnd.github.raw' "repos/$REPO/contents/frontdesk/$n?ref=$ref" >"$tmp/$n.new" 2>/dev/null \
        && mv "$tmp/$n.new" "$tmp/$n" || rm -f "$tmp/$n.new"
    done
    commit="$commit $ref@$(gh api "repos/$REPO/commits/$ref" --jq .sha 2>/dev/null | cut -c1-12 || echo unknown)"
  fi
done
names=$(cd "$tmp" && ls *.json)

{
  echo "# jagajaga/suslik frontdesk/vectors at$commit; written by scripts/sync-circles-vectors.sh"
  for n in $names; do echo "$(shasum -a 256 "$tmp/$n" | cut -d' ' -f1)  $n"; done
} >"$tmp/SOURCE"

if [ $check = 1 ]; then
  if diff <(grep -v '^#' "$tmp/SOURCE") <(grep -v '^#' "$OUT/SOURCE") >/dev/null; then echo "circles vectors: the same as $REF"; exit 0; fi
  echo "circles vectors differ from jagajaga/suslik $REF: run scripts/sync-circles-vectors.sh"; exit 1
fi
mkdir -p "$OUT"
rm -f "$OUT"/*.json
for n in $names; do cp "$tmp/$n" "$OUT/$n"; done
cp "$tmp/SOURCE" "$OUT/SOURCE"
# The app-local words (spec §15.2) ship inside the code, not as a resource bundle (bundle.sh copies no SwiftPM bundles).
if [ -f "$OUT/words.json" ]; then
  { echo "// Written by scripts/sync-circles-vectors.sh from frontdesk/vectors/words.json: do not edit. LocalWordsTests compares."
    echo 'enum LocalWordsData {'
    printf '  static let json = #"""\n'
    cat "$OUT/words.json"
    printf '"""#\n}\n'
  } > Sources/CirclesCore/LocalWordsData.swift
fi
# The circles registry (ticks.json's `table`, frontdesk/circle_parts.json), which the app signs and reads circles'
# policies by (Ticks): inside the code for the same reason, and never taken from a server answer (frontdesk/ticks.py).
if [ -f "$OUT/ticks.json" ]; then
  { echo "// Written by scripts/sync-circles-vectors.sh from frontdesk/vectors/ticks.json's table: do not edit. TicksTests compares."
    echo 'enum TicksTableData {'
    printf '  static let json = #"""\n'
    python3 -c 'import json, sys; print(json.dumps(json.load(open(sys.argv[1], encoding="utf-8"))["table"], indent=1, ensure_ascii=False, sort_keys=True))' "$OUT/ticks.json"
    printf '"""#\n}\n'
  } > Sources/CirclesCore/TicksTableData.swift
fi
# desk-core's words, for the demo server's answers (DemoCircles): inside the code for the same reason.
if [ -f "$OUT/core_words.json" ]; then
  { echo "// Written by scripts/sync-circles-vectors.sh from frontdesk/core_words.json: do not edit. DemoCirclesTests compares."
    echo 'enum DemoCoreWordsData {'
    printf '  static let json = #"""\n'
    cat "$OUT/core_words.json"
    printf '"""#\n}\n'
  } > Sources/SuslikKit/Circles/DemoCoreWordsData.swift
fi
echo "copied $(echo $names | wc -w | tr -d ' ') vectors from$commit"
