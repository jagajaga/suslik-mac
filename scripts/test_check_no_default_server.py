#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Mutants for scripts/check_no_default_server.py: the owner's server put back anywhere it guards must fail it.
  python3 scripts/test_check_no_default_server.py"""
import os
import shutil
import subprocess
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.join(HERE, "..")
CHECK = os.path.join(HERE, "check_no_default_server.py")
SERVER = "https://" + "server" + ".example/app"


class Mutants(unittest.TestCase):
    def run_on(self, path=None, text=None):
        d = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, d)
        for top in ["Sources", "Resources", "scripts", ".github"]:
            shutil.copytree(os.path.join(ROOT, top), os.path.join(d, top), ignore=shutil.ignore_patterns(".build"))
        if path:
            p = os.path.join(d, path)
            with open(p, "a", encoding="utf-8") as f:
                f.write(text)
        return subprocess.run([sys.executable, CHECK, "--root", d], capture_output=True, text=True)

    def test_the_tree_passes(self):
        self.assertEqual(self.run_on().returncode, 0)

    def test_a_default_in_defaults_sh(self):
        self.assertEqual(self.run_on("scripts/defaults.sh", f': "${{SUSLIK_SERVER:={SERVER}}}"\n').returncode, 1)

    def test_a_feed_in_bundle_sh(self):
        self.assertEqual(self.run_on("scripts/bundle.sh", f"# <key>SUFeedURL</key><string>{SERVER}/app/mac/appcast.xml</string>\n").returncode, 1)

    def test_a_prefill_in_the_login_form(self):
        self.assertEqual(self.run_on("Sources/Suslik/LoginView.swift", f'let fallback = "{SERVER.upper()}"\n').returncode, 1)

    def test_a_resource(self):
        self.assertEqual(self.run_on("Resources/server.txt", SERVER).returncode, 1)

    def test_a_workflow(self):
        self.assertEqual(self.run_on(".github/workflows/quick.yml", f"# SUSLIK_SERVER: {SERVER}\n").returncode, 1)


if __name__ == "__main__":
    unittest.main()
