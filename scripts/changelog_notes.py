#!/usr/bin/env python3
"""The user's notes of a Mac build, for scripts/publish.sh: the `Changelog:` paragraphs of the commits since the
previous release tag (or of the last 14 days when there is none), newest first, as a JSON array of strings.

A paragraph starts at a line `Changelog: <words>` and goes on until a blank line; its lines are joined with one space.
`Changelog: none` (internal work) is left out, as is a line said twice. At most 40 notes of at most 300 characters
each, the limits a server takes them with from sparkle.json. The words are kept as written (any language).

    changelog_notes.py [REV] [--exp]   REV: the build's commit (default HEAD); --exp: a build of Suslik Exp, whose
                                       previous release is the previous exp-<version> tag (docs/EXPERIMENTAL.md)
"""
from __future__ import annotations

import json
import re
import subprocess
import sys

MAX_NOTES = 40
MAX_CHARS = 300
FALLBACK = "14 days ago"
SEP = "\x1e"  # between commit messages in `git log` output

_START = re.compile(r"^\s*Changelog:\s*(.*)$")


def notes(message: str) -> list[str]:
    """The `Changelog:` paragraphs of one commit message, in order; `none` left out."""
    out: list[str] = []
    cur: list[str] | None = None

    def close() -> None:
        if cur is None:
            return
        text = " ".join(p for p in cur if p).strip()
        if text and text.rstrip(".").strip().lower() != "none":
            out.append(text)

    for line in message.splitlines():
        m = _START.match(line)
        if m:
            close()
            cur = [m.group(1).strip()]
        elif cur is not None:
            if not line.strip():
                close()
                cur = None
            else:
                cur.append(line.strip())
    close()
    return out


def collect(messages: list[str]) -> list[str]:
    """Every note of the messages (newest first), each once, capped as the gateway takes them."""
    seen: set[str] = set()
    out: list[str] = []
    for msg in messages:
        for n in notes(msg):
            if len(n) > MAX_CHARS:
                n = n[: MAX_CHARS - 1].rstrip() + "…"
            if n in seen:
                continue
            seen.add(n)
            out.append(n)
            if len(out) == MAX_NOTES:
                return out
    return out


def git(*args: str) -> str:
    return subprocess.run(["git", *args], check=True, capture_output=True, text=True, encoding="utf-8").stdout


def previous_tag(rev: str, match: str = "v[0-9]*") -> str | None:
    """The newest release tag before REV (a tag on REV itself is this build's own)."""
    for base in (rev, rev + "^"):
        try:
            tag = git("describe", "--tags", "--abbrev=0", "--match", match, base).strip()
        except subprocess.CalledProcessError:
            return None
        if git("rev-list", "-n1", tag).strip() != git("rev-parse", rev).strip():
            return tag
    return None


def messages(rev: str, match: str = "v[0-9]*") -> list[str]:
    tag = previous_tag(rev, match)
    rng = [f"{tag}..{rev}"] if tag else [f"--since={FALLBACK}", rev]
    out = git("log", f"--format=%B{SEP}", *rng)
    return [m for m in out.split(SEP) if m.strip()]


def main(argv: list[str]) -> int:
    args = [a for a in argv[1:] if a != "--exp"]
    rev = args[0] if args else "HEAD"
    try:
        found = collect(messages(rev, "exp-[0-9]*" if "--exp" in argv[1:] else "v[0-9]*"))
    except (subprocess.CalledProcessError, OSError) as e:
        print(f"changelog_notes: {e}", file=sys.stderr)
        found = []
    print(json.dumps(found, ensure_ascii=False))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
