#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""scripts/ios-signing.py only reads: every check that fails stops with exit 3, one plain line and nothing changed.

Runs anywhere, the Mac builder's guards job too, so nothing here may reach a real keychain, profile or Apple's API:
PATH is one temporary folder of fakes; `urllib.request.urlopen` is a fake that refuses any request the case does not
list; `subprocess.run` is a recorder that refuses any program not in that folder and answers for it; the account's
home (`pwd.getpwuid`) is a temporary folder. Every value is invented.
"""
import base64
import contextlib
import datetime
import hashlib
import importlib.util
import io
import json
import os
import plistlib
import pwd
import shutil
import subprocess
import sys
import tempfile
import unittest
import urllib.error
import urllib.parse
import urllib.request
from unittest import mock

HERE = os.path.dirname(os.path.abspath(__file__))
SCRIPT = os.path.join(HERE, "ios-signing.py")
REAL_RUN = subprocess.run

TEAM = "TEAM000000"
BUNDLE = "test.invalid.app"
BUNDLE_RES = "BUNDLE0001"
CERT_RES, CERT2_RES = "CERT000001", "CERT000002"
PROFILE_RES = "PROFILE001"
NAME = "Test Profile Name"
UUID = "00000000-0000-4000-8000-000000000001"
CERT_DER, CERT2_DER = b"invented certificate one", b"invented certificate two"
SHA1, SHA1_2 = (hashlib.sha1(d).hexdigest().upper() for d in (CERT_DER, CERT2_DER))
PROFILE_BYTES = b"invented signed profile " + TEAM.encode()
APPLE_TEXT = "SECRET-APPLE-DETAIL"
# Strings that must never reach the log: ids, the home folder and Apple's own words.
PRIVATE = [TEAM, BUNDLE, BUNDLE_RES, CERT_RES, CERT2_RES, PROFILE_RES, UUID, SHA1, SHA1_2, APPLE_TEXT, "Traceback"]
FAKED = ("security", "openssl", "defaults", "xcodebuild", "xcrun", "codesign", "curl", "git")
PASS_DAYS = datetime.timedelta(days=30, hours=1)
SHORT_DAYS = datetime.timedelta(days=29, hours=23)


def read_text(path):
    with open(path) as f:
        return f.read()


class Refused(BaseException):
    """Raised by the fakes on anything outside the case; a BaseException, so the script's catch-all cannot hide it."""


def load():
    spec = importlib.util.spec_from_file_location("ios_signing", SCRIPT)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def iso(delta):
    return (datetime.datetime.now(datetime.timezone.utc) + delta).strftime("%Y-%m-%dT%H:%M:%S.000+00:00")


def cert(res, der, left=datetime.timedelta(days=300)):
    return {"id": res, "type": "certificates",
            "attributes": {"certificateContent": base64.b64encode(der).decode(), "expirationDate": iso(left)}}


def profile(**over):
    a = {"name": NAME, "profileType": "IOS_APP_STORE", "profileState": "ACTIVE", "uuid": UUID,
         "expirationDate": iso(datetime.timedelta(days=300)), "profileContent": base64.b64encode(PROFILE_BYTES).decode()}
    a.update(over.pop("attributes", {}))
    p = {"id": PROFILE_RES, "type": "profiles", "attributes": a,
         "relationships": {"bundleId": {"data": {"type": "bundleIds", "id": BUNDLE_RES}},
                           "certificates": {"data": [{"type": "certificates", "id": CERT_RES}]}}}
    p["relationships"].update(over.pop("relationships", {}))
    return p


def identities(*sha1s):
    lines = [f'  {i}) {s} "Apple Distribution: Invented ({TEAM})"' for i, s in enumerate(sha1s, 1)]
    return "\n".join(lines + [f"     {len(sha1s)} valid identities found"]) + "\n"


def decoded(aps="production"):
    ent = {"application-identifier": f"{TEAM}.{BUNDLE}"}
    if aps:
        ent["aps-environment"] = aps
    return plistlib.dumps({"UUID": UUID, "Entitlements": ent})


class Reply:
    def __init__(self, body):
        self.body = json.dumps(body).encode()

    def read(self):
        return self.body

    def __enter__(self):
        return self

    def __exit__(self, *a):
        return False


class SigningTest(unittest.TestCase):
    def setUp(self):
        self.tmp = os.path.realpath(tempfile.mkdtemp(prefix="ios-signing-test."))
        self.addCleanup(shutil.rmtree, self.tmp)
        self.bin = os.path.join(self.tmp, "bin")
        self.home = os.path.join(self.tmp, "home")
        os.makedirs(self.bin)
        os.makedirs(self.home)
        os.makedirs(os.path.join(self.tmp, "not-the-account-home"))
        for tool in FAKED:   # present so PATH resolves to them; the recorder answers in their place
            path = os.path.join(self.bin, tool)
            with open(path, "w") as f:
                f.write("#!/bin/sh\necho 'fake: not to be run' >&2\nexit 99\n")
            os.chmod(path, 0o755)
        self.mod = load()
        self.requests_push = self.mod.requests_push
        self.mod.requests_push = lambda: True
        self.mod.OPENSSL = (os.path.join(self.bin, "openssl"),)
        self.requests, self.runs, self.refusals = [], [], []
        # The scripted world, each case changes a part of it.
        self.api = {
            "/bundleIds": {"data": [{"id": BUNDLE_RES, "attributes": {"identifier": BUNDLE}}], "links": {"self": "x"}},
            f"/bundleIds/{BUNDLE_RES}/bundleIdCapabilities": {"data": [{"attributes": {"capabilityType": "PUSH_NOTIFICATIONS"}}]},
            "/certificates": {"data": [cert(CERT_RES, CERT_DER)]},
            "/profiles": {"data": [profile()]},
        }
        self.find_identity = (0, identities(SHA1))
        self.roots = (0, b"test roots")
        self.cms = (0, decoded())
        self.install(PROFILE_BYTES)

    # -- the fakes ------------------------------------------------------------------------------------------------
    def fake_urlopen(self, req, timeout=None):
        url = urllib.parse.urlsplit(req.full_url)
        self.requests.append((req.get_method(), url.path))
        prefix = "/v1"
        if url.scheme != "https" or url.netloc != "api.appstoreconnect.apple.com" or not url.path.startswith(prefix):
            self.refusals.append(req.full_url)
            raise Refused(req.full_url)
        path = url.path[len(prefix):]
        if req.get_method() != "GET" or path not in self.api:
            self.refusals.append(f"{req.get_method()} {path}")
            raise Refused(path)
        if path.endswith("/bundleIdCapabilities") and url.query:
            self.refusals.append("unsupported capability query")
            raise Refused(path)
        reply = self.api[path]
        if isinstance(reply, BaseException):
            raise reply
        return Reply(reply)

    def fake_run(self, argv, **kw):
        tool = shutil.which(argv[0], path=self.bin)
        if not tool or os.path.dirname(os.path.realpath(tool)) != self.bin:
            self.refusals.append(argv[0])
            raise Refused(argv[0])
        self.runs.append(list(argv))
        name = os.path.basename(argv[0])
        text = kw.get("text")

        def done(code, out):
            if isinstance(out, str) and not text:
                out = out.encode()
            elif isinstance(out, bytes) and text:
                out = out.decode()
            if kw.get("check") and code:
                raise subprocess.CalledProcessError(code, argv)
            return subprocess.CompletedProcess(argv, code, out, "" if text else b"")

        if name == "openssl" and argv[1:3] == ["dgst", "-sha256"]:
            return done(0, bytes([0x30, 6, 2, 1, 1, 2, 1, 1]))   # a DER ECDSA signature: r = s = 1
        if name == "security" and argv[1] == "find-identity":
            return done(*self.find_identity)
        if name == "security" and argv[1:] == ["find-certificate", "-a", "-p",
                                              "/System/Library/Keychains/SystemRootCertificates.keychain"]:
            return done(*self.roots)
        if name == "openssl" and argv[1:8] == ["cms", "-verify", "-purpose", "any", "-inform", "DER", "-in"]:
            self.assertEqual(argv[9:], ["-CAfile", "/dev/stdin"])
            self.assertEqual(kw["input"], self.roots[1])
            return done(*self.cms)
        self.refusals.append(" ".join(argv[:2]))
        raise Refused(" ".join(argv[:2]))

    def install(self, data, folder="Library/Developer/Xcode/UserData/Provisioning Profiles"):
        d = os.path.join(self.home, folder)
        os.makedirs(d, exist_ok=True)
        with open(os.path.join(d, UUID + ".mobileprovision"), "wb") as f:
            f.write(data)

    def remove(self, folder="Library/Developer/Xcode/UserData/Provisioning Profiles"):
        os.remove(os.path.join(self.home, folder, UUID + ".mobileprovision"))

    def snapshot(self):
        out = {}
        for root, dirs, files in os.walk(self.tmp):
            for n in dirs + files:
                p = os.path.join(root, n)
                st = os.lstat(p)
                data = None
                if os.path.isfile(p):
                    with open(p, "rb") as f:
                        data = f.read()
                out[p] = (st.st_mode, st.st_size, st.st_mtime_ns, data)
        return out

    # -- running it ---------------------------------------------------------------------------------------------------
    def sandbox(self):
        # $HOME is not the account's home: the script must look where Xcode does (pwd), so a profile only under
        # $HOME would not count.
        env = {"PATH": self.bin, "HOME": os.path.join(self.tmp, "not-the-account-home"), "TMPDIR": self.tmp, "ASC_KEY_ID": "KEY0000000",
               "ASC_ISSUER_ID": "00000000-0000-4000-8000-0000000000ff", "ASC_KEY_PATH": os.path.join(self.tmp, "key.p8")}
        account = pwd.struct_passwd(("someone", "*", os.getuid(), os.getgid(), "", self.home, "/bin/false"))
        stack = contextlib.ExitStack()
        stack.enter_context(mock.patch.dict(os.environ, env, clear=True))
        stack.enter_context(mock.patch.object(urllib.request, "urlopen", self.fake_urlopen))
        stack.enter_context(mock.patch.object(subprocess, "run", self.fake_run))
        stack.enter_context(mock.patch.object(pwd, "getpwuid", lambda uid: account))
        return stack

    def go(self, *extra):
        argv = ["ios-signing.py", "--keychain", os.path.join(self.tmp, "invented.keychain-db"), "--bundle-id", BUNDLE,
                "--profile-name", NAME, *extra]
        before = self.snapshot()
        out, err = io.StringIO(), io.StringIO()
        code = 0
        with self.sandbox():
            for path in self.mod.profile_paths(UUID):   # the script looks only inside the temporary home
                assert path.startswith(self.home + os.sep), "a profile path is outside the test's folder: abort"
            with mock.patch.object(sys, "argv", argv), contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
                try:
                    self.mod.main()
                except SystemExit as e:
                    code = e.code
        self.assertEqual(self.refusals, [], "something outside the case was reached")
        self.assertEqual(before, self.snapshot(), "a file changed")
        self.assertTrue(all(m == "GET" for m, _ in self.requests), self.requests)
        return code, out.getvalue(), err.getvalue()

    def stops(self, item, reason=""):
        code, out, err = self.go()
        self.assertEqual(code, 3, err)
        self.assertEqual(out, "")
        self.assertEqual(len(err.splitlines()), 1, err)
        self.assertTrue(err.startswith(f"ios-signing: {item}: "), err)
        self.assertIn(reason, err)
        self.assertTrue(err.rstrip("\n").endswith("; nothing was changed"), err)
        for private in PRIVATE + [self.tmp]:
            self.assertNotIn(private, err)
        return err

    def passes(self):
        code, out, err = self.go()
        self.assertEqual((code, err), (0, ""))
        self.assertEqual(out, f"IOS_SIGN_IDENTITY={SHA1}\nIOS_PROFILE_UUID={UUID}\n")

    # -- all good -----------------------------------------------------------------------------------------------------
    def test_all_good_reads_only_and_prints_two_lines(self):
        self.passes()
        self.assertEqual([m for m, _ in self.requests], ["GET"] * 4)
        self.assertEqual([r[1] for r in self.runs], ["dgst", "find-identity", "find-certificate", "cms"])
        self.assertIn("-v", self.runs[1])
        xcode = os.path.join(self.home, "Library/Developer/Xcode/UserData/Provisioning Profiles", UUID + ".mobileprovision")
        self.assertEqual(self.runs[3][8], xcode)

    def test_an_identical_copy_in_the_old_folder_passes(self):
        self.install(PROFILE_BYTES, "Library/MobileDevice/Provisioning Profiles")
        self.passes()

    # -- app id -------------------------------------------------------------------------------------------------------
    def test_app_id_missing(self):
        self.api["/bundleIds"] = {"data": [{"id": BUNDLE_RES, "attributes": {"identifier": BUNDLE + ".other"}}]}
        self.stops("app id", "not registered")

    def test_app_id_twice(self):
        self.api["/bundleIds"]["data"].append({"id": "BUNDLE0002", "attributes": {"identifier": BUNDLE}})
        self.stops("app id", "more than once")

    def test_current_build_needs_no_push_capability_or_entitlement(self):
        self.mod.requests_push = self.requests_push
        self.assertFalse(self.mod.requests_push())
        del self.api[f"/bundleIds/{BUNDLE_RES}/bundleIdCapabilities"]
        self.cms = (0, decoded(""))
        self.passes()
        self.assertEqual(len(self.requests), 3)

    def test_mismatched_push_settings_stop_signing(self):
        self.mod.requests_push = self.requests_push
        with mock.patch.object(self.mod, "read", return_value=plistlib.dumps({"aps-environment": "production"})):
            self.stops("push", "disagree")

    def test_push_off(self):
        self.api[f"/bundleIds/{BUNDLE_RES}/bundleIdCapabilities"] = {"data": [{"attributes": {"capabilityType": "ICLOUD"}}]}
        self.stops("app id", "Push")

    # -- certificate --------------------------------------------------------------------------------------------------
    def test_listing_fails(self):
        self.find_identity = (1, identities(SHA1))
        self.stops("certificate", "could not be listed")

    def test_identity_not_valid(self):
        self.find_identity = (0, identities())
        self.assertIn("login session", self.stops("certificate", "valid identity"))

    def test_certificate_29_days_23_hours_stops(self):
        self.api["/certificates"] = {"data": [cert(CERT_RES, CERT_DER, SHORT_DAYS)]}
        self.stops("certificate", "under 30 days")

    def test_certificate_30_days_1_hour_passes(self):
        self.api["/certificates"] = {"data": [cert(CERT_RES, CERT_DER, PASS_DAYS)]}
        self.passes()

    def test_two_usable_certificates_stop(self):
        self.api["/certificates"]["data"].append(cert(CERT2_RES, CERT2_DER, datetime.timedelta(days=900)))
        self.find_identity = (0, identities(SHA1, SHA1_2))
        self.stops("certificate", "more than one")

    def test_a_second_certificate_not_in_the_keychain_or_short_is_ignored(self):
        self.api["/certificates"]["data"].append(cert(CERT2_RES, CERT2_DER, SHORT_DAYS))
        self.find_identity = (0, identities(SHA1, SHA1_2))
        self.passes()

    # -- profile at Apple ---------------------------------------------------------------------------------------------
    def test_profile_missing(self):
        self.api["/profiles"] = {"data": [profile(attributes={"name": NAME + " old"})]}
        self.stops("profile", "none with this name")

    def test_two_profiles_with_the_name(self):
        self.api["/profiles"]["data"].append(profile(attributes={"profileState": "INVALID"}))
        self.stops("profile", "more than one")

    def test_profile_inactive(self):
        self.api["/profiles"] = {"data": [profile(attributes={"profileState": "INVALID"})]}
        self.stops("profile", "not active")

    def test_profile_not_app_store(self):
        self.api["/profiles"] = {"data": [profile(attributes={"profileType": "IOS_APP_DEVELOPMENT"})]}
        self.stops("profile", "not an App Store profile")

    def test_profile_for_another_app_id(self):
        self.api["/profiles"] = {"data": [profile(relationships={"bundleId": {"data": {"id": "BUNDLE0002"}}})]}
        self.stops("profile", "another app id")

    def test_profile_lacks_our_certificate(self):
        self.api["/profiles"] = {"data": [profile(relationships={"certificates": {"data": [{"id": CERT2_RES}]}})]}
        self.stops("profile", "certificate")

    def test_profile_29_days_23_hours_stops(self):
        self.api["/profiles"] = {"data": [profile(attributes={"expirationDate": iso(SHORT_DAYS)})]}
        self.stops("profile", "under 30 days")

    def test_profile_30_days_1_hour_passes(self):
        self.api["/profiles"] = {"data": [profile(attributes={"expirationDate": iso(PASS_DAYS)})]}
        self.passes()

    def test_malformed_uuid_stops_before_any_path_is_used(self):
        self.api["/profiles"] = {"data": [profile(attributes={"uuid": "../../" + UUID})]}
        self.stops("profile", "malformed uuid")

    # -- profile on disk ----------------------------------------------------------------------------------------------
    def test_profile_file_missing(self):
        self.remove()
        self.stops("profile file", "not in Xcode's profile folder")

    def test_profile_only_in_the_old_folder(self):
        self.remove()
        self.install(PROFILE_BYTES, "Library/MobileDevice/Provisioning Profiles")
        self.stops("profile file", "not in Xcode's profile folder")

    def test_profile_file_different(self):
        # Another team, app id, certificate or device list all change the signed bytes.
        self.install(PROFILE_BYTES.replace(TEAM.encode(), b"TEAM999999"))
        self.stops("profile file", "differs")

    def test_old_folder_copy_different(self):
        self.install(b"an older profile", "Library/MobileDevice/Provisioning Profiles")
        self.stops("profile file", "MobileDevice")

    def test_cannot_read_trusted_roots(self):
        for result in ((1, b"bad"), (0, b"")):
            with self.subTest(result=result):
                self.roots = result
                self.stops("profile file", "cannot read system roots")

    def test_profile_file_not_decoded(self):
        self.cms = (1, b"")
        self.stops("profile file", "could not be decoded")

    def test_profile_without_production_push(self):
        for aps in ("", "development"):
            with self.subTest(aps=aps):
                self.cms = (0, decoded(aps))
                self.stops("profile file", "Push entitlement")

    # -- App Store Connect ------------------------------------------------------------------------------------------
    def test_second_page_stops(self):
        for path in ("/bundleIds", f"/bundleIds/{BUNDLE_RES}/bundleIdCapabilities", "/certificates", "/profiles"):
            with self.subTest(path=path):
                self.setUp()
                self.api[path]["links"] = {"next": "https://api.appstoreconnect.apple.com/v1" + path + "?cursor=AB"}
                self.stops("App Store Connect", "more than one page")

    def test_http_error_stops_without_apple_text(self):
        body = io.BytesIO(json.dumps({"errors": [{"title": APPLE_TEXT, "detail": APPLE_TEXT}]}).encode())
        self.api["/certificates"] = urllib.error.HTTPError("u", 401, APPLE_TEXT, {}, body)
        self.stops("App Store Connect", "answered 401")

    def test_network_error_stops(self):
        self.api["/bundleIds"] = urllib.error.URLError(APPLE_TEXT)
        self.stops("App Store Connect", "could not be reached")

    def test_anything_unexpected_stops_with_no_traceback(self):
        self.api["/profiles"] = {"data": [{"attributes": {"name": NAME}}]}   # no relationships: KeyError
        self.stops("unexpected", "KeyError")

    def test_call_refuses_anything_but_get_before_a_request(self):
        for method in ("POST", "DELETE", "PATCH"):
            with self.sandbox():
                asc = self.mod.Asc("KEY0000000", "issuer", os.path.join(self.tmp, "key.p8"))
                with self.assertRaises(ValueError):
                    asc.call(method, "/profiles")
            self.assertEqual(self.requests, [])
            self.assertEqual(self.refusals, [])

    # -- the text -------------------------------------------------------------------------------------------------------
    def test_no_code_that_creates_deletes_or_imports(self):
        text = read_text(SCRIPT)
        for word in ("POST", "DELETE", "PATCH", "security import", "set-key-partition-list", "genrsa",
                     "-allowProvisioningUpdates", "makedirs", '"wb"', "add-certificates", "keychain-password"):
            self.assertNotIn(word, text)

    def test_the_sandbox_refuses_what_is_outside_it(self):
        with self.sandbox():
            with self.assertRaises(Refused):
                subprocess.run(["/bin/sh", "-c", "true"])
            with self.assertRaises(Refused):
                urllib.request.urlopen(urllib.request.Request("https://example.invalid/"))
        self.refusals.clear()


if __name__ == "__main__":
    unittest.main()
