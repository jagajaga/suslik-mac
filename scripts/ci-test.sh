#!/usr/bin/env bash
# Runs the built tests (swift build --build-tests first) in SHARDS processes at once.
#   scripts/ci-test.sh [SHARDS]     default 3; SUSLIK_SCRATCH: the build directory (default .build)
# Most of the app's tests run on the main actor, so one process runs them one at a time however many cores the Mac
# has, and its serialized suites mostly wait (a page given 1.2 s to settle, 48 times): about 75 s on the Mac builder in one
# process, with tests waiting seconds for the main thread. Three processes are three main threads.
# The tests are dealt out longest first, by how long each took in this build directory's last run (durations.tsv,
# kept with the build), each to the shard with the least time so far; a test not timed yet counts as 1 s. A
# serialized suite's tests may land in different shards: no two of them ever run in one process at once, which is
# what the trait is for.
# Exit 1 if any shard failed; each failing shard's failed tests and issues are printed (they scroll far above the end).
# A shard that writes nothing for SUSLIK_SHARD_QUIET seconds (420: its slowest tests take up to 210 s, more on a busy
# Mac) is hung, not slow (2026-12-14: one shard sat at
# under 5% CPU for its last 3 minutes until the job's time limit): its unfinished tests and the end of its log are
# printed, its test process is sampled (macOS `sample`, test.N.sample.txt beside the logs), and it is stopped. The
# same report comes for every shard still running when the step is stopped (its time limit, a cancelled run), and
# the shards' logs are kept in RUNNER_TEMP either way.
# First, whether this Mac can write a completely protected file (SUSLIK_PROTECTED_PROBE, default
# scripts/runner/protected-files.py): while its screen session is locked it cannot, and the cache tests would fail
# with no word about why, so the step fails at once and says so.
set -uo pipefail
cd "$(dirname "$0")/.."
shards=${1:-3}
build="${SUSLIK_SCRATCH:-.build}"
scratch=(--scratch-path "$build")
if ! why=$("${SUSLIK_PROTECTED_PROBE:-scripts/runner/protected-files.py}" 2>&1); then
  echo "::error::$why"
  exit 1
fi
tmp=$(mktemp -d "${RUNNER_TEMP:-/tmp}/ci-test.XXXXXX")
swift test list --skip-build "${scratch[@]}" 2>"$tmp/list.err" > "$tmp/list" \
  || { cat "$tmp/list.err"; echo "::error::swift test list failed"; exit 1; }
python3 - "$shards" "$tmp" "$build/durations.tsv" <<'PY' || exit 1
import os, re, sys
n, tmp, timed = int(sys.argv[1]), sys.argv[2], sys.argv[3]
tests = sorted({l.strip() for l in open(f"{tmp}/list") if "/" in l})
if not tests:
    sys.exit("ci-test: no tests listed")
took = {}
if os.path.exists(timed):
    for line in open(timed):
        name, _, secs = line.rstrip("\n").partition("\t")
        try: took[name] = float(secs)
        except ValueError: pass
weight = {t: took.get(t.rsplit("/", 1)[-1], 1.0) for t in tests}
bins = [[0.0, []] for _ in range(n)]
for t in sorted(tests, key=lambda t: (-weight[t], t)):
    b = min(bins, key=lambda b: b[0])
    b[0] += weight[t]
    b[1].append(t)
for i, (secs, names) in enumerate(bins):
    with open(f"{tmp}/filter.{i}", "w") as f:
        f.write("^(" + "|".join(re.escape(t) for t in names) + ")" if names else "^$")
    print(f"shard {i}: {len(names)} tests, about {secs:.0f} s")
PY
# The runner is a launchd daemon (the System session). There the app's tests stop part-way and still pass: the main
# run loop ends under them, swift-testing's async main returns and the process exits 0 without its summary (in CI,
# about 100 of the 148 app tests never ran, and it was green). In the runner user's own session (what ssh gets, a
# Background one) they all run. Not the logged-in screen session: no window there, nothing to take the focus from.
# sudo resets the environment: what the shrink-only guards read (the base to compare with, whether this is a pull
# request's run, ExtensionStandardGuardTests) is passed on by name.
in_session=()
if [ "$(launchctl managername 2>/dev/null)" = System ]; then
  in_session=(sudo -n launchctl asuser "$(id -u)" sudo -n -u "$(id -un)" -- env HOME="$HOME" PATH="$PATH" TMPDIR="${TMPDIR:-/tmp}"
    SHRINK_BASE="${SHRINK_BASE:-}" GITHUB_EVENT_NAME="${GITHUB_EVENT_NAME:-}")
fi
# SwiftPM locks the build directory for a whole command; these only read it.
pids=()
for i in $(seq 0 $((shards - 1))); do
  ${in_session[@]+"${in_session[@]}"} swift test --skip-build --ignore-lock "${scratch[@]}" --filter "$(cat "$tmp/filter.$i")" > "$tmp/test.$i.log" 2>&1 &
  pids+=($!)
done
out="${RUNNER_TEMP:-$tmp}"
quiet=${SUSLIK_SHARD_QUIET:-420}
keep_logs() { [ "$out" = "$tmp" ] || cp "$tmp"/test.*.log "$out/" 2>/dev/null || true; }
# A shard's processes of this account (its first process may be sudo's, root's: not ours to signal).
shard_tree() {
  ps -A -o pid=,ppid=,uid= | awk -v root="$1" -v me="$(id -u)" '
    { parent[$1] = $2; uid[$1] = $3 }
    END { for (p in parent) { q = p; while (q > 1 && q != root) q = parent[q]; if (q == root && uid[p] == me) print p } }'
}
alive() { ps -o stat= -p "$1" 2>/dev/null | grep -qv Z; }
unfinished() {   # tests a shard's log says started and not yet passed or failed
  sed -nE 's/^◇ Test ([^ ]+\(.*\)) started\.$/\1/p' "$tmp/test.$1.log" | sort > "$tmp/started.$1"
  sed -nE 's/^[✔✘] Test ([^ ]+\(.*\)) (passed|failed).*/\1/p' "$tmp/test.$1.log" | sort > "$tmp/ended.$1"
  comm -23 "$tmp/started.$1" "$tmp/ended.$1"
}
report() {   # report SHARD WHY: what it was doing, and a sample of its test process started (in the background)
  echo "::error::shard $1 $2; unfinished: $(unfinished "$1" | tr '\n' ' ')"
  echo "--- shard $1, the end of its log:"
  grep -vE "^(✔|↳)" "$tmp/test.$1.log" | tail -20
  local p
  command -v sample >/dev/null || return 0
  for p in $(shard_tree "${pids[$1]}"); do
    case "$(ps -o comm= -p "$p" 2>/dev/null)" in *swiftpm-testing-helper*|*xctest*|*PackageTests*)
      sample "$p" 1 -file "$out/test.$1.sample.txt" >/dev/null 2>&1 &
      samples+=($!)
      echo "(a sample of it: test.$1.sample.txt)" ;; esac
  done
}
stop_shard() { local tree; tree=$(shard_tree "${pids[$1]}"); [ -n "$tree" ] && kill -TERM $tree 2>/dev/null; }
done_=(); samples=()
on_stop() {   # the runner sends INT, then TERM 7.5 s later: the samples (1 s each) run side by side
  trap - TERM INT
  local live=()
  for i in $(seq 0 $((shards - 1))); do
    if [ -z "${done_[$i]:-}" ] && alive "${pids[$i]}"; then report "$i" "still running when the step was stopped"; live+=("$i"); fi
  done
  [ ${#samples[@]} -gt 0 ] && wait "${samples[@]}" 2>/dev/null
  for i in ${live[@]+"${live[@]}"}; do stop_shard "$i"; done
  keep_logs
  exit 1
}
trap on_stop TERM INT
rc=0
size=(); since=(); stopped=()
left=$shards
while [ "$left" -gt 0 ]; do
  for i in $(seq 0 $((shards - 1))); do
    [ -n "${done_[$i]:-}" ] && continue
    if ! alive "${pids[$i]}"; then
      done_[$i]=1; left=$((left - 1))
      if wait "${pids[$i]}"; then
        echo "shard $i: $(grep -E 'Test run with' "$tmp/test.$i.log" | tr '\n' ' ')"
      else
        rc=1
        echo "::error::shard $i failed"
        tail -20 "$tmp/test.$i.log"
        echo "--- shard $i, failed:"
        grep -E "✘|: error: |recorded an issue|↳" "$tmp/test.$i.log" | grep -v "^↳ ///" | head -80
      fi
      continue
    fi
    if [ -n "${stopped[$i]:-}" ]; then      # stopped as hung: made sure of, 15 s on
      [ $((SECONDS - ${stopped[$i]})) -ge 15 ] && kill -KILL $(shard_tree "${pids[$i]}") 2>/dev/null
      continue
    fi
    n=$(wc -c < "$tmp/test.$i.log")
    if [ "$n" != "${size[$i]:-}" ]; then size[$i]=$n; since[$i]=$SECONDS
    elif [ $((SECONDS - ${since[$i]})) -ge "$quiet" ]; then
      report "$i" "hung: no output for $quiet s"
      [ ${#samples[@]} -gt 0 ] && wait "${samples[@]}" 2>/dev/null      # its sample (never `wait` alone: the shards)
      samples=()
      stop_shard "$i"
      stopped[$i]=$SECONDS
      rc=1
    fi
  done
  if [ "$left" -gt 0 ]; then sleep 5 & wait $!; fi      # the trap runs during the sleep, not only after it
done
# Every listed test ran: a test bundle that never started (its process gone before its first test) leaves no line
# and, for swift test, no failure.
ran=$(cat "$tmp"/test.*.log | sed -nE 's/^[✔✘] Test run with ([0-9]+) tests? .*/\1/p' | awk '{ s += $1 } END { print s + 0 }')
listed=$(grep -c / "$tmp/list")
echo "$ran of $listed tests ran"
if [ "$ran" -lt "$listed" ]; then
  rc=1
  echo "::error::only $ran of the $listed tests ran"
  for i in $(seq 0 $((shards - 1))); do echo "--- shard $i, the end:"; grep -vE "^(◇|✔|↳)" "$tmp/test.$i.log" | tail -15; done
fi
# How long each test took (by its function name), for the next run's deal.
cat "$tmp"/test.*.log | sed -nE 's/^[✔✘] Test ([^ ]+\(.*\)).* (passed|failed) after ([0-9.]+) seconds.*/\1	\3/p' > "$build/durations.tsv.new" \
  && [ -s "$build/durations.tsv.new" ] && mv "$build/durations.tsv.new" "$build/durations.tsv"
echo "slowest:"; sort -t "$(printf '\t')" -k2 -rn "$build/durations.tsv" 2>/dev/null | head -5
keep_logs
exit $rc
