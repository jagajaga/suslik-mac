#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Keeps the `experimental` branch (main plus the experimental features: Suslik Exp, docs/EXPERIMENTAL.md) up to date
# with main. Run by .github/workflows/experimental-sync.yml, in the repository's checkout:
#
#   GITHUB_TOKEN=... GITHUB_REPOSITORY=owner/repo scripts/experimental-sync.sh
#
# - experimental already has every commit of main (or there is no experimental branch yet): nothing to do;
# - main merges cleanly: the merge (a fast-forward when experimental has nothing of its own) is pushed to
#   experimental, never forced (a push that is not a fast-forward of what is there is refused, and the next run tries
#   again), and experimental.yml is started on it: a push made with the job's token starts no workflow by itself;
# - it does not: nothing is pushed, an issue says which files conflict and how to merge them by hand (one issue: an
#   open one of the same title is left as it is), and the run fails. Once main merges again (cleanly, or by hand so
#   that experimental has it already), the next run closes that issue, saying how.
# The merge is made in a temporary worktree, so the runner's checkout is never touched. With the REST API (gh is not
# installed on the runner Mac); the token goes to curl through a config on stdin, never on a command line.
# GITHUB_API_URL (set by Actions) overrides the endpoint; SYNC_REMOTE (default origin) the remote; tests use both.
# SYNC_MIN_LAG_HOURS (a push to main sets it): merge only once the oldest commit of main that experimental lacks is that
# many hours old, so a busy day of pushes makes one Exp build every so often, not one per push. Empty: merge now.
set -euo pipefail
set +x
: "${GITHUB_TOKEN:?GITHUB_TOKEN is not set}" "${GITHUB_REPOSITORY:?GITHUB_REPOSITORY is not set}"
API="${GITHUB_API_URL:-https://api.github.com}"
REMOTE="${SYNC_REMOTE:-origin}"
TITLE="experimental: main does not merge cleanly"
BODY="$(mktemp)" WT="$(mktemp -d)" REPO="$(pwd)"
cleanup() { cd "$REPO"; git worktree remove --force "$WT" >/dev/null 2>&1 || rm -rf "$WT"; git worktree prune; rm -f "$BODY" "$BODY.issue"; }
trap cleanup EXIT

api() {
  local method="$1" url="$2"; shift 2
  printf 'header = "Authorization: Bearer %s"\n' "$GITHUB_TOKEN" | curl -sS --retry 3 --max-time 30 -K - -o "$BODY" \
    -w '%{http_code}' -X "$method" -H 'Accept: application/vnd.github+json' -H 'X-GitHub-Api-Version: 2022-11-28' "$@" "$url"
}

# The number of the open conflict issue (any page of open issues), or nothing.
find_issue() {
  local page=1 found code
  while :; do
    code=$(api GET "$API/repos/$GITHUB_REPOSITORY/issues?state=open&per_page=100&page=$page")
    [ "$code" = 200 ] || { echo "experimental-sync: listing issues failed (HTTP $code)" >&2; return 1; }
    found=$(python3 -c 'import json, sys
rs = json.load(open(sys.argv[1]))
print(len(rs))
print(next((str(r["number"]) for r in rs if r.get("title") == sys.argv[2] and "pull_request" not in r), ""))' "$BODY" "$TITLE")
    if [ -n "$(printf '%s\n' "$found" | sed -n 2p)" ]; then printf '%s\n' "$found" | sed -n 2p; return 0; fi
    [ "$(printf '%s\n' "$found" | head -1)" -ge 100 ] || return 0
    page=$((page + 1))
  done
}

# Main merges into experimental again: an open conflict issue is closed, with a comment saying how. Best effort: a
# failure here is said, and the run still succeeds (experimental is right; the issue can be closed by hand).
close_issue() {
  local n code
  n=$(find_issue) || { echo "experimental-sync: could not look for an open conflict issue" >&2; return 0; }
  [ -n "$n" ] || return 0
  python3 -c 'import json, sys; print(json.dumps({"body": sys.argv[1]}))' "$1" > "$BODY.issue"
  code=$(api POST "$API/repos/$GITHUB_REPOSITORY/issues/$n/comments" -H 'Content-Type: application/json' --data-binary @"$BODY.issue")
  [ "$code" = 201 ] || echo "experimental-sync: commenting on issue #$n failed (HTTP $code)" >&2
  code=$(api PATCH "$API/repos/$GITHUB_REPOSITORY/issues/$n" -H 'Content-Type: application/json' \
    -d '{"state":"closed","state_reason":"completed"}')
  if [ "$code" = 200 ]; then echo "experimental-sync: closed issue #$n"; else echo "experimental-sync: closing issue #$n failed (HTTP $code)" >&2; fi
}

git fetch --no-tags "$REMOTE" "+refs/heads/main:refs/remotes/$REMOTE/main"
if ! git fetch --no-tags "$REMOTE" "+refs/heads/experimental:refs/remotes/$REMOTE/experimental" 2>/dev/null; then
  echo "experimental-sync: there is no experimental branch yet; nothing to do"
  exit 0
fi
MAIN=$(git rev-parse "$REMOTE/main") EXP=$(git rev-parse "$REMOTE/experimental")
if git merge-base --is-ancestor "$MAIN" "$EXP"; then
  echo "experimental-sync: experimental ($(git rev-parse --short "$EXP")) has main ($(git rev-parse --short "$MAIN")) already"
  close_issue "experimental ($(git rev-parse --short "$EXP")) has main ($(git rev-parse --short "$MAIN")) now: merged by hand. Closed by experimental-sync."
  exit 0
fi

if [ -n "${SYNC_MIN_LAG_HOURS:-}" ]; then
  # committer time: when the commit reached main (a squash merge's own time), not when it was first written
  oldest=$(git log --reverse --format=%ct "$EXP..$MAIN" | head -1)
  lag=$(( $(date +%s) - oldest ))
  if [ "$lag" -lt $(( SYNC_MIN_LAG_HOURS * 3600 )) ]; then
    echo "experimental-sync: main's oldest commit that experimental lacks is $((lag / 60)) min old, under ${SYNC_MIN_LAG_HOURS} h: merged by a later push, run or the schedule"
    exit 0
  fi
fi

git worktree add --quiet --detach "$WT" "$EXP"
cd "$WT"
if git -c user.name="Suslik CI" -c user.email="ci@example.com" merge --no-edit \
     -m "chore(experimental): merge main $(git rev-parse --short "$MAIN")" "$MAIN" >/dev/null; then
  git push "$REMOTE" "HEAD:refs/heads/experimental"
  echo "experimental-sync: merged main $(git rev-parse --short "$MAIN") into experimental: $(git rev-parse --short HEAD)"
  code=$(api POST "$API/repos/$GITHUB_REPOSITORY/actions/workflows/experimental.yml/dispatches" \
    -H 'Content-Type: application/json' -d '{"ref":"experimental"}')
  [ "$code" = 204 ] || { echo "experimental-sync: starting experimental.yml failed (HTTP $code)" >&2; cat "$BODY" >&2; exit 1; }
  echo "experimental-sync: started experimental.yml on experimental"
  close_issue "main ($(git rev-parse --short "$MAIN")) merged cleanly into experimental ($(git rev-parse --short HEAD)). Closed by experimental-sync."
  exit 0
fi

FILES=$(git diff --name-only --diff-filter=U)
git merge --abort
echo "experimental-sync: main $(git rev-parse --short "$MAIN") does not merge cleanly into experimental $(git rev-parse --short "$EXP"):" >&2
printf '  %s\n' $FILES >&2
# One issue for it: an open one of the same title (any page of open issues) stays as it is.
n=$(find_issue) || exit 1
if [ -n "$n" ]; then
  echo "experimental-sync: issue #$n already says so" >&2
  exit 1
fi
# The issue, written to a file (no heredoc inside $(...): the Mac's bash 3.2 misreads one).
python3 - "$MAIN" "$EXP" "$FILES" "$TITLE" > "$BODY.issue" <<'PY'
import json, sys
main, exp, files, title = sys.argv[1], sys.argv[2], [f for f in sys.argv[3].split("\n") if f], sys.argv[4]
body = "\n".join([
    f"main ({main[:10]}) does not merge cleanly into experimental ({exp[:10]}), so experimental-sync.yml merged nothing.",
    "", "Conflicting files:", "", *[f"- `{f}`" for f in files], "",
    "To merge by hand (docs/EXPERIMENTAL.md):", "",
    "```", "git fetch origin", "git switch -c merge-main origin/experimental", "git merge origin/main",
    "# resolve the conflicts, then commit", "git push origin merge-main", "```", "",
    "Then open a pull request from `merge-main` into `experimental` and merge it with a merge commit (not squashed),",
    "so experimental keeps the commits of main. The next sync closes this issue once experimental has main."])
print(json.dumps({"title": title, "body": body}))
PY
code=$(api POST "$API/repos/$GITHUB_REPOSITORY/issues" -H 'Content-Type: application/json' --data-binary @"$BODY.issue")
[ "$code" = 201 ] || { echo "experimental-sync: opening the issue failed (HTTP $code)" >&2; cat "$BODY" >&2; exit 1; }
echo "experimental-sync: opened issue #$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["number"])' "$BODY")" >&2
exit 1
