#!/usr/bin/env bash
# Guard: this app and the other Suslik app have the same features, or the registry says why not.
# Checks the vendored registry (features.yml, from jagajaga/suslik suslik/) against this repo's `// feature: <id>`
# markers (scripts/features.py check), then tells whether the vendored copy is behind jagajaga/suslik's main.
#   scripts/check-features.sh     exit 1 with ::error:: lines when a rule breaks (see features.yml's header)
# SUSLIK_FEATURES_STRICT=1 also fails when the vendored copy differs from jagajaga/suslik's main (default: warning).
set -u
cd "$(dirname "$0")/.."
PLATFORM=mac
python3 scripts/features.py check --platform "$PLATFORM" --registry features.yml; rc=$?
scripts/sync-features.sh --check >/tmp/sync-features.$$ 2>&1; s=$?
case $s in
  0) cat /tmp/sync-features.$$ ;;
  1) if [ "${SUSLIK_FEATURES_STRICT:-0}" = 1 ]; then echo "::error::vendored features.yml is behind jagajaga/suslik's main"; rc=1;
     else echo "::warning::vendored features.yml differs from jagajaga/suslik's main: run scripts/sync-features.sh"; fi
     cat /tmp/sync-features.$$ ;;
  *) echo "features: could not fetch jagajaga/suslik's registry, checked the vendored copy only" ;;
esac
rm -f /tmp/sync-features.$$
exit $rc
