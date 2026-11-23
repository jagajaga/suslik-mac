#!/usr/bin/env bash
# The SwiftPM build directory a CI job on suslik-mac builds in, kept between runs so a push compiles only what changed
# (from scratch: about 100 s for the tests and 140 s for the release build; actions/checkout deletes .build/).
#   scripts/ci-scratch.sh [NAME] >> "$GITHUB_ENV"     prints SUSLIK_SCRATCH=<dir>
# One directory per runner (suslik-mac and suslik-pr-2 share the Mac, and each runs one job at a time, so no two builds
# ever write the same one) and per Swift compiler (an Xcode update starts afresh). NAME keeps builds with other
# flags apart (crash-hunt.yml's debug info), so they do not throw away each other's objects.
# Set CI_CLEAN_BUILD=1 (ci.yml's manual "clean" input) to start a directory afresh.
set -euo pipefail
: "${RUNNER_NAME:?not on a runner}"
swift_id=$(swift --version 2>/dev/null | shasum | cut -c1-10)
dir="$HOME/Library/Caches/suslik-mac-ci/$RUNNER_NAME/$swift_id${1:+-$1}"
if [ "${CI_CLEAN_BUILD:-}" = 1 ]; then rm -rf "$dir"; echo "ci-scratch: cleaned ~${dir#"$HOME"}" >&2; fi
mkdir -p "$dir"
# Directories of compilers no longer installed: removed after two weeks unused.
find "$HOME/Library/Caches/suslik-mac-ci/$RUNNER_NAME" -mindepth 1 -maxdepth 1 -type d -mtime +14 -exec rm -rf {} + 2>/dev/null || true
touch "$dir"
echo "SUSLIK_SCRATCH=$dir"
