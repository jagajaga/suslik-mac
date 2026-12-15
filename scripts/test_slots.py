#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""scripts/runner/slot.py: the Mac builder's compile and simulator slots, held step by step.

2026-12-13: with a slot held for a whole job, a pull request's iPhone job held one through five minutes of simulator
taps and its release build through notarization, pull requests queued 30-40 minutes, and load reached 140. What
must hold: no more holders than slots; main before pull requests before their release builds; a job that already
holds a whole-job slot (the job hook's) never waits for a second (two such jobs would wait for each other forever);
a simulator is reset after each job before the next gets it (a light reset after a job that passed, a full one,
booted holding a compile slot, otherwise); the job hook gives the step-slotted jobs none.

Every test has its own runners' folder (SUSLIK_RUNNERS) and a fake xcrun; nothing is timed but by its outcome (a
waiter is checked once its ticket is in the queue, not after a sleep). Runs on Linux too (flock, ps).
  python3 scripts/test_slots.py
"""
import importlib.util
import json
import os
import plistlib
import pathlib
import stat
import subprocess
import sys
import tempfile
import time
import unittest

HERE = pathlib.Path(__file__).resolve().parent
SLOT = HERE / "runner" / "slot.py"
HOOK = HERE / "runner" / "job-hook.sh"

# A fake xcrun simctl with devices that persist between calls (sims.json beside it), each with a data folder under
# devices/ (what slot.py reads for apps and photos), and a fake xcodebuild. Every call is logged; a boot is logged
# with whether the compile slot (heavy/slot.1) was held at that moment.
FAKE_XCRUN = r'''#!PYTHON
import fcntl, json, os, pathlib, plistlib, shutil, sys
t = pathlib.Path(__file__).resolve().parent.parent
lock = open(t / "sims.lock", "a")
fcntl.flock(lock, fcntl.LOCK_EX)
state = t / "sims.json"
s = json.loads(state.read_text()) if state.exists() else {"n": 0, "devices": {}}
a = sys.argv[1:]
line = " ".join(a)
def data(u):
    return t / "devices" / u / "data"
def new(name, src=None):
    s["n"] += 1
    u = f"U{s['n']}"
    s["devices"][u] = {"name": name, "state": "Shutdown", "ui": {"appearance": "light", "content_size": "large",
                                                                 "increase_contrast": "disabled"}}
    if src:
        shutil.copytree(data(src), data(u))
        s["devices"][u]["ui"] = dict(s["devices"][src]["ui"])
    else:
        (data(u) / "Media" / "DCIM" / "100APPLE").mkdir(parents=True)
        for k in range(2):
            (data(u) / "Media" / "DCIM" / "100APPLE" / f"IMG_{k}.JPG").write_text("x")
    print(u)
    return u
if a[:1] == ["simctl"]:
    c, r = a[1], a[2:]
    if c == "boot":
        fd = os.open(t / "runners" / "heavy" / "slot.1", os.O_RDWR | os.O_CREAT)
        try:
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
            line += " (compile slot free)"
        except BlockingIOError:
            line += " (compile slot held)"
        os.close(fd)
    with open(t / "xcrun.log", "a") as f:
        f.write(line + "\n")
    if c == "list" and r[0] == "runtimes":
        build = (t / "runtime-build").read_text().strip() if (t / "runtime-build").exists() else "B1"
        print(json.dumps({"runtimes": [{"platform": "iOS", "isAvailable": True, "identifier": "rt", "buildversion": build}]}))
    elif c == "list":
        print(json.dumps({"devices": {"rt": [{"name": d["name"], "udid": u, "isAvailable": True, "state": d["state"]}
                                             for u, d in s["devices"].items()]}}))
    elif c == "create":
        new(r[0])
    elif c == "clone":
        new(r[1], r[0])
    elif c == "delete":
        s["devices"].pop(r[0], None)
        shutil.rmtree(t / "devices" / r[0], ignore_errors=True)
    elif c == "boot" and r[0] in s["devices"]:
        s["devices"][r[0]]["state"] = "Booted"
    elif c == "shutdown" and r[0] in s["devices"]:
        s["devices"][r[0]]["state"] = "Shutdown"
    elif c == "uninstall":
        apps = data(r[0]) / "Containers" / "Bundle" / "Application"
        for p in apps.glob("*/*.app/Info.plist") if apps.is_dir() else []:
            if plistlib.loads(p.read_bytes()).get("CFBundleIdentifier") == r[1]:
                shutil.rmtree(p.parent.parent)
    elif c == "ui" and r[0] in s["devices"]:
        if len(r) == 3:
            s["devices"][r[0]]["ui"][r[1]] = r[2]
        else:
            print(s["devices"][r[0]]["ui"].get(r[1], "unknown"))
    elif c == "spawn" and r[1:4] == ["defaults", "read", "-g"]:
        f = data(r[0]) / f"{r[4]}.txt"
        print(f.read_text() if f.exists() else {"AppleLocale": "en_US", "AppleLanguages": '(\n    "en-US"\n)'}[r[4]])
    (t / "sims.json.new").write_text(json.dumps(s))
    os.replace(t / "sims.json.new", state)      # whole, for a test reading it meanwhile
elif a[:1] == ["xcodebuild"] or pathlib.Path(sys.argv[0]).name == "xcodebuild":
    v = (t / "xcode").read_text().strip() if (t / "xcode").exists() else "27.2"
    print(f"Xcode {v}\nBuild version X{v}")
'''


def slot_module():
    spec = importlib.util.spec_from_file_location("slot", SLOT)
    m = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(m)
    return m


class Slots(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        t = pathlib.Path(self.tmp.name)
        self.base = t / "runners"
        self.base.mkdir()
        self.bin = t / "bin"
        self.bin.mkdir()
        self.calls = t / "xcrun.log"
        self.tool("xcrun", FAKE_XCRUN.replace("PYTHON", sys.executable))
        self.tool("xcodebuild", FAKE_XCRUN.replace("PYTHON", sys.executable))
        for tool in ("lsof", "pgrep"):                     # nothing for the job hook's cleanup to find or stop
            self.tool(tool, "#!/bin/sh\nexit 1\n")
        self.procs = []

    def tearDown(self):
        for p in self.procs:
            if p.poll() is None:
                p.kill()
                p.wait()
        if (self.base / "heavy-sim" / "slot.1").exists():
            self.free_sim()      # a reset a job's end started (it runs on, detached, holding the slot)
        self.tmp.cleanup()

    def tool(self, name, text):
        f = self.bin / name
        f.write_text(text)
        f.chmod(f.stat().st_mode | stat.S_IEXEC)

    def env(self, runner="suslik-pr-1", **extra):
        e = {k: v for k, v in os.environ.items() if not k.startswith(("GITHUB_", "SUSLIK_", "RUNNER_"))}
        e.update(SUSLIK_RUNNERS=str(self.base), RUNNER_NAME=runner, PATH=f"{self.bin}:{os.environ['PATH']}",
                 SUSLIK_HEAVY_SLOTS="1", SUSLIK_SIM_SLOTS="1", SUSLIK_SIM_SETTLE_SEC="0", SUSLIK_SIM_NIGHT="0-0",
                 SUSLIK_SIM_DEVICES=str(pathlib.Path(self.tmp.name) / "devices"))
        e.update(extra)
        return e

    def job(self):
        """A stand-in for a job's Runner.Worker: its slots go when it does."""
        p = subprocess.Popen(["sleep", "300"])
        self.procs.append(p)
        return p

    def start(self, *args, runner="suslik-pr-1", job=None, **extra):
        env = self.env(runner, **extra)
        if job:
            env["SUSLIK_JOB_PID"] = str(job.pid)
        p = subprocess.Popen([sys.executable, str(SLOT), *args], env=env, stdout=subprocess.PIPE,
                             stderr=subprocess.PIPE, text=True)
        self.procs.append(p)
        return p

    def done(self, p, within=60):
        try:
            out, err = p.communicate(timeout=within)
        except subprocess.TimeoutExpired:
            self.fail(f"still waiting: {p.args}")
        self.assertEqual(p.returncode, 0, err)
        return out, err

    def queued(self, pool="heavy", n=1):
        """Waits until n waiters are in the pool's queue."""
        q = self.base / pool / "queue"
        end = time.monotonic() + 60
        while time.monotonic() < end:
            if q.is_dir() and len(list(q.iterdir())) >= n:
                return
            time.sleep(0.05)
        self.fail(f"{n} waiters never queued")

    def test_a_held_slot_makes_the_next_wait_until_it_is_given_back(self):
        a = self.job()
        out, err = self.done(self.start("take", "cpu", job=a))
        self.assertIn("cpu slot 1 of 1", err)
        self.assertRegex(out, r"^SUSLIK_BUILD_JOBS=\d+$")
        b = self.start("take", "cpu", runner="suslik-pr-2", job=self.job())
        self.queued()
        self.assertIsNone(b.poll(), "a second holder while the only slot was held")
        self.done(self.start("give", "cpu", job=a))
        self.assertIn("cpu slot 1 of 1", self.done(b)[1])

    def test_a_wait_with_a_limit_fails_as_no_slot_and_leaves_the_queue(self):
        a = self.job()
        self.done(self.start("take", "cpu", job=a))
        b = self.start("take", "cpu", "--within", "0.05", runner="suslik-pr-2", job=self.job())
        try:
            _, err = b.communicate(timeout=60)
        except subprocess.TimeoutExpired:
            self.fail("--within did not end the wait")
        self.assertEqual(b.returncode, 1, err)
        self.assertIn("no cpu slot within", err)
        self.assertEqual(list((self.base / "heavy" / "queue").iterdir()), [], "its ticket stayed in the queue")

    def test_a_job_that_ends_frees_its_slot(self):
        a = self.job()
        self.done(self.start("take", "cpu", job=a))
        b = self.start("take", "cpu", runner="suslik-pr-2", job=self.job())
        self.queued()
        a.kill()                                       # cancelled hard: no give step ran
        a.wait()
        self.done(b)

    def test_main_goes_first_then_pull_requests_then_their_release_builds(self):
        self.done(self.start("take", "cpu", job=(holder := self.job())))
        release = self.start("take", "cpu", "--prio", "7", runner="suslik-main-1", job=self.job())
        self.queued(n=1)
        pr = self.start("take", "cpu", runner="suslik-pr-2", job=self.job(), GITHUB_ACTIONS="true")
        self.queued(n=2)
        main = self.start("take", "cpu", runner="suslik-main-2", job=(m := self.job()), GITHUB_ACTIONS="true",
                          GITHUB_EVENT_NAME="push", GITHUB_REF="refs/heads/main")
        self.queued(n=3)
        self.done(self.start("give", "cpu", job=holder))
        self.done(main)
        self.assertIsNone(pr.poll(), "a pull request went before main")
        self.assertIsNone(release.poll())
        self.done(self.start("give", "cpu", runner="suslik-main-2", job=m))
        self.done(pr)
        self.assertIsNone(release.poll(), "a release build went before a pull request's tests")

    def test_a_job_with_a_whole_job_slot_takes_no_second(self):
        # The job hook holds the only slot for this runner's job (an older ci.yml, or a hook that could not tell).
        holder = self.job()
        (self.base / "suslik-pr-1").mkdir()
        (self.base / "suslik-pr-1" / "heavy-slot").write_text(f"{os.getpid()} {holder.pid}\n")
        (self.base / "suslik-pr-1" / "heavy-slot.ready").write_text("1\n")
        lock = subprocess.Popen([sys.executable, "-c", "import fcntl,os,sys,time; os.makedirs(sys.argv[1], exist_ok=True);"
                                 "f=open(sys.argv[1]+'/slot.1','a'); fcntl.flock(f, fcntl.LOCK_EX); print('held', flush=True);"
                                 "time.sleep(300)", str(self.base / "heavy")], stdout=subprocess.PIPE, text=True)
        self.procs.append(lock)
        self.assertEqual(lock.stdout.readline().strip(), "held")
        out, err = self.done(self.start("take", "cpu", job=self.job()))
        self.assertIn("for its whole run", err)
        self.assertIn("SUSLIK_BUILD_JOBS=", out)

    def test_two_compile_slots_get_half_the_cores_each(self):
        out, _ = self.done(self.start("take", "cpu", job=self.job(), SUSLIK_HEAVY_SLOTS="2"))
        cores = os.cpu_count() or 8
        if sys.platform == "darwin":
            cores = int(subprocess.run(["sysctl", "-n", "hw.ncpu"], capture_output=True, text=True).stdout)
        self.assertEqual(out.strip(), f"SUSLIK_BUILD_JOBS={max(1, cores // 2)}")

    # The simulator slot's resets (2026-12-14: an erase and boot after each job cost 940 CPU-seconds over 7 minutes of
    # every core, beside the builds; a light reset costs 22, a clone of the golden simulator 543, now booted holding a
    # compile slot).
    def device(self, name="suslik-ci-sim-1"):
        sims = json.loads((pathlib.Path(self.tmp.name) / "sims.json").read_text())["devices"]
        return next((u for u, d in sims.items() if d["name"] == name), "")

    def data(self, udid):
        return pathlib.Path(self.tmp.name) / "devices" / udid / "data"

    def install(self, udid, bundle):
        app = self.data(udid) / "Containers" / "Bundle" / "Application" / bundle / "Suslik.app"
        app.mkdir(parents=True)
        (app / "Info.plist").write_bytes(plistlib.dumps({"CFBundleIdentifier": bundle}))

    def resets(self, n, within=240):
        """The first n lines of sim.1.resets, once there are n (a reset runs on after `give`, holding the slot). A reset
        is some 30 calls of the fake simctl, each a Python start: on a loaded CI box that took over a minute."""
        log = self.base / "heavy-sim" / "sim.1.resets"
        end = time.monotonic() + within
        while time.monotonic() < end:
            lines = log.read_text().splitlines() if log.exists() else []
            if len(lines) >= n:
                return lines[:n]
            time.sleep(0.05)
        self.fail(f"{n} resets never logged: {log.read_text() if log.exists() else '(none)'}")

    def free_sim(self, within=240):
        """Waits until the simulator slot is free (its reset has ended, not only logged)."""
        import fcntl
        end = time.monotonic() + within
        while time.monotonic() < end:
            with open(self.base / "heavy-sim" / "slot.1", "a") as f:
                try:
                    fcntl.flock(f, fcntl.LOCK_EX | fcntl.LOCK_NB)
                    return
                except BlockingIOError:
                    pass
            time.sleep(0.05)
        self.fail("the simulator slot was never given back")

    def logged(self):
        log = self.base / "heavy-sim" / "sim.1.resets"
        return len(log.read_text().splitlines()) if log.exists() else 0

    def job_with_sim(self, outcome="success", runner="suslik-pr-1"):
        """A job that takes the simulator slot and gives it back with its outcome: (its udid, the calls since)."""
        a = self.job()
        out, _ = self.done(self.start("take", "sim", runner=runner, job=a))
        udid = out.strip().split("=", 1)[1]
        self.calls.write_text("")
        give = ("give", "sim") + (("--outcome", outcome) if outcome else ())
        if outcome is None:      # the job ends without giving the slot back
            a.kill()
            a.wait()
        else:
            self.done(self.start(*give, runner=runner, job=a))
        return udid

    def test_a_job_that_passed_gets_the_light_reset_back_to_the_golden_simulator(self):
        udid = self.job_with_sim()
        self.assertEqual(len(self.resets(2)), 2)      # the first take: a full one (none yet); then this job's
        first, light = self.resets(2)
        self.assertRegex(first, r" full .*there is none yet")
        self.assertRegex(light, r" light .* booted$")
        # The next job: the same simulator, with what this one installed gone and the rest reset in place.
        self.install(udid, "me.jagajaga.suslik.ios")
        self.install(udid, "me.jagajaga.suslik.ios.uitests.xctrunner")
        self.calls.write_text("")
        self.assertEqual(self.job_with_sim(), udid)
        self.assertRegex(self.resets(3)[2], r" light ")
        changes = [c for c in self.calls.read_text().splitlines()
                   if c.split()[1] not in ("list",) and not (c.split()[1] == "ui" and len(c.split()) == 4)
                   and "defaults read" not in c]
        self.assertEqual(changes, [
            f"simctl uninstall {udid} me.jagajaga.suslik.ios",
            f"simctl uninstall {udid} me.jagajaga.suslik.ios.uitests.xctrunner",
            f"simctl privacy {udid} reset all",
            f"simctl keychain {udid} reset",
            f"simctl pbcopy {udid}",
            f"simctl status_bar {udid} clear",
            f"simctl ui {udid} appearance light",
            f"simctl ui {udid} content_size large",
            f"simctl ui {udid} increase_contrast disabled",
        ], "the light reset's list changed")
        self.assertEqual(list((self.data(udid) / "Containers" / "Bundle" / "Application").iterdir()), [])
        # It runs as a copy of slot.py outside every runner's folder: the watchdog's leftovers never stop it.
        copy = self.base / "heavy-sim" / "slot-reset.py"
        self.free_sim()
        self.assertIn(f", by {copy}\n", (self.base / "heavy-sim" / "sim.1.reset.log").read_text())
        inside = f"{self.base}/suslik-pr-1/_work/suslik-mac/suslik-mac/scripts/runner/slot.py"
        for script, stopped in ((copy, []), (inside, [("suslik-pr-1", 4242)])):
            procs = {4242: (1, os.getuid(), 999, "Python", f"python3 {script} _reset 1 5 success")}
            self.assertEqual(slot_module().leftovers(procs, {4242: "/"}, os.getuid(), set(), str(self.base), set(),
                                                     {"suslik-pr-1": 0.0}, 10_000.0, 120, set()), stopped, script)

    def test_what_the_light_reset_cannot_put_back_gets_a_full_reset(self):
        udid = self.job_with_sim()
        self.resets(2)
        for what, change in (("photos", lambda u: (self.data(u) / "Media" / "DCIM" / "100APPLE" / "IMG_9.JPG").write_text("x")),
                             ("locale", lambda u: (self.data(u) / "AppleLocale.txt").write_text("de_DE")),
                             ("appearance", None)):
            a = self.job()
            udid = self.done(self.start("take", "sim", job=a))[0].strip().split("=", 1)[1]
            if change:
                change(udid)
            else:      # one the light reset sets back: no full reset for it
                subprocess.run(["xcrun", "simctl", "ui", udid, "appearance", "dark"], env=self.env(), check=True)
            n = self.logged()
            self.calls.write_text("")
            self.done(self.start("give", "sim", "--outcome", "success", job=a))
            last = self.resets(n + 1)[-1]
            if change:
                self.assertRegex(last, rf" full .*the light reset left {what}", what)
                self.assertIn(f"simctl delete {udid}", self.calls.read_text(), what)
                self.assertNotEqual(self.device(), udid, what)
            else:
                self.assertRegex(last, r" light ", what)
                self.assertEqual(self.device(), udid, what)

    def test_a_full_reset_after_a_failed_or_silent_job_every_20_jobs_and_nightly(self):
        self.job_with_sim()
        self.resets(2)
        for k, outcome in enumerate(("failure", "cancelled", None), start=3):
            before = self.device()
            self.job_with_sim(outcome)
            line = self.resets(k)[-1]
            self.assertRegex(line, r" full .*the job did not pass", outcome)
            self.assertIn(f"simctl clone", self.calls.read_text(), outcome)
            self.assertNotEqual(self.device(), before, f"{outcome}: the same simulator after a full reset")
        # The rule itself: every 20th job, nightly, none for 30 hours, or every job with sim-reset "full".
        m, now = slot_module(), 1_000_000.0
        fresh = {"light": 0, "last_full": now}
        self.assertEqual(m.full_reason(fresh, "success", "light", now), "")
        self.assertEqual(m.full_reason({"light": 18, "last_full": now}, "success", "light", now), "")
        self.assertIn("every 20 jobs", m.full_reason({"light": 19, "last_full": now}, "success", "light", now))
        self.assertIn("nightly", m.full_reason(fresh, "nightly", "light", now))
        self.assertIn("30 hours", m.full_reason({"light": 0, "last_full": now - 31 * 3600}, "success", "light", now))
        self.assertIn("every job", m.full_reason(fresh, "success", "full", now))
        self.assertIn("did not pass", m.full_reason(fresh, "", "light", now))
        # The watchdog's nightly one: a free slot only, in the night's hours, and not twice a night.
        self.free_sim()
        state = self.base / "heavy-sim" / "sim.1.state"
        state.write_text(json.dumps({"light": 0, "last_full": 0}))
        n = len(self.resets(5))
        self.done(self.start("idle-sims", SUSLIK_SIM_NIGHT="0-0"))
        self.done(self.start("idle-sims", SUSLIK_SIM_NIGHT="0-24"))
        self.assertRegex(self.resets(n + 1)[-1], r" full .*nightly")
        self.free_sim()
        self.done(self.start("idle-sims", SUSLIK_SIM_NIGHT="0-24"))
        self.free_sim()
        self.assertEqual(self.logged(), n + 1, "a second nightly reset in the same night")

    def test_a_simulator_boots_only_while_its_reset_holds_a_compile_slot(self):
        self.job_with_sim()
        self.resets(2)
        builder = self.job()
        self.done(self.start("take", "cpu", job=builder))      # a build holds the only compile slot
        a = self.job()
        self.done(self.start("take", "sim", job=a))
        self.calls.write_text("")
        self.done(self.start("give", "sim", "--outcome", "failure", job=a))
        self.queued("heavy")      # the reset waits for the compile slot ...
        time.sleep(1)
        self.assertNotIn("boot", self.calls.read_text(), "it booted a simulator beside the build")
        self.done(self.start("give", "cpu", job=builder))      # ... and boots once the build gives it back
        self.assertRegex(self.resets(3)[-1], r" full ")
        boots = [c for c in self.calls.read_text().splitlines() if c.startswith("simctl boot ")]
        self.assertTrue(boots)
        for c in boots:
            self.assertTrue(c.endswith("(compile slot held)"), c)
        # The slot's simulator shut down while idle boots on the next take inside a compile slot too.
        subprocess.run(["xcrun", "simctl", "shutdown", self.device()], env=self.env(), check=True)
        self.calls.write_text("")
        c = self.job()
        self.done(self.start("take", "sim", job=c))
        boots = [c for c in self.calls.read_text().splitlines() if c.startswith("simctl boot ")]
        self.assertEqual(len(boots), 1)
        self.assertTrue(boots[0].endswith("(compile slot held)"), boots[0])
        # Never stuck for good: after SUSLIK_SIM_CPU_WAIT_MIN without a compile slot it boots without one.
        self.done(self.start("give", "sim", "--outcome", "success", job=c))
        self.free_sim()
        builder = self.job()
        self.done(self.start("take", "cpu", job=builder))
        a = self.job()
        self.done(self.start("take", "sim", job=a, SUSLIK_SIM_CPU_WAIT_MIN="0.02"))
        n = self.logged()
        self.done(self.start("give", "sim", "--outcome", "failure", job=a))
        self.assertRegex(self.resets(n + 1)[-1], r" full .* booted ")
        self.free_sim()
        self.assertIn("no cpu slot within", (self.base / "heavy-sim" / "sim.1.reset.log").read_text())

    def test_the_golden_simulator_is_made_again_when_xcode_or_the_runtime_changes_never_cloned_stale(self):
        self.job_with_sim()
        self.resets(2)
        golden = self.device("suslik-ci-golden")
        self.assertTrue(golden)
        self.job_with_sim("failure")
        self.assertRegex(self.resets(3)[-1], r" full ")
        self.assertEqual(self.device("suslik-ci-golden"), golden, "the golden simulator was made again for nothing")
        for k, change in enumerate(("runtime-build", "xcode"), start=4):
            self.free_sim()
            (pathlib.Path(self.tmp.name) / change).write_text("NEW")
            self.job_with_sim("success")      # its light reset sees the golden is out of date: a full one
            self.assertRegex(self.resets(k)[-1], r" full .*golden simulator cannot be used", change)
            calls = self.calls.read_text().splitlines()
            made = next(n for n, c in enumerate(calls) if c.startswith("simctl create suslik-ci-golden"))
            clone = next(n for n, c in enumerate(calls) if c.startswith("simctl clone"))
            self.assertLess(made, clone, f"{change}: cloned before the golden simulator was made again")
            self.assertIn(f"simctl delete {golden}", calls, change)
            self.assertEqual(calls[clone].split()[2], self.device("suslik-ci-golden"), change)
            golden = self.device("suslik-ci-golden")
        m = slot_module()
        ok = {"key": "K", "udid": "G"}
        self.assertEqual(m.golden_stale(ok, "K", "G"), "")
        self.assertIn("made with", m.golden_stale(ok, "K2", "G"))
        self.assertTrue(m.golden_stale(ok, "K", "G2"))
        self.assertTrue(m.golden_stale({}, "K", "G"))
        self.assertTrue(m.golden_stale(ok, "K", ""))

    def test_the_watchdog_shuts_an_idle_simulator_down_and_creates_none(self):
        (self.base / "heavy-sim").mkdir()
        (self.base / "heavy-sim" / "slot.1").write_text("")
        self.done(self.start("idle-sims"))
        self.assertNotIn("simctl create", self.calls.read_text() if self.calls.exists() else "")
        self.assertNotIn("simctl clone", self.calls.read_text() if self.calls.exists() else "")
        self.job_with_sim()
        self.resets(2)
        self.free_sim()
        self.calls.write_text("")
        self.done(self.start("idle-sims", SUSLIK_SIM_IDLE_MIN="0"))
        self.assertIn(f"simctl shutdown {self.device()}", self.calls.read_text())

    def test_tidy_deletes_old_runner_logs_and_a_gone_runners_build_directories_only(self):
        old, new = time.time() - 15 * 86400, time.time() - 3600
        def made(path, when, folder=False):
            path = self.base / path
            if folder:
                path.mkdir(parents=True, exist_ok=True)
            else:
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_text("x")
            os.utime(path, (when, when))
            return path
        made("suslik-pr-1/_work", new, folder=True)
        keep = [made("suslik-pr-1/_diag/Worker_new.log", new), made("suslik-pr-1/_diag/pages/old.log", old),
                made("suslik-pr-1/_diag/notes.txt", old),
                made("cache/suslik-pr-1/ee0c5633ac/obj", old), made("cache/releases/" + "a" * 40 + "-ee0c5633ac/x", old),
                made("cache/passed/ee0c5633ac", old, folder=True), made("cache/gone-but-busy/ee0c5633ac/x", new),
                made("cache/gone-odd/ee0c5633ac/x", old), made("cache/gone-odd/notes.txt", old)]
        gone = [made("suslik-pr-1/_diag/Worker_old.log", old), made("suslik-pr-1/_diag/Runner_old.log", old),
                made("cache/gone/ee0c5633ac/obj", old), made("cache/gone/ee0c5633ac-ios/obj", old)]
        for d in ("cache/gone/ee0c5633ac", "cache/gone/ee0c5633ac-ios", "cache/gone", "cache/gone-odd",
                  "cache/gone-odd/ee0c5633ac", "cache/suslik-pr-1", "cache/suslik-pr-1/ee0c5633ac", "cache/passed"):
            os.utime(self.base / d, (old, old))
        out, _ = self.done(self.start("tidy", SUSLIK_DISK_WARN_GB="0"))
        for p in keep:
            self.assertTrue(p.exists(), f"deleted {p.relative_to(self.base)}")
        for p in gone:
            self.assertFalse(p.exists(), f"kept {p.relative_to(self.base)}")
        self.assertFalse((self.base / "cache" / "gone").exists())
        self.assertIn("deleted 2 runner logs", out)
        self.assertNotIn("WARNING", out)
        # Under SUSLIK_DISK_WARN_GB free, it says so (once an hour, like the rest).
        (self.base / "tidy.stamp").unlink()
        out, _ = self.done(self.start("tidy", SUSLIK_DISK_WARN_GB="100000"))
        self.assertRegex(out, r"WARNING: the runners' disk has [\d.]+ GB free, under 100000 GB")
        # at most hourly
        made("suslik-pr-1/_diag/Worker_old2.log", old)
        self.done(self.start("tidy"))
        self.assertTrue((self.base / "suslik-pr-1/_diag/Worker_old2.log").exists(), "it ran again within the hour")

    def test_run_holds_a_slot_while_its_command_runs(self):
        p = self.start("run", "cpu", "--", "sh", "-c", "echo ran with $SUSLIK_BUILD_JOBS jobs in $SUSLIK_SLOT")
        out, err = self.done(p)
        self.assertRegex(out, r"ran with \d+ jobs in cpu\.1")
        self.assertIn("cpu slot 1 of 1", err)

    def test_a_build_by_hand_outside_a_slot_is_lowered_and_one_in_a_slot_is_not(self):
        sleep = subprocess.run(["sh", "-c", "command -v sleep"], capture_output=True, text=True).stdout.strip()
        stray = self.bin / "swift-frontend"     # a compiler by its name (a link: macOS kills a copied system binary)
        stray.symlink_to(sleep)
        outside = subprocess.Popen([str(stray), "300"])
        self.procs.append(outside)
        inside = self.start("run", "cpu", "--", str(stray), "300")
        end = time.monotonic() + 30
        def kids():
            return subprocess.run(["pgrep", "-P", str(inside.pid)], capture_output=True, text=True,
                                  env={"PATH": "/usr/bin:/bin"}).stdout.split()
        while not kids() and time.monotonic() < end:
            time.sleep(0.05)
        slotted = int(kids()[0])
        self.addCleanup(lambda: subprocess.run(["kill", "-9", str(slotted)], capture_output=True))
        out, _ = self.done(self.start("nice-strays", SUSLIK_STRAY_ROOT=str(os.getpid())))
        nice = lambda pid: int(subprocess.run(["ps", "-o", "nice=", "-p", str(pid)], capture_output=True, text=True).stdout)
        self.assertEqual(nice(outside.pid), 15, out)
        self.assertLess(nice(slotted), 15, "a build in a slot was lowered")

    def test_a_simulator_booted_by_hand_is_lowered_and_a_ci_one_is_not(self):
        hand, ci = "11111111-1111-1111-1111-111111111111", "22222222-2222-2222-2222-222222222222"
        self.tool("xcrun", f"""#!/bin/sh
echo '{{"devices": {{"rt": [{{"name": "suslik-test-someagent", "udid": "{hand}"}}, {{"name": "suslik-ci-sim-1", "udid": "{ci}"}}]}}}}'
""")
        sims = {}
        for u in (hand, ci):
            # launchd_sim <path of the device's bootstrap plist>, as ps shows a booted simulator's
            p = subprocess.Popen(["bash", "-c", f'exec -a launchd_sim bash -c "sleep 300; :" /x/Devices/{u}/data/launchd.plist'],
                                 start_new_session=True)
            self.addCleanup(lambda p=p: subprocess.run(["kill", "-9", f"-{p.pid}"], capture_output=True))
            sims[u] = p
        end = time.monotonic() + 10
        while time.monotonic() < end and not all("Devices" in subprocess.run(["ps", "-o", "command=", "-p", str(p.pid)],
                capture_output=True, text=True).stdout for p in sims.values()):
            time.sleep(0.05)
        out, _ = self.done(self.start("nice-strays", SUSLIK_STRAY_ROOT=str(os.getpid())))
        nice = lambda pid: int(subprocess.run(["ps", "-o", "nice=", "-p", str(pid)], capture_output=True, text=True).stdout)
        self.assertEqual(nice(sims[hand].pid), 15, out)
        self.assertLess(nice(sims[ci].pid), 15, "CI's own simulator was lowered")

    def test_only_this_accounts_processes_are_ever_matched(self):
        # The Mac builder is shared: other CI accounts, the desktop session's user, root. Each here has a compiler and
        # a simulator booted by hand, as this account has; only this account's are ever matched.
        spec = importlib.util.spec_from_file_location("slot", SLOT)
        slot = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(slot)
        me, users = 4001, {4001: "builder", 4002: "other-ci", 4003: "desk", 4004: "ci-runner", 0: "root"}
        slot.user_name = lambda uid: users.get(uid, str(uid))
        procs, names, pid = {}, {}, 100
        for uid in users:
            u = f"{uid:08X}-0000-0000-0000-000000000000"
            names[u] = f"suslik-se-{uid}"
            procs[pid] = (1, 0, 31, uid, "swift-frontend", "/x/swift-frontend -c a.swift")
            procs[pid + 1] = (1, 0, 31, uid, "launchd_sim", f"launchd_sim /x/Devices/{u}/data/launchd.plist")
            procs[pid + 2] = (pid + 1, 0, 31, uid, "SpringBoard", "/x/SpringBoard")
            procs[pid + 3] = (pid + 1, 0, 31, 4002 if uid == me else uid, "x", "/x/x")    # another's, under mine
            pid += 10
        never = {"other-ci", "desk", "ci-runner"}
        found = slot.strays(procs, me, never, 0, names, set())
        hit = [p for _, pids in found for p in pids]
        self.assertEqual(sorted(hit), [100, 101, 102], found)
        self.assertTrue(all(procs[p][3] == me for p in hit), "another account's process was matched")
        # Whatever lists it gets, it never matches root's or a never-listed account's, nor any if it runs as one.
        self.assertEqual(slot.strays(procs, 4002, never, 0, names, set()), [])
        self.assertEqual(slot.strays(procs, 0, set(), 0, names, set()), [])
        # A simulator a `run sim --device` holds the slot for is its own to boot; a compiler in a slot is left too.
        held = [w for w, _ in slot.strays(procs, me, never, 0, names, {"suslik-se-4001"})]
        self.assertEqual(held, ["swift-frontend 100"])
        # A CI job's test shards run through sudo (root's) to the runner account's own session: still the job's.
        procs[100] = (98, 0, 31, me, "swift-package", "/x/swift-package test")
        procs[98] = (97, 0, 31, 0, "sudo", "sudo -n launchctl asuser 4001 sudo -n -u builder -- swift test")
        procs[97] = (96, 0, 31, me, "bash", "bash scripts/ci-test.sh")
        procs[96] = (1, 0, 31, me, "Runner.Worker", "/x/bin/Runner.Worker spawnclient 1 2")
        self.assertEqual([w for w, _ in slot.strays(procs, me, never, 0, names, {"suslik-se-4001"})], [])
        # The tests' root: nothing outside it is theirs to touch, this account's or not.
        self.assertEqual(slot.strays(procs, me, never, 4242, names, set()), [])
        procs[100] = (99, 0, 31, me, "swift-frontend", "/x/swift-frontend")
        procs[99] = (1, 0, 31, me, "Python", "python3 slot.py run cpu --prio 9 -- make")
        self.assertEqual([w for w, _ in slot.strays(procs, me, never, 0, names, set())], ["simulator suslik-se-4001"])

    def test_the_background_band_is_only_logged_in_dry_run_and_only_used_with_a_never_list(self):
        sleep = subprocess.run(["sh", "-c", "command -v sleep"], capture_output=True, text=True).stdout.strip()
        stray = self.bin / "swift-frontend"
        stray.symlink_to(sleep)
        outside = subprocess.Popen([str(stray), "300"])
        self.procs.append(outside)
        pri = lambda: int(subprocess.run(["ps", "-o", "pri=", "-p", str(outside.pid)], capture_output=True, text=True).stdout)
        root = dict(SUSLIK_STRAY_ROOT=str(os.getpid()))
        self.done(self.start("nice-strays", **root))      # off (no stray-background): lowered, nothing more
        before = pri()                                    # (Linux's pri follows nice; macOS's only the band)
        (self.base / "stray-background").write_text("on\n")
        out, _ = self.done(self.start("nice-strays", **root))
        self.assertIn("no stray-never-users list", out)
        self.assertEqual(pri(), before, "put in the background with no list of accounts it must never touch")
        (self.base / "stray-never-users").write_text("other-ci desk  # not this account\n")
        (self.base / "stray-background").write_text("dry-run\n")
        out, _ = self.done(self.start("nice-strays", **root))
        self.assertIn(f"would background: swift-frontend {outside.pid}", out)
        self.assertEqual(pri(), before, "dry-run changed something")
        if sys.platform == "darwin":
            (self.base / "stray-background").write_text("on\n")
            out, _ = self.done(self.start("nice-strays", **root))
            self.assertIn(f"background: swift-frontend {outside.pid}", out)
            self.assertEqual(pri(), 4, out)
        listing, _ = self.done(self.start("nice-strays", "--list", **root))
        self.assertIn("never touched: desk other-ci", listing)

    def test_what_an_ended_job_left_running_is_matched_and_nothing_else(self):
        # A cancelled job's compiler or test helper outlives it, outside every slot, until that runner's next job
        # starts (2026-12-14: 10 min on the cores). Matched: this account's, under the runner's _work or cache/<runner>,
        # with no job on that runner, 2 min after its job and running 2 min or more. Nothing else.
        spec = importlib.util.spec_from_file_location("slot", SLOT)
        slot = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(slot)
        slot.user_name = lambda uid: {4001: "builder", 4002: "other-ci", 0: "root"}.get(uid, str(uid))
        b, me, now, old = "/r", 4001, 10000.0, 500
        ended = {"suslik-pr-1": now - 300, "suslik-pr-10": now - 300, "suslik-main-1": now - 300,
                 "suslik-pr-2": now - 30}
        procs = {
            10: (1, me, old, "swift-frontend", "/x/swift-frontend -c /r/suslik-pr-1/_work/a/b.swift"),   # by its command
            11: (1, me, old, "swiftpm-testing-helper", "/x/swiftpm-testing-helper /r/cache/suslik-pr-1/.build/t"),
            12: (1, me, old, "xcodebuild", "/x/xcodebuild -scheme Suslik"),                              # by its directory
            20: (1, 4002, old, "swift-frontend", "/x/swift-frontend /r/suslik-pr-1/_work/a.swift"),      # another account's
            21: (1, 0, old, "swift-frontend", "/x/swift-frontend /r/suslik-pr-1/_work/a.swift"),         # root's
            22: (1, me, 30, "swift-frontend", "/x/swift-frontend /r/suslik-pr-1/_work/a.swift"),         # just started
            23: (1, me, old, "swift-frontend", "/x/swift-frontend /r/suslik-main-1/_work/a.swift"),      # its runner has a job
            24: (1, me, old, "swift-frontend", "/x/swift-frontend /r/suslik-pr-2/_work/a.swift"),        # its job ended 30 s ago
            25: (1, me, old, "swift-frontend", "/x/swift-frontend /r/suslik-pr-100/_work/a.swift"),      # not a runner here
            26: (1, me, old, "bash", "bash"),                                                           # elsewhere
            27: (1, me, old, "bash", "bash /r/suslik-pr-1/_work/x.sh"),                                 # the watchdog's own
        }
        cwds = {12: "/r/suslik-pr-10/_work/s", 26: "/r/suslik-pr-1/_workshop"}
        found = slot.leftovers(procs, cwds, me, {"other-ci"}, b, {"suslik-main-1"}, ended, now, 120, {27})
        self.assertEqual(sorted(found), [("suslik-pr-1", 10), ("suslik-pr-1", 11), ("suslik-pr-10", 12)])
        self.assertEqual(slot.leftovers(procs, cwds, 4002, {"other-ci"}, b, set(), ended, now, 120, set()), [])
        self.assertEqual(slot.leftovers(procs, cwds, 0, set(), b, set(), ended, now, 120, set()), [])

    def test_the_watchdog_stops_an_ended_jobs_leftovers_only_when_on(self):
        runners = {}
        for r in ("suslik-pr-1", "suslik-pr-2"):
            (self.base / r / "_work").mkdir(parents=True)
            (self.base / r / "_diag").mkdir()
            w = self.base / r / "_diag" / "Worker_1.log"
            w.write_text("done\n")
            os.utime(w, (time.time() - 600, time.time() - 600))
            runners[r] = self.base / r
        # pr-2 runs a job: its Runner.Worker, and a compiler of that job
        (self.base / "suslik-pr-2" / "bin").mkdir()
        worker = subprocess.Popen(["bash", "-c", f'exec -a {self.base}/suslik-pr-2/bin/Runner.Worker sleep 300'])
        self.procs.append(worker)
        def compiler(r):
            p = subprocess.Popen(["bash", "-c", f'exec -a swift-frontend bash -c "sleep 300; :" {self.base}/{r}/_work/a.swift'],
                                 start_new_session=True)
            self.addCleanup(lambda p=p: subprocess.run(["kill", "-9", f"-{p.pid}"], capture_output=True))
            self.procs.append(p)
            return p
        left, running = compiler("suslik-pr-1"), compiler("suslik-pr-2")
        end = time.monotonic() + 10
        while time.monotonic() < end and not all("_work" in subprocess.run(["ps", "-o", "command=", "-p", str(p.pid)],
                capture_output=True, text=True).stdout for p in (left, running)):
            time.sleep(0.05)
        env = dict(SUSLIK_LEFTOVER_SEC="0")
        out, _ = self.done(self.start("leftovers", **env))
        self.assertEqual(out, "", "off (no leftovers file) did something")
        (self.base / "leftovers").write_text("on\n")
        out, _ = self.done(self.start("leftovers", **env))
        self.assertIn("no stray-never-users list", out)
        (self.base / "stray-never-users").write_text("other-ci\n")
        (self.base / "leftovers").write_text("dry-run\n")
        out, _ = self.done(self.start("leftovers", **env))
        self.assertIn(f"would stop what runner suslik-pr-1's last job left running: ", out)
        self.assertIn(f" {left.pid}", out)
        self.assertNotIn(str(running.pid), out, "a running job's compiler was matched")
        self.assertIsNone(left.poll(), "dry-run stopped it")
        (self.base / "leftovers").write_text("on\n")
        out, _ = self.done(self.start("leftovers", **env))
        self.assertIn(f"stopped what runner suslik-pr-1's last job left running: ", out)
        left.wait(timeout=10)
        self.assertIsNone(running.poll(), "a running job's compiler was stopped")
        self.assertIsNone(worker.poll())

    def test_a_run_for_its_own_simulator_leaves_the_pool_simulator_alone_and_shuts_its_own_down(self):
        t = pathlib.Path(self.tmp.name)
        self.tool("xcrun", f"""#!/bin/sh
echo "$*" >> {self.calls}
case "$*" in
  "simctl list devices -j") echo '{{"devices": {{"rt": [{{"name": "suslik-se-local", "udid": "U9", "isAvailable": true}}]}}}}' ;;
esac
exit 0
""")
        mark = self.base / "heavy-sim" / "slot.1.device"
        out, _ = self.done(self.start("run", "sim", "--prio", "9", "--device", "suslik-se-local", "--",
                                      "sh", "-c", f"cat {mark}; echo udid=$SUSLIK_SIM_UDID"))
        self.assertIn("suslik-se-local", out)
        self.assertIn("udid=U9", out)
        calls = self.calls.read_text()
        self.assertNotIn("create", calls, "it made the pool's simulator")
        self.assertNotIn("erase", calls, "it erased a simulator")
        self.assertNotIn("boot", calls, "it booted a simulator: the command's to do")
        self.assertIn("simctl shutdown U9", calls, "its simulator was left running")
        self.assertFalse(mark.exists(), "the slot still says it is held for that simulator")

    def test_the_job_hook_gives_the_step_slotted_jobs_no_whole_job_slot(self):
        lock = subprocess.Popen([sys.executable, "-c", "import fcntl,os,sys,time; os.makedirs(sys.argv[1], exist_ok=True);"
                                 "f=open(sys.argv[1]+'/slot.1','a'); fcntl.flock(f, fcntl.LOCK_EX); print('held', flush=True);"
                                 "time.sleep(300)", str(self.base / "heavy")], stdout=subprocess.PIPE, text=True)
        self.procs.append(lock)
        self.assertEqual(lock.stdout.readline().strip(), "held")
        (self.base / "suslik-pr-1").mkdir()
        for job_id in ("mac-test", "mac-release", "iphone"):
            env = self.env(GITHUB_JOB=job_id, SUSLIK_JOB_PID=str(self.job().pid))
            r = subprocess.run(["bash", str(HOOK)], env=env, capture_output=True, text=True, timeout=60)
            self.assertIn("step by step", r.stdout, job_id)
            self.assertFalse((self.base / "suslik-pr-1" / "heavy-slot").exists(), job_id)
        # Any other job (an older ci.yml's) still waits for a whole-job slot.
        env = self.env(GITHUB_JOB="test", SUSLIK_JOB_PID=str(self.job().pid))
        p = subprocess.Popen(["bash", str(HOOK)], env=env, stdout=subprocess.PIPE, text=True)
        self.procs.append(p)
        mark = self.base / "suslik-pr-1" / "heavy-slot.ready.waiting"
        end = time.monotonic() + 60
        while not mark.exists() and time.monotonic() < end:
            time.sleep(0.05)
        self.assertTrue(mark.exists() and p.poll() is None, "an older job's hook did not wait for its slot")


if __name__ == "__main__":
    unittest.main()
