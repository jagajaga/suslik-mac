#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Archives the iPhone app, signs it for the App Store and uploads it to TestFlight, from the signing setup on this Mac.
#
#   scripts/ios-testflight.sh [BUILD_NUMBER]        (on the Mac builder; ios-testflight.yml runs it)
#
# Reads, on this Mac only (mode 600, never in the repo or in GitHub):
#   ~/.suslik-signing/asc.env (or $ASC_ENV)          ASC_KEY_ID, ASC_ISSUER_ID, ASC_KEY_PATH (the .p8), APPLE_TEAM_ID,
#                                                   optional ASC_IOS_PROFILE_NAME (exact App Store profile name)
#   ~/.suslik-signing/signing.env (or $SIGNING_ENV)  SIGNING_KEYCHAIN, SIGNING_KEYCHAIN_PASSWORD_FILE (as notarize.sh)
# The key only reads certificates and profiles (App Manager with access to certificates, or Admin). The app record (BUNDLE_ID below)
# must exist in App Store Connect: the API cannot create apps.
#
# Signing is manual and Apple Distribution from the start, with what is already set up: scripts/ios-signing.py checks,
# read only, the certificate (its key in the signing keychain) and the installed App Store profile, and stops the run
# before anything is built when one is missing, about to expire, or not the only one. It never creates, deletes or
# installs anything (that is done by hand: iOS/README.md). So the archive never asks for a Development profile (an
# iPhone one needs a registered device) and Xcode never writes into a keychain itself.
# Exit: 0 accepted by App Store Connect; 3 signing check failed, nothing built; other non-zero: a setup, archive or
# export step failed. Nothing secret is printed.
set -euo pipefail
set +x
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BUNDLE_ID=me.jagajaga.suslik.ios   # the app id: ios-signing.py checks it and the export signs it
BUILD="${1:-$(git -C "$ROOT" log -1 --format=%ct)}"   # the commit's time: always rising, as the Mac app's build number

# A runner is a launchd daemon (and ssh a background session), outside the user's login session: there the keychain's
# identities count as not valid and codesign finds none. Signing runs inside the user's session (as notarize.sh does).
if [ "${IOS_TESTFLIGHT_IN_SESSION:-}" != 1 ] && [ "$(launchctl managername 2>/dev/null)" != Aqua ]; then
  exec sudo -n launchctl asuser "$(id -u)" sudo -n -u "$(id -un)" env IOS_TESTFLIGHT_IN_SESSION=1 HOME="$HOME" \
    ${ASC_ENV:+ASC_ENV="$ASC_ENV"} ${SIGNING_ENV:+SIGNING_ENV="$SIGNING_ENV"} PATH="$PATH" "$BASH" "$ROOT/scripts/ios-testflight.sh" "$BUILD"
fi

ENV_FILE="${ASC_ENV:-$HOME/.suslik-signing/asc.env}"
SIGN_FILE="${SIGNING_ENV:-$HOME/.suslik-signing/signing.env}"
[ -f "$ENV_FILE" ] || { echo "ios-testflight: $ENV_FILE is missing: see iOS/README.md, Distribution" >&2; exit 2; }
[ -f "$SIGN_FILE" ] || { echo "ios-testflight: $SIGN_FILE is missing: see docs/PUBLISHING.md, Signing and notarization" >&2; exit 2; }
set -a; . "$ENV_FILE"; . "$SIGN_FILE"; set +a
: "${ASC_KEY_ID:?not set in $ENV_FILE}" "${ASC_ISSUER_ID:?not set in $ENV_FILE}" "${ASC_KEY_PATH:?not set in $ENV_FILE}" "${APPLE_TEAM_ID:?not set in $ENV_FILE}"
: "${SIGNING_KEYCHAIN:?not set in $SIGN_FILE}" "${SIGNING_KEYCHAIN_PASSWORD_FILE:?not set in $SIGN_FILE}"
KC="$SIGNING_KEYCHAIN"
. "$ROOT/scripts/log-mask.sh"   # error lines are shown with ~ and $TMPDIR: the run log is public

# Both runners on this Mac share one user and one keychain search list: one signer at a time (notarize.sh's lock).
exec 9>"$(dirname "$SIGN_FILE")/lock"
python3 -c 'import fcntl; fcntl.flock(9, fcntl.LOCK_EX)'

saved_list=$(security list-keychains -d user | tr -d '" ')
work="$(mktemp -d -t suslik-ios-archive)"
restore() {
  # shellcheck disable=SC2086
  if [ -n "$saved_list" ]; then security list-keychains -d user -s $saved_list || true
  else defaults delete com.apple.security DLDBSearchList 2>/dev/null || true; fi
  security lock-keychain "$KC" || true
  rm -rf "$work"
}
trap restore EXIT
security unlock-keychain -p "$(cat "$SIGNING_KEYCHAIN_PASSWORD_FILE")" "$KC"
security set-keychain-settings -t 3600 "$KC"   # stays unlocked through a long archive; locked again on exit
# shellcheck disable=SC2086
security list-keychains -d user -s "$KC" $saved_list

# The helper's two lines are matched, never run as shell: whatever it prints, only a SHA-1 and a uuid get through.
signing_failed() { echo "ios-testflight: signing check failed (${1}); nothing was built or uploaded" >&2; exit 3; }
read_signing() {
  # exit 3 itself on every mismatch: set -e does not act inside a function called from if, && or ||.
  local sha1_line='^IOS_SIGN_IDENTITY=([0-9A-F]{40})$'
  local uuid_line='^IOS_PROFILE_UUID=([0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12})$'
  local lines=() line
  while IFS= read -r line; do lines+=("$line"); done <<< "$1"
  [ "${#lines[@]}" -eq 2 ] || signing_failed "it did not print two lines"
  [[ ${lines[0]} =~ $sha1_line ]] || signing_failed "unexpected identity line"
  IOS_SIGN_IDENTITY=${BASH_REMATCH[1]}
  [[ ${lines[1]} =~ $uuid_line ]] || signing_failed "unexpected profile line"
  IOS_PROFILE_UUID=${BASH_REMATCH[1]}
  readonly IOS_SIGN_IDENTITY IOS_PROFILE_UUID
}
unset IOS_SIGN_IDENTITY IOS_PROFILE_NAME IOS_PROFILE_UUID   # never values left by the env files
if ! signing=$(python3 "$ROOT/scripts/ios-signing.py" --keychain "$KC" --bundle-id "$BUNDLE_ID" \
                ${ASC_IOS_PROFILE_NAME:+--profile-name="$ASC_IOS_PROFILE_NAME"}); then
  signing_failed "reason above"
fi
read_signing "$signing"
echo "ios-testflight: signing with Apple Distribution ${IOS_SIGN_IDENTITY:0:8}…, profile $IOS_PROFILE_UUID"

# Apple's tools first: the export copies with /usr/bin/rsync (openrsync), which starts its other end as the first
# `rsync` on PATH, and the runner's Nix rsync 3.4 refuses openrsync's options ("Copy failed").
export PATH="/usr/bin:/bin:/usr/sbin:/sbin:$PATH"
auth=(-authenticationKeyPath "$ASC_KEY_PATH" -authenticationKeyID "$ASC_KEY_ID" -authenticationKeyIssuerID "$ASC_ISSUER_ID")
# Only the app target maps SUSLIK_APP_PROFILE to PROVISIONING_PROFILE_SPECIFIER.
# Xcode also passes command-line settings to Swift package resource bundles, which cannot use a profile.
sign=(CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM="$APPLE_TEAM_ID" CODE_SIGN_IDENTITY="$IOS_SIGN_IDENTITY"
      SUSLIK_APP_PROFILE="$IOS_PROFILE_UUID" OTHER_CODE_SIGN_FLAGS="--keychain $KC")

log="$work/archive.log"
if ! xcodebuild -project "$ROOT/iOS/Suslik.xcodeproj" -scheme Suslik -configuration Release -destination 'generic/platform=iOS' \
  -archivePath "$work/Suslik.xcarchive" -derivedDataPath "$work/derived" "${sign[@]}" CURRENT_PROJECT_VERSION="$BUILD" \
  archive > "$log" 2>&1; then
  grep -E 'error:|warning: .*(sign|profile)|ARCHIVE FAILED' "$log" | tail -30 | mask >&2
  exit 1
fi
tail -3 "$log" | mask

cat > "$work/export.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>method</key><string>app-store-connect</string>
  <key>destination</key><string>upload</string>
  <key>teamID</key><string>$APPLE_TEAM_ID</string>
  <key>signingStyle</key><string>manual</string>
  <key>signingCertificate</key><string>$IOS_SIGN_IDENTITY</string>
  <key>provisioningProfiles</key><dict><key>$BUNDLE_ID</key><string>$IOS_PROFILE_UUID</string></dict>
  <key>manageAppVersionAndBuildNumber</key><false/>
  <key>uploadSymbols</key><true/>
</dict></plist>
PLIST
log="$work/export.log"
if ! xcodebuild -exportArchive -archivePath "$work/Suslik.xcarchive" -exportOptionsPlist "$work/export.plist" \
  -exportPath "$work/out" "${auth[@]}" > "$log" 2>&1; then
  grep -E 'error|FAILED' "$log" | tail -20 | mask >&2
  # The reason is in Xcode's distribution logs, named on the "logs at" line.
  dist=$(sed -n 's/.*Created bundle at path "\(.*\.xcdistributionlogs\)".*/\1/p' "$log" | tail -1)
  [ -n "$dist" ] && grep -hE 'error|failed|Error Domain' "$dist"/IDEDistribution.standard.log | cut -c1-400 | tail -20 | mask >&2
  exit 1
fi
tail -3 "$log" | mask
echo "ios-testflight: build $BUILD uploaded; it shows in TestFlight once App Store Connect has processed it"
