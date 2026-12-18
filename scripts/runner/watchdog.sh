#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# The runners' watchdog (launchd, every minute, see setup.sh). What the job hook (job-hook.sh) cannot catch:
# - a job whose worker stalled while starting (its log stops after its first lines: seen on a Mac deep in swap): its
#   worker is killed after 3 minutes, so the job fails at once instead of holding its runner to its time limit;
# - a job past every job's time limit (the longest, crash-hunt.yml and local-setup.yml, is 90 min): its Runner.Worker and everything under it are killed,
#   so a force-cancelled job whose worker hung no longer keeps its runner "busy";
# - build and test processes of this account older than 40 min that no live job owns (a manual or cancelled
#   `swift test` whose helper hung): killed;
# - what a runner's ended or cancelled job left running under its _work or cache/<runner> (compilers, test helpers):
#   stopped 2 min after the job when no job runs on that runner (slot.py leftovers; $SUSLIK_RUNNERS/leftovers on,
#   dry-run or off): the job hook would stop them only when that runner's next job starts;
# - simulators of a runner with no job running (suslik-<what>-<runner>): shut down;
# - the slots' simulators (suslik-ci-sim-N, slot.py) unused for 30 min: shut down (kept reset, booted on next use);
#   between 02:00 and 05:00 a free one's full reset (a fresh clone of the golden simulator), if it had none for 12 h;
# - compilers of this account that no CI job and no slot runs (a build by hand over ssh): nice 15, so CI keeps the
#   cores (build by hand with `python3 $SUSLIK_RUNNERS/hooks/slot.py run cpu -- ...` to wait for a slot instead);
# - hourly, what grows with every job: runner logs older than 7 days, a removed runner's build directories (slot.py tidy);
#   and a WARNING line when the disk has under 20 GB free;
# - a WARNING line when this Mac stops being able to write a completely protected file (its screen session was
#   locked: the cache tests fail until someone at the Mac unlocks it, protected-files.py), and a line when it can again.
#   watchdog.sh            (SUSLIK_RUNNERS: the runners' folder, default /opt/suslik-runners)
set -u
base="${SUSLIK_RUNNERS:-/opt/suslik-runners}"
log="$base/watchdog.log"
[ -f "$log" ] && [ "$(stat -f %z "$log")" -gt 1000000 ] && mv "$log" "$log.1"
say() { echo "$(date -u +%FT%TZ) $*" >> "$log"; }
secs() {   # ps etime ([[dd-]hh:]mm:ss) in seconds
  awk -v t="$1" 'BEGIN { d = 0; if (index(t, "-")) { split(t, a, "-"); d = a[1]; t = a[2] } n = split(t, b, ":");
    s = 0; for (i = 1; i <= n; i++) s = s * 60 + b[i]; print d * 86400 + s }'
}
tree() {   # a process and all its descendants
  local p=$1 c
  echo "$p"
  for c in $(pgrep -P "$p"); do tree "$c"; done
}
uid=$(id -u)
live=""
for w in $(pgrep -u "$uid" -f "$base/[^/]+/bin/Runner.Worker"); do
  age=$(secs "$(ps -o etime= -p "$w" | tr -d ' ')")
  runner=$(ps -o command= -p "$w" | sed -E "s#^$base/([^/]+)/bin/.*#\1#")
  wlog=$(ls -t "$base/$runner/_diag/"Worker_*.log 2>/dev/null | head -1)
  if [ "$age" -gt 180 ] && [ -n "$wlog" ] && [ "$(wc -l < "$wlog")" -lt 10 ]; then
    say "runner $runner: its worker stalled while starting ($((age / 60)) min): killing it"
    kill -KILL $(tree "$w") 2>/dev/null
  elif [ "$age" -gt 6000 ]; then
    say "runner $runner: job running for $((age / 60)) min, past every time limit: killing its worker"
    kill -KILL $(tree "$w") 2>/dev/null
  else
    live="$live $runner "
  fi
done
for pid in $(pgrep -u "$uid" -f "swiftpm-testing-helper|/xctest |swift-build|swift-test|swift-frontend|xcodebuild"); do
  age=$(secs "$(ps -o etime= -p "$pid" | tr -d ' ')")
  [ "$age" -gt 2400 ] || continue
  cmd=$(ps -o command= -p "$pid")
  owner=$(printf '%s' "$cmd" | sed -nE "s#.*$base/(cache/)?([^/]+)/.*#\2#p")
  case "$live" in *" $owner "*) continue ;; esac
  say "killing $(basename "${cmd%% *}") ($((age / 60)) min old, no job owns it)"
  kill -KILL "$pid" 2>/dev/null
done
xcrun simctl list devices booted -j 2>/dev/null | python3 -c '
import json, sys
for ds in json.load(sys.stdin).get("devices", {}).values():
    for d in ds:
        if d.get("state") == "Booted" and d["name"].startswith("suslik-"):
            print(d["udid"], d["name"].split("-", 2)[-1])' 2>/dev/null | while read -r u runner; do
  case "$live" in *" $runner "*) continue ;; esac
  [ -d "$base/$runner" ] || continue
  say "shutting down simulator of runner $runner (no job running)"
  xcrun simctl shutdown "$u" >/dev/null 2>&1 || true
done
hooks="$(cd "$(dirname "$0")" && pwd)"
if [ -f "$hooks/slot.py" ]; then
  out=$(SUSLIK_RUNNERS="$base" python3 "$hooks/slot.py" idle-sims 2>&1; SUSLIK_RUNNERS="$base" python3 "$hooks/slot.py" leftovers 2>&1
        SUSLIK_RUNNERS="$base" python3 "$hooks/slot.py" nice-strays 2>&1; SUSLIK_RUNNERS="$base" python3 "$hooks/slot.py" tidy 2>&1)
  [ -n "$out" ] && printf '%s\n' "$out" | while read -r l; do say "$l"; done
fi
if [ -f "$hooks/protected-files.py" ]; then
  locked="$base/protected-files.locked"
  if why=$(python3 "$hooks/protected-files.py" 2>&1); then
    [ -f "$locked" ] && { rm -f "$locked"; say "this Mac can write completely protected files again"; }
  elif [ ! -f "$locked" ]; then
    touch "$locked"; say "WARNING: $why"
  fi
fi
exit 0
