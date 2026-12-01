#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Makes sure the signing keychain can sign the iPhone app for the App Store, through the App Store Connect API.

    ios-signing.py --keychain KC --keychain-password-file F [--bundle-id ID] [--profile-name NAME]

Uses ASC_KEY_ID, ASC_ISSUER_ID, ASC_KEY_PATH and APPLE_TEAM_ID from the environment (scripts/ios-testflight.sh loads
~/.suslik-signing/asc.env). The keychain must be unlocked and on the search list. Each step reuses what exists:

1. the bundle id (registered if missing), with the Push Notifications capability (turned on if missing; the profile is
   then made again, as Apple's old one lacks the aps-environment entitlement);
2. an Apple Distribution certificate whose private key is in the keychain; when none is, a new key and certificate
   (the key also kept as ~/.suslik-signing/ios-distribution-<serial>.p12, mode 600, its password next to it);
3. Apple's WWDR G3 intermediate in the keychain, so the identity is valid;
4. an active App Store profile for the bundle id with that certificate, installed where xcodebuild looks.

Prints shell assignments, nothing secret: IOS_SIGN_IDENTITY (the certificate's SHA-1), IOS_PROFILE_NAME, IOS_PROFILE_UUID.
Only the standard library and openssl: the Mac's python3 has no cryptography package.
"""
import argparse
import base64
import datetime
import hashlib
import json
import os
import secrets
import shlex
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request

API = "https://api.appstoreconnect.apple.com/v1"
WWDR_G3 = "https://www.apple.com/certificateauthority/AppleWWDRCAG3.cer"
SIGNING_DIR = os.path.expanduser("~/.suslik-signing")
PROFILE_DIRS = [os.path.expanduser("~/Library/MobileDevice/Provisioning Profiles"),
                os.path.expanduser("~/Library/Developer/Xcode/UserData/Provisioning Profiles")]
# A certificate this close to expiring is replaced rather than used: an upload signed with it would expire in testers' hands.
MIN_DAYS_LEFT = 30


def log(msg):
    print(f"ios-signing: {msg}", file=sys.stderr)


def openssl():
    for p in ("/opt/homebrew/bin/openssl", "/usr/local/bin/openssl", "openssl"):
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

    def call(self, method, path, body=None, query=None):
        url = API + path + ("?" + urllib.parse.urlencode(query) if query else "")
        req = urllib.request.Request(url, method=method, data=json.dumps(body).encode() if body is not None else None,
                                     headers={"Authorization": f"Bearer {self.token()}", "Content-Type": "application/json"})
        try:
            with urllib.request.urlopen(req, timeout=60) as r:
                raw = r.read()
                return json.loads(raw) if raw else {}
        except urllib.error.HTTPError as e:
            detail = e.read().decode(errors="replace")
            try:
                detail = "; ".join(f"{x.get('title')}: {x.get('detail')}" for x in json.loads(detail).get("errors", []))
            except ValueError:
                pass
            sys.exit(f"ios-signing: {method} {path} answered {e.code}: {detail}")


def keychain_identities(kc):
    """SHA-1s of every code signing identity (certificate with its private key) in the keychain."""
    out = subprocess.run(["security", "find-identity", "-p", "codesigning", kc], capture_output=True, text=True).stdout
    return {line.split()[1].upper() for line in out.splitlines() if line.strip()[:1].isdigit() and ")" in line}


def keychain_has_cert(kc, sha1):
    out = subprocess.run(["security", "find-certificate", "-a", "-Z", kc], capture_output=True, text=True).stdout
    return sha1.upper() in out.upper()


def bundle_id(asc, identifier, team):
    found = asc.call("GET", "/bundleIds", query={"filter[identifier]": identifier, "limit": "200"})["data"]
    for b in found:
        if b["attributes"]["identifier"] == identifier:
            return b["id"]
    log(f"registering the bundle id {identifier}")
    return asc.call("POST", "/bundleIds", {"data": {"type": "bundleIds", "attributes": {
        "identifier": identifier, "name": "Suslik iPhone", "platform": "IOS", "seedId": team}}})["data"]["id"]


def push_capability(asc, bundle):
    """Turns on Push Notifications for the bundle id; True when it was off (the profile must be made again)."""
    caps = asc.call("GET", f"/bundleIds/{bundle}/bundleIdCapabilities", query={"limit": "200"})["data"]
    if any(c["attributes"].get("capabilityType") == "PUSH_NOTIFICATIONS" for c in caps):
        return False
    log("turning on Push Notifications for the bundle id")
    asc.call("POST", "/bundleIdCapabilities", {"data": {"type": "bundleIdCapabilities",
                                                        "attributes": {"capabilityType": "PUSH_NOTIFICATIONS"},
                                                        "relationships": {"bundleId": {"data": {"type": "bundleIds", "id": bundle}}}}})
    return True


def days_left(cert):
    exp = datetime.datetime.fromisoformat(cert["attributes"]["expirationDate"].replace("Z", "+00:00"))
    return (exp - datetime.datetime.now(datetime.timezone.utc)).days


def distribution_cert(asc, kc, kc_pass):
    have = keychain_identities(kc)
    certs = asc.call("GET", "/certificates", query={"filter[certificateType]": "DISTRIBUTION", "limit": "200"})["data"]
    usable = []
    for c in certs:
        sha1 = hashlib.sha1(base64.b64decode(c["attributes"]["certificateContent"])).hexdigest().upper()
        if sha1 in have and days_left(c) >= MIN_DAYS_LEFT:
            usable.append((days_left(c), c["id"], sha1))
    if usable:
        _, cid, sha1 = max(usable)
        return cid, sha1
    log(f"no Apple Distribution certificate with its key in the keychain ({len(certs)} on the team): making one")
    return new_distribution_cert(asc, kc, kc_pass)


def new_distribution_cert(asc, kc, kc_pass):
    ossl = openssl()
    with tempfile.TemporaryDirectory() as tmp:
        key, csr = os.path.join(tmp, "key.pem"), os.path.join(tmp, "req.csr")
        subprocess.run([ossl, "genrsa", "-out", key, "2048"], check=True, capture_output=True)
        subprocess.run([ossl, "req", "-new", "-key", key, "-out", csr, "-subj", "/CN=Suslik iPhone Distribution/C=NL"],
                       check=True, capture_output=True)
        created = asc.call("POST", "/certificates", {"data": {"type": "certificates", "attributes": {
            "certificateType": "DISTRIBUTION", "csrContent": open(csr).read()}}})["data"]
        der = base64.b64decode(created["attributes"]["certificateContent"])
        serial = created["attributes"].get("serialNumber", created["id"])
        cer = os.path.join(tmp, "cert.cer")
        open(cer, "wb").write(der)
        # A .p12 kept beside the other signing files (mode 600), so the key survives the keychain; its password beside it.
        p12_pass = secrets.token_urlsafe(24)
        p12 = os.path.join(SIGNING_DIR, f"ios-distribution-{serial}.p12")
        old = os.umask(0o077)
        try:
            pem = os.path.join(tmp, "cert.pem")
            subprocess.run([ossl, "x509", "-inform", "DER", "-in", cer, "-out", pem], check=True, capture_output=True)
            subprocess.run([ossl, "pkcs12", "-export", "-legacy", "-inkey", key, "-in", pem, "-out", p12,
                            "-passout", "env:P12_PASS", "-name", "Suslik iPhone Distribution"],
                           env={**os.environ, "P12_PASS": p12_pass}, check=True, capture_output=True)
            with open(p12 + ".pass", "w") as f:
                f.write(p12_pass)
        finally:
            os.umask(old)
        os.chmod(p12, 0o600)
        os.chmod(p12 + ".pass", 0o600)
        subprocess.run(["security", "import", p12, "-k", kc, "-f", "pkcs12", "-P", p12_pass,
                        "-T", "/usr/bin/codesign", "-T", "/usr/bin/security", "-T", "/usr/bin/productbuild"],
                       check=True, capture_output=True)
    # Lets codesign use the new key without asking (there is no one at the screen to answer).
    subprocess.run(["security", "set-key-partition-list", "-S", "apple-tool:,apple:,codesign:", "-s", "-k", kc_pass, kc],
                   check=True, capture_output=True)
    sha1 = hashlib.sha1(der).hexdigest().upper()
    log(f"made Apple Distribution certificate {serial}, key imported into the keychain")
    return created["id"], sha1


def wwdr_g3(kc):
    with tempfile.TemporaryDirectory() as tmp:
        path = os.path.join(tmp, "wwdr.cer")
        with urllib.request.urlopen(WWDR_G3, timeout=60) as r:
            der = r.read()
        if keychain_has_cert(kc, hashlib.sha1(der).hexdigest()):
            return
        open(path, "wb").write(der)
        subprocess.run(["security", "import", path, "-k", kc], check=True, capture_output=True)
        log("added Apple's WWDR G3 intermediate to the keychain")


def app_store_profile(asc, name, bundle, cert_id, fresh=False):
    found = asc.call("GET", "/profiles", query={"filter[name]": name, "include": "certificates,bundleId", "limit": "200"})
    for p in ([] if fresh else found["data"]):
        a = p["attributes"]
        certs = {c["id"] for c in p["relationships"]["certificates"]["data"]} if "data" in p["relationships"]["certificates"] else set()
        if a["name"] == name and a["profileType"] == "IOS_APP_STORE" and a["profileState"] == "ACTIVE" \
                and p["relationships"]["bundleId"].get("data", {}).get("id") == bundle and cert_id in certs:
            return p
    for p in found["data"]:
        if p["attributes"]["name"] == name:
            log(f"removing the stale profile {p['attributes']['uuid']} ({p['attributes']['profileState']})")
            asc.call("DELETE", f"/profiles/{p['id']}")
    log(f"making the App Store profile \"{name}\"")
    return asc.call("POST", "/profiles", {"data": {"type": "profiles", "attributes": {"name": name, "profileType": "IOS_APP_STORE"},
                                                   "relationships": {"bundleId": {"data": {"type": "bundleIds", "id": bundle}},
                                                                     "certificates": {"data": [{"type": "certificates", "id": cert_id}]}}}})["data"]


def install_profile(p):
    content = base64.b64decode(p["attributes"]["profileContent"])
    for d in PROFILE_DIRS:
        os.makedirs(d, exist_ok=True)
        with open(os.path.join(d, p["attributes"]["uuid"] + ".mobileprovision"), "wb") as f:
            f.write(content)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--keychain", required=True)
    ap.add_argument("--keychain-password-file", required=True)
    ap.add_argument("--bundle-id", default="me.jagajaga.suslik.ios")
    ap.add_argument("--profile-name", default="Suslik iPhone App Store")
    args = ap.parse_args()
    env = {k: os.environ.get(k) for k in ("ASC_KEY_ID", "ASC_ISSUER_ID", "ASC_KEY_PATH", "APPLE_TEAM_ID")}
    missing = [k for k, v in env.items() if not v]
    if missing:
        sys.exit(f"ios-signing: {', '.join(missing)} not set")
    asc = Asc(env["ASC_KEY_ID"], env["ASC_ISSUER_ID"], os.path.expanduser(env["ASC_KEY_PATH"]))
    kc_pass = open(args.keychain_password_file).read().strip()

    bundle = bundle_id(asc, args.bundle_id, env["APPLE_TEAM_ID"])
    capability_added = push_capability(asc, bundle)
    wwdr_g3(args.keychain)
    cert_id, sha1 = distribution_cert(asc, args.keychain, kc_pass)
    profile = app_store_profile(asc, args.profile_name, bundle, cert_id, fresh=capability_added)
    install_profile(profile)
    print(f"IOS_SIGN_IDENTITY={sha1}")
    print(f"IOS_PROFILE_NAME={shlex.quote(profile['attributes']['name'])}")
    print(f"IOS_PROFILE_UUID={profile['attributes']['uuid']}")


if __name__ == "__main__":
    main()
