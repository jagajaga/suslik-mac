#!/usr/bin/env python3
"""Can the release people have installed update to this build? Checked by scripts/publish.sh before it uploads.

    GITHUB_TOKEN=... GITHUB_REPOSITORY=owner/repo \
      scripts/update_path.py --app out/Suslik.app --zip out/Suslik-X.zip --signature SIG

The releases installed today are two, one per channel: the newest earlier GitHub release of this repository with a
sparkle.json (what every Suslik server builds its /app/mac/appcast.xml from), prerelease or not (a server on the upstream
channel serves every build, published as a prerelease), and the newest such full release (the stable channel's; the
same one when the newest is stable). A release from before sparkle.json was published is read from its Suslik.zip. A
release of this build's own version (a re-run) is skipped. Each one's zip is downloaded (with GITHUB_TOKEN while the
repository is private) and its Info.plist read, and this build must pass the checks that build's Sparkle makes before
it offers and installs an update:

- its build number (CFBundleVersion) compares higher than the installed one's, as Sparkle compares them;
- the zip's EdDSA signature verifies with the installed build's SUPublicEDKey (not only with this build's own key:
  a new key in the repository would sign updates no installed app accepts);
- it still has a public key, and it runs on every macOS the installed build runs on (LSMinimumSystemVersion).

Which feed an app reads is not checked: each app reads the appcast of the server it signed in to, and every server
builds it from these releases. Nothing published yet: nothing to check. Exit 1 with every problem listed.

`--channel exp`: Suslik Exp, the experimental channel's app (docs/EXPERIMENTAL.md). Its releases are the prereleases
tagged exp-<version>, each with a sparkle-exp.json and no sparkle.json, and only they count: the release installed is
the newest of them. They never count for Suslik's channels (an exp- release is another app's).
"""
from __future__ import annotations

import argparse
import base64
import hashlib
import json
import io
import os
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
import urllib.request
import zipfile

ED25519_SPKI = bytes.fromhex("302a300506032b6570032100")  # DER prefix of a raw 32-byte Ed25519 public key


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


def problems(installed: dict, new: dict, zip_path: str, signature: str, verify=verify_ed25519) -> list[str]:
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
    return out


EXP_TAG = "exp-"
EXP_JSON = "sparkle-exp.json"


def previous_release(releases: list[dict], besides_tag: str, stable: bool = False,
                     channel: str = "mac") -> tuple[dict, dict | None, dict | None] | None:
    """The release installed today, from the GitHub API's list of releases (newest first): (release, its sparkle.json
    asset, or None and its Suslik.zip asset). The newest published release with a sparkle.json, other than `besides_tag`
    (a re-run of this version); without one anywhere, the newest one's Suslik.zip. Prereleases (the upstream channel)
    count unless `stable`. Suslik Exp's releases (exp-…) never count; with `channel` "exp" only they do, by their
    sparkle-exp.json."""
    exp = channel == "exp"
    published = [r for r in releases if not r.get("draft") and not (stable and r.get("prerelease"))
                 and r.get("tag_name") != besides_tag and (r.get("tag_name") or "").startswith(EXP_TAG) == exp]
    assets = lambda r: {a.get("name"): a for a in r.get("assets") or []}
    meta = EXP_JSON if exp else "sparkle.json"
    for r in published:
        if meta in assets(r):
            return r, assets(r)[meta], None
    if exp:
        return None
    for r in published:
        if "Suslik.zip" in assets(r):
            return r, None, assets(r)["Suslik.zip"]
    return None


def fetch(url: str, accept: str = "application/vnd.github+json") -> bytes:
    """GET with GITHUB_TOKEN when set. The token is an unredirected header: an asset's download redirects to a storage
    host, which must not get it (and refuses a request that has it)."""
    req = urllib.request.Request(url, headers={"User-Agent": "suslik-mac-ci update_path", "Accept": accept,
                                               "X-GitHub-Api-Version": "2022-11-28"})
    if os.environ.get("GITHUB_TOKEN"):
        req.add_unredirected_header("Authorization", f"Bearer {os.environ['GITHUB_TOKEN']}")
    with urllib.request.urlopen(req, timeout=120) as r:
        return r.read()


def asset_bytes(asset: dict) -> bytes:
    # The API's asset URL with application/octet-stream works for a private repository too.
    return fetch(asset["url"], accept="application/octet-stream")


def installed_releases(releases: list[dict], besides_tag: str, channel: str = "mac") -> list[tuple[dict, dict | None, dict | None]]:
    """The release each channel has installed today: upstream's (the newest, prerelease or not), then stable's when it
    is another one; for Suslik Exp (`channel` "exp") its newest. Empty when nothing is published yet."""
    if channel == "exp":
        found = previous_release(releases, besides_tag, channel="exp")
        return [found] if found else []
    out = []
    for found in (previous_release(releases, besides_tag), previous_release(releases, besides_tag, stable=True)):
        if found is not None and all(found[0].get("tag_name") != o[0].get("tag_name") for o in out):
            out.append(found)
    return out


def check(found: tuple[dict, dict | None, dict | None], new: dict, zip_path: str, signature: str) -> bool:
    """Whether the installed release `found` can update to the new build; what stops it is printed."""
    release, sparkle_asset, zip_asset = found
    sha = None
    if sparkle_asset is not None:
        meta = json.loads(asset_bytes(sparkle_asset))
        named = {x.get("name"): x for x in release.get("assets") or []}
        if meta.get("asset") not in named:
            raise SystemExit(f"update_path: {release['tag_name']}'s {sparkle_asset.get('name')} names {meta.get('asset')!r}, "
                             "which the release does not have")
        zip_asset, sha = named[meta["asset"]], meta.get("sha256")
    data = asset_bytes(zip_asset)
    if sha and hashlib.sha256(data).hexdigest() != sha:
        print(f"::warning::{release['tag_name']}: {zip_asset['name']} does not match its sparkle.json's sha256",
              file=sys.stderr)
    installed = info_plist_from_zip(data)
    found_problems = problems(installed, new, zip_path, signature)
    channel = ("experimental" if release.get("tag_name", "").startswith(EXP_TAG)
               else "upstream" if release.get("prerelease") else "stable")
    who = f"{installed.get('CFBundleShortVersionString')} ({installed.get('CFBundleVersion')}, {release['tag_name']}, {channel})"
    if found_problems:
        print(f"update path: the installed release {who} cannot update to this build:", file=sys.stderr)
        for p in found_problems:
            print(f"  - {p}", file=sys.stderr)
        return False
    print(f"update path: {who} -> {new.get('CFBundleShortVersionString')} ({new.get('CFBundleVersion')}): "
          "newer build, signature verifies with the installed key, same minimum macOS")
    return True


def all_releases(api: str, repo: str, pages: int = 20) -> list[dict]:
    """Every release, newest first, a page at a time (a page of fewer than 100 is the last): Suslik Exp's prereleases
    are many, and the newest of Suslik's stable ones may be far down the list."""
    out: list[dict] = []
    for page in range(1, pages + 1):
        got = json.loads(fetch(f"{api.rstrip('/')}/repos/{repo}/releases?per_page=100&page={page}"))
        out += got
        if len(got) < 100:
            break
    return out


def main(argv: list[str]) -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--repo", default=os.environ.get("GITHUB_REPOSITORY"), help="owner/repo (GITHUB_REPOSITORY)")
    ap.add_argument("--api", default=os.environ.get("GITHUB_API_URL", "https://api.github.com"))
    ap.add_argument("--app", required=True, help="the new Suslik.app")
    ap.add_argument("--zip", required=True, help="the new zip, as it will be uploaded")
    ap.add_argument("--signature", required=True, help="the zip's EdDSA signature (sign_update)")
    ap.add_argument("--channel", choices=("mac", "exp"), default="mac", help="exp: Suslik Exp's releases (exp-<version>)")
    a = ap.parse_args(argv)
    if not a.repo:
        raise SystemExit("update_path: no repository (--repo or GITHUB_REPOSITORY)")
    with open(os.path.join(a.app, "Contents", "Info.plist"), "rb") as f:
        new = plistlib.load(f)
    releases = all_releases(a.api, a.repo)
    tag = (EXP_TAG if a.channel == "exp" else "v") + str(new.get("CFBundleShortVersionString"))
    installed = installed_releases(releases, besides_tag=tag, channel=a.channel)
    if not installed:
        print(f"update path: {a.repo} has no earlier release yet")
        return 0
    # Every channel's, each said: one that cannot update fails the build.
    return 0 if all([check(found, new, a.zip, a.signature) for found in installed]) else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
