#!/usr/bin/env bash
# Publishes out/Suslik.app (scripts/bundle.sh) as a Sparkle update, to this repository's GitHub releases and nowhere
# else: zips it, signs the zip with the EdDSA key, checks the signature against the app's own SUPublicEDKey and that
# the previous release can update to it (scripts/update_path.py), writes out/sparkle.json (what every Suslik server
# builds its appcast from: docs/PUBLISHING.md) and uploads that very zip, the disk image and sparkle.json to the release
# v<version> (scripts/github-release.sh).
#   GITHUB_TOKEN=... GITHUB_REPOSITORY=owner/repo scripts/publish.sh [out/Suslik.dmg]
# Needs the private key, ~/.suslik-signing/sparkle-ed25519.key on the publishing Mac (or SPARKLE_KEY_FILE). Run by
# .github/workflows/ci.yml for every push to main. SUSLIK_REQUIRE_NOTARIZED=1 refuses an app that is not Developer ID
# signed and stapled.
# SUSLIK_EXP=1: "out/Suslik Exp.app" (scripts/bundle.sh SUSLIK_EXP=1), the experimental channel's app, published by
# .github/workflows/experimental.yml as the prerelease exp-<version> (docs/EXPERIMENTAL.md): the zip as
# SuslikExp-<version>_<build>.zip, its metadata as out/sparkle-exp.json (never sparkle.json, which every Suslik server
# reads) and SHA256SUMS, no disk image; the update path checked against the previous exp- release only. Same key,
# same checks.
set -euo pipefail
DMG="${1:-}"
cd "$(dirname "$0")/.."
: "${GITHUB_TOKEN:?GITHUB_TOKEN is not set}" "${GITHUB_REPOSITORY:?GITHUB_REPOSITORY is not set}"
KEY="${SPARKLE_KEY_FILE:-$HOME/.suslik-signing/sparkle-ed25519.key}"
SPARKLE=2.10.1 SPARKLE_SHA256=1a856d2a9edb8e628de88121d7be04cf0e2167f8641650b78fca00b14244cf27
if [ "${SUSLIK_EXP:-}" = 1 ]; then APP="out/Suslik Exp.app" CHANNEL=exp META=out/sparkle-exp.json
else APP=out/Suslik.app CHANNEL=mac META=out/sparkle.json; fi
plist() { /usr/libexec/PlistBuddy -c "Print :$1" "$APP/Contents/Info.plist"; }
VERSION=$(plist CFBundleShortVersionString) BUILD=$(plist CFBundleVersion) PUBKEY=$(plist SUPublicEDKey)
MIN_OS=$(plist LSMinimumSystemVersion)
# The app is the channel's: Suslik Exp's bundle id ends in .exp (SuslikKit AppIdentity), Suslik's never does.
BUNDLE_ID=$(plist CFBundleIdentifier)
case "$BUNDLE_ID" in *.exp) APP_CHANNEL=exp ;; *) APP_CHANNEL=mac ;; esac
[ "$APP_CHANNEL" = "$CHANNEL" ] || { echo "publish: $APP ($BUNDLE_ID) is not the $CHANNEL channel's app" >&2; exit 1; }
# Suslik Exp is published as a zip only (its first install too): the disk image is Suslik's.
[ "$CHANNEL" = mac ] || [ -z "$DMG" ] || { echo "publish: Suslik Exp has no disk image" >&2; exit 1; }
# A signed-and-notarized build only: the ad-hoc app must never reach users. All of codesign's output is read into a
# variable first (grep -q would close the pipe early and make codesign die of SIGPIPE under pipefail).
if [ "${SUSLIK_REQUIRE_NOTARIZED:-}" = 1 ]; then
  SIGINFO=$(codesign -dvv "$APP" 2>&1 || true)
  case "$SIGINFO" in *"Authority=Developer ID Application:"*) ;; *) echo "not notarized: refusing to publish ($APP is not signed with a Developer ID Application identity)" >&2; exit 1 ;; esac
  xcrun stapler validate "$APP" >/dev/null 2>&1 || { echo "not notarized: refusing to publish ($APP has no valid stapled ticket)" >&2; exit 1; }
fi
[ -f "$KEY" ] || { echo "no Sparkle key (SPARKLE_KEY_FILE, or ~/.suslik-signing/sparkle-ed25519.key)" >&2; exit 1; }

# Sparkle's command line tools (sign_update), from its release, checked against the known hash.
TOOLS="$HOME/Library/Caches/sparkle-$SPARKLE/bin"
if [ ! -x "$TOOLS/sign_update" ]; then
  D="$(dirname "$TOOLS")"; rm -rf "$D"; mkdir -p "$D"
  curl -sSfL --retry 3 -o "$D/s.tar.xz" "https://github.com/sparkle-project/Sparkle/releases/download/$SPARKLE/Sparkle-$SPARKLE.tar.xz"
  echo "$SPARKLE_SHA256  $D/s.tar.xz" | shasum -a 256 -c >/dev/null
  tar -xf "$D/s.tar.xz" -C "$D" && rm "$D/s.tar.xz"
fi

codesign --verify --deep --strict "$APP"
# The zip users download and Sparkle installs: signed here and uploaded as it is, never zipped again.
if [ "$CHANNEL" = exp ]; then ZIP="out/SuslikExp-${VERSION}_$BUILD.zip"; else ZIP="out/Suslik-$VERSION.zip"; fi
rm -f "$ZIP"; ditto -c -k --sequesterRsrc --keepParent "$APP" "$ZIP"
SIG=$("$TOOLS/sign_update" -p -f "$KEY" "$ZIP")
LEN=$(stat -f %z "$ZIP")
SHA=$(shasum -a 256 "$ZIP" | cut -d' ' -f1)
# What the app will check: this signature under the public key in its Info.plist (a key mismatch would fail every update).
V="$(mktemp -d)"
cat > "$V/v.swift" <<'SWIFT'
import CryptoKit
import Foundation
let a = CommandLine.arguments
let key = try Curve25519.Signing.PublicKey(rawRepresentation: Data(base64Encoded: a[1])!)
let ok = key.isValidSignature(Data(base64Encoded: a[3])!, for: try Data(contentsOf: URL(fileURLWithPath: a[2])))
print(ok ? "signature matches SUPublicEDKey" : "signature does NOT match SUPublicEDKey"); exit(ok ? 0 : 1)
SWIFT
swift "$V/v.swift" "$PUBKEY" "$ZIP" "$SIG"; rm -rf "$V"
# What the release people have installed will check (scripts/update_path.py): a higher build, this signature under ITS
# key, the same minimum macOS. A build that fails this would be published and never reach anyone.
python3 scripts/update_path.py --app "$APP" --zip "$ZIP" --signature "$SIG" --channel "$CHANNEL"

# What this build brings, in the users' words: the `Changelog:` paragraphs of the commits since the previous release
# (scripts/changelog_notes.py), shown in the apps' Settings ▸ Updates. Never stops a publish: no notes is "[]".
NOTES=$(python3 scripts/changelog_notes.py HEAD ${SUSLIK_EXP:+--exp} 2>/dev/null || echo '[]')
echo "notes: $NOTES"
# sparkle.json: everything a server needs for this build's appcast item, the zip being the release's asset of that name.
python3 - "$VERSION" "$BUILD" "$(basename "$ZIP")" "$LEN" "$SIG" "$MIN_OS" "$SHA" "$NOTES" > "$META" <<'PY'
import json, sys
version, build, asset, length, sig, min_os, sha, notes = sys.argv[1:]
notes = json.loads(notes)
assert isinstance(notes, list) and all(isinstance(n, str) for n in notes), notes
print(json.dumps({"version": version, "build": int(build), "asset": asset, "length": int(length), "edSignature": sig,
                  "minimumSystemVersion": min_os, "sha256": sha, "notes": notes}, ensure_ascii=False, separators=(",", ":")))
PY
cat "$META"
if [ "$CHANNEL" = exp ]; then
  # The checksums of what the release carries, as `shasum -a 256 -c` reads them.
  (cd out && shasum -a 256 "$(basename "$ZIP")") > out/SHA256SUMS
  cat out/SHA256SUMS
  SUSLIK_EXP=1 scripts/github-release.sh "$ZIP" "$VERSION" "" "$META" out/SHA256SUMS
  echo "published Suslik Exp $VERSION ($BUILD): https://github.com/$GITHUB_REPOSITORY/releases/tag/exp-$VERSION"
  exit 0
fi
scripts/github-release.sh "$ZIP" "$VERSION" "$DMG" out/sparkle.json
echo "published $VERSION ($BUILD): https://github.com/$GITHUB_REPOSITORY/releases/tag/v$VERSION"
