#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Mutants for scripts/docs_check.py: each kind of drift must fail it, on a small tree of its own.
  python3 scripts/test_docs_check.py"""
import os
import shutil
import subprocess
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.dont_write_bytecode = True      # no __pycache__ in the checkout
sys.path.insert(0, HERE)
import docs_check as dc  # noqa: E402

WORKFLOW = "name: ci\n\n# Checks things. More words.\non:\n  push:\n  pull_request:\njobs: {}\n"
FEATURES = """version: 2
features:
  - id: a.one
    title: "One"
    android: done
    mac: done
    ios: done
  - id: a.two
    title: "Two"
    android: missing
    mac: done
    ios: done
    android_deferred: "jagajaga/suslik-android#1"
"""
DOC = """# Title

## Part one

<!-- generated:workflows -->
<!-- /generated:workflows -->
<!-- generated:features -->
<!-- /generated:features -->

See [the guide](guide.md#part-two), [root](/docs/guide.md) and `scripts/tool.sh`.
"""


class Mutants(unittest.TestCase):
    def setUp(self):
        self.d = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, self.d)
        files = {".github/workflows/ci.yml": WORKFLOW, "features.yml": FEATURES, "docs/a.md": DOC,
                 "docs/guide.md": "# Guide\n\n## Part two\n", "scripts/tool.sh": "",
                 "scripts/features.py": open(os.path.join(HERE, "features.py"), encoding="utf-8").read(),
                 ".gitignore": "out/\n"}
        for rel, text in files.items():
            p = os.path.join(self.d, rel)
            os.makedirs(os.path.dirname(p), exist_ok=True)
            with open(p, "w", encoding="utf-8") as f:
                f.write(text)
        subprocess.run(["git", "init", "-q"], cwd=self.d, check=True)
        self.git_add()
        self.assertEqual(dc.check(self.d, write=True), [])
        self.assertEqual(dc.check(self.d), [])

    def git_add(self):
        subprocess.run(["git", "add", "-A"], cwd=self.d, check=True)

    def edit(self, rel, old, new):
        p = os.path.join(self.d, rel)
        with open(p, encoding="utf-8") as f:
            text = f.read()
        self.assertIn(old, text)
        with open(p, "w", encoding="utf-8") as f:
            f.write(text.replace(old, new))

    def fails_with(self, needle):
        problems = dc.check(self.d)
        self.assertTrue(any(needle in p for p in problems), problems)

    def test_the_generated_blocks_say_what_the_code_says(self):
        with open(os.path.join(self.d, "docs/a.md"), encoding="utf-8") as f:
            text = f.read()
        self.assertIn("| `ci.yml` | push, pull_request | Checks things. |", text)
        self.assertIn("- `a.two` missing (jagajaga/suslik-android#1)", text)  # no Package.swift here: the Android table

    def test_a_new_workflow_fails_until_regenerated(self):
        self.edit(".github/workflows/ci.yml", "Checks things.", "Checks other things.")
        self.fails_with("generated block differs")

    def test_a_feature_change_fails_until_regenerated(self):
        self.edit("features.yml", "android: missing", "android: done")
        self.fails_with("generated block differs")

    def test_a_renamed_script_fails(self):
        os.rename(os.path.join(self.d, "scripts/tool.sh"), os.path.join(self.d, "scripts/tool2.sh"))
        self.git_add()
        self.fails_with("`scripts/tool.sh` names a path")

    def test_a_broken_link_or_anchor_fails(self):
        self.edit("docs/a.md", "guide.md#part-two", "gone.md")
        self.fails_with("link to gone.md: no such file")
        self.edit("docs/a.md", "gone.md", "guide.md#part-three")
        self.fails_with("no heading #part-three")
        self.edit("docs/a.md", "(/docs/guide.md)", "(/docs/gone.md)")
        self.fails_with("link to /docs/gone.md")

    def test_ignored_runtime_paths_pass(self):
        self.edit("docs/a.md", "`scripts/tool.sh`", "`scripts/tool.sh` and `out/x.sh`")
        self.assertEqual(dc.check(self.d), [])


if __name__ == "__main__":
    unittest.main()
