#!/usr/bin/env bash
# Publishes a release of the app to GitHub, with the REST API (gh is not installed on the runner Mac): the Sparkle-signed
# zip, its disk image and its sparkle.json. Run by scripts/publish.sh, which signs the zip and writes the sparkle.json.
#
#   GITHUB_TOKEN=... GITHUB_REPOSITORY=owner/repo scripts/github-release.sh out/Suslik-1.2.3.zip 1.2.3 [out/Suslik.dmg] [out/sparkle.json]
#   scripts/github-release.sh --check-dmg out/Suslik.dmg    (only the image's check)
#
# Creates release v<version> at $GITHUB_SHA (the built commit; Actions sets it) as a prerelease, not the latest: the
# upstream channel, which a server on that channel serves at once. .github/workflows/promote.yml makes one the stable
# release (full and latest) later, without a rebuild. A tag that already has a release reuses it as it is. It uploads
# the zip, byte for byte, as Suslik-<version>.zip and Suslik.zip (and the image as Suslik-<version>.dmg and
# Suslik.dmg), replacing assets of those names, so a re-run is safe. The sparkle.json (what every Suslik server builds
# its appcast from: docs/PUBLISHING.md) is taken down first and uploaded last, so a release never shows one that
# describes other bytes. The stable links, https://github.com/<owner>/<repo>/releases/latest/download/Suslik.zip and
# …/Suslik.dmg (the website's download), are the newest stable release's. An image that is not Developer ID signed,
# notarized and stapled is refused before anything is uploaded. The token goes to curl through a config on stdin,
# never on a command line.
# GITHUB_API_URL (set by Actions) and GITHUB_UPLOAD_URL override the endpoints; tests point them at a local stub.
#
# SUSLIK_EXP=1: a release of Suslik Exp, the experimental channel's app (docs/EXPERIMENTAL.md), which only a server on
# the experimental channel reads: tag exp-<version>, named "Suslik Exp <version>", always a prerelease and never the
# latest (promote.sh never takes one). Its assets are the zip under its own name (SuslikExp-<version>_<build>.zip,
# from publish.sh), the image as SuslikExp-<version>.dmg, SHA256SUMS (the next argument) and the Sparkle metadata
# as sparkle-exp.json, never sparkle.json: a stable or upstream server builds Suslik's appcast from every release
# that has a sparkle.json, and would offer Suslik's users the other app. Nor Suslik.zip or Suslik.dmg (Suslik's
# download links and its older releases' fallback).
#   SUSLIK_EXP=1 ... github-release.sh out/SuslikExp-2.1.195_20301201101500.zip 2.1.195 "" out/sparkle-exp.json out/SHA256SUMS
set -euo pipefail
set +x
# check_dmg IMAGE: refuses (exit 1) an image that is not Developer ID signed, notarized and stapled. Codesign's output
# is read whole before matching (grep -q under pipefail would kill it with SIGPIPE).
check_dmg() {
  local sig assess
  [ -f "$1" ] || { echo "github-release: $1 does not exist" >&2; exit 1; }
  sig=$(codesign -dvv "$1" 2>&1 || true)
  case "$sig" in *"Authority=Developer ID Application:"*) ;; *) echo "github-release: refusing $1: not signed with a Developer ID Application identity" >&2; exit 1 ;; esac
  xcrun stapler validate "$1" >/dev/null 2>&1 || { echo "github-release: refusing $1: no valid stapled ticket" >&2; exit 1; }
  assess=$(spctl -a -t open --context context:primary-signature -v "$1" 2>&1 || true)
  case "$assess" in *"source=Notarized Developer ID"*) ;; *) echo "github-release: refusing $1: Gatekeeper does not call it Notarized Developer ID" >&2; exit 1 ;; esac
}
# --check-dmg IMAGE: only that check (CI runs it before publishing anything).
if [ "${1:-}" = --check-dmg ]; then check_dmg "${2:?usage: github-release.sh --check-dmg Suslik.dmg}"; echo "${2}: signed, notarized and stapled"; exit 0; fi
ZIP="${1:?usage: github-release.sh Suslik.zip version}" VERSION="${2:?usage: github-release.sh Suslik.zip version}"
: "${GITHUB_TOKEN:?GITHUB_TOKEN is not set}" "${GITHUB_REPOSITORY:?GITHUB_REPOSITORY is not set}"
DMG="${3:-}" SPARKLE_JSON="${4:-}" SUMS="${5:-}"
[ -f "$ZIP" ] || { echo "github-release: $ZIP does not exist" >&2; exit 1; }
[ -z "$SPARKLE_JSON" ] || [ -f "$SPARKLE_JSON" ] || { echo "github-release: $SPARKLE_JSON does not exist" >&2; exit 1; }
[ -z "$SUMS" ] || [ -f "$SUMS" ] || { echo "github-release: $SUMS does not exist" >&2; exit 1; }
[ -z "$DMG" ] || check_dmg "$DMG"
case "$VERSION" in ''|*[!0-9A-Za-z._-]*) echo "github-release: odd version '$VERSION'" >&2; exit 1 ;; esac
API="${GITHUB_API_URL:-https://api.github.com}"
if [ -n "${GITHUB_UPLOAD_URL:-}" ]; then UPLOAD="$GITHUB_UPLOAD_URL"
elif [ "$API" = https://api.github.com ]; then UPLOAD=https://uploads.github.com
else UPLOAD="$API"; fi
if [ "${SUSLIK_EXP:-}" = 1 ]; then
  EXP=1 TAG="exp-$VERSION" TITLE="Suslik Exp $VERSION" META=sparkle-exp.json
  ZIP_NAME="$(basename "$ZIP")"
  printf '%s\n' "$ZIP_NAME" | grep -Eqx '[A-Za-z0-9_.-]{1,100}\.zip' \
    || { echo "github-release: the zip's name '$ZIP_NAME' is not one a server takes (^[\\w.-]{1,100}\\.zip\$)" >&2; exit 1; }
  case "$ZIP_NAME" in SuslikExp-*) ;; *) echo "github-release: Suslik Exp's zip must be named SuslikExp-…, not '$ZIP_NAME'" >&2; exit 1 ;; esac
else
  EXP="" TAG="v$VERSION" TITLE="Suslik $VERSION" META=sparkle.json
  [ -z "$SUMS" ] || { echo "github-release: SHA256SUMS is Suslik Exp's (SUSLIK_EXP=1)" >&2; exit 1; }
fi
BODY="$(mktemp)"; trap 'rm -f "$BODY"' EXIT

# api METHOD URL [curl args...]: the response body goes to $BODY, the HTTP status is printed.
api() {
  local method="$1" url="$2"; shift 2
  printf 'header = "Authorization: Bearer %s"\n' "$GITHUB_TOKEN" | curl -sS --retry 3 -K - -o "$BODY" -w '%{http_code}' \
    -X "$method" -H 'Accept: application/vnd.github+json' -H 'X-GitHub-Api-Version: 2022-11-28' "$@" "$url"
}
field() { python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))[sys.argv[2]])' "$BODY" "$1"; }

code=$(api GET "$API/repos/$GITHUB_REPOSITORY/releases/tags/$TAG")
if [ "$code" = 404 ]; then
  code=$(api POST "$API/repos/$GITHUB_REPOSITORY/releases" -H 'Content-Type: application/json' \
    -d "{\"tag_name\":\"$TAG\",${GITHUB_SHA:+\"target_commitish\":\"$GITHUB_SHA\",}\"name\":\"$TITLE\",\"generate_release_notes\":true,\"prerelease\":true,\"make_latest\":\"false\"}")
  [ "$code" = 201 ] || { echo "github-release: creating $TAG failed (HTTP $code)" >&2; cat "$BODY" >&2; exit 1; }
elif [ "$code" != 200 ]; then
  echo "github-release: looking up $TAG failed (HTTP $code)" >&2; cat "$BODY" >&2; exit 1
fi
ID=$(field id)
# Suslik Exp's releases stay prereleases: one made a full release by hand is not published to.
[ -z "$EXP" ] || [ "$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get("prerelease") is True)' "$BODY")" = True ] \
  || { echo "github-release: $TAG is not a prerelease; Suslik Exp's releases must be" >&2; exit 1; }
# The assets already on the release, as "id name" lines, so a re-run can replace them.
code=$(api GET "$API/repos/$GITHUB_REPOSITORY/releases/$ID/assets?per_page=100")
[ "$code" = 200 ] || { echo "github-release: listing assets failed (HTTP $code)" >&2; exit 1; }
EXISTING=$(python3 -c 'import json,sys; [print(a["id"], a["name"]) for a in json.load(open(sys.argv[1]))]' "$BODY")

if [ -n "$EXP" ]; then
  ASSETS=("$ZIP_NAME|$ZIP|application/zip")
  [ -n "$DMG" ] && ASSETS+=("SuslikExp-$VERSION.dmg|$DMG|application/x-apple-diskimage")
  [ -n "$SUMS" ] && ASSETS+=("SHA256SUMS|$SUMS|text/plain")
else
  ASSETS=("Suslik-$VERSION.zip|$ZIP|application/zip" "Suslik.zip|$ZIP|application/zip")
  [ -n "$DMG" ] && ASSETS+=("Suslik-$VERSION.dmg|$DMG|application/x-apple-diskimage" "Suslik.dmg|$DMG|application/x-apple-diskimage")
fi
[ -n "$SPARKLE_JSON" ] && ASSETS+=("$META|$SPARKLE_JSON|application/json")
# Never Suslik's names on Suslik Exp's release (above): checked here too, before anything is uploaded.
if [ -n "$EXP" ]; then
  for A in "${ASSETS[@]}"; do
    case "${A%%|*}" in sparkle.json|Suslik.zip|Suslik.dmg|Suslik-*) echo "github-release: refusing to put ${A%%|*} on Suslik Exp's release $TAG" >&2; exit 1 ;; esac
  done
fi
# drop NAME: deletes the release's asset of that name, if it has one.
drop() {
  while read -r AID ANAME; do
    [ "$ANAME" = "$1" ] || continue
    code=$(api DELETE "$API/repos/$GITHUB_REPOSITORY/releases/assets/$AID")
    [ "$code" = 204 ] || { echo "github-release: deleting old $1 failed (HTTP $code)" >&2; exit 1; }
  done <<< "$EXISTING"
}
[ -z "$SPARKLE_JSON" ] || drop "$META"
for A in "${ASSETS[@]}"; do
  IFS='|' read -r NAME FILE TYPE <<< "$A"
  [ "$NAME" = "$META" ] || drop "$NAME"
  code=$(api POST "$UPLOAD/repos/$GITHUB_REPOSITORY/releases/$ID/assets?name=$NAME" -H "Content-Type: $TYPE" --data-binary @"$FILE")
  [ "$code" = 201 ] || { echo "github-release: uploading $NAME failed (HTTP $code)" >&2; cat "$BODY" >&2; exit 1; }
  size=$(wc -c < "$FILE" | tr -d ' ')
  [ "$(field size)" = "$size" ] || { echo "github-release: $NAME is $(field size) bytes on GitHub, $size here" >&2; exit 1; }
  echo "uploaded $NAME to $TAG ($size bytes)"
done
if [ -n "$EXP" ]; then
  echo "published $TAG as a prerelease (experimental: Suslik Exp), never the latest"
  echo "download: https://github.com/$GITHUB_REPOSITORY/releases/download/$TAG/$ZIP_NAME"
  exit 0
fi
echo "published $TAG as a prerelease (upstream); promote.yml makes it stable"
echo "download: https://github.com/$GITHUB_REPOSITORY/releases/download/$TAG/Suslik-$VERSION.zip"
[ -z "$DMG" ] || echo "download: https://github.com/$GITHUB_REPOSITORY/releases/download/$TAG/Suslik-$VERSION.dmg"
