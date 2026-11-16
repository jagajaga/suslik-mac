#!/bin/sh
# Prints the version of the next release ("2.1.5"): one patch above the published one, and never below the VERSION file
# (owner, 2026-11-16: "normal numbers for versions"; raise the major or minor by editing VERSION).
#   next-version.sh android|mac
set -eu
base=$(tr -d ' \n' < "$(dirname "$0")/../VERSION")
case "$base" in *[!0-9.]*|"") echo "next-version: VERSION must be like 2.1.4, got '$base'" >&2; exit 1;; esac
. "$(dirname "$0")/defaults.sh"
server=$SUSLIK_SERVER
case "${1:-}" in
  android) pub=$(curl -fsS --max-time 20 "$server/app/version.json" | sed -n 's/.*"versionName":"\([0-9][0-9]*\.[0-9][0-9]*\.[0-9][0-9]*\).*/\1/p') ;;
  mac) pub=$(curl -fsS --max-time 20 "$server/app/mac/appcast.xml" | sed -n 's/.*<sparkle:shortVersionString>\([0-9][0-9]*\.[0-9][0-9]*\.[0-9][0-9]*\)<.*/\1/p' | head -1) ;;
  *) echo "usage: next-version.sh android|mac" >&2; exit 1 ;;
esac
[ -n "$pub" ] || { echo "next-version: could not read the published version" >&2; exit 1; }
next="${pub%.*}.$(( ${pub##*.} + 1 ))"
# The higher of the two.
printf '%s\n%s\n' "$base" "$next" | sort -t. -k1,1n -k2,2n -k3,3n | tail -1
