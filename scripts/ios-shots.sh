#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Builds the iPhone app for the simulator, runs it on the demo backend on the smallest and the largest iPhone, and
# saves a picture of each screen in light and dark, plus the time to first content of a cold start.
#
#   scripts/ios-shots.sh OUT_DIR            (on a Mac with Xcode and the iOS simulator runtime; CI: suslik-mac)
#
# Env: IOS_DERIVED (build directory, default $OUT_DIR/../ios-derived), IOS_SCREENS (default: the list below),
# IOS_DEVICES ("SE:<device type id> MAX:<device type id>"). The simulators it makes are its own (named
# suslik-shots-<run>-<size>) and are shut down and deleted on any exit: the Mac is shared with the Mac app's CI.
set -euo pipefail
OUT="${1:?usage: ios-shots.sh OUT_DIR}"
mkdir -p "$OUT"
OUT="$(cd "$OUT" && pwd)"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DERIVED="${IOS_DERIVED:-$OUT/../ios-derived}"
SCREENS="${IOS_SCREENS:-login chats chat memory settings connections}"
DEVICES="${IOS_DEVICES:-se:com.apple.CoreSimulator.SimDeviceType.iPhone-SE-3rd-generation max:com.apple.CoreSimulator.SimDeviceType.iPhone-18-Pro-Max}"
RUNTIME="$(xcrun simctl list runtimes -j | python3 -c 'import json,sys; r=[x for x in json.load(sys.stdin)["runtimes"] if x["platform"]=="iOS" and x["isAvailable"]]; print(r[-1]["identifier"] if r else "")')"
[ -n "$RUNTIME" ] || { echo "ios-shots: no iOS simulator runtime (xcodebuild -downloadPlatform iOS)" >&2; exit 1; }
BUNDLE=me.jagajaga.suslik.ios
TAG="${GITHUB_RUN_ID:-local}-$$"
made=()
cleanup() {
  for u in "${made[@]:-}"; do
    [ -n "$u" ] || continue
    xcrun simctl shutdown "$u" >/dev/null 2>&1 || true
    xcrun simctl delete "$u" >/dev/null 2>&1 || true
  done
}
trap cleanup EXIT

echo "ios-shots: building for the simulator"
set -o pipefail
xcodebuild -project "$ROOT/iOS/Suslik.xcodeproj" -scheme Suslik -configuration Debug -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath "$DERIVED" CODE_SIGNING_ALLOWED=NO build 2>&1 | tail -3
APP="$DERIVED/Build/Products/Debug-iphonesimulator/Suslik.app"
[ -d "$APP" ] || { echo "ios-shots: no $APP" >&2; exit 1; }

summary="$OUT/summary.txt"
: > "$summary"
for d in $DEVICES; do
  size="${d%%:*}"; type="${d#*:}"
  udid="$(xcrun simctl create "suslik-shots-$TAG-$size" "$type" "$RUNTIME")"
  made+=("$udid")
  xcrun simctl boot "$udid"
  xcrun simctl bootstatus "$udid" -b >/dev/null
  # Fixed status bar: the same time and full bars in every picture.
  xcrun simctl status_bar "$udid" override --time "9:41" --dataNetwork wifi --wifiBars 3 --cellularBars 4 --batteryState charged --batteryLevel 100 || true
  xcrun simctl install "$udid" "$APP"
  # Cold start, measured three times (the first after install warms the caches).
  for i in 1 2 3; do
    xcrun simctl terminate "$udid" "$BUNDLE" >/dev/null 2>&1 || true
    data="$(xcrun simctl get_app_container "$udid" "$BUNDLE" data)"
    rm -f "$data/Documents/first-content-ms"
    xcrun simctl launch "$udid" "$BUNDLE" -demo -screen chats -appearance light >/dev/null
    for _ in $(seq 1 100); do [ -s "$data/Documents/first-content-ms" ] && break; sleep 0.1; done
    echo "$size cold start $i: $(cat "$data/Documents/first-content-ms" 2>/dev/null || echo '?') ms to first content" | tee -a "$summary"
  done
  for look in light dark; do
    xcrun simctl ui "$udid" appearance "$look" || true
    for s in $SCREENS; do
      xcrun simctl terminate "$udid" "$BUNDLE" >/dev/null 2>&1 || true
      xcrun simctl launch "$udid" "$BUNDLE" -demo -screen "$s" -appearance "$look" >/dev/null
      sleep 4
      xcrun simctl io "$udid" screenshot --type=png "$OUT/$size-$look-$s.png" >/dev/null
      echo "$size $look $s"
    done
  done
  xcrun simctl terminate "$udid" "$BUNDLE" >/dev/null 2>&1 || true
  xcrun simctl shutdown "$udid" || true
done
echo "ios-shots: $(ls "$OUT"/*.png | wc -l | tr -d ' ') pictures in $OUT"
cat "$summary"
