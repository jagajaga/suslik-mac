#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""scripts/ci-changes.py: what a pull request's files run on the Mac builder.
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
    p.pop("ios_flows")
    return p


def ios_plan(*files):
    return cc.plan(list(files))["ios"]


class Plan(unittest.TestCase):
    def test_not_a_pull_request_runs_everything(self):
        self.assertEqual(cc.plan(None, "workflow_dispatch"), {"test": True, "bundle": True, "ios": True, "ios_test": True,
                                                                  "ios_flows": True})

    def test_main_boots_no_simulator(self):
        self.assertEqual(cc.plan(None, "push"), {"test": True, "bundle": True, "ios": True, "ios_test": False,
                                                      "ios_flows": False})

    def test_docs_only_runs_nothing_on_the_mac(self):
        self.assertEqual(plan("README.md", "docs/PUBLISHING.md", "Vendor/TelegramUI/README.md", "LICENSE"),
                         {"test": False, "bundle": False})

    def test_the_mac_apps_code_runs_the_tests_and_its_release(self):
        # A pull request builds the release main will publish when it changes the Mac app (shared code included).
        for f in ("Sources/SuslikKit/Store.swift", "Sources/SuslikUI/ChatRow.swift", "Sources/Suslik/ChatView.swift"):
            self.assertEqual(plan(f), {"test": True, "bundle": True}, f)

    def test_the_tests_alone_build_no_release(self):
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
        self.assertEqual(plan("scripts/strings.sh"), {"test": True, "bundle": True})
        self.assertEqual(plan("something-new.txt"), {"test": True, "bundle": True})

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

    def test_the_key_flows_run_where_they_go_through(self):
        for f in ("iOS/App/SettingsScreen.swift", "iOS/Flows/SecretKeyFlows.swift", "scripts/ios-flows.sh",
                  "Sources/SuslikUI/ConnectionsSettings.swift", "Sources/SuslikUI/ConnectionsExtension.swift",
                  "Sources/SuslikUI/SecretsPieces.swift", "Sources/SuslikKit/Extensions.swift", "Sources/SuslikKit/DemoSecrets.swift",
                  "Sources/SuslikKit/Resources/connect/catalog.json", ".github/workflows/ci.yml"):
            self.assertTrue(cc.plan([f])["ios_flows"], f)
        for f in ("Sources/SuslikKit/Store.swift", "Sources/SuslikUI/ChatRow.swift", "Sources/Suslik/ChatView.swift", "README.md"):
            self.assertFalse(cc.plan([f])["ios_flows"], f)
        # The flows' script is the iPhone's own: nothing of the Mac's runs for it.
        self.assertEqual(plan("scripts/ios-flows.sh"), {"test": False, "bundle": False})

    def test_the_pictures_and_the_runners_scripts_run_nothing(self):
        for f in ("scripts/ios-shots.sh", ".github/workflows/ios-nightly.yml", "scripts/runner/job-hook.sh",
                  "scripts/runner/watchdog.sh", "scripts/runner/setup.sh"):
            self.assertEqual(cc.plan([f]), {"test": False, "bundle": False, "ios": False, "ios_test": False,
                                           "ios_flows": False}, f)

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


class Kept(unittest.TestCase):
    """A scratch repository with this script: kept test results and releases by tree (needs swift for the key)."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.repo = os.path.join(self.tmp.name, "repo")
        os.makedirs(os.path.join(self.repo, "scripts"))
        with open(os.path.join(HERE, "ci-changes.py")) as src, open(os.path.join(self.repo, "scripts", "ci-changes.py"), "w") as dst:
            dst.write(src.read())
        self.passed = os.path.join(self.tmp.name, "passed")
        self.releases = os.path.join(self.tmp.name, "releases")
        os.makedirs(self.passed)
        self.git("init", "-q")
        self.commit("Sources/SuslikKit/A.swift", "let a = 1\n")

    def tearDown(self):
        self.tmp.cleanup()

    def git(self, *args):
        return subprocess.run(["git", "-C", self.repo, "-c", "user.email=ci@example.invalid", "-c", "user.name=ci", *args],
                              capture_output=True, text=True, check=True).stdout.strip()

    def commit(self, path, text):
        full = os.path.join(self.repo, path)
        os.makedirs(os.path.dirname(full), exist_ok=True)
        with open(full, "w") as f:
            f.write(text)
        self.git("add", "-A")
        self.git("commit", "-q", "-m", path)

    def run_plan(self, *extra, event="push"):
        out = subprocess.run([sys.executable, os.path.join(self.repo, "scripts", "ci-changes.py"), "--event", event,
                              "--passed", self.passed, "--releases", self.releases, *extra],
                             capture_output=True, text=True, check=True).stdout
        p = dict(l.split("=", 1) for l in out.splitlines())
        if not p["tree"]:
            self.skipTest("no swift here: the key needs the compiler")
        return p

    def mark(self, tree):
        with open(os.path.join(self.passed, f"test-{tree}"), "w") as f:
            f.write("https://example.invalid/run/1\n")

    def test_a_docs_commit_on_a_passed_parent_is_not_tested(self):
        first = self.run_plan()
        self.mark(first["tree"])
        self.commit("docs/NOTES.md", "notes\n")
        second = self.run_plan()
        self.assertNotEqual(second["tree"], first["tree"])
        self.assertEqual(second["test"], "false")
        self.assertTrue(os.path.exists(os.path.join(self.passed, f"test-{second['tree']}")), "the mark is inherited")

    def test_a_code_commit_on_a_passed_parent_is_tested(self):
        self.mark(self.run_plan()["tree"])
        self.commit("Sources/SuslikKit/A.swift", "let a = 2\n")
        self.assertEqual(self.run_plan()["test"], "true")

    def test_a_docs_commit_on_an_untested_parent_is_tested(self):
        self.run_plan()
        self.commit("docs/NOTES.md", "notes\n")
        self.assertEqual(self.run_plan()["test"], "true")

    def keep_release(self, tree, version, files=("Suslik.zip", "Suslik.dmg")):
        d = os.path.join(self.releases, tree)
        os.makedirs(d)
        for name in files:
            with open(os.path.join(d, name), "wb") as f:
                f.write(b"data")
        with open(os.path.join(d, "meta"), "w") as f:
            f.write(f"version={version}\nbuild=20990101000000\nrun=https://example.invalid/run/2\n")
        return d

    def test_a_kept_release_of_the_next_version_is_not_built_again(self):
        tree = self.run_plan("--version", "2.1.9")["tree"]
        d = self.keep_release(tree, "2.1.9")
        p = self.run_plan("--version", "2.1.9")
        self.assertEqual((p["bundle"], p["release"]), ("false", d))
        self.assertEqual(self.run_plan("--version", "2.1.9", event="pull_request")["bundle"], "false")

    def test_a_kept_release_without_its_disk_image_is_built_again(self):
        tree = self.run_plan("--version", "2.1.9")["tree"]
        self.keep_release(tree, "2.1.9", files=("Suslik.zip",))
        p = self.run_plan("--version", "2.1.9")
        self.assertEqual((p["bundle"], p["release"]), ("true", ""))

    def test_a_kept_release_of_another_version_is_built_again(self):
        tree = self.run_plan("--version", "2.1.9")["tree"]
        self.keep_release(tree, "2.1.9")
        p = self.run_plan("--version", "2.1.10")
        self.assertEqual((p["bundle"], p["release"]), ("true", ""))
        self.assertEqual(self.run_plan("--version", "2.1.9", "--no-reuse")["bundle"], "true")

    def test_a_pull_request_builds_its_release_only_when_it_changes_the_mac_app(self):
        # Docs, the guards, the iPhone app alone: no release build on any push of it (main builds it once merged).
        base = self.git("rev-parse", "HEAD")
        self.commit("docs/NOTES.md", "notes\n")
        self.commit("features.yml", "features: []\n")
        self.commit("iOS/App/Screen.swift", "// the iPhone's\n")
        p = self.run_plan("--base", base, "--version", "2.1.9", event="pull_request")
        self.assertEqual((p["bundle"], p["test"], p["ios"]), ("false", "false", "true"))
        self.commit("Sources/Suslik/ChatView.swift", "// the Mac's\n")
        p = self.run_plan("--base", base, "--version", "2.1.9", event="pull_request")
        self.assertEqual((p["bundle"], p["test"]), ("true", "true"))


if __name__ == "__main__":
    unittest.main()
