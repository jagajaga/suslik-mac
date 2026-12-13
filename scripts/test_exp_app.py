#!/usr/bin/env python3
"""Tests for scripts/exp_app.py: Suslik Exp passes only as another app than Suslik, with Suslik's update key.
The Info.plists are scripts/bundle.sh's own, written for both apps from its heredoc (no Mac needed)."""
from __future__ import annotations

import os
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import exp_app  # noqa: E402


def bundle_plist(exp: bool) -> dict:
    """The Info.plist scripts/bundle.sh writes, from its own text: its identity block for the app and its heredoc."""
    with open(os.path.join(HERE, "bundle.sh"), encoding="utf-8") as f:
        text = f.read()
    ident = re.search(r'if \[ "\$\{SUSLIK_EXP:-\}" = 1 \]; then\n(.*?)\nelse\n(.*?)\nfi\n', text, re.S)
    heredoc = re.search(r"<<PLIST\n(.*?)\nPLIST\n", text, re.S).group(1)
    env = {"VERSION": "2.1.5", "BUILD": "20300105101500", "SU_PUBLIC_KEY": "a2V5"}
    script = ident.group(1 if exp else 2) + "\ncat <<PLIST\n" + heredoc + "\nPLIST\n"
    out = subprocess.run(["bash", "-c", script], capture_output=True, text=True, env={**os.environ, **env}, check=True).stdout
    return plistlib.loads(out.encode())


class ExpAppTests(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, self.dir)

    def app(self, name, plist, icon=b"icon"):
        res = os.path.join(self.dir, name, "Contents", "Resources")
        shutil.rmtree(os.path.join(self.dir, name), ignore_errors=True)
        os.makedirs(res)
        with open(os.path.join(self.dir, name, "Contents", "Info.plist"), "wb") as f:
            plistlib.dump(plist, f)
        with open(os.path.join(res, "AppIcon.icns"), "wb") as f:
            f.write(icon)
        return os.path.join(self.dir, name)

    def check(self, suslik=None, exp=None, exp_icon=b"exp icon"):
        s = self.app("Suslik.app", suslik or bundle_plist(False))
        e = self.app("Suslik Exp.app", exp or bundle_plist(True), exp_icon)
        return exp_app.problems(s, e)

    def test_bundle_sh_makes_two_apps_that_share_nothing(self):
        self.assertEqual(self.check(), [])
        e = bundle_plist(True)
        self.assertEqual((e["CFBundleIdentifier"], e["CFBundleName"]), ("me.jagajaga.suslik.mac.exp", "Suslik Exp"))
        self.assertEqual(bundle_plist(False)["CFBundleIdentifier"], "me.jagajaga.suslik.mac")

    def test_a_shared_identity_fails(self):
        e = bundle_plist(True)
        e["CFBundleIdentifier"] = "me.jagajaga.suslik.mac"
        self.assertTrue(any("bundle id" in p for p in self.check(exp=e)))

    def test_a_shared_link_scheme_or_services_port_fails(self):
        e = bundle_plist(True)
        e["CFBundleURLTypes"][0]["CFBundleURLSchemes"] = ["suslik"]
        self.assertTrue(any("scheme" in p for p in self.check(exp=e)))
        e = bundle_plist(True)
        e["NSServices"][0]["NSPortName"] = "Suslik"
        self.assertTrue(any("Services port" in p for p in self.check(exp=e)))

    def test_the_same_icon_fails(self):
        self.assertTrue(any("icon" in p for p in self.check(exp_icon=b"icon")))

    def test_another_update_key_fails(self):
        e = bundle_plist(True)
        e["SUPublicEDKey"] = "b3RoZXI="
        self.assertTrue(any("SUPublicEDKey" in p for p in self.check(exp=e)))

    def test_main_says_so(self):
        s = self.app("Suslik.app", bundle_plist(False))
        e = self.app("Suslik Exp.app", bundle_plist(True), b"exp icon")
        r = subprocess.run([sys.executable, os.path.join(HERE, "exp_app.py"), s, e], capture_output=True, text=True)
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn("me.jagajaga.suslik.mac.exp", r.stdout)


if __name__ == "__main__":
    unittest.main()
