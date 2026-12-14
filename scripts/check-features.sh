#!/usr/bin/env bash
# Guard: the Mac and iPhone apps have every feature the other apps have, or the registry says why not (an app-specific
# feature with its reason, or a gap with its open issue). Checks the vendored registry (features.yml, from
# jagajaga/suslik suslik/) against this repo (scripts/features.py check): `// feature: <id>` markers in screen code,
# the gateway routes each app calls (gateway-calls-mac.txt, gateway-calls-ios.txt), tests tagged with the feature id (a warning for now);
# then that every deferral's issue is open, and that the vendored copy agrees with jagajaga/suslik's branch of its
# channel (scripts/features_ref.py: in CI the one named like the pull request's base or the pushed branch when that is
# a channel, main otherwise; SUSLIK_FEATURES_REF or main on a local run).
#   scripts/check-features.sh     exit 1 with ::error:: lines when a rule breaks (suslik/docs/FEATURES.md)
# SUSLIK_FEATURES_STRICT=0 turns "the branch cannot be read" into a warning on a local run (offline work); in CI
# (GITHUB_ACTIONS=true) it is always an error. SUSLIK_FEATURES_STRICT_TESTS=1 makes an untested done feature an error.
set -u
cd "$(dirname "$0")/.."
rc=0
ref=$(python3 scripts/features_ref.py) && [ -n "$ref" ] || { echo "::error::scripts/features_ref.py chose no jagajaga/suslik branch"; exit 1; }
export SUSLIK_FEATURES_REF=$ref
ci=0
# In CI the registry is read from GitHub at that branch only, never from a local checkout's working tree.
[ "${GITHUB_ACTIONS:-}" = true ] && { ci=1; unset SUSLIK_SERVER_DIR SUSLIK_GATEWAY_DIR; }
tests=(); [ "${SUSLIK_FEATURES_STRICT_TESTS:-0}" = 1 ] && tests=(--strict-tests)
for PLATFORM in mac ios; do
  python3 scripts/features.py check --platform "$PLATFORM" --registry features.yml --calls "gateway-calls-$PLATFORM.txt" ${tests[@]+"${tests[@]}"} || rc=1
done
python3 scripts/features.py issues --platform mac --platform ios --registry features.yml || rc=1
# The vendored copy against jagajaga/suslik's $ref, both files from that branch: features.py byte for byte;
# features.yml may differ only in this repository's columns (features.py vendored). A row the branch marks done that
# this branch's copy does not is pending (a warning) on a pull request or a local run, and an error on a push to main.
echo "features: comparing the vendored registry with jagajaga/suslik's $ref"
up=$(mktemp -d)
scripts/sync-features.sh --fetch "$up" >"$up/log" 2>&1; s=$?
if [ $s != 0 ]; then
  cat "$up/log"
  what="jagajaga/suslik's $ref could not be read, so the vendored copy cannot be checked against it"
  if [ $ci = 0 ] && [ "${SUSLIK_FEATURES_STRICT:-1}" = 0 ]; then echo "::warning::$what (SUSLIK_FEATURES_STRICT=0, a local run)"; else echo "::error::$what"; rc=1; fi
else
  if ! cmp -s "$up/features.py" scripts/features.py; then
    echo "::error::scripts/features.py differs from jagajaga/suslik's $ref: run SUSLIK_FEATURES_REF=$ref scripts/sync-features.sh"; rc=1
  fi
  pr=(--pull-request)
  [ "${GITHUB_EVENT_NAME:-}" = push ] && [ "${GITHUB_REF:-}" = refs/heads/main ] && pr=()
  python3 "$up/features.py" vendored --registry features.yml --upstream "$up/features.yml" --platform mac --platform ios \
    ${pr[@]+"${pr[@]}"} >"$up/out" 2>&1 || rc=1
  # features.py is jagajaga/suslik's, vendored byte for byte, and its messages call the branch it was given "main":
  # name the branch it compared with, and sync from that branch.
  sed -e "s|jagajaga/suslik's main|jagajaga/suslik's $ref|g" \
      -e "s|run scripts/sync-features.sh|run SUSLIK_FEATURES_REF=$ref scripts/sync-features.sh|g" "$up/out"
fi
rm -rf "$up"
exit $rc
