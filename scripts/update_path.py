#!/usr/bin/env python3
"""Can the release people have installed update to this build? Checked by scripts/publish.sh before it uploads.

    scripts/update_path.py --feed URL --app out/Suslik.app --zip out/Suslik-X_B.zip --signature SIG

The release installed today is the newest other build in the appcast (--feed, the one every installed build checks: the
signed-in server's /app/mac/appcast.xml, Sources/Suslik/Updates.swift). Its zip is downloaded and its Info.plist read,
and this build must pass the checks that build's Sparkle makes before it offers and installs an update:

- its build number (CFBundleVersion) compares higher than the installed one's, as Sparkle compares them;
- the zip's EdDSA signature verifies with the installed build's SUPublicEDKey (not only with this build's own key:
  a new key in the repository would sign updates no installed app accepts);
- it still has a public key, and it runs on every macOS the installed build runs on (LSMinimumSystemVersion);
- the installed build has no SUFeedURL of its own that points away from the feed being published to.

Nothing published yet: nothing to check. Exit 1 with every problem listed.
"""
from __future__ import annotations

import argparse
import base64
import io
import os
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
import urllib.request
import xml.etree.ElementTree as ET
import zipfile

SPARKLE_NS = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"
ED25519_SPKI = bytes.fromhex("302a300506032b6570032100")  # DER prefix of a raw 32-byte Ed25519 public key


def newest_item(appcast: bytes, besides: str | None = None) -> dict | None:
    """The item Sparkle would compare against: the highest sparkle:version in the feed (other than `besides`: a
    re-run of a published build compares with the release before it)."""
    items = []
    for it in ET.fromstring(appcast).iter("item"):
        enc = it.find("enclosure")
        version = it.findtext(f"{SPARKLE_NS}version")
        if enc is None or not version or version.strip() == besides:
            continue
        items.append({"build": version.strip(), "url": enc.get("url"), "signature": enc.get(f"{SPARKLE_NS}edSignature"),
                      "minimumSystemVersion": it.findtext(f"{SPARKLE_NS}minimumSystemVersion")})
    if not items:
        return None
    best = items[0]
    for it in items[1:]:
        if compare_versions(it["build"], best["build"]) > 0:
            best = it
    return best


def _chunks(v: str) -> list[str]:
    # SUStandardVersionComparator: runs of digits, runs of letters, and separators, compared chunk by chunk.
    return re.findall(r"\d+|[A-Za-z]+|[^\dA-Za-z]+", v)


def compare_versions(a: str, b: str) -> int:
    """-1, 0 or 1, like Sparkle's SUStandardVersionComparator for the plain numbers this app uses."""
    ca, cb = _chunks(a), _chunks(b)
    for x, y in zip(ca, cb):
        if x == y:
            continue
        if x.isdigit() and y.isdigit():
            return (int(x) > int(y)) - (int(x) < int(y))
        if x.isdigit() != y.isdigit():
            return 1 if x.isdigit() else -1  # a number beats a letter or a separator in the same place
        return (x > y) - (x < y)
    if len(ca) == len(cb):
        return 0
    rest = (ca if len(ca) > len(cb) else cb)[min(len(ca), len(cb))]
    longer = 1 if len(ca) > len(cb) else -1
    # "1.0" < "1.0.1", but "1.0" > "1.0b1" (a trailing pre-release word makes it older)
    return longer if (rest.isdigit() or not rest.isalpha()) else -longer


def os_tuple(v: str | None) -> tuple[int, ...]:
    return tuple(int(p) for p in re.findall(r"\d+", v or "0"))


def _write(path: str, data: bytes) -> None:
    with open(path, "wb") as f:
        f.write(data)


def verify_ed25519(public_key_b64: str, signature_b64: str, data_path: str) -> bool:
    """The zip's signature under this key (openssl; CryptoKit on a Mac whose openssl has no Ed25519)."""
    try:
        key = base64.b64decode(public_key_b64, validate=True)
        sig = base64.b64decode(signature_b64, validate=True)
    except ValueError:
        return False
    if len(key) != 32 or len(sig) != 64:
        return False
    with tempfile.TemporaryDirectory() as d:
        kp, sp = os.path.join(d, "k.der"), os.path.join(d, "s.bin")
        _write(kp, ED25519_SPKI + key)
        _write(sp, sig)
        if shutil.which("openssl"):
            r = subprocess.run(["openssl", "pkeyutl", "-verify", "-pubin", "-inkey", kp, "-keyform", "DER", "-rawin",
                                "-in", data_path, "-sigfile", sp], capture_output=True, text=True)
            if r.returncode == 0 and "Verified Successfully" in r.stdout:
                return True
            if "Verification Failure" in r.stdout:
                return False
            # Anything else: this openssl cannot do it (LibreSSL without Ed25519, no -rawin); ask CryptoKit.
        if shutil.which("swift"):
            vs = os.path.join(d, "v.swift")
            _write(vs, (
                "import CryptoKit\nimport Foundation\nlet a = CommandLine.arguments\n"
                "let k = try Curve25519.Signing.PublicKey(rawRepresentation: Data(base64Encoded: a[1])!)\n"
                "exit(k.isValidSignature(Data(base64Encoded: a[2])!, for: try Data(contentsOf: URL(fileURLWithPath: a[3]))) ? 0 : 1)\n").encode())
            return subprocess.run(["swift", vs, public_key_b64, signature_b64, data_path], capture_output=True).returncode == 0
        raise SystemExit("update_path: no Ed25519 verifier (openssl with Ed25519, or swift)")


def info_plist_from_zip(data: bytes) -> dict:
    with zipfile.ZipFile(io.BytesIO(data)) as z:
        names = [n for n in z.namelist() if re.fullmatch(r"[^/]+\.app/Contents/Info\.plist", n)]
        if not names:
            raise ValueError("no <name>.app/Contents/Info.plist at the top of the zip")
        return plistlib.loads(z.read(names[0]))


def problems(installed: dict, new: dict, zip_path: str, signature: str, feed: str, verify=verify_ed25519) -> list[str]:
    """What stops the installed build (its Info.plist) from updating to the new one (its Info.plist, zip, signature)."""
    out = []
    old_build, new_build = str(installed.get("CFBundleVersion", "")), str(new.get("CFBundleVersion", ""))
    if compare_versions(new_build, old_build) <= 0:
        out.append(f"build {new_build} does not compare higher than the installed {old_build}: Sparkle would offer nothing")
    old_key, new_key = installed.get("SUPublicEDKey"), new.get("SUPublicEDKey")
    if not new_key:
        out.append("the new build has no SUPublicEDKey: Sparkle refuses an update that drops the key")
    if old_key and not verify(old_key, signature, zip_path):
        out.append(f"the zip's signature does not verify with the installed build's SUPublicEDKey ({old_key}): "
                   "every installed app would reject this update")
    if os_tuple(new.get("LSMinimumSystemVersion")) > os_tuple(installed.get("LSMinimumSystemVersion")):
        out.append(f"the new build needs macOS {new.get('LSMinimumSystemVersion')}, the installed one runs on "
                   f"{installed.get('LSMinimumSystemVersion')}: Macs in between would never be offered it")
    own_feed = installed.get("SUFeedURL")
    if own_feed and own_feed.rstrip("/") != feed.rstrip("/"):
        out.append(f"the installed build reads its own feed {own_feed}, not {feed}: it would never see this build")
    return out


def fetch(url: str) -> bytes:
    req = urllib.request.Request(url, headers={"User-Agent": "suslik-mac-ci update_path"})
    with urllib.request.urlopen(req, timeout=120) as r:
        return r.read()


def main(argv: list[str]) -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--feed", required=True, help="the appcast installed builds read")
    ap.add_argument("--app", required=True, help="the new Suslik.app")
    ap.add_argument("--zip", required=True, help="the new zip, as it will be uploaded")
    ap.add_argument("--signature", required=True, help="the zip's EdDSA signature (sign_update)")
    a = ap.parse_args(argv)
    try:
        appcast = fetch(a.feed)
    except urllib.error.HTTPError as e:
        if e.code == 404:
            print(f"update path: nothing published at {a.feed} yet")
            return 0
        raise
    with open(os.path.join(a.app, "Contents", "Info.plist"), "rb") as f:
        new = plistlib.load(f)
    item = newest_item(appcast, besides=str(new.get("CFBundleVersion")))
    if item is None:
        print(f"update path: {a.feed} lists no other build yet")
        return 0
    installed = info_plist_from_zip(fetch(item["url"]))
    found = problems(installed, new, a.zip, a.signature, a.feed)
    who = f"{installed.get('CFBundleShortVersionString')} ({installed.get('CFBundleVersion')})"
    if found:
        print(f"update path: the installed release {who} cannot update to this build:", file=sys.stderr)
        for p in found:
            print(f"  - {p}", file=sys.stderr)
        return 1
    print(f"update path: {who} -> {new.get('CFBundleShortVersionString')} ({new.get('CFBundleVersion')}): "
          "newer build, signature verifies with the installed key, same feed, same minimum macOS")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
