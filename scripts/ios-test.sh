#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# The iPhone app's unit tests (iOS/Tests) on a simulator of their own (suslik-test-<runner>, kept between runs: a new
# one's first boot keeps the Mac busy for minutes), shut down on any exit (the Mac is shared with the Mac app's CI).
#   scripts/ios-test.sh [--build-only]   (IOS_DERIVED: the build directory, default .build/ios-derived)
# --build-only builds the app and its tests for the simulator (arm64, as a run on this Mac's simulator builds them, so
# the two share their products) and boots none: what a change to the shared code needs (ci.yml).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DERIVED="${IOS_DERIVED:-$ROOT/.build/ios-derived}"
if [ "${1:-}" = --build-only ]; then
  set -o pipefail
  xcodebuild -project "$ROOT/iOS/Suslik.xcodeproj" -scheme Suslik -destination 'generic/platform=iOS Simulator' \
    -derivedDataPath "$DERIVED" ARCHS=arm64 ONLY_ACTIVE_ARCH=YES CODE_SIGNING_ALLOWED=NO build-for-testing 2>&1 \
    | tee "${RUNNER_TEMP:-/tmp}/ios-test.log" | grep -E "error:|BUILD (SUCC|FAIL)|TEST BUILD (SUCC|FAIL)" || true
  grep -qE "(TEST )?BUILD SUCCEEDED" "${RUNNER_TEMP:-/tmp}/ios-test.log"
  exit
fi
name="suslik-test-${RUNNER_NAME:-local}"
udid="$(xcrun simctl list devices -j | python3 -c 'import json,sys; n=sys.argv[1]; print(next((d["udid"] for ds in json.load(sys.stdin)["devices"].values() for d in ds if d["name"]==n and d.get("isAvailable")), ""))' "$name")"
[ -n "$udid" ] || udid="$(xcrun simctl create "$name" com.apple.CoreSimulator.SimDeviceType.iPhone-SE-3rd-generation)"
trap 'xcrun simctl shutdown "$udid" >/dev/null 2>&1 || true' EXIT
set -o pipefail
xcodebuild -project "$ROOT/iOS/Suslik.xcodeproj" -scheme Suslik -destination "id=$udid" -derivedDataPath "$DERIVED" \
  CODE_SIGNING_ALLOWED=NO test 2>&1 | tee "${RUNNER_TEMP:-/tmp}/ios-test.log" | grep -E "error:|✘|✔ Test run|Test run with|TEST (SUCC|FAIL)" || true
grep -q "TEST SUCCEEDED" "${RUNNER_TEMP:-/tmp}/ios-test.log"
