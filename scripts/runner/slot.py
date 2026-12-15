#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""The Mac builder's shared resources, held step by step by the jobs that use them (8 cores, 16 GB, one Mac).

Two pools, each a few slots (an flock on POOL/slot.N: the kernel frees it the moment its holder ends, however it ends):
  cpu  what compiles (swift build, xcodebuild) and the Mac's tests: SUSLIK_HEAVY_SLOTS (default 2), the same slots
       the job hook's whole-job holder takes (job-hook.sh, heavy-slot.py), so the two never add up. A holder is told
       how many compiler processes to run: SUSLIK_BUILD_JOBS = cores / slots, so load stays at the core count.
  sim  a booted iPhone simulator: SUSLIK_SIM_SLOTS (default 1). Slot N owns the simulator suslik-ci-sim-N, kept booted
       between jobs and reset after each while the slot is still held, so the next job gets it clean and booted:
       after a job that passed, a light reset (apps removed; privacy, keychain, pasteboard, status bar, appearance,
       text size and contrast back to the golden simulator's; then photos, contacts, locale and languages checked
       against it); a full one (a clone of the golden simulator, booted holding a compile slot until it settles)
       after a job that failed or did not say, every SUSLIK_SIM_FULL_EVERY (20) jobs, nightly, when the light one
       finds something it cannot put back, and after every job with $SUSLIK_RUNNERS/sim-reset "full". The golden
       simulator (suslik-ci-golden: past its first boot) is made again whenever Xcode or the runtime changes. Each
       reset adds a line to heavy-sim/sim.N.resets. The watchdog shuts it down once unused for SUSLIK_SIM_IDLE_MIN
       (30) minutes. SUSLIK_SIM_UDID names it to the holder.
Waiters queue by priority, then by arrival: main's runs (0) before pull requests (5) before their release builds (7,
--prio) before a build by hand (9). Only the head of the queue takes a free slot.

  slot.py take POOL [--prio N] [--within MIN]
                                 in a job's step: waits for a slot (with --within at most MIN minutes, then fails
                                 with "no POOL slot within MIN min"), then leaves a holder running until `give` or
                                 the job's end (its Runner.Worker gone); prints KEY=VALUE lines for $GITHUB_ENV
  slot.py give POOL [--outcome S]   in a later step (if: always()): lets it go; for sim, S is the job's status
                                 (${{ job.status }}): a light reset only after "success"
  slot.py run POOL [--prio N] -- CMD...   holds a slot while CMD runs (by hand on the Mac builder:
                                 python3 /opt/suslik-runners/hooks/slot.py run cpu -- xcodebuild ...)
  slot.py run sim --device NAME -- CMD...  the sim slot for a simulator of CMD's own (it boots it; shut down after)
  slot.py status                 who holds and who waits
  slot.py idle-sims              (watchdog) shuts down pool simulators unused for SUSLIK_SIM_IDLE_MIN minutes; between
                                 SUSLIK_SIM_NIGHT (2-5) o'clock, a free one's full reset if it had none for 12 hours
  slot.py leftovers              (watchdog) stops what a runner's ended or cancelled job left running (a compiler, a
                                 test helper: by its command line or its directory, under that runner's _work or
                                 cache/<runner>), SUSLIK_LEFTOVER_SEC (120) after the job, with no job on that runner,
                                 only this account's; $SUSLIK_RUNNERS/leftovers "on" stops them, "dry-run" only logs
  slot.py tidy                   (watchdog, at most hourly) deletes what the runners leave growing: every runner's
                                 _diag logs older than SUSLIK_DIAG_DAYS (7) days, and the build directories of a
                                 runner that is gone (cache/<name> with no <name>/_work beside it) unused for 14 days;
                                 warns when the disk has under SUSLIK_DISK_WARN_GB (20) GB free
  slot.py nice-strays [--list]   (watchdog) lowers to nice 15 the compilers no CI job and no slot runs (builds by hand
                                 over ssh) and the simulators booted by hand, so they never take the cores from CI;
                                 with $SUSLIK_RUNNERS/stray-background "on" also to the background band (taskpolicy
                                 -b), "dry-run" only logs it. Only this account's processes, never root's or those
                                 of an account in $SUSLIK_RUNNERS/stray-never-users. --list: what it would touch

Off the Mac builder (no runners' folder: SUSLIK_RUNNERS unset and not installed in it) take/give do nothing and run
just runs CMD. Stdlib only.
"""
from __future__ import annotations

import fcntl
import json
import os
import plistlib
import pwd
import re
import shutil
import signal
import sqlite3
import subprocess
import sys
import time

SIM_TYPE = "com.apple.CoreSimulator.SimDeviceType.iPhone-SE-3rd-generation"
COMPILERS = ("swift-frontend", "swift-build", "swift-package", "swift-driver", "xcodebuild", "clang", "ld", "SWBBuildService",
             "swift-test", "XCBBuildService")


def base() -> str:
    b = os.environ.get("SUSLIK_RUNNERS", "")
    if b:
        return b
    here = os.path.dirname(os.path.abspath(__file__))
    return os.path.dirname(here) if os.path.basename(here) == "hooks" else ""


def pool_dir(b: str, pool: str) -> str:
    return os.path.join(b, {"cpu": "heavy", "sim": "heavy-sim"}[pool])


def count(pool: str) -> int:
    var, default = {"cpu": ("SUSLIK_HEAVY_SLOTS", 2), "sim": ("SUSLIK_SIM_SLOTS", 1)}[pool]
    try:
        return max(1, int(os.environ.get(var, default)))
    except ValueError:
        return default


def alive(pid: int) -> bool:
    try:
        os.kill(pid, 0)
        return True
    except ProcessLookupError:
        return False
    except PermissionError:
        return True


def default_prio() -> int:
    if os.environ.get("GITHUB_EVENT_NAME") == "push" and os.environ.get("GITHUB_REF") == "refs/heads/main":
        return 0
    if os.environ.get("GITHUB_ACTIONS"):
        return 5
    return 9


def job_pid() -> int:
    """The job's Runner.Worker (the holder ends with it), else this process's parent (a shell by hand)."""
    if os.environ.get("SUSLIK_JOB_PID"):
        return int(os.environ["SUSLIK_JOB_PID"])
    p = os.getppid()
    while p > 1:
        out = subprocess.run(["ps", "-o", "ppid=,comm=", "-p", str(p)], capture_output=True, text=True).stdout.strip()
        if not out:
            break
        ppid, comm = out.split(None, 1)
        if os.path.basename(comm) == "Runner.Worker":
            return p
        p = int(ppid)
    return os.getppid()


def say(msg: str) -> None:
    print(f"slot: {msg}", file=sys.stderr, flush=True)


# The queue: one file per waiter, <prio>.<arrival ns>.<pid>; dead waiters' files are dropped by whoever looks.
def tickets(d: str) -> list[tuple[int, int, int, str]]:
    q = os.path.join(d, "queue")
    out = []
    for name in os.listdir(q) if os.path.isdir(q) else []:
        try:
            prio, ns, pid = (int(x) for x in name.split("."))
        except ValueError:
            continue
        if alive(pid):
            out.append((prio, ns, pid, name))
        else:
            try:
                os.unlink(os.path.join(q, name))
            except FileNotFoundError:
                pass
    return sorted(out)


class NoSlot(Exception):
    pass


def acquire(b: str, pool: str, prio: int, who: str, owner: int = 0, within: int = 0) -> tuple[int, int]:
    """Waits at its place in the queue, then takes a free slot: (slot number, open fd holding its lock). within: at
    most that many seconds (0: no limit), then NoSlot (its ticket leaves the queue)."""
    d = pool_dir(b, pool)
    os.makedirs(os.path.join(d, "queue"), exist_ok=True)
    n = count(pool)
    ticket = os.path.join(d, "queue", f"{prio}.{time.time_ns()}.{os.getpid()}")
    open(ticket, "w").close()
    start, said = time.monotonic(), False
    try:
        while True:
            head = tickets(d)
            if head and head[0][2] == os.getpid():
                for i in range(1, n + 1):
                    fd = os.open(os.path.join(d, f"slot.{i}"), os.O_RDWR | os.O_CREAT, 0o644)
                    try:
                        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
                    except BlockingIOError:
                        os.close(fd)
                        continue
                    waited = int(time.monotonic() - start)
                    with open(os.path.join(d, f"slot.{i}.holder"), "w") as f:
                        f.write(f"{owner or os.getpid()} {who}\n")      # the pid it lives as long as
                    say(f"{pool} slot {i} of {n} (waited {waited} s)")
                    return i, fd
            if within and time.monotonic() - start >= within:
                raise NoSlot(f"no {pool} slot within {within / 60:g} min "
                             f"({next((k for k, t in enumerate(head) if t[2] == os.getpid()), 0)} ahead in the queue)")
            if not said:
                ahead = next((k for k, t in enumerate(head) if t[2] == os.getpid()), 0)
                say(f"waiting for one of the {n} {pool} slots on this Mac ({ahead} ahead in the queue)")
                said = True
            time.sleep(1)
    finally:
        try:
            os.unlink(ticket)
        except FileNotFoundError:
            pass


# The pool's simulators. After each job a light reset puts the slot's simulator back to the golden simulator's state
# without a reboot (2 s, about 20 CPU-seconds); a full reset replaces it with a clone of the golden simulator (a
# simulator past its first boot, made once per Xcode and runtime) and boots it, holding a compile slot until it settles
# (2026-12-14, measured on the Mac builder: an erase and boot cost 940 CPU-seconds over 7 minutes of every core, a
# clone of the golden 543 over 2 minutes, the light reset 22 over 19 s).
GOLDEN = "suslik-ci-golden"
RESET_PRIO = 1      # a reset's compile slot: after main's builds, before pull requests' (the simulator waits for it)
UI_OPTIONS = ("appearance", "content_size", "increase_contrast")


def num(name: str, default: int) -> int:
    try:
        return int(os.environ.get(name, "") or default)
    except ValueError:
        return default


def simctl(*args: str, check: bool = False, stdin: str | None = None) -> str:
    return subprocess.run(["xcrun", "simctl", *args], capture_output=True, text=True, check=check, input=stdin,
                          stdin=None if stdin is not None else subprocess.DEVNULL).stdout


def named(name: str) -> str:
    """A simulator's udid by its name ("" if there is none)."""
    devs = json.loads(simctl("list", "devices", "-j") or "{}").get("devices", {})
    return next((dv["udid"] for ds in devs.values() for dv in ds
                 if dv.get("name") == name and dv.get("isAvailable", True)), "")


def sim_udid(i: int) -> str:
    return named(f"suslik-ci-sim-{i}")


def sim_state(udid: str) -> str:
    devs = json.loads(simctl("list", "devices", "-j") or "{}").get("devices", {})
    return next((dv.get("state", "") for ds in devs.values() for dv in ds if dv.get("udid") == udid), "")


def latest_runtime() -> dict:
    runtimes = [r for r in json.loads(simctl("list", "runtimes", "-j") or "{}").get("runtimes", [])
                if r.get("platform") == "iOS" and r.get("isAvailable")]
    if not runtimes:
        raise SystemExit("slot: no iOS simulator runtime")
    return runtimes[-1]


def golden_key() -> str:
    """What the golden simulator is made with: Xcode, the iOS runtime (and its build), the device type."""
    xcode = " ".join(subprocess.run(["xcodebuild", "-version"], capture_output=True, text=True).stdout.split())
    rt = latest_runtime()
    return f"{xcode}; {rt.get('identifier', '')} {rt.get('buildversion', '')}; {SIM_TYPE}"


def golden_stale(state: dict, key: str, udid: str) -> str:
    """Why the golden simulator must not be cloned ("" if it may): there is none, it was made with another Xcode or
    runtime than now (golden_key), or its device is not the one it was made as."""
    if not state or not udid:
        return "there is none yet"
    if state.get("key") != key:
        return f"made with {state.get('key')}, now {key}"
    if state.get("udid") != udid:
        return "its device is not the one it was made as"
    return ""


def read_json(path: str) -> dict:
    try:
        with open(path) as f:
            v = json.load(f)
        return v if isinstance(v, dict) else {}
    except (OSError, ValueError):
        return {}


def write_json(path: str, v: dict) -> None:
    with open(path + ".new", "w") as f:
        json.dump(v, f, indent=1)
    os.replace(path + ".new", path)


def cpu_seconds(t: str) -> float:
    """ps's time ([dd-][hh:]mm:ss[.ss]) in seconds."""
    d, _, t = t.rpartition("-")
    s = 0.0
    for x in t.split(":"):
        s = s * 60 + float(x)
    return (int(d) if d.isdigit() else 0) * 86400 + s


def device_tree(procs: dict, me: int, udid: str) -> list[int]:
    """One simulator's processes: its launchd_sim (the one whose command names /Devices/<udid>/) and every process
    under it, only of the account `me` (never root's), and none of another simulator's."""
    if me == 0 or not re.fullmatch(r"[0-9A-F-]{36}", udid):
        return []
    kids: dict[int, list[int]] = {}
    for pid, row in procs.items():
        kids.setdefault(row[0], []).append(pid)
    todo = [pid for pid, (_, uid, comm, command) in procs.items()
            if uid == me and "launchd_sim" in (comm, os.path.basename(command.split()[0]))
            and f"/Devices/{udid}/" in command]
    tree: list[int] = []
    while todo:
        q = todo.pop()
        if q in procs and procs[q][1] == me and q not in tree:
            tree.append(q)
            todo += kids.get(q, [])
    return sorted(tree)


def tree_cpu(udid: str) -> dict[int, float]:
    """CPU-seconds so far of each process of the simulator (device_tree)."""
    out = subprocess.run(["ps", "-A", "-o", "pid=,ppid=,uid=,time=,ucomm=,command="], capture_output=True,
                         text=True).stdout
    rows, cpu = {}, {}
    for line in out.splitlines():
        f = line.split(None, 5)
        if len(f) == 6 and f[0].isdigit() and f[1].isdigit() and f[2].isdigit():
            rows[int(f[0])] = (int(f[1]), int(f[2]), f[4], f[5])
            try:
                cpu[int(f[0])] = cpu_seconds(f[3])
            except ValueError:
                cpu[int(f[0])] = 0.0
    return {q: cpu[q] for q in device_tree(rows, os.getuid(), udid)}


def settle(udid: str, limit: int, since: dict[int, float]) -> tuple[float | None, float]:
    """Waits until the simulator's processes stay under half a core for SUSLIK_SIM_SETTLE_SEC (30) seconds, at most
    `limit` seconds: (when that quiet began, or None; the CPU-seconds they used since `since`, a tree_cpu taken
    before)."""
    window, start = num("SUSLIK_SIM_SETTLE_SEC", 30), time.monotonic()
    seen: dict[int, float] = {}
    series = [(0.0, 0.0)]
    while True:
        for q, c in tree_cpu(udid).items():
            seen[q] = max(seen.get(q, 0.0), c)
        total = sum(c - since.get(q, 0.0) for q, c in seen.items())
        now = time.monotonic() - start
        series.append((now, total))
        before = [x for x in series if x[0] <= now - window]
        if before and total - before[-1][1] <= 0.5 * window:
            return max(0.0, now - window), total
        if now >= limit:
            return None, total
        time.sleep(2)


def device_data(udid: str) -> str:
    root = os.environ.get("SUSLIK_SIM_DEVICES") or os.path.expanduser("~/Library/Developer/CoreSimulator/Devices")
    return os.path.join(root, udid, "data")


def sim_facts(udid: str) -> dict:
    """What a job can leave behind on a simulator that the light reset cannot undo, or must check it did: the apps
    installed (by bundle id), how many photos and contacts it has, its locale and languages, its appearance, text
    size and contrast."""
    data = device_data(udid)
    apps = []
    bundles = os.path.join(data, "Containers", "Bundle", "Application")
    for c in sorted(os.listdir(bundles)) if os.path.isdir(bundles) else []:
        for app in os.listdir(os.path.join(bundles, c)) if os.path.isdir(os.path.join(bundles, c)) else []:
            try:
                with open(os.path.join(bundles, c, app, "Info.plist"), "rb") as f:
                    apps.append(plistlib.load(f).get("CFBundleIdentifier", app))
            except (OSError, ValueError, plistlib.InvalidFileException):
                if app.endswith(".app"):
                    apps.append(app)
    photos = sum(len(files) for _, _, files in os.walk(os.path.join(data, "Media", "DCIM")))
    try:
        db = sqlite3.connect(f"file:{os.path.join(data, 'Library', 'AddressBook', 'AddressBook.sqlitedb')}?mode=ro",
                             uri=True, timeout=10)
        try:
            contacts = db.execute("select count(*) from ABPerson").fetchone()[0]
        finally:
            db.close()
    except sqlite3.Error:
        contacts = -1
    pref = lambda k: " ".join(simctl("spawn", udid, "defaults", "read", "-g", k).split())
    facts = {"apps": sorted(apps), "photos": photos, "contacts": contacts, "locale": pref("AppleLocale"),
             "languages": pref("AppleLanguages")}
    for o in UI_OPTIONS:
        facts[o] = simctl("ui", udid, o).strip()
    return facts


def light_reset(udid: str, golden: dict) -> str:
    """Puts a booted simulator back to the golden's state (`golden`: its sim_facts) without a reboot: every app a job
    installed removed, privacy grants, keychain, pasteboard and status bar reset, appearance, text size and contrast
    set to the golden's. Then checks sim_facts against the golden's: "" when they match, else what differs (photos,
    contacts, locale or languages a job changed: the full reset puts those back)."""
    for app in sim_facts(udid)["apps"]:
        simctl("uninstall", udid, app)
    simctl("privacy", udid, "reset", "all")
    simctl("keychain", udid, "reset")
    simctl("pbcopy", udid, stdin="")
    simctl("status_bar", udid, "clear")
    for o in UI_OPTIONS:
        if golden.get(o) and golden[o] not in ("unknown", "unsupported"):
            simctl("ui", udid, o, golden[o])
    now = sim_facts(udid)
    return "; ".join(f"{k} {now.get(k)!r}, the golden's {v!r}" for k, v in sorted(golden.items()) if now.get(k) != v)


def reset_mode(b: str) -> str:
    """$SUSLIK_RUNNERS/sim-reset: "light" (the default: a light reset after a job that passed) or "full" (a full reset
    after every job, as before the light one)."""
    try:
        with open(os.path.join(b, "sim-reset")) as f:
            mode = f.read().strip()
    except OSError:
        return "light"
    return "full" if mode == "full" else "light"


def full_reason(state: dict, outcome: str, mode: str, now: float) -> str:
    """Why the slot's simulator gets a full reset now, not a light one ("" for a light one). state: its sim.N.state
    (light resets since the last full one, when that was); outcome: the job's (success, failure, cancelled; "" when it
    ended without saying, "nightly" from the watchdog)."""
    every, hours = num("SUSLIK_SIM_FULL_EVERY", 20), num("SUSLIK_SIM_FULL_HOURS", 30)
    if mode == "full":
        return "every job gets one ($SUSLIK_RUNNERS/sim-reset)"
    if outcome == "nightly":
        return "the nightly one"
    if outcome != "success":
        return f"the job did not pass ({outcome or 'it ended without saying'})"
    if state.get("light", 0) + 1 >= every:
        return f"every {every} jobs"
    if now - state.get("last_full", 0) > hours * 3600:
        return f"none for {hours} hours"
    return ""


def golden(b: str) -> tuple[str, dict]:
    """The golden simulator (udid, its sim_facts), made again first when golden_stale says so: created, booted, left
    to settle (its first boot: minutes of every core) and shut down. ("", {}) if it cannot be made. Called holding a
    compile slot."""
    d = pool_dir(b, "sim")
    with open(os.path.join(d, "golden.lock"), "a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        path = os.path.join(d, "golden.json")
        state, key, udid = read_json(path), golden_key(), named(GOLDEN)
        why = golden_stale(state, key, udid)
        if not why:
            return udid, state.get("facts", {})
        say(f"making the golden simulator again: {why}")
        if udid:
            simctl("shutdown", udid)
            simctl("delete", udid)
        udid = simctl("create", GOLDEN, SIM_TYPE, latest_runtime()["identifier"]).strip()
        if not udid:
            return "", {}
        simctl("boot", udid)
        simctl("bootstatus", udid, "-b")
        settled, cpu = settle(udid, num("SUSLIK_GOLDEN_SETTLE_MAX", 900), {})
        facts = sim_facts(udid)
        simctl("shutdown", udid)
        write_json(path, {"key": key, "udid": udid, "facts": facts, "made": time.strftime("%Y-%m-%dT%H:%M:%SZ",
                   time.gmtime()), "settled_s": settled, "cpu_s": round(cpu)})
        say(f"golden simulator {udid}: {round(cpu)} CPU-s, " + (f"settled at {settled:.0f} s" if settled is not None
                                                                else "not settled"))
        return udid, facts


def cpu_slot(b: str, what: str) -> tuple[int, int]:
    """A compile slot for a simulator's boot (one boot is minutes of most cores): (its fd, seconds waited). After
    SUSLIK_SIM_CPU_WAIT_MIN (30) minutes without one, -1: it boots without (whatever holds both slots could be waiting
    for this simulator)."""
    t = time.monotonic()
    try:
        wait = float(os.environ.get("SUSLIK_SIM_CPU_WAIT_MIN", "") or 30)
        _, fd = acquire(b, "cpu", RESET_PRIO, what, within=max(1, int(60 * wait)))
    except NoSlot as e:
        say(f"{e}: booting without one")
        fd = -1
    return fd, int(time.monotonic() - t)


def let_go(fd: int) -> None:
    if fd >= 0:
        os.close(fd)


def full_reset(b: str, i: int, why: str) -> dict:
    """Replaces suslik-ci-sim-N with a clone of the golden simulator and boots it, holding a compile slot until it
    settles (SUSLIK_SIM_SETTLE_MAX, 300 s, at most). Without a golden one (it could not be made) a new simulator is
    made instead (its first boot is the long one)."""
    fd, waited = cpu_slot(b, f"suslik-ci-sim-{i}'s full reset ({why})")
    try:
        start = time.monotonic()
        g, _ = golden(b)
        name = f"suslik-ci-sim-{i}"
        old = named(name)
        if old:
            simctl("shutdown", old)
            simctl("delete", old)
        udid = simctl("clone", g, name).strip() if g else ""
        if not udid:
            say("no golden simulator: a new one is made instead")
            udid = simctl("create", name, SIM_TYPE, latest_runtime()["identifier"]).strip()
        simctl("boot", udid)
        simctl("bootstatus", udid, "-b")
        settled, cpu = settle(udid, num("SUSLIK_SIM_SETTLE_MAX", 300), {})
        return {"udid": udid, "kind": "full", "why": why, "cpu_wait_s": waited, "settled_s": settled, "cpu_s": cpu,
                "s": time.monotonic() - start}
    finally:
        let_go(fd)


def cold_boot(b: str, i: int, udid: str) -> dict:
    """Boots the slot's simulator (shut down by the watchdog when idle) in a compile slot, until it settles."""
    fd, waited = cpu_slot(b, f"suslik-ci-sim-{i}'s boot")
    try:
        start = time.monotonic()
        simctl("boot", udid)
        simctl("bootstatus", udid, "-b")
        settled, cpu = settle(udid, num("SUSLIK_SIM_SETTLE_MAX", 300), {})
        return {"udid": udid, "kind": "boot", "why": "it was shut down", "cpu_wait_s": waited, "settled_s": settled,
                "cpu_s": cpu, "s": time.monotonic() - start}
    finally:
        let_go(fd)


def record(d: str, i: int, r: dict) -> None:
    """Notes a reset: sim.N.state (light resets since the last full one, when that was) and a line in sim.N.resets."""
    path = os.path.join(d, f"sim.{i}.state")
    state = read_json(path)
    ok = bool(r.get("udid")) and sim_state(r["udid"]) == "Booted"
    if r["kind"] == "full" and ok:
        state = {"light": 0, "last_full": time.time()}
    elif r["kind"] == "light":
        state["light"] = state.get("light", 0) + 1
    write_json(path, state)
    settled = r.get("settled_s")
    with open(os.path.join(d, f"sim.{i}.resets"), "a") as f:
        f.write(f"{time.strftime('%Y-%m-%dT%H:%M:%SZ', time.gmtime())} {r['kind']} {r.get('s', 0):.0f} s, "
                f"{r.get('cpu_s', 0):.0f} CPU-s, " + (f"settled at {settled:.0f} s" if settled is not None else
                "not settled") + f", waited {r.get('cpu_wait_s', 0)} s for a compile slot, "
                f"{'booted' if ok else 'NOT BOOTED'}" + (f" ({r['why']})" if r.get("why") else "") + "\n")


def sim_ready(d: str, i: int) -> str:
    """The slot's simulator, reset and booted (a job that ended before its reset finished leaves it marked dirty: it
    gets a full reset now)."""
    b = base()
    for name in (f"sim.{i}.outcome",):      # one a job that never got its reset left
        try:
            os.unlink(os.path.join(d, name))
        except FileNotFoundError:
            pass
    udid = sim_udid(i)
    dirty = os.path.join(d, f"sim.{i}.dirty")
    if not udid or os.path.exists(dirty):
        why = "it was not reset after its last job" if udid else "there is none yet"
        say(f"its simulator gets a full reset first: {why}")
        r = full_reset(b, i, why)
        record(d, i, r)
        udid = r["udid"]
    elif sim_state(udid) != "Booted":
        say("booting its simulator (in a compile slot)")
        record(d, i, cold_boot(b, i, udid))
    open(dirty, "w").close()
    return udid


def reset(i: int, fd: int, outcome: str) -> int:
    """The reset after a job (after_sim starts it; fd: the slot, held until it ends): a light one after a job that
    passed, a full one when full_reason says so or the light one could not put the simulator back to the golden's
    state. Each adds a line to sim.N.resets."""
    b = base()
    d = pool_dir(b, "sim")
    start = time.monotonic()
    print(f"{time.strftime('%Y-%m-%dT%H:%M:%SZ', time.gmtime())} reset of suslik-ci-sim-{i} after a job "
          f"({outcome or 'it ended without saying'}), by {os.path.abspath(__file__)}", flush=True)
    state, udid = read_json(os.path.join(d, f"sim.{i}.state")), sim_udid(i)
    why = full_reason(state, outcome, reset_mode(b), time.time())
    g = read_json(os.path.join(d, "golden.json"))
    if not why and (not udid or sim_state(udid) != "Booted"):
        why = "it was not booted"
    stale = "" if why else golden_stale(g, golden_key(), named(GOLDEN))
    if stale:
        why = f"the golden simulator cannot be used ({stale})"
    r: dict = {}
    if not why:
        before = tree_cpu(udid)
        why = light_reset(udid, g.get("facts", {}))
        if not why:
            settled, cpu = settle(udid, num("SUSLIK_SIM_LIGHT_SETTLE_MAX", 120), before)
            r = {"udid": udid, "kind": "light", "why": "", "settled_s": settled, "cpu_s": cpu,
                 "s": time.monotonic() - start}
        else:
            why = f"the light reset left {why}"
    if why:
        r = full_reset(b, i, why)
    record(d, i, r)
    ok = bool(r["udid"]) and sim_state(r["udid"]) == "Booted"
    if ok:
        try:
            os.unlink(os.path.join(d, f"sim.{i}.dirty"))
        except FileNotFoundError:
            pass
    open(os.path.join(d, f"slot.{i}.holder"), "a").close()
    os.utime(os.path.join(d, f"slot.{i}.holder"))
    os.close(fd)
    return 0 if ok else 1


def after_sim(d: str, i: int, fd: int, outcome: str) -> None:
    """Resets the slot's simulator (reset above), holding the slot (fd) until done, in a process of its own: the job
    goes on, and neither the job hook, the runner's end-of-job cleanup nor the watchdog's leftovers stop it (a copy of
    this script outside every runner's folder, its directory /, no RUNNER_TRACKING_ID)."""
    copy = os.path.join(d, "slot-reset.py")
    with open(os.path.abspath(__file__), "rb") as src, open(copy + ".new", "wb") as dst:
        dst.write(src.read())
    os.replace(copy + ".new", copy)
    env = {k: v for k, v in os.environ.items() if k != "RUNNER_TRACKING_ID"}
    log = open(os.path.join(d, f"sim.{i}.reset.log"), "w")
    subprocess.Popen([sys.executable, copy, "_reset", str(i), str(fd), outcome or "-"], cwd="/", env=env,
                     pass_fds=(fd,), stdin=subprocess.DEVNULL, stdout=log, stderr=log, start_new_session=True)


def job_outcome(d: str, i: int) -> str:
    """What `give sim --outcome` said of the job ("" if it said nothing: it ended without giving the slot back)."""
    path = os.path.join(d, f"sim.{i}.outcome")
    try:
        with open(path) as f:
            out = f.read().strip()
        os.unlink(path)
        return out
    except OSError:
        return ""


def used(pool: str, i: int) -> None:
    """Marks when the slot was last used (the watchdog shuts an idle pool simulator down)."""
    path = os.path.join(pool_dir(base(), pool), f"slot.{i}.holder")
    if os.path.exists(path):
        os.utime(path)


def build_jobs() -> int:
    cores = os.cpu_count() or 8
    return max(1, cores // count("cpu"))


def own_job_slot(b: str) -> str:
    """The cpu slot the job hook holds for this whole job, if it does (an older workflow's job, or a job the hook
    does not know takes its slots step by step): a step then needs no second one, and waiting for it could deadlock."""
    name = os.environ.get("RUNNER_NAME", "")
    state = os.path.join(b, name, "heavy-slot")
    try:
        with open(state) as f:
            _, holder = f.read().split()[:2]
        with open(state + ".ready") as f:
            n = f.read().strip()
        return n if n and alive(int(holder)) else ""
    except (OSError, ValueError):
        return ""


def env_lines(pool: str, i: int, udid: str = "") -> list[str]:
    if pool == "cpu":
        return [f"SUSLIK_BUILD_JOBS={build_jobs()}"]
    return [f"SUSLIK_SIM_UDID={udid}"]


def state_file(b: str, pool: str) -> str:
    return os.path.join(b, os.environ.get("RUNNER_NAME", "local"), f"slot-{pool}")


def take(pool: str, prio: int, within: int = 0) -> int:
    b = base()
    if not b:
        say("not on the Mac builder: no slot")
        return 0
    if pool == "cpu" and own_job_slot(b):
        say(f"this job holds cpu slot {own_job_slot(b)} for its whole run (the job hook)")
        print("\n".join(env_lines(pool, 0)))
        return 0
    give(pool, quiet=True)      # one this runner's last job left
    job = job_pid()
    try:
        i, fd = acquire(b, pool, prio, f"{os.environ.get('RUNNER_NAME', 'local')} {os.environ.get('GITHUB_JOB', '')} "
                                       f"{os.environ.get('GITHUB_RUN_ID', '')}", job, within)
    except NoSlot as e:
        say(str(e))
        return 1
    d = pool_dir(b, pool)
    udid = sim_ready(d, i) if pool == "sim" else ""
    # The holder: this script again, holding the lock's fd, until `give` (SIGTERM) or the job's end.
    env = {k: v for k, v in os.environ.items() if k != "RUNNER_TRACKING_ID"}
    holder = subprocess.Popen([sys.executable, os.path.abspath(__file__), "_hold", pool, str(i), str(fd), str(job)],
                              cwd="/", env=env, pass_fds=(fd,), stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                              stderr=subprocess.DEVNULL, start_new_session=True)
    os.close(fd)
    holder.stdout.readline()      # its signal handler is set: a `give` right away still erases the simulator
    holder.stdout.close()
    os.makedirs(os.path.dirname(state_file(b, pool)), exist_ok=True)
    with open(state_file(b, pool), "w") as f:
        f.write(f"{holder.pid} {i}\n")
    print("\n".join(env_lines(pool, i, udid)))
    return 0


def hold(pool: str, i: int, fd: int, job: int) -> int:
    done = []
    signal.signal(signal.SIGTERM, lambda *_: done.append(1))
    signal.signal(signal.SIGHUP, signal.SIG_IGN)
    signal.signal(signal.SIGPIPE, signal.SIG_IGN)
    try:
        print("ready", flush=True)
        sys.stdout.close()
    except OSError:
        pass
    while not done and alive(job):
        time.sleep(2)
    used(pool, i)
    if pool == "sim":
        d = pool_dir(base(), pool)
        after_sim(d, i, fd, job_outcome(d, i))
    return 0


def give(pool: str, quiet: bool = False, outcome: str = "") -> int:
    """Lets the slot go; for the sim pool, `outcome` (the job's: success, failure, cancelled) decides its reset."""
    b = base()
    if not b:
        return 0
    sf = state_file(b, pool)
    try:
        with open(sf) as f:
            holder, i = (int(x) for x in f.read().split()[:2])
    except (OSError, ValueError):
        if not quiet:
            say(f"no {pool} slot held")
        return 0
    if pool == "sim" and outcome:
        with open(os.path.join(pool_dir(b, pool), f"sim.{i}.outcome"), "w") as f:
            f.write(outcome + "\n")
    if alive(holder):
        os.kill(holder, signal.SIGTERM)
        end = time.monotonic() + 30
        while alive(holder) and time.monotonic() < end:
            time.sleep(0.2)
    os.unlink(sf)
    if not quiet:
        say(f"{pool} slot {i} given back" + (" (its simulator is being reset for the next job)" if pool == "sim" else ""))
    return 0


def device_udid(device: str) -> str:
    """A simulator's udid by its udid or name ("" if there is none yet)."""
    devs = json.loads(simctl("list", "devices", "-j") or "{}").get("devices", {})
    return next((dv["udid"] for ds in devs.values() for dv in ds
                 if device in (dv.get("udid"), dv.get("name")) and dv.get("isAvailable", True)), "")


def run(pool: str, prio: int, cmd: list[str], device: str = "") -> int:
    """With --device (sim only): the slot for a simulator of the command's own (by name or udid; it boots it), not the
    slot's suslik-ci-sim-N (left as it is); the watchdog leaves that simulator alone while the slot is held, and it
    is shut down when the command ends."""
    b = base()
    if not b or not cmd:
        return subprocess.call(cmd) if cmd else 2
    i, fd = acquire(b, pool, prio, f"{os.environ.get('USER', '')} by hand: {' '.join(cmd)[:80]}")
    d = pool_dir(b, pool)
    env = dict(os.environ, SUSLIK_SLOT=f"{pool}.{i}")
    mark = os.path.join(d, f"slot.{i}.device")
    if device:
        with open(mark, "w") as f:
            f.write(f"{os.getpid()} {device}\n")
        if device_udid(device):
            env["SUSLIK_SIM_UDID"] = device_udid(device)
    else:
        for line in env_lines(pool, i, sim_ready(d, i) if pool == "sim" else ""):
            k, v = line.split("=", 1)
            env[k] = v
    p = subprocess.Popen(cmd, env=env)
    for s in (signal.SIGTERM, signal.SIGINT):
        signal.signal(s, lambda sig, _: p.send_signal(sig))
    rc = p.wait()
    used(pool, i)
    if device:
        udid = device_udid(device)
        if udid:
            simctl("shutdown", udid)
        os.unlink(mark)
    elif pool == "sim":
        after_sim(d, i, fd, "success" if rc == 0 else "failure")
    return rc


def status() -> int:
    b = base()
    if not b:
        print("not on the Mac builder")
        return 0
    for pool in ("cpu", "sim"):
        d = pool_dir(b, pool)
        os.makedirs(d, exist_ok=True)
        print(f"{pool}: {count(pool)} slots")
        for i in range(1, count(pool) + 1):
            path = os.path.join(d, f"slot.{i}")
            fd = os.open(path, os.O_RDWR | os.O_CREAT, 0o644)
            try:
                fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
                fcntl.flock(fd, fcntl.LOCK_UN)
                print(f"  slot {i}: free")
            except BlockingIOError:
                who = ""
                if os.path.exists(path + ".holder"):
                    pid, _, rest = open(path + ".holder").read().strip().partition(" ")
                    who = rest if pid.isdigit() and alive(int(pid)) else ""    # else left by an earlier holder
                print(f"  slot {i}: held by {who or 'a whole job (the job hook)'}")
            finally:
                os.close(fd)
        for prio, ns, pid, _ in tickets(d):
            print(f"  waiting: pid {pid}, priority {prio}, for {int(time.time() - ns / 1e9)} s")
    return 0


def at_night(hour: int) -> bool:
    """SUSLIK_SIM_NIGHT: the hours of the Mac's clock for the nightly full reset, "2-5" (02:00 to 05:00)."""
    try:
        lo, hi = (int(x) for x in os.environ.get("SUSLIK_SIM_NIGHT", "2-5").split("-"))
    except ValueError:
        lo, hi = 2, 5
    return lo <= hour < hi


def idle_sims() -> int:
    """(watchdog) For each free sim slot: at night, its simulator's full reset if it had none for 12 hours; else shuts
    it down once unused for SUSLIK_SIM_IDLE_MIN minutes."""
    b = base()
    if not b:
        return 0
    d = pool_dir(b, "sim")
    idle = 60 * int(os.environ.get("SUSLIK_SIM_IDLE_MIN", "30"))
    for i in range(1, count("sim") + 1):
        path = os.path.join(d, f"slot.{i}")
        if not os.path.exists(path):
            continue
        fd = os.open(path, os.O_RDWR)
        try:
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            os.close(fd)
            continue
        try:
            udid = sim_udid(i)      # only one a job made: the watchdog creates none
            last_full = read_json(os.path.join(d, f"sim.{i}.state")).get("last_full", 0)
            if udid and at_night(time.localtime().tm_hour) and time.time() - last_full > 12 * 3600:
                after_sim(d, i, fd, "nightly")      # it holds the slot (fd) until done
                print(f"nightly full reset of suslik-ci-sim-{i}")
                continue
            last = os.path.getmtime(path + ".holder") if os.path.exists(path + ".holder") else 0
            if time.time() - last > idle:
                if udid and sim_state(udid) == "Booted":
                    simctl("shutdown", udid)
                    print(f"shut down suslik-ci-sim-{i} (unused for {int((time.time() - last) / 60)} min)")
        finally:
            os.close(fd)
    return 0


PRIO_DARWIN_PROCESS, PRIO_DARWIN_BG = 4, 0x1000      # setpriority(2) on macOS: what `taskpolicy -b -p PID` does
BACKGROUND_PRI = 4                                   # ps's pri of a process in the background band


def user_name(uid: int) -> str:
    try:
        return pwd.getpwuid(uid).pw_name
    except KeyError:
        return str(uid)


def never_users(b: str) -> set[str] | None:
    """The accounts the watchdog must never touch, by name, one per line in $SUSLIK_RUNNERS/stray-never-users (the
    machine's other CI accounts, its desktop session's user, root): None when there is no such list."""
    try:
        with open(os.path.join(b, "stray-never-users")) as f:
            return {w for line in f for w in line.split("#", 1)[0].split()}
    except OSError:
        return None


def background_mode(b: str) -> str:
    """$SUSLIK_RUNNERS/stray-background: off (the default), dry-run (log what it would do) or on."""
    try:
        with open(os.path.join(b, "stray-background")) as f:
            mode = f.read().strip()
    except OSError:
        return "off"
    return mode if mode in ("off", "dry-run", "on") else "off"


def held_devices(b: str) -> set[str]:
    """The simulators (names or udids) a `run sim --device` holds the sim slot for now: theirs to boot."""
    d, out = pool_dir(b, "sim"), set()
    for name in os.listdir(d) if os.path.isdir(d) else []:
        if not re.fullmatch(r"slot\.\d+\.device", name):
            continue
        try:
            with open(os.path.join(d, name)) as f:
                pid, dev = f.read().split(None, 1)
        except (OSError, ValueError):
            continue
        if pid.isdigit() and alive(int(pid)):
            out.add(dev.strip())
    return out


def proc_table() -> dict[int, tuple[int, int, int, int, str, str]]:
    """Every process: pid -> (ppid, nice, pri, uid, ucomm, command)."""
    out = subprocess.run(["ps", "-A", "-o", "pid=,ppid=,nice=,pri=,uid=,ucomm=,command="],
                         capture_output=True, text=True).stdout
    procs = {}
    for line in out.splitlines():
        parts = line.split(None, 6)
        if len(parts) < 7 or not all(x.lstrip("-").isdigit() for x in parts[:5]):
            continue
        pid, ppid, nice, pri, uid = (int(x) for x in parts[:5])
        procs[pid] = (ppid, nice, pri, uid, os.path.basename(parts[5]), parts[6])
    return procs


def strays(procs: dict, me: int, never: set[str], root: int, names: dict[str, str], held: set[str]
           ) -> list[tuple[str, list[int]]]:
    """What the watchdog lowers, as (what, pids): this account's compilers that no CI job (Runner.Worker) and no slot
    (`slot.py run`) has above them, and its simulators booted by hand (any device but the slots' suslik-ci-sim-N, the
    runners' suslik-<what>-<runner> and those a `run sim --device` holds the slot for), each with every process of
    this account under its launchd_sim (a booting simulator is a hundred busy processes). Only processes of the
    account `me`, never of root and never of an account in `never`: nothing at all if `me` is one of them."""
    if me == 0 or user_name(me) in never:
        return []
    def under_root(pid: int) -> bool:
        while pid in procs and pid > 1:
            if pid == root:
                return True
            pid = procs[pid][0]
        return False
    # root (the tests'): only processes under it, and the look upwards stops there. The tests run on the Mac builder
    # itself: without it they would lower and background whatever an agent builds there at the time.
    mine = lambda pid: procs[pid][3] == me and (not root or under_root(pid))
    slotted = lambda c: "Runner.Worker" in c or re.search(r"slot\.py\s+run\s", c) is not None
    found = []
    for pid, (ppid, _, _, _, comm, command) in procs.items():
        exe = comm if comm in COMPILERS else os.path.basename(command.split()[0])
        if not mine(pid) or exe not in COMPILERS:
            continue
        p, ok = ppid, False
        while p in procs and p > 1 and p != root:
            if slotted(procs[p][5]):
                ok = True
                break
            p = procs[p][0]
        if not ok:
            found.append((f"{exe} {pid}", [pid]))
    ci = re.compile(r"^suslik-(ci-sim-\d+|ci-golden|.+-suslik-(pr|main|light)-\d+)$")
    kids: dict[int, list[int]] = {}
    for pid, (ppid, *_rest) in procs.items():
        kids.setdefault(ppid, []).append(pid)
    for pid, (_, _, _, _, comm, command) in procs.items():
        sim = mine(pid) and "launchd_sim" in (comm, os.path.basename(command.split()[0]))
        m = re.search(r"/Devices/([0-9A-F-]{36})/", command) if sim else None
        name = names.get(m.group(1), "") if m else ""
        if not name or ci.match(name) or name in held or m.group(1) in held:
            continue
        todo, tree = [pid], []
        while todo:
            q = todo.pop()
            if mine(q):
                tree.append(q)
                todo += kids.get(q, [])
        found.append((f"simulator {name}", tree))
    return found


def nice_strays(listing: bool = False) -> int:
    """Lowers the strays (above) to nice 15; with stray-background on, puts them in the background band too (the
    efficiency cores, throttled disk: `taskpolicy -b`), with dry-run only says what it would. --list: lowers nothing,
    shows per account how many of its processes it would touch (only ever this account's)."""
    b = base()
    procs = proc_table()
    names = {}
    try:
        for ds in json.loads(simctl("list", "devices", "-j") or "{}").get("devices", {}).values():
            for dv in ds:
                names[dv.get("udid", "")] = dv.get("name", "")
    except (OSError, ValueError):
        names = {}
    never = never_users(b) if b else None
    mode = background_mode(b) if b else "off"
    if mode != "off" and never is None:
        print(f"stray-background is {mode} but there is no stray-never-users list: nothing is put in the background")
        mode = "off"
    found = strays(procs, os.getuid(), never or set(), int(os.environ.get("SUSLIK_STRAY_ROOT", "0") or 0), names,
                   held_devices(b) if b else set())
    if listing:
        hit = {p for _, pids in found for p in pids}
        per: dict[str, list[int]] = {}
        for pid, row in procs.items():
            per.setdefault(user_name(row[3]), [0, 0])
            per[user_name(row[3])][0] += 1
            per[user_name(row[3])][1] += pid in hit
        print(f"background: {mode}; never touched: {' '.join(sorted(never)) if never is not None else '(no list)'}")
        for user, (n, k) in sorted(per.items(), key=lambda kv: -kv[1][0]):
            print(f"  {user}: {n} processes, {k} matched")
        for what, pids in found:
            print(f"  would lower: {what} ({len(pids)} processes)")
        return 0
    for what, pids in found:
        low = [p for p in pids if procs[p][1] < 15]
        n = 0
        for p in low:
            try:
                os.setpriority(os.PRIO_PROCESS, p, 15)      # absolute (macOS's renice -n adds)
                n += 1
            except OSError:
                pass
        if n:
            print(f"nice 15: {what} ({n} processes; no CI job and no slot above it)")
        fore = [p for p in pids if sys.platform != "darwin" or procs[p][2] > BACKGROUND_PRI]
        if fore and mode == "dry-run":
            print(f"would background: {what} ({len(fore)} processes)")
        elif fore and mode == "on":
            n = 0
            for p in fore:
                try:
                    os.setpriority(PRIO_DARWIN_PROCESS, p, PRIO_DARWIN_BG)
                    n += 1
                except OSError:
                    pass
            if n:
                print(f"background: {what} ({n} processes)")
    return 0


def etime_s(t: str) -> int:
    """ps's etime ([[dd-]hh:]mm:ss) in seconds."""
    d, _, t = t.rpartition("-")
    s = 0
    for x in t.split(":"):
        s = s * 60 + int(x)
    return int(d or 0) * 86400 + s


def leftovers(procs: dict, cwds: dict[int, str], me: int, never: set[str], b: str, live: set[str],
              ended: dict[str, float], now: float, grace: int, keep: set[int]) -> list[tuple[str, int]]:
    """What a runner's last job left running, as (runner, pid): this account's processes (never root's, none at all if
    it is one of `never`) whose command line names <b>/<runner>/_work/ or <b>/cache/<runner>/, or whose current
    directory (cwds) is under <b>/<runner>/_work/, of a runner with no job now (not in `live`) whose last job ended
    (`ended`: its worker log's last write) `grace` seconds ago or more, each running for `grace` seconds or more (so
    never a job that just started). procs: pid -> (ppid, user, etime s, comm, command); keep: never these."""
    if me == 0 or user_name(me) in never:
        return []
    found = []
    for pid, (_, uid, age, _, command) in procs.items():
        if uid != me or pid in keep or age < grace:
            continue
        for runner, end in ended.items():
            if runner in live or now - end < grace:
                continue
            work, cache = f"{b}/{runner}/_work/", f"{b}/cache/{runner}/"
            real = os.path.realpath(work) + "/"      # lsof names the directory resolved
            cwd = cwds.get(pid, "") + "/"
            if work in command or cache in command or cwd.startswith(work) or cwd.startswith(real):
                found.append((runner, pid))
                break
    return found


def setting(b: str, name: str) -> str:
    """$SUSLIK_RUNNERS/<name>: off (the default), dry-run or on."""
    try:
        with open(os.path.join(b, name)) as f:
            mode = f.read().strip()
    except OSError:
        return "off"
    return mode if mode in ("off", "dry-run", "on") else "off"


def stop_leftovers() -> int:
    """(watchdog) Stops what ended or cancelled jobs left running (leftovers above): TERM, then KILL 5 s later.
    $SUSLIK_RUNNERS/leftovers: off (default), dry-run (only logs) or on; needs the stray-never-users list."""
    b = base()
    if not b:
        return 0
    mode, never = setting(b, "leftovers"), never_users(b)
    if mode == "off":
        return 0
    if never is None:
        print("leftovers is on but there is no stray-never-users list: nothing is stopped")
        return 0
    grace = int(os.environ.get("SUSLIK_LEFTOVER_SEC", "120"))
    def table() -> dict:
        out = subprocess.run(["ps", "-A", "-o", "pid=,ppid=,uid=,etime=,ucomm=,command="], capture_output=True,
                             text=True).stdout
        t = {}
        for line in out.splitlines():
            f = line.split(None, 5)
            if len(f) == 6 and f[0].isdigit():
                t[int(f[0])] = (int(f[1]), int(f[2]), etime_s(f[3]), f[4], f[5])
        return t
    def live_runners(t: dict) -> set[str]:
        return {m.group(1) for _, _, _, _, c in t.values()
                if (m := re.search(re.escape(b) + r"/([^/]+)/bin/Runner\.Worker", c))}
    ended = {}
    for runner in os.listdir(b):
        logs = [os.path.join(b, runner, "_diag", n) for n in (os.listdir(os.path.join(b, runner, "_diag"))
                if os.path.isdir(os.path.join(b, runner, "_diag")) else []) if n.startswith("Worker_")]
        if os.path.isdir(os.path.join(b, runner, "_work")):
            ended[runner] = max((os.path.getmtime(x) for x in logs), default=0.0)
    me, t = os.getuid(), table()
    cwds, pid = {}, 0
    out = subprocess.run(["lsof", "-a", "-u", str(me), "-d", "cwd", "-Fn"], capture_output=True, text=True).stdout
    for line in out.splitlines():
        if line.startswith("p") and line[1:].isdigit():
            pid = int(line[1:])
        elif line.startswith("n") and pid:
            cwds[pid] = line[1:]
    keep, p = set(), os.getpid()
    while p > 1 and p in t:
        keep.add(p)
        p = t[p][0]
    found = leftovers(t, cwds, me, never, b, live_runners(t), ended, time.time(), grace, keep)
    if found and mode == "on":
        live = live_runners(table())      # once more: a job that started since keeps everything it runs
        found = [(r, q) for r, q in found if r not in live]
    per: dict[str, list[int]] = {}
    for r, q in found:
        per.setdefault(r, []).append(q)
    for r, pids in sorted(per.items()):
        what = " ".join(f"{t[q][3]} {q}" for q in pids)
        if mode == "dry-run":
            print(f"would stop what runner {r}'s last job left running: {what}")
            continue
        for q in pids:
            try:
                os.kill(q, signal.SIGTERM)
            except OSError:
                pass
        end = time.monotonic() + 5
        while time.monotonic() < end and any(alive(q) for q in pids):
            time.sleep(0.2)
        for q in pids:
            try:
                os.kill(q, signal.SIGKILL)
            except OSError:
                pass
        print(f"stopped what runner {r}'s last job left running: {what}")
    return 0


SHARED_CACHES = {"releases", "passed", "handoff"}      # cache/ folders of every runner's, kept by their own rules
SCRATCH = re.compile(r"[0-9a-f]{10}(-[\w.-]+)?")      # ci-scratch.sh's per-compiler build directory


def tidy(now: float | None = None) -> int:
    """(watchdog) Deletes what grows on the Mac builder with every job and nothing else removes (2026-12-15: the disk
    was 97% full): each runner's _diag/*.log older than SUSLIK_DIAG_DAYS (7) days (the runner writes two per job and
    never deletes one: 3,800 in two weeks), and cache/<name> of a runner that no longer exists (no <name>/_work: a
    runner renamed or removed; ci-scratch.sh only prunes its own runner's) once nothing in it changed for 14 days, if
    it holds only ci-scratch.sh's build directories. At most once an hour (tidy.stamp)."""
    b = base()
    if not b:
        return 0
    now = time.time() if now is None else now
    stamp = os.path.join(b, "tidy.stamp")
    if os.path.exists(stamp) and now - os.path.getmtime(stamp) < 3600:
        return 0
    open(stamp, "a").close()
    os.utime(stamp, (now, now))
    free, warn = shutil.disk_usage(b).free / 2**30, num("SUSLIK_DISK_WARN_GB", 20)
    if free < warn:
        print(f"WARNING: the runners' disk has {free:.1f} GB free, under {warn} GB")
    days = num("SUSLIK_DIAG_DAYS", 7)
    logs = 0
    for runner in sorted(os.listdir(b)):
        diag = os.path.join(b, runner, "_diag")
        if not os.path.isdir(os.path.join(b, runner, "_work")) or not os.path.isdir(diag):
            continue
        for name in os.listdir(diag):
            path = os.path.join(diag, name)
            if name.endswith(".log") and os.path.isfile(path) and now - os.path.getmtime(path) > days * 86400:
                os.unlink(path)
                logs += 1
    if logs:
        print(f"tidy: deleted {logs} runner logs older than {days} days")
    cache = os.path.join(b, "cache")
    for name in sorted(os.listdir(cache)) if os.path.isdir(cache) else []:
        path = os.path.join(cache, name)
        if name in SHARED_CACHES or not os.path.isdir(path) or os.path.isdir(os.path.join(b, name, "_work")):
            continue
        inside = os.listdir(path)
        if not all(SCRATCH.fullmatch(x) and os.path.isdir(os.path.join(path, x)) for x in inside):
            continue
        newest = max([os.path.getmtime(path)] + [os.path.getmtime(os.path.join(path, x)) for x in inside])
        if now - newest > 14 * 86400:
            shutil.rmtree(path, ignore_errors=True)
            print(f"tidy: deleted the build directories of runner {name}, which is gone ({len(inside)}, unused for "
                  f"{int((now - newest) / 86400)} days)")
    return 0


def main(argv: list[str]) -> int:
    if not argv:
        print(__doc__, file=sys.stderr)
        return 2
    cmd, rest = argv[0], argv[1:]
    prio = default_prio()
    if "--prio" in rest:
        k = rest.index("--prio")
        prio = int(rest[k + 1])
        del rest[k:k + 2]
    within = 0
    if "--within" in rest:      # minutes
        k = rest.index("--within")
        within = int(float(rest[k + 1]) * 60)
        del rest[k:k + 2]
    if cmd == "take":
        return take(rest[0], prio, within)
    if cmd == "give":
        outcome = ""
        if "--outcome" in rest:
            k = rest.index("--outcome")
            outcome = rest[k + 1]
            del rest[k:k + 2]
        return give(rest[0], outcome=outcome)
    if cmd == "run":
        sep = rest.index("--") if "--" in rest else len(rest)
        opts, command = rest[:sep], rest[sep + 1:]
        device = ""
        if "--device" in opts:
            k = opts.index("--device")
            device = opts[k + 1]
            del opts[k:k + 2]
        if device and opts[0] != "sim":
            print("slot: --device is for the sim pool", file=sys.stderr)
            return 2
        return run(opts[0], prio, command or opts[1:], device)
    if cmd == "_reset":
        return reset(int(rest[0]), int(rest[1]), "" if rest[2] == "-" else rest[2])
    if cmd == "_hold":
        return hold(rest[0], int(rest[1]), int(rest[2]), int(rest[3]))
    if cmd == "status":
        return status()
    if cmd == "idle-sims":
        return idle_sims()
    if cmd == "leftovers":
        return stop_leftovers()
    if cmd == "tidy":
        return tidy()
    if cmd == "nice-strays":
        return nice_strays(listing="--list" in rest)
    print(__doc__, file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
