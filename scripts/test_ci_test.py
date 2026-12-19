#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""scripts/ci-test.sh: a hung shard is named, not waited for to the job's time limit.

2026-12-14: one shard sat at under 5% CPU for its last 3 minutes until the 20-minute job limit cancelled the run, and
nothing said which test it was in. What must hold: a shard quiet for SUSLIK_SHARD_QUIET seconds is reported with its
unfinished tests and stopped; a shard still running when the step is stopped (TERM, as at a step's time limit or a
cancel) is reported the same way, and every shard's log is kept in RUNNER_TEMP. A stub swift stands in for the tests.
SUSLIK_TEST_HOST_LOCKED reaches every shard (the Mac's screen session is locked; Sources/SuslikKit/KeptFile.swift), and
every workflow step that runs ci-test.sh sets it.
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
# STUB_MODE=known: hangs() passes too, and b() passes with a known issue, as swift-testing prints it (━).
# STUB_MODE=missing: hangs() passes too, and the process that has b() ends before it, with no summary and no failure.
# The mode is written into the stub, not passed in the environment: on a runner that is a launchd daemon ci-test.sh starts
# the shards through sudo, which resets it (the stub then hung, and two tests here timed out on CI only).
SWIFT = r"""#!/bin/bash
STUB_MODE=""
STUB_ENV_LOG=""
[ -n "$STUB_ENV_LOG" ] && echo "locked=${SUSLIK_TEST_HOST_LOCKED:-}" >> "$STUB_ENV_LOG"
if [ "$2" = list ]; then printf 'S/hangs()\nS/a()\nS/b()\n'; exit 0; fi
f=""; while [ $# -gt 0 ]; do [ "$1" = --filter ] && f="$2"; shift; done
n=0; mark="✔"; known=""
for t in "hangs()" "a()" "b()"; do
  case "$f" in *"/${t%%(*}\\("*) ;; *) continue ;; esac
  [ "$t$STUB_MODE" = "b()missing" ] && exit 0
  echo "◇ Test $t started."
  [ "$t$STUB_MODE" = "hangs()" ] && { sleep 300; exit 0; }
  if [ "$t$STUB_MODE" = "b()known" ]; then
    mark="━"; known=" with 1 known issue"
    echo "━ Test $t recorded a known issue at T.swift:1:1: Expectation failed: x"
  fi
  echo "$mark Test $t passed after 0.001 seconds$known."
  n=$((n + 1))
done
echo "$mark Test run with $n tests passed after 0.01 seconds$known."
"""

# The runner's session (a launchd daemon's, System) and a sudo that keeps nothing of the environment but PATH.
LAUNCHCTL = r"""#!/bin/bash
case "$1" in managername) echo System ;; asuser) shift 2; exec "$@" ;; esac
"""
SUDO = r"""#!/bin/bash
while [ $# -gt 0 ]; do case "$1" in -n) shift ;; -u) shift 2 ;; --) shift; break ;; *) break ;; esac; done
exec env -i PATH="$PATH" "$@"
"""
WORKFLOWS = ROOT / ".github" / "workflows"


class CiTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        t = pathlib.Path(self.tmp.name)
        (t / "bin").mkdir()
        self.stub = t / "bin" / "swift"
        self.stub.write_text(SWIFT)
        self.stub.chmod(self.stub.stat().st_mode | stat.S_IEXEC)
        self.t = t
        self.mode("")
        (t / "build").mkdir()
        (t / "out").mkdir()
        self.t = t
        self.env = {k: v for k, v in os.environ.items() if not k.startswith(("GITHUB_", "RUNNER_", "SUSLIK_"))}
        self.env.update(PATH=f"{t}/bin:{os.environ['PATH']}", SUSLIK_SCRATCH=str(t / "build"), RUNNER_TEMP=str(t / "out"))

    def tearDown(self):
        self.tmp.cleanup()

    def mode(self, name, swift=SWIFT):
        # the log's path is written into the stub too: sudo resets the environment on the runner
        self.stub.write_text(swift.replace('STUB_MODE=""', f'STUB_MODE="{name}"', 1)
                             .replace('STUB_ENV_LOG=""', f'STUB_ENV_LOG="{self.t}/env.log"', 1))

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

    def test_a_run_that_passes_with_a_known_issue_counts_and_is_timed(self):
        # 2026-12-15: 1876 of 1876 tests ran and passed, and the step failed with "only 1864 of the 1876 tests ran"
        self.mode("known")
        p = self.start()
        out, _ = p.communicate(timeout=180)
        self.assertIn("3 of 3 tests ran", out)
        self.assertEqual(p.returncode, 0, out)
        self.assertIn("b()\t0.001\n", (self.t / "build" / "durations.tsv").read_text())

    def test_a_test_that_passed_with_a_known_issue_is_not_unfinished(self):
        (self.t / "build" / "durations.tsv").write_text("hangs()\t9\na()\t1\nb()\t1\n")
        # b() passes with a known issue, then the same process hangs
        self.mode("known", SWIFT.replace('"hangs()" "a()" "b()"', '"a()" "b()" "hangs()"').replace(
            '"$t$STUB_MODE" = "hangs()"', '"$t" = "hangs()"'))
        p = subprocess.Popen(["bash", str(ROOT / "scripts" / "ci-test.sh"), "1"], cwd=ROOT,
                             env=dict(self.env, SUSLIK_SHARD_QUIET="3"),
                             stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, start_new_session=True)
        self.addCleanup(lambda: subprocess.run(["kill", "-9", f"-{p.pid}"], capture_output=True))
        out, _ = p.communicate(timeout=180)
        self.assertRegex(out, r"unfinished: hangs\(\) *\n")

    def test_a_test_that_never_ran_fails_the_step(self):
        self.mode("missing")
        p = self.start()
        out, _ = p.communicate(timeout=180)
        self.assertEqual(p.returncode, 1, out)
        self.assertIn("::error::only 2 of the 3 tests ran", out)

    def test_the_locked_host_opt_in_reaches_every_shard(self):
        # as on the runner, a launchd daemon: the shards start through sudo, which resets the environment
        for name, body in (("launchctl", LAUNCHCTL), ("sudo", SUDO)):
            f = self.t / "bin" / name
            f.write_text(body)
            f.chmod(f.stat().st_mode | stat.S_IEXEC)
        self.mode("known")
        p = self.start(SUSLIK_TEST_HOST_LOCKED="1")
        out, _ = p.communicate(timeout=180)
        self.assertEqual(p.returncode, 0, out)
        seen = (self.t / "env.log").read_text().splitlines()
        self.assertEqual(len(seen), 4, seen)      # swift test list and the three shards
        self.assertEqual(set(seen), {"locked=1"}, "SUSLIK_TEST_HOST_LOCKED did not reach the tests")


class Workflows(unittest.TestCase):
    def test_every_step_that_runs_ci_test_says_the_host_is_locked(self):
        """A step running scripts/ci-test.sh without SUSLIK_TEST_HOST_LOCKED: "1" goes red on the circles suites while
        the Mac's screen session is locked (their completely protected writes fail with EPERM)."""
        seen = 0
        for wf in sorted(WORKFLOWS.glob("*.yml")):
            lines = wf.read_text().splitlines()
            for i, line in enumerate(lines):
                if "scripts/ci-test.sh" not in line or not line.strip().startswith("run:"):
                    continue
                start = max(j for j in range(i + 1) if lines[j].lstrip().startswith("- "))
                indent = len(lines[start]) - len(lines[start].lstrip())
                end = next((j for j in range(i + 1, len(lines)) if lines[j].strip()
                            and len(lines[j]) - len(lines[j].lstrip()) <= indent), len(lines))
                seen += 1
                self.assertRegex("\n".join(lines[start:end]), r'\n +SUSLIK_TEST_HOST_LOCKED: "1"\n',
                                 f'{wf.name}:{i + 1} runs ci-test.sh without SUSLIK_TEST_HOST_LOCKED: "1"')
        self.assertGreaterEqual(seen, 3, "the workflows' ci-test.sh steps were not found")


if __name__ == "__main__":
    unittest.main()
