#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Checks, read only, that the signing keychain and App Store Connect hold what the iPhone app's upload signs with.

    ios-signing.py --keychain KC --bundle-id ID [--profile-name NAME]

Uses ASC_KEY_ID, ASC_ISSUER_ID and ASC_KEY_PATH from the environment (scripts/ios-testflight.sh loads
~/.suslik-signing/asc.env). The keychain must be unlocked and on the search list, and this must run in the user's login
session (outside it no identity counts as valid). It only reads: it asks App Store Connect with GET alone, and it
creates, deletes, imports and writes nothing. Each check must find exactly what it expects, or it stops:

1. App Store Connect answers every question in full (an error, or a second page of answers, stops);
2. the app id is registered exactly once, with Push Notifications on if requested by this build;
3. exactly one Apple Distribution certificate is a valid identity in the keychain (`security find-identity -v`) with
   30 days or more left (none, or two, stops);
4. exactly one profile has the name, and it is an active App Store profile for this app id, with that certificate and
   30 days or more left;
5. Xcode's profile folder (~/Library/Developer/Xcode/UserData/Provisioning Profiles) holds that profile byte for byte
   as App Store Connect has it, any copy in ~/Library/MobileDevice/Provisioning Profiles is the same, and builds requesting
   push require the production entitlement in the profile.

Setting these up (a new certificate, a new profile, installing its file) is done by hand: see iOS/README.md.
A failed check prints one line, `ios-signing: <item>: <reason>; nothing was changed`, with no id and no text from
Apple, and exits 3. Only when every check passes it prints two lines, nothing secret:
IOS_SIGN_IDENTITY=<the certificate's SHA-1> and IOS_PROFILE_UUID=<the profile's uuid>.
Only the standard library and openssl: the Mac's python3 has no cryptography package.
"""
import argparse
import base64
import datetime
import hashlib
import json
import os
import plistlib
import pwd
import re
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

API = "https://api.appstoreconnect.apple.com/v1"
OPENSSL = ("/opt/homebrew/bin/openssl", "/usr/local/bin/openssl", "openssl")
# Days a certificate or profile must still have. An early warning only: a TestFlight build does not expire with them.
CERT_MIN_DAYS_LEFT = 30
PROFILE_MIN_DAYS_LEFT = 30
# Two usable Distribution certificates: stop and let a person remove one (False), or sign with the longest-lived (True).
TAKE_LONGEST_LIVED_CERT = False
# The folder recent Xcode reads, and the older one, relative to the account's home.
XCODE_PROFILES = "Library/Developer/Xcode/UserData/Provisioning Profiles"
OLD_PROFILES = "Library/MobileDevice/Provisioning Profiles"
UUID = re.compile(r"[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}")
EXIT_STOP = 3


def stop(item, reason):
    """One plain line on stderr and exit 3. Callers pass fixed words only: no id, path or text from Apple."""
    print(f"ios-signing: {item}: {reason}; nothing was changed", file=sys.stderr)
    sys.exit(EXIT_STOP)


def openssl():
    for p in OPENSSL:
        if p == "openssl" or os.path.exists(p):
            return p


def b64url(b):
    return base64.urlsafe_b64encode(b).rstrip(b"=").decode()


def der_to_raw(sig):
    """ECDSA signature: DER SEQUENCE{r, s} -> r||s, 32 bytes each (what JWT's ES256 wants)."""
    assert sig[0] == 0x30
    i = 2 if sig[1] < 0x80 else 2 + (sig[1] & 0x7F)
    out = b""
    for _ in range(2):
        assert sig[i] == 0x02
        n = sig[i + 1]
        out += sig[i + 2:i + 2 + n].lstrip(b"\x00").rjust(32, b"\x00")
        i += 2 + n
    return out


class Asc:
    def __init__(self, key_id, issuer, key_path):
        self.key_id, self.issuer, self.key_path = key_id, issuer, key_path
        self._token, self._exp = None, 0

    def token(self):
        now = int(time.time())
        if self._token and now < self._exp - 60:
            return self._token
        head = b64url(json.dumps({"alg": "ES256", "kid": self.key_id, "typ": "JWT"}).encode())
        body = b64url(json.dumps({"iss": self.issuer, "iat": now, "exp": now + 1200, "aud": "appstoreconnect-v1"}).encode())
        msg = f"{head}.{body}".encode()
        der = subprocess.run([openssl(), "dgst", "-sha256", "-sign", self.key_path], input=msg, capture_output=True, check=True).stdout
        self._token, self._exp = f"{head}.{body}.{b64url(der_to_raw(der))}", now + 1200
        return self._token

    def call(self, method, path, query=None):
        """A GET, answered in full: anything else is refused before a request is made."""
        if method != "GET":
            raise ValueError("ios-signing only reads from App Store Connect")
        url = API + path + ("?" + urllib.parse.urlencode(query) if query else "")
        req = urllib.request.Request(url, method="GET", headers={"Authorization": f"Bearer {self.token()}"})
        try:
            with urllib.request.urlopen(req, timeout=60) as r:
                raw = r.read()
        except urllib.error.HTTPError as e:
            stop("App Store Connect", f"answered {e.code}")
        except (urllib.error.URLError, TimeoutError, OSError):
            stop("App Store Connect", "could not be reached")
        reply = json.loads(raw) if raw else {}
        if (reply.get("links") or {}).get("next"):
            stop("App Store Connect", "answered with more than one page")
        return reply


def days_left(expiration):
    exp = datetime.datetime.fromisoformat(expiration.replace("Z", "+00:00"))
    return (exp - datetime.datetime.now(datetime.timezone.utc)).days


def requests_push():
    ios = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "iOS")
    entitlements = plistlib.loads(read(os.path.join(ios, "Suslik.entitlements")))
    info = plistlib.loads(read(os.path.join(ios, "Info.plist")))
    push = "aps-environment" in entitlements
    if push != ("remote-notification" in info.get("UIBackgroundModes", [])):
        stop("push", "the app entitlement and background mode disagree")
    return push


def app_id(asc, identifier, push):
    found = [b for b in asc.call("GET", "/bundleIds", query={"filter[identifier]": identifier, "limit": "200"})["data"]
             if b["attributes"]["identifier"] == identifier]
    if len(found) != 1:
        stop("app id", "not registered" if not found else "registered more than once")
    bundle = found[0]["id"]
    if not push:
        return bundle
    # Apple rejects limit on this relationship. Asc.call still rejects a second page.
    caps = asc.call("GET", f"/bundleIds/{bundle}/bundleIdCapabilities")["data"]
    if not any(c["attributes"].get("capabilityType") == "PUSH_NOTIFICATIONS" for c in caps):
        stop("app id", "Push Notifications is off")
    return bundle


def valid_identities(kc):
    """SHA-1s of the keychain's valid code signing identities (certificate, private key and a trusted chain)."""
    r = subprocess.run(["security", "find-identity", "-v", "-p", "codesigning", kc], capture_output=True, text=True)
    if r.returncode != 0:
        stop("certificate", "the keychain's signing identities could not be listed")
    return {line.split()[1].upper() for line in r.stdout.splitlines() if line.strip()[:1].isdigit() and ")" in line}


def distribution_cert(asc, kc):
    have = valid_identities(kc)
    certs = asc.call("GET", "/certificates", query={"filter[certificateType]": "DISTRIBUTION", "limit": "200"})["data"]
    mine = []
    for c in certs:
        sha1 = hashlib.sha1(base64.b64decode(c["attributes"]["certificateContent"])).hexdigest().upper()
        if sha1 in have:
            mine.append((days_left(c["attributes"]["expirationDate"]), c["id"], sha1))
    if not mine:
        stop("certificate", "no Apple Distribution certificate is a valid identity in the keychain "
                            "(outside the user's login session none counts as valid)")
    usable = [m for m in mine if m[0] >= CERT_MIN_DAYS_LEFT]
    if not usable:
        stop("certificate", f"expires in under {CERT_MIN_DAYS_LEFT} days")
    if len(usable) > 1 and not TAKE_LONGEST_LIVED_CERT:
        stop("certificate", "more than one usable Apple Distribution certificate in the keychain; remove the extra one by hand")
    _, cid, sha1 = max(usable)
    return cid, sha1


def app_store_profile(asc, name, bundle, cert_id):
    found = [p for p in asc.call("GET", "/profiles", query={"filter[name]": name, "include": "certificates,bundleId",
                                                             "limit": "200"})["data"]
             if p["attributes"]["name"] == name]
    if len(found) != 1:
        stop("profile", "none with this name at App Store Connect" if not found else "more than one with this name")
    p = found[0]
    a, rel = p["attributes"], p["relationships"]
    if a["profileType"] != "IOS_APP_STORE":
        stop("profile", "not an App Store profile")
    if a["profileState"] != "ACTIVE":
        stop("profile", "not active")
    if (rel["bundleId"].get("data") or {}).get("id") != bundle:
        stop("profile", "made for another app id")
    if cert_id not in {c["id"] for c in rel["certificates"].get("data") or []}:
        stop("profile", "does not hold the keychain's certificate")
    if days_left(a["expirationDate"]) < PROFILE_MIN_DAYS_LEFT:
        stop("profile", f"expires in under {PROFILE_MIN_DAYS_LEFT} days")
    if not UUID.fullmatch(a["uuid"]):
        stop("profile", "App Store Connect gave a malformed uuid")
    return a["uuid"], base64.b64decode(a["profileContent"])


def home():
    """The account's own home, where Xcode looks, whatever $HOME says."""
    return pwd.getpwuid(os.getuid()).pw_dir


def profile_paths(uuid):
    """(Xcode's copy, the older folder's copy) of the profile."""
    return tuple(os.path.join(home(), d, f"{uuid}.mobileprovision") for d in (XCODE_PROFILES, OLD_PROFILES))


def read(path):
    with open(path, "rb") as f:
        return f.read()


def installed_profile(uuid, content, push):
    xcode, old = profile_paths(uuid)
    if not os.path.isfile(xcode):
        stop("profile file", "not in Xcode's profile folder; install it by hand (iOS/README.md)")
    if read(xcode) != content:
        stop("profile file", "differs from App Store Connect's")
    if os.path.exists(old) and read(old) != content:
        stop("profile file", "the copy in the MobileDevice folder differs from App Store Connect's")
    # security cms -D tries to import certificates into a default keychain.
    # Check the signed profile against macOS system roots without importing anything.
    roots = subprocess.run(["security", "find-certificate", "-a", "-p",
                            "/System/Library/Keychains/SystemRootCertificates.keychain"], capture_output=True)
    if roots.returncode != 0 or not roots.stdout:
        stop("profile file", "cannot read system roots")
    r = subprocess.run([openssl(), "cms", "-verify", "-purpose", "any", "-inform", "DER", "-in", xcode,
                        "-CAfile", "/dev/stdin"], input=roots.stdout, capture_output=True)
    if r.returncode != 0:
        stop("profile file", "could not be decoded")
    entitlements = plistlib.loads(r.stdout)["Entitlements"]
    if push and entitlements.get("aps-environment") != "production":
        stop("profile file", "lacks the production Push entitlement")


def check(args):
    env = {k: os.environ.get(k) for k in ("ASC_KEY_ID", "ASC_ISSUER_ID", "ASC_KEY_PATH")}
    missing = [k for k, v in env.items() if not v]
    if missing:
        stop("setup", f"{', '.join(missing)} not set")
    asc = Asc(env["ASC_KEY_ID"], env["ASC_ISSUER_ID"], os.path.expanduser(env["ASC_KEY_PATH"]))
    push = requests_push()
    bundle = app_id(asc, args.bundle_id, push)
    cert_id, sha1 = distribution_cert(asc, args.keychain)
    uuid, content = app_store_profile(asc, args.profile_name, bundle, cert_id)
    installed_profile(uuid, content, push)
    return sha1, uuid


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--keychain", required=True)
    ap.add_argument("--bundle-id", required=True)
    ap.add_argument("--profile-name", default="Suslik iPhone App Store")
    args = ap.parse_args()
    try:
        sha1, uuid = check(args)
    except Exception as e:  # no traceback: it would carry paths and Apple's text into the public log
        stop("unexpected", type(e).__name__)
    print(f"IOS_SIGN_IDENTITY={sha1}")
    print(f"IOS_PROFILE_UUID={uuid}")


if __name__ == "__main__":
    main()
