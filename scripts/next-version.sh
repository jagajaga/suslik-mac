#!/bin/sh
# Prints the version of the next Mac release ("2.1.5"): one patch above this repository's latest GitHub release
# (v<version>, scripts/github-release.sh), and never below the VERSION file (owner, 2026-11-16: "normal numbers for
# versions"; raise the major or minor by editing VERSION).
#   [GITHUB_TOKEN=... GITHUB_REPOSITORY=owner/repo] next-version.sh mac
# CI sets both (the token reads the releases while the repository is private); a local run without them prints VERSION
# as it is. No release yet: VERSION. GITHUB_API_URL (set by Actions) overrides the endpoint; tests point it at a stub.
set -eu
base=$(tr -d ' \n' < "$(dirname "$0")/../VERSION")
case "$base" in *[!0-9.]*|"") echo "next-version: VERSION must be like 2.1.4, got '$base'" >&2; exit 1;; esac
[ "${1:-}" = mac ] || { echo "usage: next-version.sh mac" >&2; exit 1; }
if [ -z "${GITHUB_TOKEN:-}" ] || [ -z "${GITHUB_REPOSITORY:-}" ]; then
  echo "$base"; exit 0
fi
body=$(mktemp); trap 'rm -f "$body"' EXIT
# The token goes to curl through a config on stdin, never on a command line.
get() {
  printf 'header = "Authorization: Bearer %s"\n' "$GITHUB_TOKEN" | curl -sS --retry 3 --max-time 20 -K - -o "$body" \
    -w '%{http_code}' -H 'Accept: application/vnd.github+json' -H 'X-GitHub-Api-Version: 2022-11-28' \
    "${GITHUB_API_URL:-https://api.github.com}/repos/$GITHUB_REPOSITORY$1" \
    || { echo "next-version: could not reach the GitHub API" >&2; exit 1; }
}
code=$(get /releases/latest)
case "$code" in
  # No release yet, or a token that cannot see the (private) repository: only the first is VERSION.
  404) [ "$(get "")" = 200 ] || { echo "next-version: $GITHUB_REPOSITORY is not readable with this token" >&2; exit 1; }
       echo "$base"; exit 0 ;;
  200) ;;
  *) echo "next-version: reading the latest release failed (HTTP $code)" >&2; exit 1 ;;
esac
pub=$(python3 -c 'import json, sys; print(json.load(open(sys.argv[1])).get("tag_name", ""))' "$body" \
  | sed -n 's/^v\{0,1\}\([0-9][0-9]*\.[0-9][0-9]*\.[0-9][0-9]*\)$/\1/p')
[ -n "$pub" ] || { echo "next-version: the latest release's tag is not v<major>.<minor>.<patch>" >&2; exit 1; }
next="${pub%.*}.$(( ${pub##*.} + 1 ))"
# The higher of the two.
printf '%s\n%s\n' "$base" "$next" | sort -t. -k1,1n -k2,2n -k3,3n | tail -1
