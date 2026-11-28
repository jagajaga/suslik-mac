#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""scripts/log-mask.sh: xcodebuild's error lines reach the public run log with no home or temporary folder in them."""
import os
import subprocess
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
HOME = "/Users/someone"
TMP = "/var/folders/ab/cd123/T/"
RUNNER_TEMP = "/opt/runners/one/_work/_temp"


def mask(text, **env):
    e = {"PATH": os.environ.get("PATH", "/usr/bin:/bin"), "HOME": HOME, "TMPDIR": TMP, "RUNNER_TEMP": RUNNER_TEMP, **env}
    return subprocess.run(["/bin/bash", "-c", f'. "{HERE}/log-mask.sh"; mask'], input=text, env=e,
                          capture_output=True, text=True, check=True).stdout


class LogMaskTest(unittest.TestCase):
    def test_home_and_temp_folders_are_masked(self):
        out = mask(f"error: no key at {HOME}/.signing/key.p8\n"
                   f"{TMP}suslik-ios-archive.x1/derived/a.swift:3: error: x\n"
                   f"/private{TMP}suslik-ios-archive.x1/out: error: y\n"
                   f"{RUNNER_TEMP}/build.log: error: z\n")
        self.assertEqual(out, "error: no key at ~/.signing/key.p8\n"
                              "$TMPDIR/suslik-ios-archive.x1/derived/a.swift:3: error: x\n"
                              "$TMPDIR/suslik-ios-archive.x1/out: error: y\n"
                              "$TMPDIR/build.log: error: z\n")
        for leak in (HOME, "/var/folders", RUNNER_TEMP, "someone"):
            self.assertNotIn(leak, out)

    def test_other_lines_and_a_last_line_without_newline_are_kept(self):
        self.assertEqual(mask("** EXPORT FAILED **\n  spaced  \t line"), "** EXPORT FAILED **\n  spaced  \t line\n")

    def test_unset_or_root_values_mask_nothing(self):
        self.assertEqual(mask("/private/x /Users/a/b\n", HOME="/", TMPDIR="", RUNNER_TEMP=""), "/private/x /Users/a/b\n")


if __name__ == "__main__":
    unittest.main()
