# SPDX-License-Identifier: GPL-2.0-or-later
"""At most SUSLIK_HEAVY_SLOTS jobs of the pr and main runners run at once on the Mac builder; light jobs never wait.

2026-12-05: six runners on 8 cores and 16 GB ran five compiling jobs at once (load 270-470) and swift test runs
timed out. The job hook now holds a slot (scripts/runner/heavy-slot.py) from a heavy job's start to its end.

Every test has its own runners' folder (SUSLIK_RUNNERS), so its slots are never the machine's own. Nothing is timed:
a hook that must return gets two minutes (a busy CI Mac took longer than 20 s to start the holder's Python), and a
hook that must wait is checked once its holder has said every slot is taken (the .waiting mark), not after a sleep.
"""

import os
import pathlib
import stat
import subprocess
import tempfile
import time
import unittest

HOOK = pathlib.Path(__file__).with_name("runner") / "job-hook.sh"


class HeavySlotTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        tmp = pathlib.Path(self.tmp.name)
        self.base = tmp / "runners"
        self.base.mkdir()
        bin_dir = tmp / "bin"
        bin_dir.mkdir()
        for tool in ("lsof", "pgrep", "xcrun"):     # nothing for the hook's cleanup to find or stop
            f = bin_dir / tool
            f.write_text("#!/bin/sh\nexit 1\n")
            f.chmod(f.stat().st_mode | stat.S_IEXEC)
        self.path = f"{bin_dir}:{os.environ['PATH']}"
        self.jobs = []
        self.hooks = []

    def tearDown(self):
        for p in self.hooks + self.jobs:
            if p.poll() is None:
                p.kill()
                p.wait()
        self.tmp.cleanup()

    def job(self):
        """A stand-in for a job's Runner.Worker: the job runs while it does."""
        p = subprocess.Popen(["sleep", "300"])
        self.jobs.append(p)
        return p

    def hook(self, runner, job, slots=2):
        (self.base / runner).mkdir(exist_ok=True)
        env = dict(os.environ, RUNNER_NAME=runner, SUSLIK_RUNNERS=str(self.base), SUSLIK_JOB_PID=str(job.pid),
                   SUSLIK_HEAVY_SLOTS=str(slots), PATH=self.path)
        p = subprocess.Popen(["bash", str(HOOK)], env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        self.hooks.append(p)
        return p

    def done(self, p, within=120):
        """The hook's output once it has returned (fails if it is still waiting after `within` seconds)."""
        try:
            out, _ = p.communicate(timeout=within)
        except subprocess.TimeoutExpired:
            self.fail("the hook is still waiting")
        return out

    def waiting(self, p, runner):
        """Whether the hook of [runner] is waiting for a slot: its holder found every slot taken, and it has not returned."""
        mark = self.base / runner / "heavy-slot.ready.waiting"
        end = time.monotonic() + 120
        while not mark.exists() and p.poll() is None and time.monotonic() < end:
            time.sleep(0.1)
        return mark.exists() and p.poll() is None and not (self.base / runner / "heavy-slot.ready").exists()

    def test_a_third_heavy_job_waits_until_one_ends(self):
        a, b, c = self.job(), self.job(), self.job()
        self.assertIn("slot 1 of 2", self.done(self.hook("suslik-pr-1", a)))
        self.assertIn("slot 2 of 2", self.done(self.hook("suslik-main-1", b)))
        third = self.hook("suslik-main-2", c)
        self.assertTrue(self.waiting(third, "suslik-main-2"), "a third compiling job started while two ran")
        self.done(self.hook("suslik-pr-1", a))      # the first job's completed hook lets its slot go
        self.assertIn("slot 1 of 2", self.done(third))

    def test_a_light_job_never_waits(self):
        a, b, c = self.job(), self.job(), self.job()
        self.done(self.hook("suslik-pr-1", a))
        self.done(self.hook("suslik-pr-2", b))
        out = self.done(self.hook("suslik-light-1", c))
        self.assertNotIn("slot", out)

    def test_a_job_that_dies_without_its_completed_hook_frees_its_slot(self):
        a, b, c = self.job(), self.job(), self.job()
        self.done(self.hook("suslik-pr-1", a))
        self.done(self.hook("suslik-pr-2", b))
        third = self.hook("suslik-main-1", c)
        self.assertTrue(self.waiting(third, "suslik-main-1"))
        b.kill()                                                # its runner died, or the job was cancelled hard
        b.wait()
        self.assertIn("slot 2 of 2", self.done(third))

    def test_the_next_job_on_a_runner_clears_a_slot_its_last_job_left(self):
        a, b, c = self.job(), self.job(), self.job()
        self.done(self.hook("suslik-pr-1", a))
        self.done(self.hook("suslik-pr-2", b))
        # pr-1's next job, its last job's completed hook never ran: the old holder goes, the new job takes a slot.
        self.assertIn("of 2", self.done(self.hook("suslik-pr-1", c)))


if __name__ == "__main__":
    unittest.main()
