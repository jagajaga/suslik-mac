#!/usr/bin/env python3
"""Tests for scripts/update_path.py: each way an installed release could be cut off from a new build fails it."""
from __future__ import annotations

import base64
import io
import os
import plistlib
import sys
import tempfile
import unittest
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

FEED = "https://suslik.example.com/app/mac/appcast.xml"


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

    def check(self, installed, new, sig=SIG, feed=FEED):
        return up.problems(installed, new, self.zip, sig, feed)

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

    def test_an_installed_build_with_its_own_other_feed_fails(self):
        other = info(SUFeedURL="https://elsewhere.example.com/app/mac/appcast.xml")
        self.assertTrue(any("its own feed" in p for p in self.check(other, info(build="20300112093000"))))
        same = info(SUFeedURL=FEED)
        self.assertEqual(self.check(same, info(build="20300112093000")), [])

    def test_versions_compare_as_sparkle_compares_them(self):
        c = up.compare_versions
        self.assertEqual(c("20300112093000", "20300105101500"), 1)
        self.assertEqual(c("20300105101500", "20300112093000"), -1)
        self.assertEqual(c("20300105101500", "20300105101500"), 0)
        self.assertEqual(c("10", "9"), 1)          # numbers, not strings
        self.assertEqual(c("1.0.1", "1.0"), 1)
        self.assertEqual(c("1.0", "1.0b1"), 1)
        self.assertEqual(c("1.4.10", "1.4.9"), 1)

    def test_the_newest_item_of_the_appcast_is_the_highest_build_not_the_first(self):
        xml = b"""<?xml version="1.0"?><rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle"><channel>
          <item><sparkle:version>20300110140000</sparkle:version><enclosure url="https://x/a.zip" sparkle:edSignature="a"/></item>
          <item><sparkle:version>20300112093000</sparkle:version><sparkle:minimumSystemVersion>26.0</sparkle:minimumSystemVersion>
            <enclosure url="https://x/b.zip" sparkle:edSignature="b"/></item>
          <item><sparkle:version>20300108080000</sparkle:version><enclosure url="https://x/c.zip" sparkle:edSignature="c"/></item>
        </channel></rss>"""
        item = up.newest_item(xml)
        self.assertEqual((item["build"], item["url"], item["signature"]), ("20300112093000", "https://x/b.zip", "b"))
        self.assertIsNone(up.newest_item(b"<rss><channel></channel></rss>"))
        # Publishing the same build again compares it with the release before it.
        self.assertEqual(up.newest_item(xml, besides="20300112093000")["build"], "20300110140000")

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


if __name__ == "__main__":
    unittest.main()
