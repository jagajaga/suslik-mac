#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# The runners' job hook (ACTIONS_RUNNER_HOOK_JOB_STARTED and _COMPLETED in each runner's .env, see setup.sh): before
# and after every job, kills what an earlier job on this runner left running and shuts down this runner's simulators.
# A runner runs one job at a time, so at either point nothing of a job may still run under its directories. A
# cancelled job's `swift test` helper or xcodebuild outlives the job (the runner kills only the step's own process),
# holds the build directory's lock and the cores, and the next job on that runner hangs behind it.
#   job-hook.sh            (RUNNER_NAME: the runner; SUSLIK_RUNNERS: the runners' folder, default /opt/suslik-runners;
#                           SUSLIK_HEAVY_SLOTS: how many pr and main jobs may run at once, default 2)
# Always exits 0: a hook that fails would fail the job (the runner runs it with bash -e).
set +e -u
trap 'exit 0' EXIT
name="${RUNNER_NAME:-}"
[ -n "$name" ] || exit 0
base="${SUSLIK_RUNNERS:-/opt/suslik-runners}"
# This hook and the runner processes above it (the hook runs in the job's workspace).
keep=" $$ "
p=$$
while [ "${p:-0}" -gt 1 ]; do p=$(ps -o ppid= -p "$p" | tr -d ' '); keep="$keep$p "; done
pids=""
# Named in the command line: the checkout (_work) and the kept build directory (cache/<runner>/).
for pid in $(pgrep -u "$(id -u)" -f "$base/($name/_work/|cache/$name/)" 2>/dev/null); do pids="$pids $pid"; done
# Started inside the checkout with relative paths: their current directory is under it (lsof names it resolved).
work="$base/$name/_work/"
# Never let a missing workspace widen the match: an empty resolve would leave "/", which every process's
# current directory starts with, and the loop below would stop every job on this machine.
real="$(cd "$work" 2>/dev/null && pwd -P)" || real=""
case "$real" in ""|/) real="" ;; *) real="$real/" ;; esac
[ -n "$real" ] && for pid in $(lsof -a -u "$(id -u)" -d cwd -Fn 2>/dev/null | awk -v w="$work" -v r="$real" '/^p/ { p = substr($0, 2) } /^n/ { n = substr($0, 2) "/"; if (index(n, w) == 1 || index(n, r) == 1) print p }'); do pids="$pids $pid"; done
# Not this hook's own subshells (their current directory is the workspace too), and only what still runs.
mine() { local q=$1; while [ "${q:-0}" -gt 1 ]; do [ "$q" = $$ ] && return 0; q=$(ps -o ppid= -p "$q" 2>/dev/null | tr -d ' '); done; return 1; }
left=""
for pid in $pids; do
  case "$keep" in *" $pid "*) continue ;; esac
  case "$left" in *" $pid "*) continue ;; esac
  kill -0 "$pid" 2>/dev/null || continue
  mine "$pid" && continue
  left="$left $pid "
done
if [ -n "${left// /}" ]; then
  echo "job-hook: stopping what an earlier job left running on this runner: $(ps -o comm= -p "$(echo $left | tr ' ' ',')" 2>/dev/null | xargs -n1 basename 2>/dev/null | sed "s/.*@.*/(a login session)/" | sort | uniq -c | xargs)"
  kill -TERM $left 2>/dev/null
  for _ in 1 2 3 4 5; do sleep 1; kill -0 $left 2>/dev/null || break; done
  kill -KILL $left 2>/dev/null
fi
# This runner's simulators (suslik-<what>-<runner>, scripts/ios-test.sh and ios-shots.sh).
if command -v xcrun >/dev/null; then
  xcrun simctl list devices booted -j 2>/dev/null | python3 -c '
import json, sys
n = sys.argv[1]
for ds in json.load(sys.stdin).get("devices", {}).values():
    for d in ds:
        if d.get("state") == "Booted" and d["name"].startswith("suslik-") and d["name"].endswith("-" + n):
            print(d["udid"])' "$name" 2>/dev/null | while read -r u; do
    echo "job-hook: shutting down a simulator left booted"
    xcrun simctl shutdown "$u" >/dev/null 2>&1 || true
  done
fi

# Heavy jobs: a job on a pr or main runner compiles (swift build, swift test, xcodebuild) and takes one of
# SUSLIK_HEAVY_SLOTS (2) slots on this Mac for the whole job; a light runner's job never waits. Six runners on 8
# cores and 16 GB ran five compiling jobs at once (load 270-470, 2026-12-05) and jobs timed out. The slot is held by
# heavy-slot.py (an flock, freed by the kernel when it ends), started here when the job starts and ended here when it
# completes; it also lets go by itself when the job's Runner.Worker is gone (a runner that died, a cancelled job).
case "$name" in *-light-*) exit 0 ;; esac
# ci.yml's jobs that hold slots only while they compile or use a simulator (scripts/runner/slot.py take/give, by
# step): no slot for the whole job. GITHUB_JOB is the job's id; an older ci.yml's jobs (test, bundle, ios) and every
# other workflow's still hold one for their whole run.
case "${GITHUB_JOB:-}" in
  mac-test|mac-release|iphone)
    st="$base/$name/heavy-slot"
    if [ -f "$st" ]; then   # left by an earlier job on this runner that ended without its completed hook
      read -r _ h < "$st"; [ -n "${h:-}" ] && kill "$h" 2>/dev/null
      rm -f "$st" "$st.ready" "$st.ready.waiting"
    fi
    echo "job-hook: $GITHUB_JOB takes its slots step by step (slot.py)"
    exit 0 ;;
esac
hooks="$(cd "$(dirname "$0")" && pwd)"
job="${SUSLIK_JOB_PID:-}"
if [ -z "$job" ]; then
  p=$$
  while [ "${p:-0}" -gt 1 ]; do
    case "$(ps -o comm= -p "$p" 2>/dev/null)" in */Runner.Worker|Runner.Worker) job=$p; break ;; esac
    p=$(ps -o ppid= -p "$p" 2>/dev/null | tr -d ' ')
  done
fi
[ -n "$job" ] || exit 0
state="$base/$name/heavy-slot"      # "<job pid> <holder pid>": this runner's held slot
was="" holder=""
[ -f "$state" ] && read -r was holder < "$state"
if [ "$was" = "$job" ]; then         # this job's completed hook: let the slot go
  [ -n "$holder" ] && kill "$holder" 2>/dev/null
  rm -f "$state" "$state.ready" "$state.ready.waiting"
  exit 0
fi
[ -n "$holder" ] && kill "$holder" 2>/dev/null   # left by a job that ended without its completed hook
rm -f "$state" "$state.ready" "$state.ready.waiting"
slots="${SUSLIK_HEAVY_SLOTS:-2}"
(cd / && exec python3 "$hooks/heavy-slot.py" "$base/heavy" "$slots" "$job" "$state.ready" </dev/null >/dev/null 2>&1) &
holder=$!
echo "$job $holder" > "$state"
start=$(date +%s) said=""
while [ ! -s "$state.ready" ] && kill -0 "$holder" 2>/dev/null; do
  [ -z "$said" ] && { echo "job-hook: waiting for one of the $slots heavy-job slots on this Mac"; said=1; }
  sleep 1
done
[ -s "$state.ready" ] && echo "job-hook: heavy-job slot $(cat "$state.ready") of $slots (waited $(( $(date +%s) - start )) s)"
exit 0
