#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Sourced by ios-testflight.sh. mask: stdin to stdout with the runner account's home shown as ~ and its temporary
# folders ($TMPDIR, also as /private/..., and $RUNNER_TEMP) as $TMPDIR, so the lines can go to a public run log.
# Bash 3.2 (the Mac's /bin/bash): patterns and replacements are plain variables; it cannot parse them nested.
mask() {
  local line t tilde='~' tmp='$TMPDIR' home="${HOME%/}" temps=()
  [ -n "${RUNNER_TEMP:-}" ] && temps+=("${RUNNER_TEMP%/}")
  if [ -n "${TMPDIR:-}" ]; then temps+=("/private${TMPDIR%/}" "${TMPDIR%/}"); fi
  while IFS= read -r line || [ -n "$line" ]; do
    for t in ${temps[@]+"${temps[@]}"}; do line=${line//"$t"/$tmp}; done
    [ -n "$home" ] && line=${line//"$home"/$tilde}
    printf '%s\n' "$line"
  done
}
