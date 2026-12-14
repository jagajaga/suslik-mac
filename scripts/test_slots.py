#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""scripts/runner/slot.py: the Mac builder's compile and simulator slots, held step by step.

2026-12-13: with a slot held for a whole job, a pull request's iPhone job held one through five minutes of simulator
taps and its release build through notarization, pull requests queued 30-40 minutes, and load reached 140. What
must hold: no more holders than slots; main before pull requests before their release builds; a job that already
holds a whole-job slot (the job hook's) never waits for a second (two such jobs would wait for each other forever);
a simulator is erased after each job before the next gets it; the job hook gives the step-slotted jobs none.

Every test has its own runners' folder (SUSLIK_RUNNERS) and a fake xcrun; nothing is timed but by its outcome (a
waiter is checked once its ticket is in the queue, not after a sleep). Runs on Linux too (flock, ps).
  python3 scripts/test_slots.py
"""
import importlib.util
import os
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


class Slots(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        t = pathlib.Path(self.tmp.name)
        self.base = t / "runners"
        self.base.mkdir()
        self.bin = t / "bin"
        self.bin.mkdir()
        self.calls = t / "xcrun.log"
        # A fake xcrun: one iPhone runtime, one device once created, every call logged.
        self.tool("xcrun", f"""#!/bin/sh
echo "$*" >> {self.calls}
case "$*" in
  "simctl list runtimes -j") echo '{{"runtimes": [{{"platform": "iOS", "isAvailable": true, "identifier": "rt"}}]}}' ;;
  "simctl list devices -j") if [ -f {t}/made ]; then echo '{{"devices": {{"rt": [{{"name": "suslik-ci-sim-1", "udid": "U1", "isAvailable": true, "state": "Booted"}}]}}}}'; else echo '{{"devices": {{}}}}'; fi ;;
  simctl\\ create*) touch {t}/made; echo U1 ;;
esac
exit 0
""")
        for tool in ("lsof", "pgrep"):                     # nothing for the job hook's cleanup to find or stop
            self.tool(tool, "#!/bin/sh\nexit 1\n")
        self.procs = []

    def tearDown(self):
        for p in self.procs:
            if p.poll() is None:
                p.kill()
                p.wait()
        self.tmp.cleanup()

    def tool(self, name, text):
        f = self.bin / name
        f.write_text(text)
        f.chmod(f.stat().st_mode | stat.S_IEXEC)

    def env(self, runner="suslik-pr-1", **extra):
        e = {k: v for k, v in os.environ.items() if not k.startswith(("GITHUB_", "SUSLIK_", "RUNNER_"))}
        e.update(SUSLIK_RUNNERS=str(self.base), RUNNER_NAME=runner, PATH=f"{self.bin}:{os.environ['PATH']}",
                 SUSLIK_HEAVY_SLOTS="1", SUSLIK_SIM_SLOTS="1")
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

    def test_the_simulator_is_erased_after_a_job_before_the_next_gets_it(self):
        a = self.job()
        out, _ = self.done(self.start("take", "sim", job=a))
        self.assertEqual(out.strip(), "SUSLIK_SIM_UDID=U1")
        self.calls.write_text("")
        self.done(self.start("give", "sim", job=a))
        # Erased and booted again right after the job, not when the next one comes (that would be on its clock).
        end = time.monotonic() + 60
        while "bootstatus" not in self.calls.read_text() and time.monotonic() < end:
            time.sleep(0.05)
        self.assertIn("simctl erase", self.calls.read_text(), "the simulator was not erased after the job")
        b = self.done(self.start("take", "sim", runner="suslik-pr-2", job=self.job()))
        self.assertEqual(b[0].strip(), "SUSLIK_SIM_UDID=U1")
        calls = [c.split()[:2] for c in self.calls.read_text().splitlines() if c.startswith("simctl ") and "list" not in c]
        self.assertEqual(calls[:4], [["simctl", "shutdown"], ["simctl", "erase"], ["simctl", "boot"], ["simctl", "bootstatus"]],
                         "the next job got the simulator before it was erased and booted")

    def test_the_watchdog_shuts_an_idle_simulator_down_and_creates_none(self):
        (self.base / "heavy-sim").mkdir()
        (self.base / "heavy-sim" / "slot.1").write_text("")
        self.done(self.start("idle-sims"))
        self.assertNotIn("simctl create", self.calls.read_text() if self.calls.exists() else "")
        a = self.job()
        self.done(self.start("take", "sim", job=a))
        self.done(self.start("give", "sim", job=a))
        end = time.monotonic() + 60
        while "bootstatus" not in self.calls.read_text() and time.monotonic() < end:
            time.sleep(0.05)
        self.calls.write_text("")
        self.done(self.start("idle-sims", SUSLIK_SIM_IDLE_MIN="0"))
        self.assertIn("simctl shutdown U1", self.calls.read_text())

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
