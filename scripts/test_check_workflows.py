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
GUARD = ("    if: github.repository_owner == 'jagajaga' && (github.event_name != 'pull_request' || "
         "github.event.pull_request.head.repo.full_name == github.repository)")
FORK_CHECK = "github.event.pull_request.head.repo.full_name == github.repository"


class Mutants(unittest.TestCase):
    def run_on(self, edit=None, name="ci.yml"):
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

    # a container on the shared build server: labelled suslik.ci and removed by the job (--rm, compose down -v)
    def test_a_docker_run_without_the_label_or_rm_fails_and_with_both_passes(self):
        step = "      - run: docker run{} alpine:3 true\n"
        def add(flags):
            return lambda s: s.replace("    steps:\n", "    steps:\n" + step.format(flags), 1)
        self.assertEqual(self.run_on(add(" --rm")).returncode, 1)
        self.assertEqual(self.run_on(add(' --label "suslik.ci=$GITHUB_RUN_ID"')).returncode, 1)
        self.assertEqual(self.run_on(add(' --rm --label "suslik.ci=$GITHUB_RUN_ID"')).returncode, 0)

    def test_a_compose_stack_nothing_takes_down_fails(self):
        up = "      - run: docker compose -p ci-$GITHUB_RUN_ID --label suslik.ci=x up -d\n"
        self.assertEqual(self.run_on(lambda s: s.replace("    steps:\n", "    steps:\n" + up, 1)).returncode, 1)

    def test_the_mac_jobs_are_guarded(self):
        # ci.yml runs on pull requests: each of its self-hosted jobs must carry the guard (a mutant per job).
        with open(os.path.join(WORKFLOWS, "ci.yml"), encoding="utf-8") as f:
            n = f.read().count(GUARD)
        self.assertGreaterEqual(n, 3)
        for i in range(n):
            def drop(s, i=i):
                parts = s.split(GUARD)
                return GUARD.join(parts[:i + 1]) + "    if: always()" + GUARD.join(parts[i + 1:])
            self.assertEqual(self.run_on(drop).returncode, 1, f"guard {i}")

    def test_a_comment_trigger_fails(self):
        self.assertEqual(self.run_on(lambda s: s.replace("on:\n  push:\n", "on:\n  issue_comment:\n  push:\n")).returncode, 1)

    def test_a_workflow_run_trigger_fails(self):
        self.assertEqual(self.run_on(lambda s: s.replace("on:\n  push:\n", "on:\n  workflow_run:\n  push:\n")).returncode, 1)

    def test_an_inline_comment_trigger_fails(self):
        self.assertEqual(self.run_on(lambda s: s.replace("on:\n  workflow_dispatch:\n", "on: [workflow_dispatch, issue_comment]\n"),
                                     "build.yml").returncode, 1)

    def test_pull_request_target_fails(self):
        self.assertEqual(self.run_on(lambda s: s.replace("on:\n  push:\n", "on:\n  push:\n  pull_request_target:\n")).returncode, 1)

    def test_a_missing_guard_fails(self):
        self.assertEqual(self.run_on(lambda s: s.replace(GUARD + "\n", "", 1), "looks.yml").returncode, 1)

    def test_a_guard_without_the_fork_check_fails(self):
        self.assertEqual(self.run_on(lambda s: s.replace(GUARD, "    if: github.repository_owner == 'jagajaga'", 1)).returncode, 1)
        weaker = GUARD.replace(FORK_CHECK, "github.event.pull_request.head.repo.full_name != ''")
        self.assertEqual(self.run_on(lambda s: s.replace(GUARD, weaker, 1)).returncode, 1)

    def test_a_guard_opened_up_by_an_or_fails(self):
        self.assertEqual(self.run_on(lambda s: s.replace(GUARD + "\n", GUARD + " || true\n", 1), "looks.yml").returncode, 1)

    def test_a_stricter_guard_passes(self):
        r = self.run_on(lambda s: s.replace(GUARD + "\n", GUARD + " && github.ref == 'refs/heads/main'\n", 1), "looks.yml")
        self.assertEqual(r.returncode, 0, r.stdout)


if __name__ == "__main__":
    unittest.main()
