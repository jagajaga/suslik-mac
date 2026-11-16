#!/usr/bin/env bash
# One capture run of the bundled app in demo mode: scripts/looks.sh LOOK SIZE [LANG]
#   LOOK light|dark, SIZE 1180x780, LANG en|ru  ->  out/screenshots/LOOK-SIZE[-LANG]/*.png and log.txt
# The run is red unless the app reached its last capture (it logs "captures done"): a run cut short by the time
# limit, a hang or a crash must not pass as a quietly smaller set of pictures. LOOKS_LIMIT is the limit in seconds.
set -euo pipefail
cd "$(dirname "$0")/.."
look="$1"; size="$2"; lang="${3:-en}"; limit="${LOOKS_LIMIT:-420}"
d="out/screenshots/$look-$size"; [ "$lang" = en ] || d="$d-$lang"
locale=en_US; [ "$lang" = ru ] && locale=ru_RU
rm -rf "$d"
# The app's first window capture raises the system's "bypass the window picker" question, which takes the focus
# (pictures of an inactive, greyed window under an alert; run 43943689844). A throwaway run takes the question,
# unrecorded, and on CI the approval is also written where macOS keeps its monthly answer.
if [ ! -e "${TMPDIR:-/tmp}/suslik-looks-warm" ]; then
  if [ -n "${CI:-}" ]; then
    defaults write "$HOME/Library/Group Containers/group.com.apple.replayd/ScreenCaptureApprovals.plist" \
      "$PWD/out/Suslik.app/Contents/MacOS/Suslik" -date "2099-01-01 00:00:00 +0000" || true
  fi
  w="${TMPDIR:-/tmp}/suslik-looks-warmup"; rm -rf "$w"
  open -n -W out/Suslik.app --args --demo --screenshot "$w" & wp=$!
  for _ in $(seq 1 60); do [ -e "$w/1-chat.png" ] && break; sleep 1; done
  sleep 3; kill $wp 2>/dev/null || true; pkill -x Suslik || true; sleep 1
  touch "${TMPDIR:-/tmp}/suslik-looks-warm"
fi
[ -n "${CI:-}" ] && { system_profiler SPDisplaysDataType | grep -E "Resolution|Retina|UI Looks" || true; }
open -n -W out/Suslik.app --args --demo --appearance "$look" --size "$size" --screenshot "$PWD/$d" \
  -AppleLanguages "($lang)" -AppleLocale "$locale" &
pid=$!
# Over the limit, or nothing logged for 45 s (the longest pause between two captures is 8 s): the app hangs. What its
# threads are doing goes into the artifact (hang-sample.txt) before it is stopped.
last=$(date +%s)
for _ in $(seq 1 "$limit"); do
  kill -0 $pid 2>/dev/null || break
  sleep 1
  now=$(date +%s); m=$(stat -f %m "$d/log.txt" 2>/dev/null || echo "$last"); [ "$m" -gt "$last" ] && last=$m
  [ $((now - last)) -ge 45 ] && { echo "::error::Nothing captured for 45 s ($look $size $lang): the app hangs"; break; }
done
if kill -0 $pid 2>/dev/null; then
  sample Suslik 3 -file "$d/hang-sample.txt" >/dev/null 2>&1 || true
  sed -n '/^Call graph:/,/^Total number in stack/p' "$d/hang-sample.txt" 2>/dev/null | head -70 || true
fi
kill $pid 2>/dev/null || true; pkill -x Suslik || true
ls "$d" || true
tail -3 "$d/log.txt" 2>/dev/null || echo "no log"
if grep -q "^inactive" "$d/log.txt" 2>/dev/null; then
  echo "::error::Something else had the focus during the captures ($look $size $lang): see the *-screen.png pictures"; exit 1
fi
grep -q "captures done" "$d/log.txt" 2>/dev/null || { echo "::error::The capture run ($look $size $lang) did not finish within ${limit}s"; exit 1; }
