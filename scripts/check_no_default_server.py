#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Fail when the app or its scripts name the owner's server: the app has no default server (a fresh install asks for
one, updates come from the server signed in to) and the publisher's comes from outside the repo (scripts/defaults.sh).
  python3 scripts/check_no_default_server.py [--root DIR]      (mutants: scripts/test_check_no_default_server.py)"""
import argparse
import os
import sys

# Spelled in pieces so this file does not name it either.
TERMS = ["server" + ".example"]
DIRS = ["Sources", "Resources", "scripts", ".github"]


def hits(root):
    for top in DIRS:
        for d, _, files in os.walk(os.path.join(root, top)):
            for name in files:
                p = os.path.join(d, name)
                try:
                    with open(p, "rb") as f:
                        text = f.read().decode("utf-8", "replace").lower()
                except OSError:
                    continue
                for n, line in enumerate(text.splitlines(), 1):
                    for t in TERMS:
                        if t in line:
                            yield os.path.relpath(p, root), n, t


def main():
    a = argparse.ArgumentParser()
    a.add_argument("--root", default=os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
    found = list(hits(a.parse_args().root))
    for p, n, t in found:
        print(f"{p}:{n}: names the owner's server ({t}); the app has no default server", file=sys.stderr)
    print("no default server" if not found else f"{len(found)} line(s) name the owner's server")
    return 1 if found else 0


if __name__ == "__main__":
    sys.exit(main())
