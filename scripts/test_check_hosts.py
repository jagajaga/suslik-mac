#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Mutants for scripts/check_hosts.py: a server not on its list, put anywhere it guards, must fail it.
  python3 scripts/test_check_hosts.py"""
import os
import shutil
import subprocess
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.join(HERE, "..")
CHECK = os.path.join(HERE, "check_hosts.py")
sys.path.insert(0, HERE)
import check_hosts  # noqa: E402

# A made-up gateway on a real-looking domain: what someone's own server in the repo would look like. Spelled in pieces,
# as are the URLs below, so this file passes the check itself.
HOST = "gw." + "suslik-gateway.net"
SERVER = "https" + "://" + HOST + "/secure/app"


class Mutants(unittest.TestCase):
    def run_on(self, path=None, text=None):
        d = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, d)
        for top in check_hosts.DIRS:
            shutil.copytree(os.path.join(ROOT, top), os.path.join(d, top), ignore=shutil.ignore_patterns(".build"))
        if path:
            p = os.path.join(d, path)
            os.makedirs(os.path.dirname(p), exist_ok=True)
            with open(p, "a", encoding="utf-8") as f:
                f.write(text)
        return subprocess.run([sys.executable, CHECK, "--root", d], capture_output=True, text=True)

    def test_the_tree_passes(self):
        r = self.run_on()
        self.assertEqual(r.returncode, 0, r.stderr)

    def test_a_default_in_a_script(self):
        r = self.run_on("scripts/bundle.sh", f': "${{SERVER:={SERVER}}}"\n')
        self.assertEqual(r.returncode, 1)
        self.assertIn("gw.suslik-gateway.net", r.stderr)

    def test_a_feed_in_the_info_plist(self):
        self.assertEqual(self.run_on("scripts/bundle.sh", f"# <key>SUFeedURL</key><string>{SERVER}/app/mac/appcast.xml</string>\n").returncode, 1)

    def test_a_prefill_in_the_login_form_in_capitals(self):
        self.assertEqual(self.run_on("Sources/Suslik/LoginView.swift", f'let fallback = "{SERVER.upper()}"\n').returncode, 1)

    def test_a_resource(self):
        self.assertEqual(self.run_on("Resources/server.txt", SERVER).returncode, 1)

    def test_a_workflow(self):
        self.assertEqual(self.run_on(".github/workflows/ci.yml", f"# SERVER: {SERVER}\n").returncode, 1)

    def test_plain_http_and_websockets(self):
        self.assertEqual(self.run_on("Sources/Suslik/LoginView.swift", f"// http:{'//'}{HOST}:8080/x\n").returncode, 1)
        self.assertEqual(self.run_on("Sources/Suslik/LoginView.swift", f"// wss:{'//'}{HOST}/ws\n").returncode, 1)

    def test_a_regex_with_escaped_dots(self):
        self.assertEqual(self.run_on("Sources/Suslik/LoginView.swift", 'let r = #"https:' + "//" + HOST.replace(".", "\\.") + '/"#\n').returncode, 1)

    def test_a_lookalike_of_an_allowed_host(self):
        # A suffix only counts at a dot: "notgithub.com" and "github.com.evil.net" are not GitHub.
        self.assertEqual(self.run_on("scripts/x.sh", "curl https:" + "//notgithub.com/a\n").returncode, 1)
        self.assertEqual(self.run_on("scripts/x.sh", "curl https:" + "//github.com.evil.net/a\n").returncode, 1)

    def test_what_is_allowed(self):
        for host in ["github.com", "api.github.com", "objects.githubusercontent.com", "suslik.example.com",
                     "hotel.example", "example.invalid", "localhost", "www.apple.com"]:
            self.assertTrue(check_hosts.allowed(host), host)
        for host in ["example.co", "suslik-gateway.net", "apple.com.example.net.evil.io"]:
            self.assertFalse(check_hosts.allowed(host), host)


if __name__ == "__main__":
    unittest.main()
