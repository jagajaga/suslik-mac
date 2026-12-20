#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""scripts/ci-test.sh: a hung shard is named, not waited for to the job's time limit.

2026-12-14: one shard sat at under 5% CPU for its last 3 minutes until the 20-minute job limit cancelled the run, and
nothing said which test it was in. What must hold: a shard quiet for SUSLIK_SHARD_QUIET seconds is reported with its
unfinished tests and stopped; a shard still running when the step is stopped (TERM, as at a step's time limit or a
cancel) is reported the same way, and every shard's log is kept in RUNNER_TEMP. A stub swift stands in for the tests.
2026-12-18: the builder's screen session was locked, class A writes failed and four cache tests failed with no word
about why. What must hold: when the Mac cannot write a completely protected file, the step fails before any test
runs and says why (the probe is stubbed: it passes for the other tests whatever the Mac running them is doing).
  python3 scripts/test_ci_test.py
"""
import os
import pathlib
import signal
import stat
import subprocess
import tempfile
import time
import unittest

HERE = pathlib.Path(__file__).resolve().parent
ROOT = HERE.parent

# swift test list: three tests; swift test --filter F: each test in F starts and passes, but hangs() starts and hangs.
SWIFT = r"""#!/bin/bash
if [ "$2" = list ]; then printf 'S/hangs()\nS/a()\nS/b()\n'; exit 0; fi
f=""; while [ $# -gt 0 ]; do [ "$1" = --filter ] && f="$2"; shift; done
n=0
for t in "hangs()" "a()" "b()"; do
  case "$f" in *"${t%%(*}"*) ;; *) continue ;; esac
  echo "◇ Test $t started."
  [ "$t" = "hangs()" ] && { sleep 300; exit 0; }
  echo "✔ Test $t passed after 0.001 seconds."
  n=$((n + 1))
done
echo "✔ Test run with $n tests passed after 0.01 seconds."
"""


class CiTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        t = pathlib.Path(self.tmp.name)
        (t / "bin").mkdir()
        s = t / "bin" / "swift"
        s.write_text(SWIFT)
        s.chmod(s.stat().st_mode | stat.S_IEXEC)
        (t / "build").mkdir()
        (t / "out").mkdir()
        self.t = t
        self.env = {k: v for k, v in os.environ.items() if not k.startswith(("GITHUB_", "RUNNER_", "SUSLIK_"))}
        self.env.update(PATH=f"{t}/bin:{os.environ['PATH']}", SUSLIK_SCRATCH=str(t / "build"), RUNNER_TEMP=str(t / "out"),
                        SUSLIK_PROTECTED_PROBE="true")

    def tearDown(self):
        self.tmp.cleanup()

    def start(self, **extra):
        # its own process group, so a test that fails leaves no stub behind: the group is the test's to stop
        p = subprocess.Popen(["bash", str(ROOT / "scripts" / "ci-test.sh"), "3"], cwd=ROOT, env=dict(self.env, **extra),
                             stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, start_new_session=True)
        self.addCleanup(lambda: subprocess.run(["kill", "-9", f"-{p.pid}"], capture_output=True))
        return p

    def test_a_quiet_shard_is_named_with_its_unfinished_test_and_stopped(self):
        p = self.start(SUSLIK_SHARD_QUIET="3")
        try:
            out, _ = p.communicate(timeout=180)
        except subprocess.TimeoutExpired:
            self.fail("ci-test.sh waited for the hung shard instead of stopping it")
        self.assertEqual(p.returncode, 1, out)
        self.assertRegex(out, r"::error::shard \d hung: no output for 3 s; unfinished: hangs\(\)")
        self.assertIn("✔ Test a() passed", (self.t / "out" / "test.0.log").read_text()
                      + (self.t / "out" / "test.1.log").read_text() + (self.t / "out" / "test.2.log").read_text())

    def test_a_stopped_step_names_what_still_ran_and_keeps_the_logs(self):
        p = self.start(SUSLIK_SHARD_QUIET="600")
        end = time.monotonic() + 120      # bounds only: the CI box runs this under load
        while time.monotonic() < end and not any("hangs() started" in f.read_text()
                                                 for f in self.t.glob("**/test.*.log") if f.exists()):
            time.sleep(0.1)
        time.sleep(6)       # the shards that finish have been seen to
        p.send_signal(signal.SIGTERM)
        try:
            out, _ = p.communicate(timeout=120)
        except subprocess.TimeoutExpired:
            self.fail("ci-test.sh did not end on TERM")
        self.assertEqual(p.returncode, 1, out)
        self.assertRegex(out, r"::error::shard \d still running when the step was stopped; unfinished: hangs\(\)")
        self.assertEqual(sorted(f.name for f in (self.t / "out").glob("test.*.log")),
                         ["test.0.log", "test.1.log", "test.2.log"], "the shards' logs were not kept")

    def test_a_mac_that_cannot_write_protected_files_fails_at_once_and_says_why(self):
        probe = self.t / "bin" / "probe"
        probe.write_text("#!/bin/bash\necho 'this Mac cannot write a completely protected file now'\nexit 1\n")
        probe.chmod(probe.stat().st_mode | stat.S_IEXEC)
        p = self.start(SUSLIK_PROTECTED_PROBE=str(probe))
        out, _ = p.communicate(timeout=60)
        self.assertEqual(p.returncode, 1, out)
        self.assertIn("::error::this Mac cannot write a completely protected file now", out)
        self.assertEqual(list((self.t / "out").glob("**/test.*.log")), [], "tests ran on a Mac that cannot pass them")


if __name__ == "__main__":
    unittest.main()
