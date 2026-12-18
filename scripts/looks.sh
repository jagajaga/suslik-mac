#!/usr/bin/env bash
# One capture run of the bundled app in demo mode: scripts/looks.sh LOOK SIZE [LANG]
#   LOOK light|dark, SIZE 1180x780, LANG en  ->  out/screenshots/LOOK-SIZE[-LANG]/*.png and log.txt
#   LOOKS_DEMO_TIME=HH:MM: the demo clock starts today at that time (the landing page's screenshots: 11:05)
#   LOOKS_CAPTURES=live|counts|graphs|updates|appearance|login|memory|circles|contours|memory-import|memory-queue|connections|import|google-setup|tidy|newthread|voices: only that set (the app's --captures), in out/screenshots/LOOK-SIZE[-LANG]-SET
# The run is red unless the app reached its last capture (it logs "captures done"): a run cut short by the time
# limit, a hang or a crash must not pass as a quietly smaller set of pictures. LOOKS_LIMIT is the limit in seconds.
set -euo pipefail
cd "$(dirname "$0")/.."
look="$1"; size="$2"; lang="${3:-en}"; limit="${LOOKS_LIMIT:-420}"
d="out/screenshots/$look-$size"; [ "$lang" = en ] || d="$d-$lang"; d="$d${LOOKS_CAPTURES:+-$LOOKS_CAPTURES}${LOOKS_NEEDS:+-needs}${LOOKS_BEHIND:+-behind}${LOOKS_CIRCLES:+-$LOOKS_CIRCLES}"
# the locale goes with the language, so a ru run formats its dates and times as a Russian Mac does
case "$lang" in en) locale=en_US ;; *) locale="${lang}_$(tr a-z A-Z <<<"$lang")" ;; esac
rm -rf "$d"
[ -n "${CI:-}" ] && { system_profiler SPDisplaysDataType | grep -E "Resolution|Retina|UI Looks" || true; }
# In a screen session (scripts/screen-session.sh); on CI on a Retina display of the app's own (CaptureDisplay: the CI
# Mac has no monitor).
mkdir -p "$d"
scripts/screen-session.sh "$PWD/out/Suslik.app/Contents/MacOS/Suslik" --demo --appearance "$look" --size "$size" \
  --screenshot "$PWD/$d" ${CI:+--capture-display} ${LOOKS_CAPTURES:+--captures "$LOOKS_CAPTURES"} ${LOOKS_DEMO_TIME:+--demo-time "$LOOKS_DEMO_TIME"} ${LOOKS_FIRST_NAMES:+--circles-names} ${LOOKS_RECOVERABLE:+--circles-recoverable} ${LOOKS_NEEDS:+--circles-needs} ${LOOKS_BEHIND:+--circles-behind} ${LOOKS_CIRCLES:+--circles-$LOOKS_CIRCLES} -AppleLanguages "($lang)" -AppleLocale "$locale" &
pid=$!
app="$PWD/out/Suslik.app/Contents/MacOS/Suslik"   # this checkout's app only: another runner's may be running too
# The run starts when the app does (scripts/screen-session.sh lets one app at a time into the screen session).
until [ -e "$d/log.txt" ] || ! kill -0 $pid 2>/dev/null; do sleep 1; done
# Three ways not to finish: the app quits before its last capture (a crash: its report is awaited and shown), it logs
# nothing for 45 s (a hang: what its threads are doing goes to hang-sample.txt; the longest pause between two captures
# is 8 s), or it is still at it at the limit.
why=""
last=$(date +%s)
for _ in $(seq 1 "$limit"); do
  kill -0 $pid 2>/dev/null || break
  sleep 1
  now=$(date +%s); m=$(stat -f %m "$d/log.txt" 2>/dev/null || echo "$last"); [ "$m" -gt "$last" ] && last=$m
  [ $((now - last)) -ge 45 ] && { why="logged nothing for 45 s (a hang: hang-sample.txt)"; break; }
done
if kill -0 $pid 2>/dev/null; then
  [ -n "$why" ] || why="was still running after ${limit}s"
  sample "$(pgrep -f "$app" | head -1)" 3 -file "$d/hang-sample.txt" >/dev/null 2>&1 || true
  sed -n '/^Call graph:/,/^Total number in stack/p' "$d/hang-sample.txt" 2>/dev/null | head -70 || true
elif ! grep -q "captures done" "$d/log.txt" 2>/dev/null; then
  why="quit before its last capture (a crash?)"
  for _ in $(seq 1 30); do ls "$HOME"/Library/Logs/DiagnosticReports/Suslik* >/dev/null 2>&1 && break; sleep 1; done
  for r in "$HOME"/Library/Logs/DiagnosticReports/Suslik*; do
    [ -e "$r" ] || continue
    cp "$r" "$d/" || true
    # The report's summary line (JSON), then the crashed thread's frames by name.
    head -1 "$r" | cut -c1-600 || true
    python3 - "$r" <<'PY' || true
import json, sys
t = open(sys.argv[1]).read().split("\n", 1)[1]
r = json.loads(t)
print("exception:", r.get("exception"), "| termination:", r.get("termination", {}).get("indicator"))
for k in ("asi", "lastExceptionBacktrace"):
    if k in r and k == "asi": print("asi:", json.dumps(r[k])[:1500])
imgs = r.get("usedImages", [])
def frames(fr):
    for f in fr[:45]:
        print("  ", imgs[f["imageIndex"]].get("name", "?") if f.get("imageIndex", -1) < len(imgs) else "?", f.get("symbol", hex(f.get("imageOffset", 0))), f.get("sourceFile", ""), f.get("sourceLine", ""))
if "lastExceptionBacktrace" in r: print("last exception backtrace:"); frames(r["lastExceptionBacktrace"])
for th in r.get("threads", []):
    if th.get("triggered"): print("crashed thread:"); frames(th.get("frames", []))
PY
  done
fi
kill $pid 2>/dev/null || true; pkill -f "$app" || true
ls "$d" || true
tail -3 "$d/log.txt" 2>/dev/null || echo "no log"
if grep -q "^inactive" "$d/log.txt" 2>/dev/null; then
  echo "::error::Something else had the focus during the captures ($look $size $lang): see log.txt"; exit 1
fi
[ -z "$why" ] || { echo "::error::The capture run ($look $size $lang) $why"; exit 1; }
grep -q "captures done" "$d/log.txt" 2>/dev/null || { echo "::error::The capture run ($look $size $lang) did not reach its last capture"; exit 1; }
