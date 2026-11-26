#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Fails when the Mac and iPhone apps stop sharing their screens.

The screens both apps show live once, in Sources/SuslikUI; each app keeps only what its platform needs (the Mac's
windows, menus and AppKit chat list; the iPhone's tabs and UIKit pieces). Rules:

  1. Sources/SuslikUI speaks AppKit and UIKit only through its adapters: `import AppKit|UIKit|Cocoa` only in
     Platform.swift, and the platform types (NSWorkspace, NSColor, UIApplication, UIColor, ...) only there or inside
     an `#if os(...)` / `#if canImport(...)` block.
  2. No screen or component twice: a SwiftUI view type (`struct X: View` / `...Representable`) is defined once across
     the Mac app (Sources/Suslik), the shared screens (Sources/SuslikUI) and the iPhone app (iOS/App), also under a
     platform prefix or suffix (PhoneX, XiOS, MacX, ...).
  3. Every view the iPhone app keeps for itself says why on the line above it: `// iOS only: <reason>`.
  4. The brand is Суслик's picture (SuslikUI's BrandMark, from Resources/suslik-avatar.jpg), never an emoji standing in
     for it: no 🐹 / 🐿 in the apps' code (the Mac app, SuslikUI, the iPhone app).

  check_shared_ui.py [--root DIR]
"""
import argparse
import os
import re
import sys

PLATFORM_TYPES = re.compile(r"\b(NSWorkspace|NSApplication|NSApp\b|NSColor|NSImage|NSView|NSWindow|NSPasteboard|NSFont|NSScreen|"
                            r"UIApplication|UIColor|UIImage|UIView|UIWindow|UIPasteboard|UIFont|UIScreen|UIDevice)\b")
IMPORT = re.compile(r"^\s*import\s+(AppKit|UIKit|Cocoa)\b")
VIEW = re.compile(r"^\s*(?:@\w+(?:\([^)]*\))?\s+)*(?:public\s+|package\s+|private\s+|fileprivate\s+|internal\s+)?(?:final\s+)?struct\s+(\w+)"
                  r"(?:<[^>]*>)?\s*:\s*[^{]*\b(View|NSViewRepresentable|UIViewRepresentable|ViewModifier)\b")
AFFIX = re.compile(r"^(Phone|IOS|iOS|Mac|Touch)|(Phone|IOS|iOS|Mac)$")


def swift_files(root, rel):
    base = os.path.join(root, rel)
    for d, _, names in os.walk(base):
        for n in sorted(names):
            if n.endswith(".swift"):
                yield os.path.join(d, n)


def code(line):
    return re.sub(r'"(?:\\.|[^"\\])*"', '""', line).split("//")[0]


def check_adapters(root):
    bad = []
    for path in swift_files(root, "Sources/SuslikUI"):
        rel = os.path.relpath(path, root)
        if os.path.basename(path) == "Platform.swift":
            continue
        depth = 0
        for i, line in enumerate(open(path, encoding="utf-8"), 1):
            s = line.strip()
            if s.startswith("#if os(") or s.startswith("#if canImport(") or s.startswith("#if !os("):
                depth += 1
            elif s.startswith("#endif") and depth:
                depth -= 1
            if depth:
                continue
            if IMPORT.match(line):
                bad.append(f"{rel}:{i}: imports {IMPORT.match(line).group(1)} (only Platform.swift does)")
            elif PLATFORM_TYPES.search(code(line)):
                bad.append(f"{rel}:{i}: {PLATFORM_TYPES.search(code(line)).group(1)} outside Platform.swift and #if os(...)")
    return bad


def views(root, rel):
    out = []
    for path in swift_files(root, rel):
        lines = open(path, encoding="utf-8").read().split("\n")
        for i, line in enumerate(lines):
            m = VIEW.match(line)
            if m:
                out.append((m.group(1), os.path.relpath(path, root), i + 1, lines[:i]))
    return out


def check_duplicates(root):
    bad = []
    seen = {}
    for rel in ["Sources/Suslik", "Sources/SuslikUI", "iOS/App"]:
        for name, path, line, _ in views(root, rel):
            key = AFFIX.sub("", name) or name
            if key in seen and seen[key][0].split("/")[0:2] != path.split("/")[0:2]:
                bad.append(f"{path}:{line}: {name} is also {seen[key][1]} in {seen[key][0]}:{seen[key][2]}; share one (Sources/SuslikUI)")
            seen.setdefault(key, (path, name, line))
    return bad


def check_reasons(root):
    bad = []
    for name, path, line, before in views(root, "iOS/App"):
        above = [l.strip() for l in before[-6:]]
        if not any(l.startswith("// iOS only:") and len(l) > len("// iOS only:") + 3 for l in above):
            bad.append(f"{path}:{line}: {name} has no `// iOS only: <reason>` above it (or belongs in Sources/SuslikUI)")
    return bad


BRAND_EMOJI = ("\U0001F439", "\U0001F43F")   # hamster, chipmunk


def check_brand(root):
    bad = []
    for rel in ["Sources/Suslik", "Sources/SuslikUI", "iOS/App"]:
        for path in swift_files(root, rel):
            for i, line in enumerate(open(path, encoding="utf-8"), 1):
                if any(e in line for e in BRAND_EMOJI):
                    bad.append(f"{os.path.relpath(path, root)}:{i}: an emoji stands in for the brand mark; use BrandMark")
    return bad


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--root", default=os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
    root = ap.parse_args().root
    bad = check_adapters(root) + check_duplicates(root) + check_reasons(root) + check_brand(root)
    for b in bad:
        print(b)
    if bad:
        print(f"check_shared_ui: {len(bad)} problem(s); see the rules at the top of scripts/check_shared_ui.py", file=sys.stderr)
        return 1
    print("check_shared_ui: the apps share their screens")
    return 0


if __name__ == "__main__":
    sys.exit(main())
