#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Suslik.app's language folders (scripts/bundle.sh): only the languages the String Catalog lists go into the app.

    app_languages.py list CATALOG                  the catalog's source language and every localization, one per line
    app_languages.py copy FROM TO LANGUAGE...      copies those languages' folders; nothing in FROM is changed
    app_languages.py check RESOURCES LANGUAGE...   the .lproj entries directly in RESOURCES are exactly those folders

This checks language FOLDER NAMES only. It doesn't check the files inside them, or any other part of the app. A
language's folder name is its code as the catalog writes it: before another language is added, check the name the
real tools give its folder. Messages name no path and repeat nothing unexpected that was read. Stdlib only.
Tests: scripts/test_app_languages.py.
"""
from __future__ import annotations

import json
import os
import re
import subprocess
import sys

# A plain language code ("en", "pt-BR", "zh-Hans"), so never a path, an option or shell code.
CODE = re.compile(r"[A-Za-z]{2,3}(-[A-Za-z0-9]{2,8})*")


class Refused(Exception):
    """Why the build stops. Fixed words and checked language codes only."""


def checked(codes: list) -> list[str]:
    for code in codes:
        if not isinstance(code, str) or not CODE.fullmatch(code):
            raise Refused("a language is not a plain language code")
    found = sorted(set(codes))
    if not found:
        raise Refused("no languages")
    if len({code.lower() for code in found}) != len(found):
        raise Refused("two languages differ only in case")
    return found


def unique(pairs: list) -> dict:
    d = dict(pairs)
    if len(d) != len(pairs):
        raise Refused("the string catalog repeats a name")   # JSON would keep only the last one
    return d


def part(value) -> dict:
    if not isinstance(value, dict) or not value:
        raise Refused("the string catalog is empty or malformed")
    return value


def languages(catalog: str) -> list[str]:
    try:
        with open(catalog, encoding="utf-8") as f:
            data = part(json.load(f, object_pairs_hook=unique))
    except (OSError, ValueError, RecursionError):
        raise Refused("the string catalog can't be read") from None
    codes = [data.get("sourceLanguage")]
    for entry in part(data.get("strings")).values():
        if not isinstance(entry, dict):
            raise Refused("the string catalog is empty or malformed")
        if "localizations" in entry:   # most strings have none: the key is the English text
            for code, localization in part(entry["localizations"]).items():
                part(localization)
                codes.append(code)
    return checked(codes)


def folders(codes: list[str]) -> set[str]:
    return {code + ".lproj" for code in checked(codes)}


def copy(source: str, target: str, codes: list[str]) -> None:
    wanted = folders(codes)
    # Real names from the listing: opening a path would accept another case on the Mac's disk.
    try:
        with os.scandir(source) as entries:
            picked = sorted(e.path for e in entries if e.name in wanted and e.is_dir(follow_symlinks=False))
    except OSError:
        picked = []   # no resource folder: bundle.sh compiles the catalog itself
    for path in picked:
        if subprocess.run(["cp", "-R", path, os.path.join(target, "")], stderr=subprocess.DEVNULL).returncode:
            raise Refused("a language folder could not be copied")


def check(resources: str, codes: list[str]) -> None:
    missing = folders(codes)
    unexpected = 0
    with os.scandir(resources) as entries:   # these entries only: Sparkle has languages of its own, elsewhere
        for e in entries:
            if not e.name.lower().endswith(".lproj"):
                continue
            if e.name in missing and e.is_dir(follow_symlinks=False):
                missing.remove(e.name)
            else:
                unexpected += 1
    if missing or unexpected:
        raise Refused("the app's language folders are not the string catalog's: "
                      f"missing: {', '.join(sorted(missing)) or 'none'}; unexpected entries: {unexpected}")


def main(argv: list[str]) -> int:
    try:
        if len(argv) == 2 and argv[0] == "list":
            print("\n".join(languages(argv[1])))
        elif len(argv) > 3 and argv[0] == "copy":
            copy(argv[1], argv[2], argv[3:])
        elif len(argv) > 2 and argv[0] == "check":
            check(argv[1], argv[2:])
        else:
            raise Refused("usage: list CATALOG | copy FROM TO LANGUAGE... | check RESOURCES LANGUAGE...")
    except Refused as e:
        print(f"app_languages: {e}", file=sys.stderr)
        return 1
    except OSError:   # its text has the path
        print("app_languages: a folder could not be read, or cp could not run", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
