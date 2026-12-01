#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Developer ID signs, notarizes and staples an app or a disk image, from the signing keychain on this Mac.
#
#   APPLE_TEAM_ID=<team> scripts/notarize.sh out/Suslik.app
#   APPLE_TEAM_ID=<team> scripts/notarize.sh out/Suslik.dmg    (scripts/make-dmg.sh, from the notarized app)
#
# Reads ~/.suslik-signing/signing.env (or $SIGNING_ENV): SIGNING_KEYCHAIN, SIGNING_KEYCHAIN_PASSWORD_FILE, NOTARY_PROFILE.
# The file lives on the runner, never in the repo. The keychain is unlocked and put on the user search list only
# while this runs; the list is restored exactly and the keychain locked on any exit. Exit 0 only when the app (or the
# image) is signed, notarized, stapled and Gatekeeper says "source=Notarized Developer ID" (for an image: as it judges
# a downloaded one being opened, spctl -t open --context context:primary-signature).
set -euo pipefail
set +x

APP="${1:?usage: notarize.sh path/to/Suslik.app|Suslik.dmg}"
: "${APPLE_TEAM_ID:?set APPLE_TEAM_ID (the repository variable)}"
case "$APP" in
  *.dmg) [ -f "$APP" ] || { echo "notarize: $APP is not a disk image" >&2; exit 1; }
         APP="$(cd "$(dirname "$APP")" && pwd)/$(basename "$APP")" ;;
  *) [ -d "$APP" ] || { echo "notarize: $APP is not an app bundle" >&2; exit 1; }
     APP="$(cd "$APP" && pwd)" ;;
esac
HERE="$(cd "$(dirname "$0")" && pwd)"
. "$HERE/sign-lib.sh"

# A GitHub runner here is a launchd daemon, outside the user's login session: there the keychain's identity counts as
# not valid and codesign finds none. Signing runs inside the user's session (as scripts/screen-session.sh does).
if [ "${NOTARIZE_IN_SESSION:-}" != 1 ] && [ "$(launchctl managername 2>/dev/null)" = System ]; then
  exec sudo -n launchctl asuser "$(id -u)" sudo -n -u "$(id -un)" env NOTARIZE_IN_SESSION=1 HOME="$HOME" \
    APPLE_TEAM_ID="$APPLE_TEAM_ID" ${SIGNING_ENV:+SIGNING_ENV="$SIGNING_ENV"} PATH="$PATH" "$BASH" "$HERE/notarize.sh" "$APP"
fi

ENV_FILE="${SIGNING_ENV:-$HOME/.suslik-signing/signing.env}"
[ -f "$ENV_FILE" ] || { echo "notarize: the signing env file (SIGNING_ENV, or ~/.suslik-signing/signing.env) is missing (see docs/PUBLISHING.md, Signing and notarization)" >&2; exit 1; }
set -a; . "$ENV_FILE"; set +a
: "${SIGNING_KEYCHAIN:?not set in the signing env file}" "${SIGNING_KEYCHAIN_PASSWORD_FILE:?not set in the signing env file}" "${NOTARY_PROFILE:?not set in the signing env file}"
KC="$SIGNING_KEYCHAIN"

# Both runners on this Mac share one user and one keychain search list: one signer at a time.
mkdir -p "$(dirname "$ENV_FILE")"
exec 9>"$(dirname "$ENV_FILE")/lock"
python3 -c 'import fcntl; fcntl.flock(9, fcntl.LOCK_EX)'

saved_list=$(security list-keychains -d user | tr -d '" ')
work="$(mktemp -d -t suslik-notarize)"
restore() {
  # shellcheck disable=SC2086
  if [ -n "$saved_list" ]; then security list-keychains -d user -s $saved_list || true
  else defaults delete com.apple.security DLDBSearchList 2>/dev/null || true; fi
  security lock-keychain "$KC" || true
  rm -rf "$work"
}
trap restore EXIT

security unlock-keychain -p "$(cat "$SIGNING_KEYCHAIN_PASSWORD_FILE")" "$KC"
# shellcheck disable=SC2086
security list-keychains -d user -s "$KC" $saved_list

ID=$(security find-identity -v -p codesigning "$KC" | grep "Developer ID Application" | grep "($APPLE_TEAM_ID)" | head -1 | sed -E 's/.*"(.*)"/\1/' || true)
[ -n "$ID" ] || { echo "notarize: no Developer ID Application identity for the team in the signing keychain" >&2; exit 1; }

# From here the app is named relative to its folder: codesign, stapler and spctl print the path they were given, and
# the absolute one is in the runner account's home.
cd "$(dirname "$APP")"
APP="$(basename "$APP")"
export APP
case "$APP" in
  *.dmg)
    # The image itself is signed (no hardened runtime: that is for code) and sent as it is.
    codesign --force --timestamp --keychain "$KC" --sign "$ID" "$APP"
    codesign --verify --strict "$APP"
    upload="$APP" ;;
  *)
    sign_all --options runtime --timestamp --keychain "$KC" --sign "$ID"
    sign_app "$APP" --options runtime --timestamp --keychain "$KC" --sign "$ID"
    codesign --verify --deep --strict "$APP"   # not --verbose=2: it lists every nested part by absolute path
    ditto -c -k --keepParent "$APP" "$work/Suslik.zip"
    upload="$work/Suslik.zip" ;;
esac
submit_rc=0
xcrun notarytool submit "$upload" --keychain-profile "$NOTARY_PROFILE" --keychain "$KC" \
  --wait --timeout 30m --output-format json > "$work/result.json" || submit_rc=$?
field() { python3 -c 'import json,sys
try: print(json.load(open(sys.argv[1])).get(sys.argv[2], ""))
except Exception: print("")' "$work/result.json" "$1"; }
status=$(field status)
if [ "$status" != "Accepted" ]; then
  id=$(field id)
  echo "notarize: Apple's notary service answered '${status:-nothing}' (notarytool exit ${submit_rc:-0})" >&2
  cat "$work/result.json" >&2 || true
  [ -n "$id" ] && xcrun notarytool log "$id" --keychain-profile "$NOTARY_PROFILE" --keychain "$KC" || true
  exit 1
fi

xcrun stapler staple "$APP"
xcrun stapler validate "$APP"
case "$APP" in
  *.dmg) assess=$(spctl -a -t open --context context:primary-signature -vv "$APP" 2>&1) || { echo "$assess"; exit 1; } ;;
  *) assess=$(spctl -a -t exec -vv "$APP" 2>&1) || { echo "$assess"; exit 1; } ;;
esac
echo "$assess"
case "$assess" in *"source=Notarized Developer ID"*) ;; *) echo "notarize: Gatekeeper does not call it Notarized Developer ID" >&2; exit 1 ;; esac
