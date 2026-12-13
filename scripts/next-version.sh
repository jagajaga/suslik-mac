#!/bin/sh
# Prints the version of the next Mac release ("2.1.5"): one patch above the highest v<major>.<minor>.<patch> among this
# repository's GitHub releases, stable or prerelease (every main build is published as a prerelease,
# scripts/github-release.sh, so the latest stable one is not the highest), and its tags; never below the VERSION file
# (owner: "normal numbers for versions"; raise the major or minor by editing VERSION).
#   [GITHUB_TOKEN=... GITHUB_REPOSITORY=owner/repo] next-version.sh mac
#   ... next-version.sh exp
# exp: the next release of Suslik Exp, the experimental channel's app (tag exp-<version>, docs/EXPERIMENTAL.md): one
# patch above the highest exp-<major>.<minor>.<patch>, and never below what `mac` prints, so its numbers keep up with
# the upstream channel's. An exp- release never counts for `mac`.
# CI sets both (the token reads the releases while the repository is private); a local run without them prints VERSION
# as it is. No release or tag yet: VERSION. GITHUB_API_URL (set by Actions) overrides the endpoint; tests point it at a stub.
set -eu
base=$(tr -d ' \n' < "$(dirname "$0")/../VERSION")
case "$base" in *[!0-9.]*|"") echo "next-version: VERSION must be like 2.1.4, got '$base'" >&2; exit 1;; esac
case "${1:-}" in mac|exp) mode=$1 ;; *) echo "usage: next-version.sh mac|exp" >&2; exit 1 ;; esac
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
# Every release, newest first, a page at a time (a page of fewer than 100 is the last); drafts have no tag yet.
tags=""
page=1
while :; do
  code=$(get "/releases?per_page=100&page=$page")
  [ "$code" = 200 ] || { echo "next-version: reading the releases of $GITHUB_REPOSITORY failed (HTTP $code)" >&2; exit 1; }
  got=$(python3 -c 'import json, sys
rs = json.load(open(sys.argv[1]))
print(len(rs))
for r in rs:
    if not r.get("draft"): print(r.get("tag_name", ""))' "$body")
  tags="$tags
$(printf '%s\n' "$got" | sed 1d)"
  [ "$(printf '%s\n' "$got" | head -1)" -ge 100 ] || break
  page=$((page + 1))
done
# The repository's own tags too (the build checks out the full history): a tag whose release is gone still names a
# version that is taken.
tags="$tags
$(git -C "$(dirname "$0")/.." tag -l 'v*' 'exp-*' 2>/dev/null || true)"
# highest PATTERN: the highest version among the tags that match the sed pattern (its \1).
highest() { printf '%s\n' "$tags" | sed -n "s/$1/\\1/p" | sort -t. -k1,1n -k2,2n -k3,3n | tail -1; }
above() { echo "${1%.*}.$(( ${1##*.} + 1 ))"; }
higher() { printf '%s\n%s\n' "$1" "$2" | sed '/^$/d' | sort -t. -k1,1n -k2,2n -k3,3n | tail -1; }
V='\([0-9][0-9]*\.[0-9][0-9]*\.[0-9][0-9]*\)'
pub=$(highest "^v\{0,1\}$V\$")
next=$base
[ -z "$pub" ] || next=$(higher "$base" "$(above "$pub")")
if [ "$mode" = exp ]; then
  exp=$(highest "^exp-$V\$")
  [ -z "$exp" ] || next=$(higher "$next" "$(above "$exp")")
fi
echo "$next"
