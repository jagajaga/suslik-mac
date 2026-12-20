#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Builds the iPhone app for the simulator, runs it on the demo backend on the smallest and the largest iPhone, and
# saves a picture of each screen in light and dark, plus the time to first content of a cold start.
#
#   scripts/ios-shots.sh OUT_DIR            (on a Mac with Xcode and the iOS simulator runtime; CI: the Mac builder)
#
# Env: IOS_DERIVED (build directory, default $OUT_DIR/../ios-derived), IOS_SCREENS (default: the list below),
# IOS_DEVICES ("SE:<device type id> MAX:<device type id>"), IOS_LOOKS (default "light dark"), IOS_LANG (the app's language and its locale, e.g. ru for ru_RU; default the simulator's). Its simulators are its own, one per size and runner
# (suslik-<size>-<runner>), kept between runs (a new one's first boot keeps the Mac busy for minutes: Spotlight and the
# simulator's own setup) and shut down on any exit: the Mac is shared with the Mac app's CI.
set -euo pipefail
OUT="${1:?usage: ios-shots.sh OUT_DIR}"
mkdir -p "$OUT"
OUT="$(cd "$OUT" && pwd)"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DERIVED="${IOS_DERIVED:-$OUT/../ios-derived}"
SCREENS="${IOS_SCREENS:-login chats chats-end chats-search chats-resort chats-resort-done chats-select-pins chat chat-failed chat-reading chat-picture chat-export chat-reply chat-find chat-forward chat-comment chat-mention reply-blocks reply-code reply-table reply-select reply-picture reply-file chat-select chat-inspector chat-skill chat-meeting chat-text-size favourites favourite-open files files-select files-sort chats-offline share-in meetings map menu inbox inbox-item inbox-approve sources memory notes note skill people person person-voice graphs graphs-circle graphs-zoomed graphs-tie graphs-pulse settings settings-chats settings-passkeys settings-devices settings-connect-device settings-notifications settings-appearance settings-storage settings-diagnostics settings-read-aloud tidy-now tidy-now-empty connections connections-phones connections-module connections-module-care connections-ext connections-ext-shown connections-addons connections-addon connections-addon-failed connections-addon-proposal connections-addon-copy connections-addon-copy-signin google-setup live live-listening live-answers live-short live-saved live-ending live-pending live-follow secrets secrets-payments secrets-key updates backups-copies meeting-transcript meeting-notes voices voices-naming asks asks-end asks-drafting asks-automatic asks-automatic-line asks-automatic-end asks-declined asks-declined-end asks-edit asks-held asks-partial asks-refusal asks-refused asks-stopped asks-held-unlabelled asks-needs asks-behind circles circles-needs circles-answer-needs circles-sheet-zone circles-names circles-renamed circles-circle circles-person circles-invite}"
DEVICES="${IOS_DEVICES:-se:com.apple.CoreSimulator.SimDeviceType.iPhone-SE-3rd-generation max:com.apple.CoreSimulator.SimDeviceType.iPhone-18-Pro-Max}"
RUNTIME="$(xcrun simctl list runtimes -j | python3 -c 'import json,sys; r=[x for x in json.load(sys.stdin)["runtimes"] if x["platform"]=="iOS" and x["isAvailable"]]; print(r[-1]["identifier"] if r else "")')"
[ -n "$RUNTIME" ] || { echo "ios-shots: no iOS simulator runtime (xcodebuild -downloadPlatform iOS)" >&2; exit 1; }
BUNDLE=me.jagajaga.suslik.ios
made=()
cleanup() {
  for u in "${made[@]:-}"; do
    [ -n "$u" ] || continue
    xcrun simctl shutdown "$u" >/dev/null 2>&1 || true
  done
}
trap cleanup EXIT
# The simulator named [1] of type [2] on [3], made the first time.
device() {
  local u
  u="$(xcrun simctl list devices -j | python3 -c 'import json,sys; n=sys.argv[1]; print(next((d["udid"] for ds in json.load(sys.stdin)["devices"].values() for d in ds if d["name"]==n and d.get("isAvailable")), ""))' "$1")"
  [ -n "$u" ] || u="$(xcrun simctl create "$1" "$2" "$3")"
  echo "$u"
}

echo "ios-shots: building for the simulator"
set -o pipefail
xcodebuild -project "$ROOT/iOS/Suslik.xcodeproj" -scheme Suslik -configuration Debug -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath "$DERIVED" CODE_SIGNING_ALLOWED=NO build 2>&1 | tail -3
APP="$DERIVED/Build/Products/Debug-iphonesimulator/Suslik.app"
[ -d "$APP" ] || { echo "ios-shots: no $APP" >&2; exit 1; }

summary="$OUT/summary.txt"
: > "$summary"
for d in $DEVICES; do
  size="${d%%:*}"; type="${d#*:}"
  udid="$(device "suslik-$size-${RUNNER_NAME:-local}" "$type" "$RUNTIME")"
  made+=("$udid")
  xcrun simctl boot "$udid" 2>/dev/null || true
  xcrun simctl bootstatus "$udid" -b >/dev/null
  # Fixed status bar: the same time and full bars in every picture.
  xcrun simctl status_bar "$udid" override --time "9:41" --dataNetwork wifi --wifiBars 3 --cellularBars 4 --batteryState charged --batteryLevel 100 || true
  xcrun simctl uninstall "$udid" "$BUNDLE" >/dev/null 2>&1 || true
  xcrun simctl install "$udid" "$APP"
  # Cold start, measured three times (the first after install warms the caches).
  for i in 1 2 3; do
    xcrun simctl terminate "$udid" "$BUNDLE" >/dev/null 2>&1 || true
    data="$(xcrun simctl get_app_container "$udid" "$BUNDLE" data)"
    rm -f "$data/Documents/first-content-ms"
    xcrun simctl launch "$udid" "$BUNDLE" -demo -screen chats -appearance light >/dev/null
    for _ in $(seq 1 100); do [ -s "$data/Documents/first-content-ms" ] && break; sleep 0.1; done
    echo "$size cold start $i: $(cat "$data/Documents/first-content-ms" 2>/dev/null || echo '?') ms to first content" | tee -a "$summary"
  done
  # IOS_TYPE: a text size of `simctl ui content_size` ("extra-extra-extra-large"), put back afterwards.
  [ -z "${IOS_TYPE:-}" ] || xcrun simctl ui "$udid" content_size "$IOS_TYPE"
  for look in ${IOS_LOOKS:-light dark}; do
    xcrun simctl ui "$udid" appearance "$look" || true
    for s in $SCREENS; do
      xcrun simctl terminate "$udid" "$BUNDLE" >/dev/null 2>&1 || true
      # "<screen>-end": the screen's list scrolled to its end.
      # Its demo case still applies: "asks-declined-end" is the declined demo's end.
      extra=(); scr="${s%-end}"; base="$scr"; [ "$scr" = "$s" ] || extra=(-scroll end)
      case "$scr" in circles-names) scr=circles; extra+=(-circles-names);; asks-needs) scr=asks; extra+=(-circles-needs);; asks-behind) scr=asks; extra+=(-circles-behind);; asks-warned|asks-unchecked|asks-desk-down|asks-drafting|asks-automatic|asks-declined) scr=asks; extra+=(-circles-"${base#asks-}");; asks-automatic-line) scr=asks; extra+=(-circles-automatic -scroll auto);; asks-own-*) extra+=(-circles-redraws);; circles-desk-down) scr=circles; extra+=(-circles-desk-down);; circles-removal) scr=circles; extra+=(-circles-removal);; circles-needs) scr=circles; extra+=(-circles-needs);; circles-answer-needs) scr=circles-sheet-answerNeeds; extra+=(-circles-needs);; circles-new-code-shown) scr=circles-sheet-rotateRecovery; extra+=(-circles-recoverable);; esac
      xcrun simctl launch "$udid" "$BUNDLE" -demo -screen "$scr" -appearance "$look" ${extra[@]+"${extra[@]}"} ${IOS_LANG:+-AppleLanguages "($IOS_LANG)" -AppleLocale "${IOS_LANG}_$(tr a-z A-Z <<<"$IOS_LANG")"} >/dev/null
      sleep 4
      # A sheet the screen opens by itself (the guided Google setup) is still sliding up after 4 s on the small iPhone.
      if [ "$s" = google-setup ] || [ "$s" = skill ] || [ "$s" = settings-connect-device ] || [ "$s" = secrets-key ] || [ "$s" = backups-key ] || [ "$s" = connections-module ] || [ "$s" = connections-module-care ] || [ "${s#connections-ext}" != "$s" ] || [ "$s" = connections-phones ] || [ "${s#connections-addon}" != "$s" ]; then sleep 2; fi
      # Voices to Name opens after People's list is in, then its picker slides up over it.
      case "$s" in voices*) sleep 7;; esac
      # Review and Approve pressed: Settings ▸ Connections opens, then the approval sheet slides up over it.
      # An Inbox item's page: the menu's sheet slides up with two pages in its stack (slow on the small iPhone).
      case "$s" in inbox-item|inbox-proposal|sources) sleep 2;; inbox-approve) sleep 4;; esac
      # A source's page reads the demo server's sources with its graph's numbers first.
      case "$s" in memory-source*) sleep 6;; esac
      # The chat tools' captures: the server's export, then the share sheet sliding up; a favourite's chat scrolled to it.
      case "$s" in chat-export|chat-reading|chat-find|chat-mention|favourite-open|chats-search) sleep 2;; esac
      # Select mode, the chat's details sheet sliding up, the chat with a Learned notice opened after the first, and a
      # meeting's page pushed from the meeting bar (it reads its detail first).
      case "$s" in chat-select|chat-inspector|chat-skill) sleep 2;; chat-meeting) sleep 3;; esac
      # The list as kept, then the server gone and the list asked for again; a shared file's new chat opening.
      case "$s" in chats-offline|share-in) sleep 2;; esac
      # Asks and Circles verify the demo's chains and cards first (feature: asks.list, circles.edit); asks-held types and checks an
      # answer the demo's draft-check holds, then shows its confirmation (feature: asks.decide)
      case "$s" in circles-invite) sleep 6;; asks|circles*) sleep 3;; asks-held*) sleep 9;; asks-*) sleep 5;; esac
      # Re-sort Chats with AI asked once the chats are in, then the demo's sort (held for "chats-resort"); a chat pinned
      # before Select mode shows two pinned chats with their handles.
      case "$s" in chats-resort|chats-resort-done) sleep 3;; chats-select-pins) sleep 2;; esac
      # A reply's part opened whole (feature: chat.code, chat.tables, chat.selection.document): the chat opens, then the
      # sheet slides up; a picture or a file downloads first, then Quick Look opens (feature: chat.images, chat.files).
      case "$s" in reply-code|reply-table|reply-select) sleep 2;; reply-picture|reply-file) sleep 3;; esac
      # The demo sends after the chat opens (a cold start on the small iPhone takes 4.6 s), then follows it to the end.
      if [ "$s" = chat-attach-sent ]; then sleep 4; fi
      # A meeting's page reads its detail after the cold start; its speaker's picker opens once it has.
      case "$s" in meeting-*) sleep 3;; esac
      # The meetings map is pushed once the list is in, then MapKit draws its tiles and the picked place's card.
      if [ "$s" = map ]; then sleep 4; fi
      # Memory's parts answer one by one (the import, the sources, data health, the problems): all of them in.
      case "$s" in memory|memory-details|memory-review-*) sleep 4;; esac
      # Contours: the demo set to the screen's state and the page read, then the screen pushed (and a search typed).
      case "$s" in memory-contour*) sleep 4;; esac
      # The Backups key sheet opens once the page has read the demo and its push has settled, then signs (no prompt in the demo).
      # So does Change where backups go ("backups-dest-<picture>"), sent first for the checking and refused pictures.
      case "$s" in backups-key|backups-dest-*|backups-copies) sleep 3;; esac
      # "push-delivered": the app allowed notifications quietly by itself; a reply's push as the server sends it
      # (fixed words, the ids, no text) arrives over the chat list.
      if [ "$s" = push-delivered ]; then
        printf '%s' '{"aps":{"alert":{"title":"Suslik","body":"New reply"},"sound":"default","thread-id":"chat-101","category":"suslik.reply"},"kind":"message","chatId":"101","messageId":"1"}' > "$OUT/push.json"
        xcrun simctl push "$udid" "$BUNDLE" "$OUT/push.json" >/dev/null || true
        sleep 1.5
      fi
      # The live screens play the demo's scripted meeting: some of it heard and a question answered, or stopped and ended.
      case "$s" in live-listening|live-answers|live-saved|live-ending|live-pending) sleep 7;; live|live-short|live-follow) sleep 3;; esac
      # The demo organiser archives a chat about every second after Archive, then leaves the note.
      if [ "$s" = organiser-note ] || [ "$s" = organiser-failed ] || [ "$s" = tidy-now-empty ]; then sleep 3; fi
      xcrun simctl io "$udid" screenshot --type=png "$OUT/$size-$look-$s.png" >/dev/null
      echo "$size $look $s"
    done
  done
  [ -z "${IOS_TYPE:-}" ] || xcrun simctl ui "$udid" content_size large || true
  xcrun simctl terminate "$udid" "$BUNDLE" >/dev/null 2>&1 || true
  xcrun simctl shutdown "$udid" || true
done
echo "ios-shots: $(ls "$OUT"/*.png | wc -l | tr -d ' ') pictures in $OUT"
cat "$summary"
