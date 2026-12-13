#!/usr/bin/env bash
# Refresh the vendored feature registry from jagajaga/suslik (the source of truth, under suslik/):
# suslik/features.yml and suslik/scripts/features.py, written here as features.yml and scripts/features.py.
# Commit the result with the change that needs it.
#   scripts/sync-features.sh            fetch from jagajaga/suslik's main and write the vendored copy
#   scripts/sync-features.sh --check    only compare; exit 1 when the copy differs from jagajaga/suslik's main,
#                                       2 when jagajaga/suslik cannot be reached
#   scripts/sync-features.sh --fetch D  only fetch main's features.yml and features.py into directory D (exit 2 when
#                                       unreachable); check-features.sh compares them with `features.py vendored`
# An app pull request that lands a feature syncs first, then flips the feature's row here (suslik/docs/FEATURES.md).
# Source, first that works: $SUSLIK_SERVER_DIR (a local jagajaga/suslik checkout, its working tree; the old name
# $SUSLIK_GATEWAY_DIR is read too), `gh api`, curl with $GITHUB_TOKEN / $GH_TOKEN, or curl without a token. Ref: $SUSLIK_FEATURES_REF
# (default main).
set -u
cd "$(dirname "$0")/.."
REPO=jagajaga/suslik
REF=${SUSLIK_FEATURES_REF:-main}
DIR=${SUSLIK_SERVER_DIR:-${SUSLIK_GATEWAY_DIR:-}}
check=0; [ "${1:-}" = "--check" ] && check=1
out=; [ "${1:-}" = "--fetch" ] && out=${2:?--fetch needs a directory}
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT

fetch() { # <path in jagajaga/suslik> <out>
  if [ -n "$DIR" ] && [ -f "$DIR/$1" ]; then cp "$DIR/$1" "$2"; return; fi
  if command -v gh >/dev/null 2>&1 && gh api -H 'Accept: application/vnd.github.raw' "repos/$REPO/contents/$1?ref=$REF" >"$2" 2>/dev/null; then return; fi
  tok=${GITHUB_TOKEN:-${GH_TOKEN:-}}
  if [ -n "$tok" ] && command -v curl >/dev/null 2>&1 && curl -fsS -m 20 -H "Authorization: Bearer $tok" -H 'Accept: application/vnd.github.raw' \
       "https://api.github.com/repos/$REPO/contents/$1?ref=$REF" -o "$2" 2>/dev/null; then return; fi
  # jagajaga/suslik is public: no token needed
  if command -v curl >/dev/null 2>&1 && curl -fsS -m 20 "https://raw.githubusercontent.com/$REPO/$REF/$1" -o "$2" 2>/dev/null; then return; fi
  return 1
}
fetch suslik/features.yml "$tmp/features.yml" && fetch suslik/scripts/features.py "$tmp/features.py" || {
  echo "sync-features: cannot fetch suslik/features.yml from $REPO@$REF (offline, no access, or not on that ref yet)"; exit 2; }

if [ -n "$out" ]; then
  cp "$tmp/features.yml" "$tmp/features.py" "$out/"; exit 0
fi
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
echo "sync-features: features.yml and scripts/features.py from $REPO@$REF (suslik/)"
git status --short features.yml scripts/features.py
