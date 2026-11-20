#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Mutants for scripts/check_workflows.py: each unsafe change to a real workflow must fail it.
  python3 scripts/test_check_workflows.py"""
import os
import shutil
import subprocess
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
WORKFLOWS = os.path.join(HERE, "..", ".github", "workflows")
GUARD = "    if: github.repository_owner == 'jagajaga' && github.event_name != 'pull_request'\n"


class Mutants(unittest.TestCase):
    def run_on(self, edit=None, name="quick.yml"):
        d = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, d)
        for f in os.listdir(WORKFLOWS):
            shutil.copy(os.path.join(WORKFLOWS, f), d)
        if edit:
            p = os.path.join(d, name)
            with open(p, encoding="utf-8") as f:
                s = f.read()
            t = edit(s)
            self.assertNotEqual(s, t, "the mutant changed nothing")
            with open(p, "w", encoding="utf-8") as f:
                f.write(t)
        return subprocess.run([sys.executable, os.path.join(HERE, "check_workflows.py"), d], capture_output=True, text=True)

    def test_the_real_workflows_pass(self):
        r = self.run_on()
        self.assertEqual(r.returncode, 0, r.stdout)

    def test_a_pull_request_trigger_fails(self):
        self.assertEqual(self.run_on(lambda s: s.replace("on:\n  push:\n", "on:\n  push:\n  pull_request:\n")).returncode, 1)

    def test_an_inline_pull_request_trigger_fails(self):
        self.assertEqual(self.run_on(lambda s: s.replace("on:\n  workflow_dispatch:\n", "on: [workflow_dispatch, pull_request]\n"),
                                     "build.yml").returncode, 1)

    def test_pull_request_target_fails(self):
        self.assertEqual(self.run_on(lambda s: s.replace("on:\n  push:\n", "on:\n  push:\n  pull_request_target:\n")).returncode, 1)

    def test_a_missing_guard_fails(self):
        self.assertEqual(self.run_on(lambda s: s.replace(GUARD, "", 1), "looks.yml").returncode, 1)

    def test_a_weaker_guard_fails(self):
        self.assertEqual(self.run_on(lambda s: s.replace(GUARD, "    if: github.repository_owner == 'jagajaga'\n")).returncode, 1)

    def test_a_stricter_guard_passes(self):
        r = self.run_on(lambda s: s.replace(GUARD, GUARD.rstrip("\n") + " && github.ref == 'refs/heads/main'\n"))
        self.assertEqual(r.returncode, 0, r.stdout)


if __name__ == "__main__":
    unittest.main()
