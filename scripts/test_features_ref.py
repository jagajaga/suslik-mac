#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Tests for the jagajaga/suslik branch the vendored feature registry is compared with (scripts/features_ref.py) and
for scripts/check-features.sh reading both files from it, failing when it cannot. check-features.sh and
sync-features.sh run for real in a temporary copy, with a stub features.py and a fake `gh` that serves an invented
jagajaga/suslik; nothing reaches the network.
  python3 scripts/test_features_ref.py"""
import os
import shutil
import subprocess
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import features_ref  # noqa: E402

CHECK = "check-features.sh"
PLATFORM_FILES = ("features.yml", "gateway-calls-mac.txt", "gateway-calls-ios.txt")  # what check-features.sh hands features.py here

# Stands in for features.py (here and on every fake branch, so the byte-for-byte compare holds): `vendored` logs its
# arguments and prints a message worded as jagajaga/suslik's features.py words it.
STUB = '''#!/usr/bin/env python3
import os, sys
if sys.argv[1] == "vendored":
    with open(os.environ["FAKE_LOG"], "a") as f:
        f.write("vendored " + " ".join(sys.argv[2:]) + "\\n")
    if os.environ.get("FAKE_VENDORED_FAILS"):
        print("::error::vendored features.yml has circles.example_row, which jagajaga/suslik's main lacks: "
              "run scripts/sync-features.sh")
        sys.exit(1)
    print("features: the vendored copy agrees with jagajaga/suslik's main")
sys.exit(0)
'''
# `gh api ... repos/jagajaga/suslik/contents/<path>?ref=<branch>`, served from $FAKE_SUSLIK/<branch>/<path>.
GH = r'''#!/usr/bin/env bash
q=${@: -1}; q=${q#repos/jagajaga/suslik/contents/}
path=${q%%\?ref=*}; ref=${q##*\?ref=}
echo "$path@$ref" >>"$FAKE_LOG"
[ -f "$FAKE_SUSLIK/$ref/$path" ] || { echo 'gh: Not Found (HTTP 404)' >&2; exit 1; }
cat "$FAKE_SUSLIK/$ref/$path"
'''
CURL = "#!/bin/sh\nexit 22\n"  # GitHub cannot be reached any other way either


class ChooseTests(unittest.TestCase):
    def ci(self, event, base="", ref_name="", **more):
        env = {"GITHUB_ACTIONS": "true", "GITHUB_EVENT_NAME": event, "GITHUB_BASE_REF": base,
               "GITHUB_REF_NAME": ref_name}
        env.update(more)
        return features_ref.from_env(env)

    def test_pull_request_into_main_compares_with_main(self):
        self.assertEqual(self.ci("pull_request", "main", "71/merge"), "main")

    def test_pull_request_into_experimental_compares_with_experimental(self):
        self.assertEqual(self.ci("pull_request", "experimental", "71/merge"), "experimental")

    def test_unknown_base_compares_with_main(self):
        for base in ("feat/circles-example", "chore/example", "release", "experimental-sync", ""):
            self.assertEqual(self.ci("pull_request", base, "experimental"), "main", base)

    def test_push_to_experimental_compares_with_experimental(self):
        self.assertEqual(self.ci("push", "", "experimental"), "experimental")
        self.assertEqual(self.ci("workflow_dispatch", "", "experimental"), "experimental")

    def test_push_elsewhere_compares_with_main(self):
        for branch in ("chore/example", "main", "feat/circles-example"):
            self.assertEqual(self.ci("push", "", branch), "main", branch)

    def test_ci_ignores_a_ref_set_by_hand(self):
        self.assertEqual(self.ci("pull_request", "experimental", "", SUSLIK_FEATURES_REF="main"), "experimental")
        self.assertEqual(self.ci("pull_request", "main", "", SUSLIK_FEATURES_REF="experimental"), "main")

    def test_a_local_run_takes_the_ref_it_is_given(self):
        self.assertEqual(features_ref.from_env({}), "main")
        self.assertEqual(features_ref.from_env({"SUSLIK_FEATURES_REF": "experimental"}), "experimental")


class CheckFeaturesTests(unittest.TestCase):
    """check-features.sh as CI runs it, against an invented jagajaga/suslik with the branches each test gives."""

    def setUp(self):
        self.dir = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, self.dir)
        self.root = os.path.join(self.dir, "app")
        os.makedirs(os.path.join(self.root, "scripts"))
        for name in (CHECK, "sync-features.sh", "features_ref.py"):
            shutil.copy2(os.path.join(HERE, name), os.path.join(self.root, "scripts", name))
        self.write(os.path.join(self.root, "scripts", "features.py"), STUB)
        for name in PLATFORM_FILES:
            self.write(os.path.join(self.root, name), "# invented\n")
        self.bin = os.path.join(self.dir, "bin")
        os.makedirs(self.bin)
        self.write(os.path.join(self.bin, "gh"), GH)
        self.write(os.path.join(self.bin, "curl"), CURL)
        self.log = os.path.join(self.dir, "log")
        self.suslik = os.path.join(self.dir, "suslik")

    @staticmethod
    def write(path, text):
        with open(path, "w") as f:
            f.write(text)
        os.chmod(path, 0o755)

    def branches(self, *names):
        for b in names:
            os.makedirs(os.path.join(self.suslik, b, "suslik", "scripts"))
            self.write(os.path.join(self.suslik, b, "suslik", "features.yml"), "# %s's registry\n" % b)
            self.write(os.path.join(self.suslik, b, "suslik", "scripts", "features.py"), STUB)

    def run_check(self, event, base="", ref_name="", **more):
        env = {"PATH": self.bin + os.pathsep + os.environ["PATH"], "HOME": self.dir, "FAKE_LOG": self.log,
               "FAKE_SUSLIK": self.suslik, "GITHUB_ACTIONS": "true", "GITHUB_EVENT_NAME": event,
               "GITHUB_BASE_REF": base, "GITHUB_REF_NAME": ref_name,
               "GITHUB_REF": "refs/heads/" + ref_name if event == "push" else "refs/pull/71/merge"}
        env.update(more)
        p = subprocess.run(["bash", os.path.join(self.root, "scripts", CHECK)], env=env, cwd=self.dir,
                           stdout=subprocess.PIPE, stderr=subprocess.STDOUT, universal_newlines=True, timeout=60)
        try:
            with open(self.log) as f:
                log = f.read().splitlines()
        except FileNotFoundError:
            log = []
        return p.returncode, p.stdout, log

    def assertRead(self, log, ref):
        """Both files were read from `ref`, and from nothing else."""
        fetched = [line for line in log if "@" in line]
        self.assertEqual(sorted(fetched), ["suslik/features.yml@" + ref, "suslik/scripts/features.py@" + ref])

    @staticmethod
    def vendored_args(log):
        return [w for line in log if line.startswith("vendored") for w in line.split()]

    def test_pull_request_into_main_compares_with_main(self):
        self.branches("main", "experimental")
        rc, out, log = self.run_check("pull_request", "main", "71/merge")
        self.assertEqual(rc, 0, out)
        self.assertRead(log, "main")
        self.assertIn("comparing the vendored registry with jagajaga/suslik's main", out)

    def test_pull_request_into_experimental_compares_with_experimental(self):
        self.branches("main", "experimental")
        rc, out, log = self.run_check("pull_request", "experimental", "71/merge")
        self.assertEqual(rc, 0, out)
        self.assertRead(log, "experimental")
        self.assertIn("--pull-request", self.vendored_args(log))

    def test_pull_request_into_main_keeps_pull_request_rules(self):
        # this repository's default branch: jagajaga/suslik's main, as before this guard took the branch from the base
        self.branches("main", "experimental")
        rc, out, log = self.run_check("pull_request", "main", "71/merge")
        self.assertEqual(rc, 0, out)
        self.assertRead(log, "main")
        self.assertIn("--pull-request", self.vendored_args(log))

    def test_push_to_main_compares_with_main_strictly(self):
        # a push to the default branch: main, and a row main has done that this copy lacks is an error there
        self.branches("main", "experimental")
        rc, out, log = self.run_check("push", "", "main")
        self.assertEqual(rc, 0, out)
        self.assertRead(log, "main")
        self.assertNotIn("--pull-request", self.vendored_args(log))

    def test_unknown_base_compares_with_main(self):
        self.branches("main", "experimental", "feat/circles-example")
        rc, out, log = self.run_check("pull_request", "feat/circles-example", "71/merge")
        self.assertEqual(rc, 0, out)
        self.assertRead(log, "main")

    def test_push_to_experimental_compares_with_experimental(self):
        self.branches("main", "experimental")
        rc, out, log = self.run_check("push", "", "experimental")
        self.assertEqual(rc, 0, out)
        self.assertRead(log, "experimental")

    def test_a_missing_branch_fails(self):
        self.branches("main")
        for strict in ("1", "0"):  # SUSLIK_FEATURES_STRICT=0 is a local run's; CI fails all the same
            open(self.log, "w").close()
            rc, out, log = self.run_check("pull_request", "experimental", "71/merge", SUSLIK_FEATURES_STRICT=strict)
            self.assertEqual(rc, 1, out)
            self.assertIn("::error::jagajaga/suslik's experimental could not be read", out)
            self.assertNotIn("@main", "\n".join(log))  # never main instead
            self.assertFalse([line for line in log if line.startswith("vendored")], "compared with nothing")

    def test_a_local_run_may_go_on_offline(self):
        self.branches("main")
        rc, out, _ = self.run_check("", GITHUB_ACTIONS="", SUSLIK_FEATURES_REF="experimental",
                                    SUSLIK_FEATURES_STRICT="0")
        self.assertEqual(rc, 0, out)
        self.assertIn("::warning::jagajaga/suslik's experimental could not be read", out)

    def test_messages_name_the_branch_compared_with(self):
        self.branches("main", "experimental")
        rc, out, _ = self.run_check("pull_request", "experimental", "71/merge", FAKE_VENDORED_FAILS="1")
        self.assertEqual(rc, 1, out)
        self.assertIn("which jagajaga/suslik's experimental lacks: run SUSLIK_FEATURES_REF=experimental "
                      "scripts/sync-features.sh", out)
        self.assertNotIn("suslik's main", out)

    def test_features_py_differing_from_the_branch_fails(self):
        self.branches("main", "experimental")
        self.write(os.path.join(self.suslik, "experimental", "suslik", "scripts", "features.py"), STUB + "# newer\n")
        rc, out, _ = self.run_check("pull_request", "experimental", "71/merge")
        self.assertEqual(rc, 1, out)
        self.assertIn("::error::scripts/features.py differs from jagajaga/suslik's experimental", out)


if __name__ == "__main__":
    unittest.main()
