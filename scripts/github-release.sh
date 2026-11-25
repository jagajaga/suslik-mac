#!/usr/bin/env bash
# Publishes a zip of the app as a GitHub release, with the REST API (gh is not installed on the runner Mac).
#
#   GITHUB_TOKEN=... GITHUB_REPOSITORY=owner/repo scripts/github-release.sh out/Suslik.zip 1.2.3
#
# Creates release v<version> at $GITHUB_SHA (the built commit; Actions sets it), or reuses it when the tag already has one) and uploads the zip as Suslik-<version>.zip and
# Suslik.zip, replacing assets of those names, so a re-run is safe. The stable link is
# https://github.com/<owner>/<repo>/releases/latest/download/Suslik.zip. The token goes to curl through a config on
# stdin, never on a command line. GITHUB_API_URL (set by Actions) and GITHUB_UPLOAD_URL override the endpoints; tests
# point them at a local stub.
set -euo pipefail
set +x
ZIP="${1:?usage: github-release.sh Suslik.zip version}" VERSION="${2:?usage: github-release.sh Suslik.zip version}"
: "${GITHUB_TOKEN:?GITHUB_TOKEN is not set}" "${GITHUB_REPOSITORY:?GITHUB_REPOSITORY is not set}"
[ -f "$ZIP" ] || { echo "github-release: $ZIP does not exist" >&2; exit 1; }
case "$VERSION" in ''|*[!0-9A-Za-z._-]*) echo "github-release: odd version '$VERSION'" >&2; exit 1 ;; esac
API="${GITHUB_API_URL:-https://api.github.com}"
if [ -n "${GITHUB_UPLOAD_URL:-}" ]; then UPLOAD="$GITHUB_UPLOAD_URL"
elif [ "$API" = https://api.github.com ]; then UPLOAD=https://uploads.github.com
else UPLOAD="$API"; fi
TAG="v$VERSION"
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
    -d "{\"tag_name\":\"$TAG\",${GITHUB_SHA:+\"target_commitish\":\"$GITHUB_SHA\",}\"name\":\"Suslik $VERSION\",\"generate_release_notes\":true,\"make_latest\":\"true\"}")
  [ "$code" = 201 ] || { echo "github-release: creating $TAG failed (HTTP $code)" >&2; cat "$BODY" >&2; exit 1; }
elif [ "$code" != 200 ]; then
  echo "github-release: looking up $TAG failed (HTTP $code)" >&2; cat "$BODY" >&2; exit 1
fi
ID=$(field id)
# The assets already on the release, as "id name" lines, so a re-run can replace them.
code=$(api GET "$API/repos/$GITHUB_REPOSITORY/releases/$ID/assets?per_page=100")
[ "$code" = 200 ] || { echo "github-release: listing assets failed (HTTP $code)" >&2; exit 1; }
EXISTING=$(python3 -c 'import json,sys; [print(a["id"], a["name"]) for a in json.load(open(sys.argv[1]))]' "$BODY")

for NAME in "Suslik-$VERSION.zip" Suslik.zip; do
  while read -r AID ANAME; do
    [ "$ANAME" = "$NAME" ] || continue
    code=$(api DELETE "$API/repos/$GITHUB_REPOSITORY/releases/assets/$AID")
    [ "$code" = 204 ] || { echo "github-release: deleting old $NAME failed (HTTP $code)" >&2; exit 1; }
  done <<< "$EXISTING"
  code=$(api POST "$UPLOAD/repos/$GITHUB_REPOSITORY/releases/$ID/assets?name=$NAME" -H 'Content-Type: application/zip' --data-binary @"$ZIP")
  [ "$code" = 201 ] || { echo "github-release: uploading $NAME failed (HTTP $code)" >&2; cat "$BODY" >&2; exit 1; }
  echo "uploaded $NAME to $TAG"
done
echo "download: https://github.com/$GITHUB_REPOSITORY/releases/latest/download/Suslik.zip"
