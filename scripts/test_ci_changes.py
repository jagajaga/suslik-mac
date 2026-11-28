#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""scripts/ci-changes.py: what a pull request's files run on suslik-mac.
  python3 scripts/test_ci_changes.py"""
import importlib.util
import os
import subprocess
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("ci_changes", os.path.join(HERE, "ci-changes.py"))
cc = importlib.util.module_from_spec(spec)
spec.loader.exec_module(cc)


def plan(*files):
    """The Mac's jobs (the iPhone's: ios_plan)."""
    p = cc.plan(list(files))
    p.pop("ios")
    p.pop("ios_test")
    return p


def ios_plan(*files):
    return cc.plan(list(files))["ios"]


class Plan(unittest.TestCase):
    def test_not_a_pull_request_runs_everything(self):
        self.assertEqual(cc.plan(None, "workflow_dispatch"), {"test": True, "bundle": True, "ios": True, "ios_test": True})

    def test_main_boots_no_simulator(self):
        self.assertEqual(cc.plan(None, "push"), {"test": True, "bundle": True, "ios": True, "ios_test": False})

    def test_docs_only_runs_nothing_on_the_mac(self):
        self.assertEqual(plan("README.md", "docs/PUBLISHING.md", "Vendor/TelegramUI/README.md", "LICENSE"),
                         {"test": False, "bundle": False})

    def test_sources_run_the_tests_not_the_bundle(self):
        self.assertEqual(plan("Sources/SuslikKit/Store.swift"), {"test": True, "bundle": False})
        self.assertEqual(plan("Tests/SuslikTests/ChatListTests.swift"), {"test": True, "bundle": False})

    def test_the_app_resources_run_the_bundle(self):
        self.assertEqual(plan("Resources/AppIcon.icns"), {"test": False, "bundle": True})
        self.assertEqual(plan("scripts/bundle.sh"), {"test": False, "bundle": True})
        self.assertEqual(plan("Sources/Suslik/Resources/Localizable.xcstrings"), {"test": True, "bundle": True})

    def test_signing_scripts_run_the_bundle(self):
        for f in ("scripts/notarize.sh", "scripts/sign-lib.sh", "scripts/github-release.sh", "scripts/update_path.py",
                  "Resources/Suslik.entitlements"):
            self.assertEqual(plan(f), {"test": False, "bundle": True}, f)

    def test_dependencies_run_both(self):
        for f in ("Package.swift", "Package.resolved", "Vendor/TelegramUI/packages/TGUIKit/Sources/TGUIKit/TableView.swift"):
            self.assertEqual(plan(f), {"test": True, "bundle": True}, f)

    def test_ci_plumbing_runs_both(self):
        for f in sorted(cc.CI_FILES):
            self.assertEqual(plan(f), {"test": True, "bundle": True}, f)

    def test_linux_checks_and_manual_workflows_run_nothing_on_the_mac(self):
        for f in ("features.yml", "scripts/check_workflows.py", ".gitleaks.toml",
                  ".github/workflows/looks.yml", ".github/workflows/local-setup.yml", "scripts/screen-session.sh"):
            self.assertEqual(plan(f), {"test": False, "bundle": False}, f)

    def test_an_unknown_file_runs_the_tests(self):
        self.assertEqual(plan("scripts/strings.sh"), {"test": True, "bundle": False})
        self.assertEqual(plan("something-new.txt"), {"test": True, "bundle": False})

    def test_the_iphone_app_alone_runs_only_its_job(self):
        for f in ("iOS/App/ChatScreen.swift", "iOS/Suslik.xcodeproj/project.pbxproj", "scripts/ios-test.sh"):
            self.assertEqual(plan(f), {"test": False, "bundle": False}, f)
            self.assertTrue(ios_plan(f), f)

    def test_shared_code_runs_both_apps(self):
        for f in ("Sources/SuslikKit/Store.swift", "Sources/SuslikUI/ConnectionsSettings.swift", "Package.swift"):
            self.assertTrue(plan(f)["test"], f)
            self.assertTrue(ios_plan(f), f)
        self.assertTrue(ios_plan("Sources/Suslik/Resources/Localizable.xcstrings"))
        self.assertTrue(ios_plan(".github/workflows/ci.yml"))

    def test_only_the_iphone_app_itself_boots_a_simulator(self):
        for f in ("iOS/App/ChatScreen.swift", "iOS/Tests/PhoneTests.swift", "scripts/ios-test.sh", ".github/workflows/ci.yml"):
            self.assertTrue(cc.plan([f])["ios_test"], f)
        for f in ("Sources/SuslikKit/Store.swift", "Sources/SuslikUI/ConnectionsSettings.swift", "Package.swift",
                  "Sources/Suslik/ChatView.swift"):
            self.assertFalse(cc.plan([f])["ios_test"], f)
            self.assertEqual(cc.plan([f])["ios"], not f.startswith("Sources/Suslik/"), f)

    def test_the_pictures_and_the_runners_scripts_run_nothing(self):
        for f in ("scripts/ios-shots.sh", ".github/workflows/ios-nightly.yml", "scripts/runner/job-hook.sh",
                  "scripts/runner/watchdog.sh", "scripts/runner/setup.sh"):
            self.assertEqual(cc.plan([f]), {"test": False, "bundle": False, "ios": False, "ios_test": False}, f)

    def test_the_mac_app_alone_skips_the_iphone(self):
        for f in ("Sources/Suslik/ChatView.swift", "Tests/SuslikTests/ChatListTests.swift", "scripts/bundle.sh", "README.md"):
            self.assertFalse(ios_plan(f), f)

    def test_every_workflow_is_classified(self):
        # A new workflow must be named in CI_FILES or MANUAL_FILES, not fall through to "code".
        wf = os.path.join(HERE, "..", ".github", "workflows")
        for f in os.listdir(wf):
            self.assertNotEqual(cc.area(f".github/workflows/{f}"), "code", f)

    def test_the_named_files_exist(self):
        root = os.path.join(HERE, "..")
        for f in sorted(cc.CI_FILES | cc.LINUX_FILES | cc.MANUAL_FILES | cc.DOCS_FILES):
            self.assertTrue(os.path.exists(os.path.join(root, f)), f)



class Reuse(unittest.TestCase):
    """A tree whose tests passed is not tested again (the CLI, in a scratch repository)."""

    def run_plan(self, passed, *extra):
        out = subprocess.run([sys.executable, os.path.join(HERE, "ci-changes.py"), "--event", "push",
                              "--passed", passed, *extra], capture_output=True, text=True, check=True).stdout
        return dict(l.split("=", 1) for l in out.splitlines())

    def test_a_passed_tree_skips_the_tests_only(self):
        with tempfile.TemporaryDirectory() as d:
            first = self.run_plan(d)
            if not first["tree"]:
                self.skipTest("no swift here: the key needs the compiler")
            self.assertEqual(first["test"], "true")
            with open(os.path.join(d, f"test-{first['tree']}"), "w") as f:
                f.write("https://example.invalid/run/1\n")
            again = self.run_plan(d)
            self.assertEqual((again["test"], again["bundle"], again["tree"]), ("false", "true", first["tree"]))
            self.assertEqual(self.run_plan(d, "--no-reuse")["test"], "true")

    def test_another_tree_is_tested(self):
        with tempfile.TemporaryDirectory() as d:
            first = self.run_plan(d)
            if not first["tree"]:
                self.skipTest("no swift here: the key needs the compiler")
            with open(os.path.join(d, "test-0000-" + first["tree"].split("-")[1]), "w") as f:
                f.write("x")
            self.assertEqual(self.run_plan(d)["test"], "true")


if __name__ == "__main__":
    unittest.main()
