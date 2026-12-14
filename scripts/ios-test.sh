#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# The iPhone app's unit tests (iOS/Tests) on a simulator.
#   scripts/ios-test.sh                    builds, then tests on a simulator of its own (suslik-test-<runner>, kept
#                                          between runs: a new one's first boot keeps the Mac busy for minutes), shut
#                                          down on any exit (the Mac is shared with the Mac app's CI)
#   scripts/ios-test.sh --build-only [--flows]
#                                          builds the app and its tests for the simulator (arm64, as a run on this
#                                          Mac's simulator builds them, so the two share their products) and boots
#                                          none; --flows builds the tapped flows (scheme SuslikFlows) too. CI builds
#                                          once here and runs every test from these products (ci.yml)
#   scripts/ios-test.sh --test-only        the unit tests from what --build-only built, without building
# Env: IOS_DERIVED (the build directory, default .build/ios-derived); SUSLIK_SIM_UDID (a booted simulator to test on,
# left booted: slot.py's, which resets it after the job); SUSLIK_BUILD_JOBS (compiler processes, slot.py).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DERIVED="${IOS_DERIVED:-$ROOT/.build/ios-derived}"
LOG="${RUNNER_TEMP:-/tmp}/ios-test.log"
jobs=(); [ -n "${SUSLIK_BUILD_JOBS:-}" ] && jobs=(-jobs "$SUSLIK_BUILD_JOBS")
set -o pipefail
if [ "${1:-}" = --build-only ]; then
  # The flows first: each scheme's build relinks Suslik.app, and the unit tests' bundle loads only into the app the
  # Suslik scheme built (built after it, the flows' app made SuslikTests.xctest fail to load). The flows drive the
  # app by its bundle id, so either build serves them.
  schemes=(Suslik); [ "${2:-}" = --flows ] && schemes=(SuslikFlows Suslik)
  : > "$LOG"
  for s in "${schemes[@]}"; do
    xcodebuild -project "$ROOT/iOS/Suslik.xcodeproj" -scheme "$s" -destination 'generic/platform=iOS Simulator' \
      -derivedDataPath "$DERIVED" ARCHS=arm64 ONLY_ACTIVE_ARCH=YES CODE_SIGNING_ALLOWED=NO ${jobs[@]+"${jobs[@]}"} \
      build-for-testing 2>&1 | tee -a "$LOG" | grep -E "error:|BUILD (SUCC|FAIL)|TEST BUILD (SUCC|FAIL)" || true
    tail -5 "$LOG" | grep -qE "(TEST )?BUILD SUCCEEDED" || { echo "ios-test: scheme $s did not build" >&2; exit 1; }
  done
  exit
fi
udid="${SUSLIK_SIM_UDID:-}"
if [ -z "$udid" ]; then
  name="suslik-test-${RUNNER_NAME:-local}"
  udid="$(xcrun simctl list devices -j | python3 -c 'import json,sys; n=sys.argv[1]; print(next((d["udid"] for ds in json.load(sys.stdin)["devices"].values() for d in ds if d["name"]==n and d.get("isAvailable")), ""))' "$name")"
  [ -n "$udid" ] || udid="$(xcrun simctl create "$name" com.apple.CoreSimulator.SimDeviceType.iPhone-SE-3rd-generation)"
  trap 'xcrun simctl shutdown "$udid" >/dev/null 2>&1 || true' EXIT
fi
action=test; [ "${1:-}" = --test-only ] && action=test-without-building
xcodebuild -project "$ROOT/iOS/Suslik.xcodeproj" -scheme Suslik -destination "id=$udid" -derivedDataPath "$DERIVED" \
  CODE_SIGNING_ALLOWED=NO ${jobs[@]+"${jobs[@]}"} "$action" 2>&1 | tee "$LOG" \
  | grep -E "error:|✘|✔ Test run|Test run with|TEST (EXECUTE )?(SUCC|FAIL)" || true
grep -qE "TEST (EXECUTE )?SUCCEEDED" "$LOG"
