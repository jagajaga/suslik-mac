#!/usr/bin/env bash
# Promotes a published release to stable: the prerelease v<version> (what every main build is published as, the
# upstream channel, scripts/github-release.sh) becomes a full release and the latest. No rebuild: the same zip, image
# and sparkle.json. A server on the stable channel serves it from then on, and the download links
# (releases/latest/download/Suslik.dmg) point at it. Run by .github/workflows/promote.yml.
#
#   GITHUB_TOKEN=... GITHUB_REPOSITORY=owner/repo scripts/promote.sh [v2.1.90]
#
# Without a tag: the newest prerelease v<major>.<minor>.<patch> (by version). A missing tag and a draft are refused; an
# already stable release is made the latest again (harmless). With the REST API, as github-release.sh (gh is not
# installed on the runner Mac); the token goes to curl through a config on stdin, never on a command line.
# GITHUB_API_URL (set by Actions) overrides the endpoint; tests point it at a local stub.
set -euo pipefail
set +x
: "${GITHUB_TOKEN:?GITHUB_TOKEN is not set}" "${GITHUB_REPOSITORY:?GITHUB_REPOSITORY is not set}"
TAG="${1:-}"
API="${GITHUB_API_URL:-https://api.github.com}"
BODY="$(mktemp)"; trap 'rm -f "$BODY"' EXIT

api() {
  local method="$1" url="$2"; shift 2
  printf 'header = "Authorization: Bearer %s"\n' "$GITHUB_TOKEN" | curl -sS --retry 3 --max-time 30 -K - -o "$BODY" \
    -w '%{http_code}' -X "$method" -H 'Accept: application/vnd.github+json' -H 'X-GitHub-Api-Version: 2022-11-28' "$@" "$url"
}
field() { python3 -c 'import json,sys; v=json.load(open(sys.argv[1])).get(sys.argv[2]); print(str(v).lower() if isinstance(v, bool) else v)' "$BODY" "$1"; }

if [ -z "$TAG" ]; then
  # The newest prerelease by version, across every page of releases (newest first; a short page is the last).
  page=1 found=""
  while :; do
    code=$(api GET "$API/repos/$GITHUB_REPOSITORY/releases?per_page=100&page=$page")
    [ "$code" = 200 ] || { echo "promote: listing releases failed (HTTP $code)" >&2; exit 1; }
    out=$(python3 -c 'import json, re, sys
rs = json.load(open(sys.argv[1]))
print(len(rs))
for r in rs:
    m = re.fullmatch(r"v(\d+)\.(\d+)\.(\d+)", r.get("tag_name") or "")
    if m and r.get("prerelease") and not r.get("draft"): print(r["tag_name"])' "$BODY")
    found="$found
$(printf '%s\n' "$out" | sed 1d)"
    [ "$(printf '%s\n' "$out" | head -1)" -ge 100 ] || break
    page=$((page + 1))
  done
  TAG=$(printf '%s\n' "$found" | sed '/^$/d' | sed 's/^v//' | sort -t. -k1,1n -k2,2n -k3,3n | tail -1)
  [ -n "$TAG" ] || { echo "promote: no prerelease to promote" >&2; exit 1; }
  TAG="v$TAG"
fi
printf '%s\n' "$TAG" | grep -Eqx 'v[0-9]+\.[0-9]+\.[0-9]+' || { echo "promote: '$TAG' is not a tag like v2.1.90" >&2; exit 1; }

# A draft has no tag yet, so /releases/tags/<tag> does not find it: a missing tag and a draft are both refused here.
code=$(api GET "$API/repos/$GITHUB_REPOSITORY/releases/tags/$TAG")
[ "$code" = 404 ] && { echo "promote: $TAG has no published release" >&2; exit 1; }
[ "$code" = 200 ] || { echo "promote: looking up $TAG failed (HTTP $code)" >&2; exit 1; }
[ "$(field draft)" = false ] || { echo "promote: $TAG is a draft; refusing" >&2; exit 1; }
ID=$(field id)
was=$( [ "$(field prerelease)" = true ] && echo prerelease || echo "already stable" )

code=$(api PATCH "$API/repos/$GITHUB_REPOSITORY/releases/$ID" -H 'Content-Type: application/json' \
  -d '{"prerelease":false,"make_latest":"true"}')
[ "$code" = 200 ] || { echo "promote: updating $TAG failed (HTTP $code)" >&2; cat "$BODY" >&2; exit 1; }
[ "$(field prerelease)" = false ] || { echo "promote: $TAG is still a prerelease after the update" >&2; exit 1; }
echo "promoted $TAG ($was) to stable: a full release, and the latest"
