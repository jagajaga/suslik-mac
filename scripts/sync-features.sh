#!/usr/bin/env bash
# Refresh the vendored feature registry from jagajaga/suslik-gateway (the source of truth):
# features.yml and scripts/features.py. Commit the result with the change that needs it.
#   scripts/sync-features.sh            fetch from the gateway's main and write the vendored copy
#   scripts/sync-features.sh --check    only compare; exit 1 when the copy differs from the gateway's main,
#                                       2 when the gateway cannot be reached (offline CI: not an error)
# Source, first that works: $SUSLIK_GATEWAY_DIR (a local checkout, its working tree), `gh api`, or curl with
# $GITHUB_TOKEN / $GH_TOKEN. Ref: $SUSLIK_FEATURES_REF (default main).
set -u
cd "$(dirname "$0")/.."
REPO=jagajaga/suslik-gateway
REF=${SUSLIK_FEATURES_REF:-main}
check=0; [ "${1:-}" = "--check" ] && check=1
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT

fetch() { # <path in gateway> <out>
  if [ -n "${SUSLIK_GATEWAY_DIR:-}" ] && [ -f "$SUSLIK_GATEWAY_DIR/$1" ]; then cp "$SUSLIK_GATEWAY_DIR/$1" "$2"; return; fi
  if command -v gh >/dev/null 2>&1 && gh api -H 'Accept: application/vnd.github.raw' "repos/$REPO/contents/$1?ref=$REF" >"$2" 2>/dev/null; then return; fi
  tok=${GITHUB_TOKEN:-${GH_TOKEN:-}}
  if [ -n "$tok" ] && command -v curl >/dev/null 2>&1 && curl -fsS -m 20 -H "Authorization: Bearer $tok" -H 'Accept: application/vnd.github.raw' \
       "https://api.github.com/repos/$REPO/contents/$1?ref=$REF" -o "$2" 2>/dev/null; then return; fi
  return 1
}
fetch features.yml "$tmp/features.yml" && fetch scripts/features.py "$tmp/features.py" || {
  echo "sync-features: cannot fetch features.yml from $REPO@$REF (offline, no access, or not on that ref yet)"; exit 2; }

if [ $check = 1 ]; then
  if cmp -s "$tmp/features.yml" features.yml && cmp -s "$tmp/features.py" scripts/features.py; then
    echo "sync-features: vendored registry matches $REPO@$REF"; exit 0
  fi
  echo "sync-features: vendored registry differs from $REPO@$REF (run scripts/sync-features.sh):"
  diff -u features.yml "$tmp/features.yml" | head -40
  exit 1
fi
cp "$tmp/features.yml" features.yml
cp "$tmp/features.py" scripts/features.py && chmod +x scripts/features.py
echo "sync-features: features.yml and scripts/features.py from $REPO@$REF"
git status --short features.yml scripts/features.py
