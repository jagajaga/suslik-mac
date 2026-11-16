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
open -n -W out/Suslik.app --args --demo --appearance "$look" --size "$size" --screenshot "$PWD/$d" \
  -AppleLanguages "($lang)" -AppleLocale "$locale" &
pid=$!
for _ in $(seq 1 "$limit"); do kill -0 $pid 2>/dev/null || break; sleep 1; done
kill $pid 2>/dev/null || true; pkill -x Suslik || true
ls "$d" || true
tail -3 "$d/log.txt" 2>/dev/null || echo "no log"
grep -q "captures done" "$d/log.txt" 2>/dev/null || { echo "::error::The capture run ($look $size $lang) did not finish within ${limit}s"; exit 1; }
