#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Archives the iPhone app, signs it for the App Store and uploads it to TestFlight, from the signing setup on this Mac.
#
#   scripts/ios-testflight.sh [BUILD_NUMBER]        (on suslik-mac; ios-testflight.yml runs it)
#
# Reads ~/.suslik-signing/asc.env (or $ASC_ENV), mode 600, never in the repo or in GitHub:
#   ASC_KEY_ID        the App Store Connect API key's id
#   ASC_ISSUER_ID     its issuer id
#   ASC_KEY_PATH      the .p8 file (mode 600, next to asc.env)
#   APPLE_TEAM_ID     the team (P7VZX463FJ signs the Mac app)
# The key needs the App Manager role (Admin to let Xcode make the Apple Distribution certificate itself: cloud-managed
# signing). Xcode registers the bundle id and makes the App Store profile on the first run (-allowProvisioningUpdates);
# the app record (me.jagajaga.suslik.ios) must exist in App Store Connect first: the API cannot create apps.
# Exit 0 only when App Store Connect accepted the upload. Nothing secret is printed.
set -euo pipefail
set +x
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
ENV_FILE="${ASC_ENV:-$HOME/.suslik-signing/asc.env}"
[ -f "$ENV_FILE" ] || { echo "ios-testflight: $ENV_FILE is missing: see iOS/README.md, Distribution" >&2; exit 2; }
set -a; . "$ENV_FILE"; set +a
: "${ASC_KEY_ID:?not set in $ENV_FILE}" "${ASC_ISSUER_ID:?not set in $ENV_FILE}" "${ASC_KEY_PATH:?not set in $ENV_FILE}" "${APPLE_TEAM_ID:?not set in $ENV_FILE}"
BUILD="${1:-$(git -C "$ROOT" log -1 --format=%ct)}"   # the commit's time: always rising, as the Mac app's build number
work="$(mktemp -d -t suslik-ios-archive)"
trap 'rm -rf "$work"' EXIT
auth=(-allowProvisioningUpdates -authenticationKeyPath "$ASC_KEY_PATH" -authenticationKeyID "$ASC_KEY_ID" -authenticationKeyIssuerID "$ASC_ISSUER_ID")

xcodebuild -project "$ROOT/iOS/Suslik.xcodeproj" -scheme Suslik -configuration Release -destination 'generic/platform=iOS' \
  -archivePath "$work/Suslik.xcarchive" -derivedDataPath "$work/derived" "${auth[@]}" \
  DEVELOPMENT_TEAM="$APPLE_TEAM_ID" CODE_SIGN_STYLE=Automatic CURRENT_PROJECT_VERSION="$BUILD" archive | tail -5

cat > "$work/export.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>method</key><string>app-store-connect</string>
  <key>destination</key><string>upload</string>
  <key>teamID</key><string>$APPLE_TEAM_ID</string>
  <key>signingStyle</key><string>automatic</string>
  <key>manageAppVersionAndBuildNumber</key><false/>
</dict></plist>
PLIST
xcodebuild -exportArchive -archivePath "$work/Suslik.xcarchive" -exportOptionsPlist "$work/export.plist" -exportPath "$work/out" "${auth[@]}" | tail -5
echo "ios-testflight: build $BUILD uploaded; it shows in TestFlight once App Store Connect has processed it"
