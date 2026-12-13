#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Checks that Suslik Exp (scripts/bundle.sh SUSLIK_EXP=1, the experimental channel's app: docs/EXPERIMENTAL.md) is
another app than Suslik, built from the same code, so the two run side by side on one Mac and share nothing:

    exp_app.py "out/Suslik.app" "out/Suslik Exp.app"

- its bundle id is Suslik's plus `.exp` (SuslikKit AppIdentity reads it: the Keychain items, Application Support,
  Caches, the VM folder and the temporary folders all follow), and its name is "Suslik Exp";
- its link scheme is its own (suslik-exp, never suslik: macOS hands a scheme two apps claim to either one), as are its
  link type's name and its Services port and menu item;
- its icon is another picture (Resources/AppIconExp.icns, the EXP badge);
- the update key, the minimum macOS and the executable are Suslik's (one key signs both channels' updates).

Exit 1 with every difference that is missing, or every sameness that is not. Stdlib only; run by ci.yml for every pull
request that builds the Mac app, from the build it made anyway.
"""
from __future__ import annotations

import hashlib
import os
import plistlib
import sys


def info(app: str) -> dict:
    with open(os.path.join(app, "Contents", "Info.plist"), "rb") as f:
        return plistlib.load(f)


def icon_hash(app: str, plist: dict) -> str:
    name = plist.get("CFBundleIconFile", "")
    path = os.path.join(app, "Contents", "Resources", name if name.endswith(".icns") else name + ".icns")
    try:
        with open(path, "rb") as f:
            return hashlib.sha256(f.read()).hexdigest()
    except OSError:
        return ""


def schemes(plist: dict) -> list[str]:
    return [s for t in plist.get("CFBundleURLTypes") or [] for s in t.get("CFBundleURLSchemes") or []]


def link_names(plist: dict) -> list[str]:
    return [t.get("CFBundleURLName", "") for t in plist.get("CFBundleURLTypes") or []]


def services(plist: dict, key: str) -> list[str]:
    out = []
    for s in plist.get("NSServices") or []:
        v = s.get(key)
        out.append(v.get("default", "") if isinstance(v, dict) else str(v or ""))
    return out


def problems(suslik_app: str, exp_app: str) -> list[str]:
    s, e = info(suslik_app), info(exp_app)
    out = []
    sid, eid = s.get("CFBundleIdentifier", ""), e.get("CFBundleIdentifier", "")
    if sid.endswith(".exp"):
        out.append(f"Suslik's bundle id {sid!r} ends in .exp: it would be taken for Suslik Exp")
    if eid != sid + ".exp":
        out.append(f"Suslik Exp's bundle id is {eid!r}, not Suslik's plus .exp ({sid + '.exp'!r})")
    for key in ("CFBundleName", "CFBundleDisplayName"):
        if e.get(key) != "Suslik Exp":
            out.append(f"Suslik Exp's {key} is {e.get(key)!r}, not 'Suslik Exp'")
        if s.get(key) == e.get(key):
            out.append(f"both apps' {key} is {s.get(key)!r}")
    if schemes(e) != ["suslik-exp"]:
        out.append(f"Suslik Exp's link schemes are {schemes(e)}, not ['suslik-exp']")
    if set(schemes(s)) & set(schemes(e)):
        out.append(f"both apps claim the link scheme(s) {sorted(set(schemes(s)) & set(schemes(e)))}")
    if set(link_names(s)) & set(link_names(e)):
        out.append(f"both apps' link types are named {sorted(set(link_names(s)) & set(link_names(e)))}")
    for key, what in (("NSPortName", "Services port"), ("NSMenuItem", "Services menu item")):
        both = set(services(s, key)) & set(services(e, key))
        if both:
            out.append(f"both apps have the {what} {sorted(both)}")
    if not icon_hash(exp_app, e):
        out.append("Suslik Exp has no icon")
    elif icon_hash(exp_app, e) == icon_hash(suslik_app, s):
        out.append("Suslik Exp's icon is Suslik's (Resources/AppIconExp.icns, the EXP badge)")
    for key in ("SUPublicEDKey", "LSMinimumSystemVersion", "CFBundleExecutable"):
        if not s.get(key) or s.get(key) != e.get(key):
            out.append(f"{key} differs: Suslik {s.get(key)!r}, Suslik Exp {e.get(key)!r} (it must be the same)")
    return out


def main(argv: list[str]) -> int:
    if len(argv) != 2:
        print(__doc__.split("\n\n")[1], file=sys.stderr)
        return 2
    found = problems(*argv)
    for p in found:
        print(f"exp_app: {p}", file=sys.stderr)
    if found:
        return 1
    e = info(argv[1])
    print(f"Suslik Exp is its own app: {e['CFBundleIdentifier']}, {e['CFBundleName']!r}, "
          f"{schemes(e)[0]}://, its own icon and Services port; Suslik's update key")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
