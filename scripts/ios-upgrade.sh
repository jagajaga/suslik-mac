#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# The update testers get: the previous build signs in and keeps its state on a simulator, this build is installed over
# it with that state kept, and iOS/Tests/UpgradeTests.swift checks the same account and server are shown and used and
# Connections draws the same (against scripts/upgrade_gateway.py, nothing real).
#
#   scripts/ios-upgrade.sh [FROM]   (FROM: the previous build's commit, default the last TestFlight upload's, cf43d443)
#
# On a Mac with Xcode and the iOS simulator runtime. Its simulator (suslik-upgrade-<runner>) is erased first and shut
# down on any exit; its build directories are its own (IOS_UPGRADE_DIR, default .build/ios-upgrade).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
FROM="${1:-cf43d443d65e59fbd5e16bdf36828e378bf87d31}"
WORK="${IOS_UPGRADE_DIR:-$ROOT/.build/ios-upgrade}"
PORT="${UPGRADE_PORT:-18766}"
mkdir -p "$WORK"
old="$WORK/old-src"
git -C "$ROOT" worktree remove --force "$old" >/dev/null 2>&1 || rm -rf "$old"
git -C "$ROOT" worktree add --detach "$old" "$FROM" >/dev/null
# The same test, built into the previous build: it uses only what both builds have.
cp "$ROOT/iOS/Tests/UpgradeTests.swift" "$old/iOS/Tests/"

name="suslik-upgrade-${RUNNER_NAME:-local}"
udid="$(xcrun simctl list devices -j | python3 -c 'import json,sys; n=sys.argv[1]; print(next((d["udid"] for ds in json.load(sys.stdin)["devices"].values() for d in ds if d["name"]==n and d.get("isAvailable")), ""))' "$name")"
[ -n "$udid" ] || udid="$(xcrun simctl create "$name" com.apple.CoreSimulator.SimDeviceType.iPhone-SE-3rd-generation)"
python3 "$ROOT/scripts/upgrade_gateway.py" "$PORT" & gw=$!
cleanup() {
  kill "$gw" 2>/dev/null || true
  xcrun simctl shutdown "$udid" >/dev/null 2>&1 || true
  git -C "$ROOT" worktree remove --force "$old" >/dev/null 2>&1 || true
}
trap cleanup EXIT

# Both builds signed to run here with the App Store app's team and id, as TestFlight's are signed with one: the
# Keychain gives an app's items to the same app id, and an unsigned build has none.
sign=(CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM="${APPLE_TEAM_ID:-P7VZX463FJ}" PROVISIONING_PROFILE_SPECIFIER=)
build() {  # $1 source, $2 derived, $3 log
  xcodebuild -project "$1/iOS/Suslik.xcodeproj" -scheme Suslik -destination 'generic/platform=iOS Simulator' -derivedDataPath "$2" \
    ARCHS=arm64 ONLY_ACTIVE_ARCH=YES "${sign[@]}" build-for-testing > "$3" 2>&1 \
    || { grep -E "error:" "$3" | head -20 >&2; echo "ios-upgrade: the build of $1 failed" >&2; exit 1; }
}
run() {  # $1 source, $2 derived, $3 step
  local log="$WORK/$3.log"
  TEST_RUNNER_UPGRADE_STEP="$3" TEST_RUNNER_UPGRADE_SERVER="http://127.0.0.1:$PORT" \
    xcodebuild -project "$1/iOS/Suslik.xcodeproj" -scheme Suslik -destination "id=$udid" -derivedDataPath "$2" \
    "${sign[@]}" test-without-building -only-testing:SuslikTests/UpgradeTests > "$log" 2>&1 || true
  grep -E "✘|error:|Expectation failed" "$log" | head -30 || true
  # Passed, and really ran (a test left off by its condition would pass too).
  grep -q "TEST EXECUTE SUCCEEDED" "$log" && grep -qE "✔ Test (seedInThePreviousBuild|theSameAccountAndServerAfterTheUpdate)\(\) passed" "$log" \
    || { echo "ios-upgrade: step $3 failed (log: $log)" >&2; exit 1; }
  echo "ios-upgrade: step $3 passed"
}

echo "ios-upgrade: building $FROM and this build"
build "$old" "$WORK/old-derived" "$WORK/old-build.log"
build "$ROOT" "$WORK/new-derived" "$WORK/new-build.log"
xcrun simctl shutdown "$udid" >/dev/null 2>&1 || true
xcrun simctl erase "$udid"
xcrun simctl boot "$udid"
xcrun simctl bootstatus "$udid" -b >/dev/null
run "$old" "$WORK/old-derived" seed
# The update: this build over the previous one, its data and Keychain kept (as TestFlight installs it).
xcrun simctl install "$udid" "$WORK/new-derived/Build/Products/Debug-iphonesimulator/Suslik.app"
run "$ROOT" "$WORK/new-derived" check
echo "ios-upgrade: the update from ${FROM:0:8} keeps the account, the server and what Connections shows"
