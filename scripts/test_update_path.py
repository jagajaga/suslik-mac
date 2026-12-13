#!/usr/bin/env python3
"""Tests for scripts/update_path.py: each way an installed release could be cut off from a new build fails it."""
from __future__ import annotations

import base64
import contextlib
import hashlib
import http.server
import io
import json
import os
import plistlib
import sys
import tempfile
import threading
import unittest
import unittest.mock
import zipfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import update_path as up  # noqa: E402

# RFC 8032, 7.1, TEST 2: a real Ed25519 key, message and signature, so the verifier itself is tested too.
PUB = base64.b64encode(bytes.fromhex("3d4017c3e843895a92b70aa74d1b7ebc9c982ccf2ec4968cc0cd55f12af4660c")).decode()
MSG = bytes.fromhex("72")
SIG = base64.b64encode(bytes.fromhex(
    "92a009a9f0d4cab8720e820b5f642540a2b27b5416503f8fb3762223ebdb69da"
    "085ac1e43e15996e458f3613d0f11d8c387b2eaeb4302aeeb00d291612bb0c00")).decode()
OTHER_PUB = base64.b64encode(bytes.fromhex("d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a")).decode()


def info(build="20300105101500", key=PUB, min_os="26.0", **extra) -> dict:
    d = {"CFBundleShortVersionString": "1.4.2", "CFBundleVersion": build, "LSMinimumSystemVersion": min_os, **extra}
    if key:
        d["SUPublicEDKey"] = key
    return d


class UpdatePathTests(unittest.TestCase):
    def setUp(self):
        fd, self.zip = tempfile.mkstemp()
        os.write(fd, MSG)
        os.close(fd)

    def tearDown(self):
        os.remove(self.zip)

    def check(self, installed, new, sig=SIG):
        return up.problems(installed, new, self.zip, sig)

    def test_a_newer_build_signed_with_the_installed_key_passes(self):
        self.assertEqual(self.check(info(), info(build="20300112093000")), [])

    def test_the_verifier_itself_rejects_a_wrong_key_and_a_wrong_signature(self):
        self.assertTrue(up.verify_ed25519(PUB, SIG, self.zip))
        self.assertFalse(up.verify_ed25519(OTHER_PUB, SIG, self.zip))
        bad = base64.b64encode(bytes(64)).decode()
        self.assertFalse(up.verify_ed25519(PUB, bad, self.zip))
        self.assertFalse(up.verify_ed25519("not base64!", SIG, self.zip))

    def test_a_signature_from_a_new_key_fails_even_if_the_new_app_trusts_it(self):
        found = self.check(info(key=OTHER_PUB), info(build="20300112093000", key=PUB))
        self.assertEqual(len(found), 1)
        self.assertIn("installed build's SUPublicEDKey", found[0])

    def test_a_build_that_does_not_compare_higher_fails(self):
        for build in ["20300105101500", "20300105101459", "99"]:
            found = self.check(info(), info(build=build))
            self.assertTrue(any("does not compare higher" in p for p in found), build)

    def test_dropping_the_key_fails(self):
        self.assertTrue(any("no SUPublicEDKey" in p for p in self.check(info(), info(build="20300112093000", key=None))))

    def test_raising_the_minimum_macos_fails(self):
        found = self.check(info(min_os="26.0"), info(build="20300112093000", min_os="26.1"))
        self.assertTrue(any("needs macOS 26.1" in p for p in found))
        self.assertEqual(self.check(info(min_os="26.1"), info(build="20300112093000", min_os="26.0")), [])

    def test_an_installed_build_with_a_feed_of_its_own_is_not_checked(self):
        # Each app reads the appcast of the server it signed in to; an old install's SUFeedURL is no reason to stop.
        other = info(SUFeedURL="https://elsewhere.example.com/app/mac/appcast.xml")
        self.assertEqual(self.check(other, info(build="20300112093000")), [])

    def test_versions_compare_as_sparkle_compares_them(self):
        c = up.compare_versions
        self.assertEqual(c("20300112093000", "20300105101500"), 1)
        self.assertEqual(c("20300105101500", "20300112093000"), -1)
        self.assertEqual(c("20300105101500", "20300105101500"), 0)
        self.assertEqual(c("10", "9"), 1)          # numbers, not strings
        self.assertEqual(c("1.0.1", "1.0"), 1)
        self.assertEqual(c("1.0", "1.0b1"), 1)
        self.assertEqual(c("1.4.10", "1.4.9"), 1)

    def test_the_previous_release_is_the_newest_with_a_sparkle_json(self):
        def rel(tag, *names, draft=False, prerelease=False):
            return {"tag_name": tag, "draft": draft, "prerelease": prerelease,
                    "assets": [{"name": n, "url": f"{tag}/{n}"} for n in names]}
        releases = [rel("v1.4.5", "sparkle.json", "Suslik-1.4.5.zip", "Suslik.zip", draft=True),
                    rel("v1.4.4", "sparkle.json", "Suslik-1.4.4.zip", prerelease=True),
                    rel("v1.4.3", "Suslik-1.4.3.zip", "Suslik.zip"),   # sparkle.json never made it: skipped
                    rel("v1.4.2", "Suslik-1.4.2.zip", "Suslik.zip", "sparkle.json"),
                    rel("v1.4.1", "Suslik-1.4.1.zip", "Suslik.zip", "sparkle.json")]
        # The upstream channel's: a prerelease counts (every main build is published as one).
        r, meta, z = up.previous_release(releases, besides_tag="v1.4.6")
        self.assertEqual((r["tag_name"], meta["url"], z), ("v1.4.4", "v1.4.4/sparkle.json", None))
        # The stable channel's: full releases only.
        r, meta, z = up.previous_release(releases, besides_tag="v1.4.6", stable=True)
        self.assertEqual((r["tag_name"], meta["url"], z), ("v1.4.2", "v1.4.2/sparkle.json", None))
        # Both are checked; a re-run of 1.4.2 compares with the release before it.
        self.assertEqual([f[0]["tag_name"] for f in up.installed_releases(releases, besides_tag="v1.4.6")], ["v1.4.4", "v1.4.2"])
        self.assertEqual([f[0]["tag_name"] for f in up.installed_releases(releases[2:], besides_tag="v1.4.2")], ["v1.4.1"])

    def test_without_any_sparkle_json_the_latest_suslik_zip_is_read(self):
        releases = [{"tag_name": "v1.4.3", "assets": [{"name": "Suslik.dmg"}]},
                    {"tag_name": "v1.4.2", "assets": [{"name": "Suslik-1.4.2.zip"}, {"name": "Suslik.zip", "url": "z"}]},
                    {"tag_name": "v1.4.1", "assets": [{"name": "Suslik.zip", "url": "older"}]}]
        r, meta, z = up.previous_release(releases, besides_tag="v1.4.4")
        self.assertEqual((r["tag_name"], meta, z["url"]), ("v1.4.2", None, "z"))
        self.assertIsNone(up.previous_release([], besides_tag="v1.4.4"))
        self.assertIsNone(up.previous_release(releases[:1], besides_tag="v1.4.4"))

    def test_the_installed_info_plist_is_read_from_the_published_zip(self):
        buf = io.BytesIO()
        with zipfile.ZipFile(buf, "w") as z:
            z.writestr("Suslik.app/Contents/Info.plist", plistlib.dumps(info()))
            z.writestr("Suslik.app/Contents/Frameworks/Sparkle.framework/Resources/Info.plist", plistlib.dumps({"x": 1}))
        self.assertEqual(up.info_plist_from_zip(buf.getvalue())["CFBundleVersion"], "20300105101500")
        empty = io.BytesIO()
        with zipfile.ZipFile(empty, "w") as z:
            z.writestr("README", "x")
        with self.assertRaises(ValueError):
            up.info_plist_from_zip(empty.getvalue())


class Stub(http.server.BaseHTTPRequestHandler):
    """The GitHub API of a private repository: the releases, and each asset by its API URL, which redirects to a
    storage path that refuses a request carrying the token (as the real storage host does)."""
    routes: dict = {}
    seen: list = []

    def do_GET(self):
        auth = self.headers.get("Authorization")
        self.seen.append((self.path, auth))
        if self.path.startswith("/storage/"):
            body = self.routes.get(self.path)
            if auth:
                return self._send(400, b"only one auth mechanism allowed")
        else:
            if auth != "Bearer t0ken":
                return self._send(404, b"{}")
            if self.path.startswith("/assets/"):
                self.send_response(302)
                self.send_header("Location", "/storage/" + self.path.rsplit("/", 1)[1])
                self.end_headers()
                return
            body = self.routes.get(self.path)
        self._send(200 if body is not None else 404, body or b"{}")

    def _send(self, code, body):
        self.send_response(code)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *a):
        pass


class MainTests(unittest.TestCase):
    """update_path.py end to end against a stub of the GitHub API."""

    def setUp(self):
        self.srv = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Stub)
        threading.Thread(target=self.srv.serve_forever, daemon=True).start()
        self.addCleanup(self.srv.server_close)
        self.addCleanup(self.srv.shutdown)
        self.api = f"http://127.0.0.1:{self.srv.server_port}"
        self.dir = tempfile.mkdtemp()
        self.addCleanup(lambda: __import__("shutil").rmtree(self.dir))
        os.makedirs(os.path.join(self.dir, "Suslik.app", "Contents"))
        self.new_zip = os.path.join(self.dir, "new.zip")
        with open(self.new_zip, "wb") as f:
            f.write(MSG)
        Stub.seen = []

    def publish(self, releases, assets, new=None, channel="mac", pages=None):
        with open(os.path.join(self.dir, "Suslik.app", "Contents", "Info.plist"), "wb") as f:
            plistlib.dump(new or info(build="20300112093000", CFBundleShortVersionString="1.4.3"), f)
        pages = pages or [releases]
        for r in [r for p in pages for r in p]:
            for a in r["assets"]:
                a["url"] = f"{self.api}/assets/{a['id']}"
        Stub.routes = {**{f"/repos/o/r/releases?per_page=100&page={n}": json.dumps(p).encode() for n, p in enumerate(pages, 1)},
                       **{f"/storage/{k}": v for k, v in assets.items()}}
        out, err = io.StringIO(), io.StringIO()
        env = {"GITHUB_TOKEN": "t0ken"}
        with unittest.mock.patch.dict(os.environ, env), contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            code = up.main(["--repo", "o/r", "--api", self.api, "--app", os.path.join(self.dir, "Suslik.app"),
                            "--zip", self.new_zip, "--signature", SIG, "--channel", channel])
        return code, out.getvalue() + err.getvalue()

    @staticmethod
    def app_zip(**kw) -> bytes:
        buf = io.BytesIO()
        with zipfile.ZipFile(buf, "w") as z:
            z.writestr("Suslik.app/Contents/Info.plist", plistlib.dumps(info(**kw)))
        return buf.getvalue()

    def test_reads_the_previous_release_through_its_sparkle_json(self):
        old = self.app_zip()
        meta = {"version": "1.4.2", "build": 20300105101500, "asset": "Suslik-1.4.2.zip", "length": len(old),
                "edSignature": "x", "minimumSystemVersion": "26.0", "sha256": hashlib.sha256(old).hexdigest(), "notes": []}
        releases = [{"tag_name": "v1.4.2", "assets": [{"id": 1, "name": "sparkle.json"}, {"id": 2, "name": "Suslik-1.4.2.zip"},
                                                      {"id": 3, "name": "Suslik.zip"}]}]
        code, out = self.publish(releases, {"1": json.dumps(meta).encode(), "2": old, "3": b"not a zip"})
        self.assertEqual(code, 0, out)
        self.assertIn("1.4.2 (20300105101500, v1.4.2, stable) -> 1.4.3 (20300112093000)", out)
        # The token went to the API, never to the storage host.
        self.assertTrue(all(a is None for p, a in Stub.seen if p.startswith("/storage/")), Stub.seen)
        self.assertTrue(all(a == "Bearer t0ken" for p, a in Stub.seen if not p.startswith("/storage/")), Stub.seen)

    def test_an_older_build_than_the_previous_release_fails(self):
        old = self.app_zip(build="20300201000000")
        releases = [{"tag_name": "v1.4.1", "assets": [{"id": 3, "name": "Suslik.zip"}]}]
        code, out = self.publish(releases, {"3": old})
        self.assertEqual(code, 1)
        self.assertIn("does not compare higher", out)

    def test_a_key_the_previous_release_does_not_trust_fails(self):
        releases = [{"tag_name": "v1.4.1", "assets": [{"id": 3, "name": "Suslik.zip"}]}]
        code, out = self.publish(releases, {"3": self.app_zip(key=OTHER_PUB)})
        self.assertEqual(code, 1)
        self.assertIn("installed build's SUPublicEDKey", out)

    def test_the_stable_release_is_checked_besides_the_newest_prerelease(self):
        # The upstream build can update; the stable one (older, another key) cannot: the build fails, saying which.
        releases = [{"tag_name": "v1.4.2", "prerelease": True, "assets": [{"id": 5, "name": "Suslik.zip"}]},
                    {"tag_name": "v1.4.1", "assets": [{"id": 3, "name": "Suslik.zip"}]}]
        code, out = self.publish(releases, {"5": self.app_zip(), "3": self.app_zip(key=OTHER_PUB)})
        self.assertEqual(code, 1, out)
        self.assertIn("v1.4.2, upstream) -> 1.4.3", out)
        self.assertIn("v1.4.1, stable) cannot update", out)
        # Both fine: both said.
        code, out = self.publish(releases, {"5": self.app_zip(), "3": self.app_zip()})
        self.assertEqual(code, 0, out)
        self.assertIn("upstream) -> 1.4.3", out)
        self.assertIn("stable) -> 1.4.3", out)

    def test_nothing_released_yet_passes(self):
        self.assertEqual(self.publish([], {})[0], 0)

    def test_every_page_of_releases_is_read(self):
        # A hundred newer releases (Suslik Exp's, which do not count) push Suslik's own onto the second page: it is
        # still found and checked.
        filler = [{"tag_name": f"exp-1.4.{200 - i}", "prerelease": True, "assets": []} for i in range(100)]
        releases = [{"tag_name": "v1.4.1", "assets": [{"id": 3, "name": "Suslik.zip"}]}]
        code, out = self.publish(None, {"3": self.app_zip(build="20300201000000")}, pages=[filler, releases])
        self.assertEqual(code, 1, out)
        self.assertIn("v1.4.1, stable) cannot update", out)

    @staticmethod
    def meta(z: bytes, asset: str, build: int) -> bytes:
        return json.dumps({"version": "1.4.2", "build": build, "asset": asset, "length": len(z), "edSignature": "x",
                           "minimumSystemVersion": "26.0", "sha256": hashlib.sha256(z).hexdigest(), "notes": []}).encode()

    def test_suslik_exp_releases_never_count_for_suslik(self):
        # The newest release is Suslik Exp's, of a build no Suslik could update past: Suslik's own is what is checked.
        exp = self.app_zip(build="20990101000000")
        releases = [{"tag_name": "exp-1.4.9", "prerelease": True,
                     "assets": [{"id": 7, "name": "sparkle-exp.json"}, {"id": 8, "name": "SuslikExp-1.4.9_20990101000000.zip"}]},
                    {"tag_name": "v1.4.2", "assets": [{"id": 3, "name": "Suslik.zip"}]}]
        code, out = self.publish(releases, {"7": self.meta(exp, "SuslikExp-1.4.9_20990101000000.zip", 20990101000000),
                                            "8": exp, "3": self.app_zip()})
        self.assertEqual(code, 0, out)
        self.assertIn("v1.4.2, stable) -> 1.4.3", out)
        self.assertNotIn("exp-", out)

    def test_suslik_exp_checks_only_its_own_releases_by_their_sparkle_exp_json(self):
        exp = self.app_zip(build="20300110000000")
        newest_suslik = {"tag_name": "v1.4.5", "prerelease": True, "assets": [{"id": 3, "name": "sparkle.json"}]}
        exp_release = {"tag_name": "exp-1.4.2", "prerelease": True,
                       "assets": [{"id": 7, "name": "sparkle-exp.json"}, {"id": 8, "name": "SuslikExp-1.4.2_20300110000000.zip"}]}
        assets = {"7": self.meta(exp, "SuslikExp-1.4.2_20300110000000.zip", 20300110000000), "8": exp, "3": b"never read"}
        code, out = self.publish([newest_suslik, exp_release], assets, channel="exp")
        self.assertEqual(code, 0, out)
        self.assertIn("1.4.2 (20300110000000, exp-1.4.2, experimental) -> 1.4.3 (20300112093000)", out)
        self.assertFalse(any(p == "/storage/3" for p, _ in Stub.seen), Stub.seen)
        # An exp build number that does not grow fails the build.
        code, out = self.publish([newest_suslik, exp_release], assets, channel="exp",
                                 new=info(build="20300109000000", CFBundleShortVersionString="1.4.3"))
        self.assertEqual(code, 1, out)
        self.assertIn("does not compare higher", out)
        # Nothing of Suslik Exp's yet: nothing to check, whatever Suslik has.
        code, out = self.publish([newest_suslik], {"3": b"never read"}, channel="exp")
        self.assertEqual(code, 0, out)
        self.assertIn("no earlier release", out)


if __name__ == "__main__":
    unittest.main()
