#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""scripts/ci-changes.py: what a pull request's files run on suslik-mac.
  python3 scripts/test_ci_changes.py"""
import importlib.util
import os
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("ci_changes", os.path.join(HERE, "ci-changes.py"))
cc = importlib.util.module_from_spec(spec)
spec.loader.exec_module(cc)


def plan(*files):
    return cc.plan(list(files))


class Plan(unittest.TestCase):
    def test_not_a_pull_request_runs_everything(self):
        self.assertEqual(cc.plan(None), {"test": True, "bundle": True})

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
        for f in ("scripts/notarize.sh", "scripts/sign-lib.sh", "scripts/github-release.sh", "Resources/Suslik.entitlements"):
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

    def test_every_workflow_is_classified(self):
        # A new workflow must be named in CI_FILES or MANUAL_FILES, not fall through to "code".
        wf = os.path.join(HERE, "..", ".github", "workflows")
        for f in os.listdir(wf):
            self.assertNotEqual(cc.area(f".github/workflows/{f}"), "code", f)

    def test_the_named_files_exist(self):
        root = os.path.join(HERE, "..")
        for f in sorted(cc.CI_FILES | cc.LINUX_FILES | cc.MANUAL_FILES | cc.DOCS_FILES):
            self.assertTrue(os.path.exists(os.path.join(root, f)), f)


if __name__ == "__main__":
    unittest.main()
