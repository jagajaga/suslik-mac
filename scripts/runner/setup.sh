#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Sets up the Mac builder's GitHub runners for ci.yml. Run on that Mac as the runners' account (passwordless sudo).
#
#   setup.sh hooks                     installs job-hook.sh and watchdog.sh into $SUSLIK_RUNNERS/hooks and the
#                                      watchdog's launchd job (every minute)
#   setup.sh add NAME KIND TOKEN       a new runner NAME of KIND (below) in $SUSLIK_RUNNERS/NAME, as a launchd daemon;
#                                      TOKEN: a registration token (gh api -X POST
#                                      repos/<owner>/<repo>/actions/runners/registration-token --jq .token)
#   setup.sh tune NAME KIND [PLIST]    an existing runner: its job hook and CPU priority. It restarts the runner, so
#                                      it refuses while the runner has a job. PLIST: its launchd plist (default
#                                      /Library/LaunchDaemons/me.jagajaga.suslik-mac-runner-NAME.plist)
#
# KIND, by what ci.yml asks for (its labels; a runner's labels can also be set in the repository's settings):
#   light   suslik-light           the plan, the guards, publishing, the verdict: nothing that compiles; nice -5,
#                                  so these few seconds of work never wait for the cores
#   pr      suslik-pr, suslik-mac, pull requests' builds and tests (suslik-heavy), and the manual workflows; nice 10
#           suslik-heavy
#   main    suslik-main            main's release builds and tests; the first main runner (suslik-main-1) also takes
#           (suslik-heavy)         pull requests' (suslik-heavy) when idle, the second stays main's own
# The heavy runners share the Mac's compile and simulator slots (slot.py, held step by step; main's runs first), so
# more runners than slots never means more builds at once.
# Every runner gets the job hook (before and after each job) and SUSLIK_CI_CACHE (the kept build directories, outside
# the account's home so build logs name no home path: scripts/ci-scratch.sh).
#
# Env: SUSLIK_RUNNERS (default /opt/suslik-runners), SUSLIK_REPO (default jagajaga/suslik-mac).
set -euo pipefail
BASE="${SUSLIK_RUNNERS:-/opt/suslik-runners}"
REPO="${SUSLIK_REPO:-jagajaga/suslik-mac}"
HERE="$(cd "$(dirname "$0")" && pwd)"
ACCOUNT="$(id -un)"
WATCHDOG_PLIST=/Library/LaunchDaemons/me.jagajaga.suslik-runner-watchdog.plist

labels() {
  case "$1" in
    light) echo suslik-light ;;
    pr) echo suslik-pr,suslik-mac,suslik-heavy ;;
    main) case "${2:-}" in *-main-1) echo suslik-main,suslik-heavy ;; *) echo suslik-main ;; esac ;;
    *) echo "setup: KIND is light, pr or main, not '$1'" >&2; exit 2 ;;
  esac
}
nice_of() { case "$1" in pr) echo 10 ;; light) echo -5 ;; *) echo 0 ;; esac; }

busy() { pgrep -f "$BASE/$1/bin/Runner.Worker" >/dev/null; }

# The runner's .env (read by the runner at start): the hook and the build cache, other lines kept.
write_env() {
  local dir="$BASE/$1" tmp
  tmp="$(mktemp)"
  [ -f "$dir/.env" ] && grep -vE '^(ACTIONS_RUNNER_HOOK_JOB_STARTED|ACTIONS_RUNNER_HOOK_JOB_COMPLETED|SUSLIK_CI_CACHE|SUSLIK_RUNNERS|LANG)=' "$dir/.env" > "$tmp" || true
  {
    echo "LANG=en_US.UTF-8"
    echo "SUSLIK_CI_CACHE=$BASE/cache"
    echo "SUSLIK_RUNNERS=$BASE"
    echo "ACTIONS_RUNNER_HOOK_JOB_STARTED=$BASE/hooks/job-hook.sh"
    echo "ACTIONS_RUNNER_HOOK_JOB_COMPLETED=$BASE/hooks/job-hook.sh"
    cat "$tmp"
  } > "$dir/.env"
  rm -f "$tmp"
}

# The launchd daemon of runner $1 at plist $2, at nice $3.
write_plist() {
  local name="$1" plist="$2" nice="$3" label tmp
  label="$(basename "$plist" .plist)"
  tmp="$(mktemp)"
  cat > "$tmp" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>Label</key><string>$label</string>
<key>ProgramArguments</key><array><string>$BASE/$name/run.sh</string></array>
<key>UserName</key><string>$ACCOUNT</string>
<key>WorkingDirectory</key><string>$BASE/$name</string>
<key>EnvironmentVariables</key><dict><key>HOME</key><string>$HOME</string><key>PATH</key><string>/usr/local/bin:/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin</string></dict>
<key>Nice</key><integer>$nice</integer>
<key>RunAtLoad</key><true/>
<key>KeepAlive</key><true/>
<key>StandardOutPath</key><string>$BASE/$name/launchd.log</string>
<key>StandardErrorPath</key><string>$BASE/$name/launchd.log</string>
</dict></plist>
PLIST
  sudo -n install -m 644 -o root -g wheel "$tmp" "$plist"
  rm -f "$tmp"
}

restart() {
  local plist="$1"
  sudo -n launchctl bootout system "$plist" 2>/dev/null || true
  sudo -n launchctl bootstrap system "$plist"
}

case "${1:-}" in
  hooks)
    mkdir -p "$BASE/hooks"
    install -m 755 "$HERE/job-hook.sh" "$BASE/hooks/job-hook.sh"
    install -m 755 "$HERE/watchdog.sh" "$BASE/hooks/watchdog.sh"
    install -m 755 "$HERE/heavy-slot.py" "$BASE/hooks/heavy-slot.py"
    install -m 755 "$HERE/slot.py" "$BASE/hooks/slot.py"
    install -m 755 "$HERE/protected-files.py" "$BASE/hooks/protected-files.py"
    tmp="$(mktemp)"
    cat > "$tmp" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>Label</key><string>me.jagajaga.suslik-runner-watchdog</string>
<key>ProgramArguments</key><array><string>/bin/bash</string><string>$BASE/hooks/watchdog.sh</string></array>
<key>UserName</key><string>$ACCOUNT</string>
<key>EnvironmentVariables</key><dict><key>HOME</key><string>$HOME</string><key>PATH</key><string>/usr/bin:/bin:/usr/sbin:/sbin</string><key>SUSLIK_RUNNERS</key><string>$BASE</string></dict>
<key>StartInterval</key><integer>60</integer>
<key>RunAtLoad</key><true/>
</dict></plist>
PLIST
    sudo -n install -m 644 -o root -g wheel "$tmp" "$WATCHDOG_PLIST"
    rm -f "$tmp"
    restart "$WATCHDOG_PLIST"
    echo "setup: hooks in $BASE/hooks, watchdog every minute (log: $BASE/watchdog.log)"
    ;;
  add)
    name="${2:?setup.sh add NAME KIND TOKEN}" kind="${3:?KIND}" token="${4:?TOKEN}"
    lab="$(labels "$kind" "$name")"
    dir="$BASE/$name"
    [ ! -e "$dir/.runner" ] || { echo "setup: $dir is configured already (use tune)" >&2; exit 1; }
    # The runner's software from one already here (same version: they update themselves together).
    src="$(dirname "$(dirname "$(ls -d "$BASE"/*/bin/Runner.Listener | head -1)")")"
    mkdir -p "$dir"
    for f in bin externals config.sh env.sh run.sh run-helper.sh run-helper.sh.template run-helper.cmd.template safe_sleep.sh svc.sh; do
      [ -e "$src/$f" ] && ditto "$src/$f" "$dir/$f"
    done
    (cd "$dir" && ./config.sh --unattended --url "https://github.com/$REPO" --token "$token" --name "$name" \
      --labels "$lab" --work _work --replace)
    write_env "$name"
    write_plist "$name" "/Library/LaunchDaemons/me.jagajaga.suslik-mac-runner-$name.plist" "$(nice_of "$kind")"
    restart "/Library/LaunchDaemons/me.jagajaga.suslik-mac-runner-$name.plist"
    echo "setup: runner $name ($lab) started"
    ;;
  tune)
    name="${2:?setup.sh tune NAME KIND [PLIST]}" kind="${3:?KIND}"
    plist="${4:-/Library/LaunchDaemons/me.jagajaga.suslik-mac-runner-$name.plist}"
    labels "$kind" "$name" >/dev/null
    [ -f "$BASE/$name/.runner" ] || { echo "setup: no runner in $BASE/$name" >&2; exit 1; }
    if busy "$name"; then echo "setup: $name has a job; run this when it is idle" >&2; exit 3; fi
    write_env "$name"
    write_plist "$name" "$plist" "$(nice_of "$kind")"
    restart "$plist"
    echo "setup: runner $name tuned (nice $(nice_of "$kind")); its labels are set on GitHub: $(labels "$kind" "$name")"
    ;;
  *)
    sed -n '3,25p' "$0" >&2
    exit 2
    ;;
esac
