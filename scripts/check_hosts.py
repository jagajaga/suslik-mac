#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Fail when the app, its scripts or its workflows name a server not on a short list: the app has no default server (a
fresh install asks for one and checks that server for updates), CI publishes only to this repository's GitHub releases,
and no one's own gateway belongs in the repo. Every http(s)/ws(s) URL's host in Sources/, Resources/, scripts/ and
.github/ must be one of HOSTS below or a subdomain of one: the services the app talks to, Apple, GitHub, Sparkle, and
the reserved example names (example.com/.org/.net, *.example, *.invalid, *.test, localhost).
  python3 scripts/check_hosts.py [--root DIR]      (mutants: scripts/test_check_hosts.py)
A new service the app connects to goes in HOSTS, in the same change."""
import argparse
import os
import re
import sys

DIRS = ["Sources", "Resources", "scripts", ".github"]
HOSTS = {
    # Reserved for examples and tests (RFC 2606, RFC 6761) and this machine.
    "example.com", "example.org", "example.net", "example", "invalid", "test", "localhost", "127.0.0.1",
    # Where the app is built, signed and published: GitHub (its API, uploads and release assets), Apple, Sparkle
    # (the project and its appcast namespace).
    "github.com", "githubusercontent.com", "apple.com", "sparkle-project.org", "andymatuschak.org",
    # What "Run Suslik on This Mac" downloads (Sources/SuslikKit/Setup).
    "docker.com", "tailscale.com",
    # Services the app links to or connects for the user.
    "anthropic.com", "openai.com", "google.com", "googleapis.com", "slack.com", "linear.app", "fireflies.ai",
    "withings.net", "ouraring.com", "open-meteo.com", "t.me", "firefox.com",
    # Where the keys for backups are made (Settings ▸ Backups ▸ Change where backups go).
    "hetzner.com", "digitalocean.com",
}
# The host of a URL (a regex's escaped dots count as dots); one without a dot ("https://x", "https://\(host)") is a
# placeholder, not a server.
URL = re.compile(r"\b(?:https?|wss?)://([a-z0-9-]+(?:\.[a-z0-9-]+)+)", re.I)


def allowed(host):
    host = host.lower().rstrip(".")
    return any(host == h or host.endswith("." + h) for h in HOSTS)


def hits(root):
    for top in DIRS:
        for d, dirs, files in os.walk(os.path.join(root, top)):
            dirs[:] = [x for x in dirs if x != ".build"]
            for name in files:
                p = os.path.join(d, name)
                try:
                    with open(p, "rb") as f:
                        text = f.read().decode("utf-8", "replace")
                except OSError:
                    continue
                for n, line in enumerate(text.splitlines(), 1):
                    for m in URL.finditer(line.replace("\\.", ".")):
                        if not allowed(m.group(1)):
                            yield os.path.relpath(p, root), n, m.group(1).lower()


def main():
    a = argparse.ArgumentParser()
    a.add_argument("--root", default=os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
    found = list(hits(a.parse_args().root))
    for p, n, h in found:
        print(f"{p}:{n}: names the host {h}, which is not in scripts/check_hosts.py's HOSTS", file=sys.stderr)
    print("every URL names a known host" if not found else f"{len(found)} URL(s) name an unknown host")
    return 1 if found else 0


if __name__ == "__main__":
    sys.exit(main())
