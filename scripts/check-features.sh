#!/usr/bin/env bash
# Guard: the Mac and iPhone apps have every feature the other apps have, or the registry says why not (an app-specific
# feature with its reason, or a gap with its open issue). Checks the vendored registry (features.yml, from
# jagajaga/suslik suslik/) against this repo (scripts/features.py check): `// feature: <id>` markers in screen code,
# the gateway routes each app calls (gateway-calls-mac.txt, gateway-calls-ios.txt), tests tagged with the feature id (a warning for now);
# then that every deferral's issue is open, and that the vendored copy agrees with jagajaga/suslik's main.
#   scripts/check-features.sh     exit 1 with ::error:: lines when a rule breaks (suslik/docs/FEATURES.md)
# SUSLIK_FEATURES_STRICT=0 turns "main cannot be read" into a warning (offline work); CI leaves it strict. SUSLIK_FEATURES_STRICT_TESTS=1 makes an untested done feature an error.
set -u
cd "$(dirname "$0")/.."
rc=0
tests=(); [ "${SUSLIK_FEATURES_STRICT_TESTS:-0}" = 1 ] && tests=(--strict-tests)
for PLATFORM in mac ios; do
  python3 scripts/features.py check --platform "$PLATFORM" --registry features.yml --calls "gateway-calls-$PLATFORM.txt" ${tests[@]+"${tests[@]}"} || rc=1
done
python3 scripts/features.py issues --platform mac --platform ios --registry features.yml || rc=1
# The vendored copy against jagajaga/suslik's main: features.py byte for byte; features.yml may differ only in this
# repository's columns (features.py vendored). A row main marks done that this branch's copy does not is pending (a
# warning) on a pull request or a local run, and an error on a push to main.
up=$(mktemp -d)
scripts/sync-features.sh --fetch "$up" >"$up/log" 2>&1; s=$?
if [ $s != 0 ]; then
  cat "$up/log"
  what="jagajaga/suslik's main could not be read, so the vendored copy is unchecked"
  if [ "${SUSLIK_FEATURES_STRICT:-1}" = 0 ]; then echo "::warning::$what"; else echo "::error::$what"; rc=1; fi
else
  if ! cmp -s "$up/features.py" scripts/features.py; then
    echo "::error::scripts/features.py differs from jagajaga/suslik's main: run scripts/sync-features.sh"; rc=1
  fi
  pr=(--pull-request)
  [ "${GITHUB_EVENT_NAME:-}" = push ] && [ "${GITHUB_REF:-}" = refs/heads/main ] && pr=()
  python3 "$up/features.py" vendored --registry features.yml --upstream "$up/features.yml" --platform mac --platform ios \
    ${pr[@]+"${pr[@]}"} || rc=1
fi
rm -rf "$up"
exit $rc
