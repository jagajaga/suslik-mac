#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""scripts/ios-testflight.sh builds nothing unless ios-signing.py passed and printed exactly a SHA-1 and a uuid.

Runs anywhere, the Mac builder's guards job too (the signing user's own account), so the script must never reach a
real keychain, search list, `defaults` or Xcode. It runs a copy, in a temporary ROOT, with:
- PATH set to one temporary folder and nothing else: fakes for every Apple and network tool, which log their
  arguments, and links to a short list of basics; checked with `command -v` before every run, or the test aborts;
- the line that puts /usr/bin first replaced by `:`, and no /usr/bin or /bin/ left anywhere in the copy;
- HOME, TMPDIR, ASC_ENV and SIGNING_ENV inside the temporary folder; a fake ios-signing.py; invented values only.
"""
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import unittest

# Only a bound on a hung script (they run against fakes, nothing waits): a swapping CI Mac took over 60 s to
# run a script of this kind (2026-12-13), so it is generous.
HANG = 600

HERE = os.path.dirname(os.path.abspath(__file__))
SCRIPT = os.path.join(HERE, "ios-testflight.sh")
PATH_LINE = 'export PATH="/usr/bin:/bin:/usr/sbin:/sbin:$PATH"'
FAKED = ("security", "defaults", "xcodebuild", "xcrun", "codesign", "launchctl", "sudo", "openssl", "curl", "git",
         "mktemp")
BASICS = ("bash", "python3", "cat", "tr", "grep", "sed", "tail", "cut", "dirname", "rm", "id", "env")
BUNDLE = "test.invalid.app"
SHA1 = "A" * 40
UUID = "00000000-0000-4000-8000-000000000001"
GOOD = f"IOS_SIGN_IDENTITY={SHA1}\nIOS_PROFILE_UUID={UUID}\n"
SAVED = "/invented/login.keychain-db /invented/other.keychain-db"
BUILD = "1234567"

# Every fake logs one JSON line: [tool, args...].
LOGGER = f"""#!{sys.executable}
import json, os, sys
with open(os.environ["FAKE_LOG"], "a") as f:
    f.write(json.dumps([os.path.basename(sys.argv[0])] + sys.argv[1:]) + "\\n")
"""
FAKES = {
    # The search list lives in a file: `-s` saves it, a bare listing prints it (quoted, as security does).
    "security": LOGGER + """
state = os.environ["FAKE_STATE"]
a = sys.argv[1:]
if a[:1] == ["list-keychains"]:
    if "-s" in a:
        open(state, "w").write(" ".join(a[a.index("-s") + 1:]))
    else:
        for k in open(state).read().split():
            print(f'    "{k}"')
""",
    "xcodebuild": LOGGER + """
a = sys.argv[1:]
if "-exportOptionsPlist" in a:
    with open(os.environ["FAKE_LOG"], "a") as f:
        f.write(json.dumps(["export.plist", open(a[a.index("-exportOptionsPlist") + 1]).read()]) + "\\n")
print("** SUCCEEDED **")
""",
    # BSD mktemp's `-d -t prefix`, on any system.
    "mktemp": LOGGER + """
import tempfile
a = sys.argv[1:]
assert a[:2] == ["-d", "-t"], a
print(tempfile.mkdtemp(prefix=a[2] + ".", dir=os.environ["TMPDIR"]))
""",
}
# The helper the copy runs in place of ios-signing.py: logs its arguments, prints and exits as the case says.
HELPER = """import json, os, sys
with open(os.environ["FAKE_LOG"], "a") as f:
    f.write(json.dumps(["ios-signing.py"] + sys.argv[1:]) + "\\n")
sys.stdout.write(open(os.environ["FAKE_HELPER_OUT"]).read())
sys.exit(int(os.environ["FAKE_HELPER_EXIT"]))
"""


def read_text(path):
    with open(path) as f:
        return f.read()


class Aborted(BaseException):
    """The sandbox is not tight: stop before the script starts."""


def copy_of_script():
    """The script as the test runs it: no PATH change, the invented app id, no comment, no system path."""
    lines = read_text(SCRIPT).split("\n")
    if [line.strip() for line in lines].count(PATH_LINE) != 1:
        raise Aborted("the PATH line is not there exactly once")
    if sum(1 for line in lines if line.startswith("BUNDLE_ID=")) != 1:
        raise Aborted("the BUNDLE_ID line is not there exactly once")
    out = []
    for line in lines:
        if line.strip() == PATH_LINE:
            line = ":"
        elif line.startswith("BUNDLE_ID="):
            line = f"BUNDLE_ID={BUNDLE}"
        elif line.lstrip().startswith("#"):
            continue
        out.append(line)
    text = "\n".join(out)
    if "/usr/bin" in text or "/bin/" in text:
        raise Aborted("a system path is left in the copy")
    return text


class TestflightTest(unittest.TestCase):
    def setUp(self):
        self.tmp = os.path.realpath(tempfile.mkdtemp(prefix="ios-testflight-test."))
        self.addCleanup(shutil.rmtree, self.tmp)
        t = lambda *p: os.path.join(self.tmp, *p)
        self.bin, self.root, self.home, self.tmpdir = t("bin"), t("root"), t("home"), t("tmp")
        for d in (self.bin, os.path.join(self.root, "scripts"), self.home, self.tmpdir, t("signing")):
            os.makedirs(d)
        self.log, self.state = t("fake.log"), t("search-list")
        self.kc = t("invented.keychain-db")
        with open(self.state, "w") as f:
            f.write(SAVED)
        for tool in FAKED:
            with open(os.path.join(self.bin, tool), "w") as f:
                f.write(FAKES.get(tool, LOGGER))
            os.chmod(os.path.join(self.bin, tool), 0o755)
        for tool in BASICS:
            real = shutil.which(tool)
            self.assertTrue(real, tool)
            os.symlink(real, os.path.join(self.bin, tool))
        self.copy = os.path.join(self.root, "scripts", "ios-testflight.sh")
        with open(self.copy, "w") as f:
            f.write(copy_of_script())
        shutil.copy(os.path.join(HERE, "log-mask.sh"), os.path.join(self.root, "scripts"))
        with open(os.path.join(self.root, "scripts", "ios-signing.py"), "w") as f:
            f.write(HELPER)
        with open(t("kcpass"), "w") as f:
            f.write("invented-password\n")
        self.asc_env, self.sign_env = t("signing", "asc.env"), t("signing", "signing.env")
        self.write_env()
        with open(self.sign_env, "w") as f:
            f.write(f"SIGNING_KEYCHAIN={self.kc}\nSIGNING_KEYCHAIN_PASSWORD_FILE={t('kcpass')}\n")

    def write_env(self, extra=""):
        with open(self.asc_env, "w") as f:
            f.write(f"ASC_KEY_ID=KEY0000000\nASC_ISSUER_ID=00000000-0000-4000-8000-0000000000ff\n"
                    f"ASC_KEY_PATH={self.tmp}/key.p8\nAPPLE_TEAM_ID=TEAM000000\n{extra}")

    def env(self, out, code):
        helper_out = os.path.join(self.tmp, "helper.out")
        with open(helper_out, "w") as f:
            f.write(out)
        return {"PATH": self.bin, "HOME": self.home, "TMPDIR": self.tmpdir, "ASC_ENV": self.asc_env,
                "SIGNING_ENV": self.sign_env, "IOS_TESTFLIGHT_IN_SESSION": "1", "FAKE_LOG": self.log,
                "FAKE_STATE": self.state, "FAKE_HELPER_OUT": helper_out, "FAKE_HELPER_EXIT": str(code)}

    def refuse_unless_sandboxed(self, env):
        """Every tool the script may call resolves inside the fake folder, or nothing runs."""
        probe = ('for t in "$@"; do p=$(command -v "$t") || exit 1; case "$p" in "$FAKE_BIN"/*) ;; *) exit 1;; esac; done')
        r = subprocess.run([os.path.join(self.bin, "bash"), "-c", probe, "probe", *FAKED, *BASICS],
                           env={**env, "FAKE_BIN": self.bin}, capture_output=True, text=True)
        if r.returncode != 0:
            raise Aborted("a tool resolves outside the fake folder")
        if env["PATH"] != self.bin:
            raise Aborted("PATH is not the fake folder alone")

    def go(self, out=GOOD, code=0):
        env = self.env(out, code)
        self.refuse_unless_sandboxed(env)
        r = subprocess.run([os.path.join(self.bin, "bash"), self.copy, BUILD], env=env, cwd=self.tmp,
                           capture_output=True, text=True, timeout=HANG)
        self.calls = []
        if os.path.exists(self.log):
            with open(self.log) as f:
                self.calls = [json.loads(line) for line in f]
        self.assert_search_list_restored()
        return r

    def assert_search_list_restored(self):
        sec = [c[1:] for c in self.calls if c[0] == "security"]
        self.assertEqual(sec[0], ["list-keychains", "-d", "user"], sec)
        self.assertIn(["unlock-keychain", "-p", "invented-password", self.kc], sec)
        sets = [c for c in sec if c[:1] == ["list-keychains"] and "-s" in c]
        self.assertEqual(sets[0], ["list-keychains", "-d", "user", "-s", self.kc, *SAVED.split()])
        self.assertEqual(sets[-1], ["list-keychains", "-d", "user", "-s", *SAVED.split()], "the trap restores the list")
        self.assertEqual(sec[-1], ["lock-keychain", self.kc])
        with open(self.state) as f:
            self.assertEqual(f.read(), SAVED)

    def stopped(self, r):
        self.assertEqual(r.returncode, 3, r.stderr)
        self.assertIn("ios-testflight: signing check failed", r.stderr)
        self.assertNotIn("xcodebuild", [c[0] for c in self.calls], "nothing is built")
        for root, dirs, files in os.walk(self.tmp):
            self.assertNotIn("pwned", files + dirs)
        self.assertFalse(os.path.exists(os.path.join(HERE, "pwned")))

    def test_all_good_signs_with_the_printed_values(self):
        r = self.go()
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn(["ios-signing.py", "--keychain", self.kc, "--bundle-id", BUNDLE], self.calls)
        archive, export = [c for c in self.calls if c[0] == "xcodebuild"]
        self.assertIn("archive", archive)
        for arg in (f"CODE_SIGN_IDENTITY={SHA1}", f"SUSLIK_APP_PROFILE={UUID}", "CODE_SIGN_STYLE=Manual",
                    f"CURRENT_PROJECT_VERSION={BUILD}"):
            self.assertIn(arg, archive)
        self.assertFalse(any(arg.startswith("PROVISIONING_PROFILE") for arg in archive))
        with open(os.path.join(HERE, "..", "iOS", "Suslik.xcodeproj", "project.pbxproj")) as f:
            configs = f.read().split("isa = XCBuildConfiguration;")
        mapped = [c.split("};", 1)[0] for c in configs if "PROVISIONING_PROFILE_SPECIFIER" in c]
        self.assertEqual(len(mapped), 1)
        self.assertIn('PROVISIONING_PROFILE_SPECIFIER = "$(SUSLIK_APP_PROFILE)";', mapped[0])
        self.assertIn('PRODUCT_NAME = Suslik;', mapped[0])
        self.assertIn("-exportArchive", export)
        plist = [c[1] for c in self.calls if c[0] == "export.plist"][0]
        self.assertIn(f"<key>signingCertificate</key><string>{SHA1}</string>", plist)
        self.assertIn(f"<dict><key>{BUNDLE}</key><string>{UUID}</string></dict>", plist)
        self.assertIn(f"profile {UUID}", r.stdout)

    def test_replacement_profile_is_checked_by_exact_name_without_fallback(self):
        name = "Replacement Push *"
        self.write_env(f"ASC_IOS_PROFILE_NAME='{name}'\n")
        self.stopped(self.go(out="", code=3))
        checks = [c for c in self.calls if c[0] == "ios-signing.py"]
        self.assertEqual(checks, [["ios-signing.py", "--keychain", self.kc, "--bundle-id", BUNDLE,
                                   f"--profile-name={name}"]])

    def test_helper_failure_with_old_values_in_the_env_files_builds_nothing(self):
        self.write_env(f"IOS_SIGN_IDENTITY={'B' * 40}\nIOS_PROFILE_UUID={UUID}\nIOS_PROFILE_NAME=old\n")
        for code in (3, 1):
            with self.subTest(code=code):
                os.path.exists(self.log) and os.remove(self.log)
                self.stopped(self.go(out="", code=code))

    def test_bad_helper_output_builds_nothing(self):
        cases = {
            "nothing": "",
            "one line": f"IOS_SIGN_IDENTITY={SHA1}\n",
            "three lines": GOOD + "IOS_PROFILE_NAME=x\n",
            "swapped": f"IOS_PROFILE_UUID={UUID}\nIOS_SIGN_IDENTITY={SHA1}\n",
            "shell in the uuid": f"IOS_SIGN_IDENTITY={SHA1}\nIOS_PROFILE_UUID=$(touch pwned)\n",
            "shell after the uuid": f"IOS_SIGN_IDENTITY={SHA1}\nIOS_PROFILE_UUID={UUID};touch pwned\n",
            "shell in the identity": f"IOS_SIGN_IDENTITY=`touch pwned`\nIOS_PROFILE_UUID={UUID}\n",
            "short identity": f"IOS_SIGN_IDENTITY={SHA1[:39]}\nIOS_PROFILE_UUID={UUID}\n",
            "lowercase identity": f"IOS_SIGN_IDENTITY={SHA1.lower()}\nIOS_PROFILE_UUID={UUID}\n",
            "space before": f" IOS_SIGN_IDENTITY={SHA1}\nIOS_PROFILE_UUID={UUID}\n",
            "uuid with a path": f"IOS_SIGN_IDENTITY={SHA1}\nIOS_PROFILE_UUID=../{UUID}\n",
            "uuid too long": f"IOS_SIGN_IDENTITY={SHA1}\nIOS_PROFILE_UUID={UUID}0\n",
        }
        for name, out in cases.items():
            with self.subTest(name):
                os.path.exists(self.log) and os.remove(self.log)
                self.stopped(self.go(out=out, code=0))

    def test_empty_search_list_is_restored_through_defaults(self):
        with open(self.state, "w") as f:
            f.write("")
        env = self.env(GOOD, 3)
        self.refuse_unless_sandboxed(env)
        r = subprocess.run([os.path.join(self.bin, "bash"), self.copy, BUILD], env=env, cwd=self.tmp,
                           capture_output=True, text=True, timeout=HANG)
        self.assertEqual(r.returncode, 3, r.stderr)
        with open(self.log) as f:
            calls = [json.loads(line) for line in f]
        self.assertIn(["defaults", "delete", "com.apple.security", "DLDBSearchList"], calls)
        self.assertEqual(calls[-1], ["security", "lock-keychain", self.kc])

    def test_the_text(self):
        text = read_text(SCRIPT)
        self.assertIsNone(re.search(r"\beval\b", text), "the helper's output is never run as shell")
        for word in ("-allowProvisioningUpdates", "keychain-password-file", "IOS_PROFILE_NAME=", "return 1"):
            self.assertNotIn(word, text)
        self.assertEqual(len(re.findall(r"^BUNDLE_ID=", text, re.M)), 1)
        self.assertNotIn("me.jagajaga.suslik.ios</key>", text, "the export uses BUNDLE_ID")

    def test_the_sandbox_aborts_when_a_tool_resolves_outside_it(self):
        os.remove(os.path.join(self.bin, "security"))
        with self.assertRaises(Aborted):
            self.refuse_unless_sandboxed(self.env(GOOD, 0))


if __name__ == "__main__":
    unittest.main()
