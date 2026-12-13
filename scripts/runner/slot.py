#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""The Mac builder's shared resources, held step by step by the jobs that use them (8 cores, 16 GB, one Mac).

Two pools, each a few slots (an flock on POOL/slot.N: the kernel frees it the moment its holder ends, however it ends):
  cpu  what compiles (swift build, xcodebuild) and the Mac's tests: SUSLIK_HEAVY_SLOTS (default 2), the same slots
       the job hook's whole-job holder takes (job-hook.sh, heavy-slot.py), so the two never add up. A holder is told
       how many compiler processes to run: SUSLIK_BUILD_JOBS = cores / slots, so load stays at the core count.
  sim  a booted iPhone simulator: SUSLIK_SIM_SLOTS (default 1). Slot N owns the simulator suslik-ci-sim-N, kept booted
       between jobs (a cold boot is a minute of every core) and erased after each (shut down, erased, booted again
       while the slot is still held, so the next job gets it clean and booted). The watchdog shuts it down once
       unused for SUSLIK_SIM_IDLE_MIN (30) minutes. SUSLIK_SIM_UDID names it to the holder.
Waiters queue by priority, then by arrival: main's runs (0) before pull requests (5) before their release builds (7,
--prio) before a build by hand (9). Only the head of the queue takes a free slot.

  slot.py take POOL [--prio N]   in a job's step: waits for a slot, then leaves a holder running until `give` or the
                                 job's end (its Runner.Worker gone); prints KEY=VALUE lines for $GITHUB_ENV
  slot.py give POOL              in a later step (if: always()): lets it go
  slot.py run POOL [--prio N] -- CMD...   holds a slot while CMD runs (by hand on the Mac builder:
                                 python3 /opt/suslik-runners/hooks/slot.py run cpu -- xcodebuild ...)
  slot.py status                 who holds and who waits
  slot.py idle-sims              (watchdog) shuts down pool simulators unused for SUSLIK_SIM_IDLE_MIN minutes
  slot.py nice-strays            (watchdog) lowers to nice 15 the compilers no CI job and no slot runs (builds by hand
                                 over ssh), so they never take the cores from CI

Off the Mac builder (no runners' folder: SUSLIK_RUNNERS unset and not installed in it) take/give do nothing and run
just runs CMD. Stdlib only.
"""
from __future__ import annotations

import fcntl
import json
import os
import re
import signal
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


def acquire(b: str, pool: str, prio: int, who: str, owner: int = 0) -> tuple[int, int]:
    """Waits at its place in the queue, then takes a free slot: (slot number, open fd holding its lock)."""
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


# The pool's simulators.
def simctl(*args: str, check: bool = False) -> str:
    return subprocess.run(["xcrun", "simctl", *args], capture_output=True, text=True, check=check).stdout


def sim_udid(i: int, create: bool = True) -> str:
    name = f"suslik-ci-sim-{i}"
    devs = json.loads(simctl("list", "devices", "-j") or "{}").get("devices", {})
    for ds in devs.values():
        for dv in ds:
            if dv.get("name") == name and dv.get("isAvailable"):
                return dv["udid"]
    if not create:
        return ""
    runtimes = [r for r in json.loads(simctl("list", "runtimes", "-j") or "{}").get("runtimes", [])
                if r.get("platform") == "iOS" and r.get("isAvailable")]
    if not runtimes:
        raise SystemExit("slot: no iOS simulator runtime")
    return simctl("create", name, SIM_TYPE, runtimes[-1]["identifier"], check=True).strip()


def sim_state(udid: str) -> str:
    devs = json.loads(simctl("list", "devices", "-j") or "{}").get("devices", {})
    return next((dv.get("state", "") for ds in devs.values() for dv in ds if dv.get("udid") == udid), "")


def reset_script(udid: str) -> str:
    return (f"xcrun simctl shutdown {udid} >/dev/null 2>&1; xcrun simctl erase {udid} && "
            f"xcrun simctl boot {udid} && xcrun simctl bootstatus {udid} -b >/dev/null")


def sim_ready(d: str, i: int) -> str:
    """The slot's simulator, clean and booted (a job that ended before its reset finished leaves it marked dirty)."""
    udid = sim_udid(i)
    dirty = os.path.join(d, f"sim.{i}.dirty")
    if os.path.exists(dirty):
        say("its simulator was not erased after its last job: erasing it now")
        subprocess.run(["/bin/sh", "-c", reset_script(udid)], check=False)
    elif sim_state(udid) != "Booted":
        say("booting its simulator")
        subprocess.run(["xcrun", "simctl", "boot", udid], capture_output=True)
        subprocess.run(["xcrun", "simctl", "bootstatus", udid, "-b"], capture_output=True)
    open(dirty, "w").close()
    return udid


def after_sim(d: str, i: int, fd: int) -> None:
    """Erases the slot's simulator and boots it again, holding the slot (fd) until done, in a process of its own: the
    job goes on, and neither the job hook nor the runner's end-of-job cleanup stops it (no runner path in its command
    line, its directory /, no RUNNER_TRACKING_ID)."""
    udid = sim_udid(i)
    script = (f"{reset_script(udid)} && rm -f {os.path.join(d, f'sim.{i}.dirty')}; "
              f"touch {os.path.join(d, f'slot.{i}.holder')}")
    env = {k: v for k, v in os.environ.items() if k != "RUNNER_TRACKING_ID"}
    log = open(os.path.join(d, f"sim.{i}.reset.log"), "w")
    subprocess.Popen(["/bin/sh", "-c", script], cwd="/", env=env, pass_fds=(fd,), stdin=subprocess.DEVNULL,
                     stdout=log, stderr=log, start_new_session=True)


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


def take(pool: str, prio: int) -> int:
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
    i, fd = acquire(b, pool, prio, f"{os.environ.get('RUNNER_NAME', 'local')} {os.environ.get('GITHUB_JOB', '')} "
                                   f"{os.environ.get('GITHUB_RUN_ID', '')}", job)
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
        after_sim(pool_dir(base(), pool), i, fd)
    return 0


def give(pool: str, quiet: bool = False) -> int:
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
    if alive(holder):
        os.kill(holder, signal.SIGTERM)
        end = time.monotonic() + 30
        while alive(holder) and time.monotonic() < end:
            time.sleep(0.2)
    os.unlink(sf)
    if not quiet:
        say(f"{pool} slot {i} given back" + (" (its simulator is being erased for the next job)" if pool == "sim" else ""))
    return 0


def run(pool: str, prio: int, cmd: list[str]) -> int:
    b = base()
    if not b or not cmd:
        return subprocess.call(cmd) if cmd else 2
    i, fd = acquire(b, pool, prio, f"{os.environ.get('USER', '')} by hand: {' '.join(cmd)[:80]}")
    d = pool_dir(b, pool)
    env = dict(os.environ, SUSLIK_SLOT=f"{pool}.{i}")
    for line in env_lines(pool, i, sim_ready(d, i) if pool == "sim" else ""):
        k, v = line.split("=", 1)
        env[k] = v
    p = subprocess.Popen(cmd, env=env)
    for s in (signal.SIGTERM, signal.SIGINT):
        signal.signal(s, lambda sig, _: p.send_signal(sig))
    rc = p.wait()
    used(pool, i)
    if pool == "sim":
        after_sim(d, i, fd)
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


def idle_sims() -> int:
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
            last = os.path.getmtime(path + ".holder") if os.path.exists(path + ".holder") else 0
            if time.time() - last > idle:
                udid = sim_udid(i, create=False)      # only one a job made: the watchdog creates none
                if udid and sim_state(udid) == "Booted":
                    simctl("shutdown", udid)
                    print(f"shut down suslik-ci-sim-{i} (unused for {int((time.time() - last) / 60)} min)")
        finally:
            os.close(fd)
    return 0


def nice_strays() -> int:
    """Compilers of this account that no CI job (Runner.Worker) and no slot (this script) has above it: nice 15."""
    out = subprocess.run(["ps", "-U", str(os.getuid()), "-o", "pid=,ppid=,nice=,ucomm=,command="],
                         capture_output=True, text=True).stdout
    procs = {}
    for line in out.splitlines():
        parts = line.split(None, 4)
        if len(parts) < 5:
            continue
        pid, ppid, nice, comm, command = int(parts[0]), int(parts[1]), parts[2], parts[3], parts[4]
        procs[pid] = (ppid, int(nice) if nice.lstrip("-").isdigit() else 0, os.path.basename(comm), command)
    # SUSLIK_STRAY_ROOT: where the look upwards stops (the tests, themselves run by a CI job).
    root = int(os.environ.get("SUSLIK_STRAY_ROOT", "0") or 0)
    slotted = lambda c: "Runner.Worker" in c or re.search(r"slot\.py\s+run\s", c) is not None
    for pid, (ppid, nice, comm, command) in procs.items():
        if (comm not in COMPILERS and os.path.basename(command.split()[0]) not in COMPILERS) or nice >= 15:
            continue
        p, ok = ppid, False
        while p in procs and p > 1 and p != root:
            if slotted(procs[p][3]):
                ok = True
                break
            p = procs[p][0]
        if not ok:
            try:
                os.setpriority(os.PRIO_PROCESS, pid, 15)    # absolute (macOS's renice -n adds)
            except OSError:
                continue
            print(f"nice 15: {comm} {pid} (no CI job and no slot above it)")
    # Simulators booted by hand (any device but the slots' suslik-ci-sim-N and the runners' suslik-<what>-<runner>):
    # their launchd_sim and everything under it (a booting simulator is a hundred busy processes).
    names = {}
    try:
        for ds in json.loads(simctl("list", "devices", "-j") or "{}").get("devices", {}).values():
            for dv in ds:
                names[dv.get("udid", "")] = dv.get("name", "")
    except (OSError, ValueError):
        names = {}
    ci = re.compile(r"^suslik-(ci-sim-\d+|.+-suslik-(pr|main|light)-\d+)$")
    kids = {}
    for pid, (ppid, *_rest) in procs.items():
        kids.setdefault(ppid, []).append(pid)
    for pid, (_, nice, comm, command) in procs.items():
        sim = "launchd_sim" in (comm, os.path.basename(command.split()[0]))
        m = re.search(r"/Devices/([0-9A-F-]{36})/", command) if sim else None
        if not m or ci.match(names.get(m.group(1), "")) or not names.get(m.group(1)):
            continue
        todo, lowered = [pid], 0
        while todo:
            q = todo.pop()
            todo += kids.get(q, [])
            if procs[q][1] < 15:
                try:
                    os.setpriority(os.PRIO_PROCESS, q, 15)
                    lowered += 1
                except OSError:
                    pass
        if lowered:
            print(f"nice 15: simulator {names[m.group(1)]} ({lowered} processes; booted by hand, not CI)")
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
    if cmd == "take":
        return take(rest[0], prio)
    if cmd == "give":
        return give(rest[0])
    if cmd == "run":
        pool = rest[0]
        sep = rest.index("--") if "--" in rest else 0
        return run(pool, prio, rest[sep + 1:] if sep else rest[1:])
    if cmd == "_hold":
        return hold(rest[0], int(rest[1]), int(rest[2]), int(rest[3]))
    if cmd == "status":
        return status()
    if cmd == "idle-sims":
        return idle_sims()
    if cmd == "nice-strays":
        return nice_strays()
    print(__doc__, file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
