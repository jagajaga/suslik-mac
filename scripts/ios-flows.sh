#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# The iPhone's tapped flows (iOS/Flows, XCUITest, scheme SuslikFlows) on the demo server, on the smallest and the
# largest iPhone, light and dark, with a picture of every step in OUT_DIR (<size>-<look>-<flow>-<step>.png).
#
#   scripts/ios-flows.sh OUT_DIR       (on a Mac with Xcode and the iOS simulator runtime)
#
# The app is installed here and the tests drive it by its bundle id.
# Env: IOS_DERIVED (build directory, default $OUT_DIR/../ios-flows-derived), IOS_DEVICES (as ios-shots.sh),
# FLOWS_LOOKS (default "light dark"), FLOWS_ONLY (an -only-testing value, e.g. SuslikFlows/SecretKeyFlows/testFromAServicesSheet). Its simulators are
# ios-shots.sh's own (suslik-<size>-<runner>), shut down on any exit: the Mac is shared with the Mac app's CI.
# SUSLIK_SIM_UDID (one device only): a booted simulator to run on instead, left booted (slot.py's, erased after the job);
# FLOWS_SKIP_BUILD=1: the flows are built already (scripts/ios-test.sh --build-only --flows, into IOS_DERIVED).
set -euo pipefail
OUT="${1:?usage: ios-flows.sh OUT_DIR}"
mkdir -p "$OUT"
OUT="$(cd "$OUT" && pwd)"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DERIVED="${IOS_DERIVED:-$OUT/../ios-flows-derived}"
DEVICES="${IOS_DEVICES:-se:com.apple.CoreSimulator.SimDeviceType.iPhone-SE-3rd-generation max:com.apple.CoreSimulator.SimDeviceType.iPhone-18-Pro-Max}"
RUNTIME="$(xcrun simctl list runtimes -j | python3 -c 'import json,sys; r=[x for x in json.load(sys.stdin)["runtimes"] if x["platform"]=="iOS" and x["isAvailable"]]; print(r[-1]["identifier"] if r else "")')"
[ -n "$RUNTIME" ] || { echo "ios-flows: no iOS simulator runtime (xcodebuild -downloadPlatform iOS)" >&2; exit 1; }
made=()
cleanup() {
  for u in "${made[@]:-}"; do
    [ -n "$u" ] || continue
    xcrun simctl shutdown "$u" >/dev/null 2>&1 || true
  done
}
trap cleanup EXIT
device() {
  local u
  u="$(xcrun simctl list devices -j | python3 -c 'import json,sys; n=sys.argv[1]; print(next((d["udid"] for ds in json.load(sys.stdin)["devices"].values() for d in ds if d["name"]==n and d.get("isAvailable")), ""))' "$1")"
  [ -n "$u" ] || u="$(xcrun simctl create "$1" "$2" "$3")"
  echo "$u"
}

if [ "${FLOWS_SKIP_BUILD:-}" != 1 ]; then
echo "ios-flows: building for the simulator"
xcodebuild -project "$ROOT/iOS/Suslik.xcodeproj" -scheme SuslikFlows -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath "$DERIVED" ARCHS=arm64 ONLY_ACTIVE_ARCH=YES CODE_SIGNING_ALLOWED=NO build-for-testing 2>&1 \
  | tee "$OUT/build.log" | grep -E "error:|(TEST )?BUILD (SUCC|FAIL)" || true
grep -q "TEST BUILD SUCCEEDED" "$OUT/build.log" || { echo "ios-flows: the build failed" >&2; exit 1; }
fi
given="${SUSLIK_SIM_UDID:-}"
[ -z "$given" ] || [ "$(echo $DEVICES | wc -w)" -eq 1 ] || { echo "ios-flows: SUSLIK_SIM_UDID is one device; IOS_DEVICES names more" >&2; exit 1; }
only=(); [ -n "${FLOWS_ONLY:-}" ] && only=(-only-testing:"$FLOWS_ONLY")
rc=0
for d in $DEVICES; do
  size="${d%%:*}"; type="${d#*:}"
  if [ -n "$given" ]; then
    udid="$given"
  else
    udid="$(device "suslik-$size-${RUNNER_NAME:-local}" "$type" "$RUNTIME")"
    made+=("$udid")
  fi
  xcrun simctl boot "$udid" 2>/dev/null || true
  xcrun simctl bootstatus "$udid" -b >/dev/null
  xcrun simctl uninstall "$udid" me.jagajaga.suslik.ios >/dev/null 2>&1 || true
  xcrun simctl install "$udid" "$DERIVED/Build/Products/Debug-iphonesimulator/Suslik.app"
  xcrun simctl status_bar "$udid" override --time "9:41" --dataNetwork wifi --wifiBars 3 --cellularBars 4 --batteryState charged --batteryLevel 100 || true
  for look in ${FLOWS_LOOKS:-light dark}; do
    xcrun simctl ui "$udid" appearance "$look" || true
    log="$OUT/$size-$look.log"
    TEST_RUNNER_FLOWS_SHOTS="$OUT" TEST_RUNNER_FLOWS_LOOK="$look" TEST_RUNNER_FLOWS_NAME="$size-$look" \
      xcodebuild -project "$ROOT/iOS/Suslik.xcodeproj" -scheme SuslikFlows -destination "id=$udid" -derivedDataPath "$DERIVED" \
      CODE_SIGNING_ALLOWED=NO test-without-building ${only[@]+"${only[@]}"} > "$log" 2>&1 || rc=1
    echo "$size $look: $(grep -E "TEST (EXECUTE )?(SUCC|FAIL)[A-Z]*" "$log" | tail -1)"
    grep -E "error:|failed|XCTAssert" "$log" | grep -v "^Test Suite" | head -20 || true
  done
  [ -n "$given" ] || xcrun simctl shutdown "$udid" || true
done
echo "ios-flows: $(ls "$OUT"/*.png 2>/dev/null | wc -l | tr -d ' ') pictures in $OUT"
exit $rc
