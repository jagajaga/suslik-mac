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
set -uo pipefail
cd "$(dirname "$0")/.."
shards=${1:-3}
build="${SUSLIK_SCRATCH:-.build}"
scratch=(--scratch-path "$build")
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
rc=0
for i in $(seq 0 $((shards - 1))); do
  if wait "${pids[$i]}"; then
    echo "shard $i: $(grep -E 'Test run with' "$tmp/test.$i.log" | tr '\n' ' ')"
  else
    rc=1
    echo "::error::shard $i failed"
    tail -20 "$tmp/test.$i.log"
    echo "--- shard $i, failed:"
    grep -E "✘|: error: |recorded an issue|↳" "$tmp/test.$i.log" | grep -v "^↳ ///" | head -80
  fi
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
[ -n "${RUNNER_TEMP:-}" ] && cp "$tmp"/test.*.log "$RUNNER_TEMP/" 2>/dev/null
exit $rc
