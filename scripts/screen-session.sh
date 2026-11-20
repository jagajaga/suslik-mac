#!/usr/bin/env bash
# Runs a command where windows can open: scripts/screen-session.sh CMD [ARGS...]
# In a screen session (a Mac someone is logged in at) the command just runs. CI's Mac runner (suslik-mac) is a launchd
# daemon, outside any screen session, and there AppKit never finishes launching an app. That Mac stays logged in, so
# the command runs in the logged-in user's screen session, still as the runner's own user (its files, its crash
# reports), through launchctl asuser (root: the runner's passwordless sudo). Nothing there may wait for a click (no one
# is at that screen): the app takes pictures of its own windows (WindowPicture), which needs no screen-recording
# permission, and a crash is not announced with an alert (CrashReporter's DialogType none for that user; the alert
# stayed up, taking the focus from every later run).
set -euo pipefail
if [ "$(launchctl managername 2>/dev/null)" = Aqua ]; then exec "$@"; fi
user=$(echo "show State:/Users/ConsoleUser" | scutil | awk '/^  Name : / { print $3; exit }')
console=$(id -u "$user" 2>/dev/null || true)
[ -n "$console" ] && [ "$console" != 0 ] || { echo "::error::No one is logged in at this Mac's screen: no screen session to run the app in" >&2; exit 1; }
as_console() { sudo -n launchctl asuser "$console" sudo -n -u "$user" -- "$@"; }
if [ "$(as_console defaults read com.apple.CrashReporter DialogType 2>/dev/null)" != none ]; then
  as_console defaults write com.apple.CrashReporter DialogType -string none
  sudo -n launchctl kickstart -k "gui/$console/com.apple.ReportCrash" || true   # it reads the setting when it starts
fi
# One app at a time in that session: suslik-mac has two runners, and two apps there would take the focus from each other
# (and the capture display). A run waits here for the one before it; its app starts (and makes its log) only then.
# Not exec'd: this script's process (the runner user's, unlike sudo's) is the one to watch with kill -0.
/usr/bin/lockf -t 7200 "${TMPDIR:-/tmp}/suslik-screen-session.lock" \
  sudo -n launchctl asuser "$console" sudo -n -u "$(id -un)" -- "$@"
