#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Fails when the apps' words slip back into jargon or break a sentence in two (CONTRIBUTING.md "UI truth").

What it reads: every key of the strings catalog (Sources/Suslik/Resources/Localizable.xcstrings: every localized
string of the Mac and iPhone apps) and the string literals on UI lines of the apps' Swift (Text, Button, Label,
.help, String(localized:) ...; in SuslikKit only String(localized:), the rest of it is data).

Rules:
  1. No banned term (BANNED below: the server's storage words, status codes, program and file names) unless
     scripts/plain-words-allow.txt allows that term in that file, with a reason. A catalog key counts as written in
     the Swift file(s) whose literal makes it.
  2. No line break inside a sentence: a "\\n" must follow the end of a sentence (. ! ? : …) or another break.
  3. No `localizedDescription` outside logging: an error reaches the screen through PlainReason (SuslikKit
     PlainWords.swift) only.

  check_plain_words.py [--root DIR]
"""
import argparse
import json
import os
import re
import sys

# term -> pattern (case-insensitive). The term is what the allowlist names.
BANNED = {
    "namespace": r"\bnamespaces?\b",
    "episode": r"\bepisodes?\b",
    "as written": r"\bas written\b",
    "the graph": r"\b(the|in the) graph\b",
    "entities": r"\bentit(y|ies)\b",
    "HTTP code": r"\bHTTP ?(\d|%|\\\()",
    "status code": r"\bstatus ?(\d|%l?l?d|\\\()",
    "manual": r"\bmanual\b",
    "cx_": r"\bcx[_-]",
    "file name": r"\b[\w-]+\.(py|js|json|toml|sh|ya?ml|sqlite|db|log)\b",
    "container": r"\bcontainers?\b",
    "systemd": r"\bsystemd\b",
    "watermark": r"\bwatermarks?\b",
    "feeder": r"\bfeeders?\b",
    "MCP": r"\bMCP\b",
}
BANNED_RE = {t: re.compile(p, re.I if t != "MCP" else 0) for t, p in BANNED.items()}

CATALOG = "Sources/Suslik/Resources/Localizable.xcstrings"
UI_DIRS = ["Sources/Suslik", "Sources/SuslikUI", "iOS/App"]
KIT_DIRS = ["Sources/SuslikKit"]
# A literal on a line with one of these is words on screen.
UI_CALL = re.compile(r"\b(Text|Button|Label|LabeledContent|Section|Toggle|InspectorSection|ContentUnavailableView|Menu|Picker|"
                     r"confirmationDialog|alert|navigationTitle|help|accessibilityLabel|accessibilityHint|SetupCard|"
                     r"ConnectGroupHeader|SecretsBadge)\(|String\(localized:|LocalizedStringKey\(")
# In SuslikKit: its localized words, and the message of an error it makes (shown as it is).
KIT_CALL = re.compile(r"String\(localized:|GatewayError\(|UploadFailure\(|Failure\(message:")
LOGGING = re.compile(r"\b(NSLog|print|trace|note|log|Log\.\w+|logger\.\w+|LiveDiagnostics\.shared\.note|errors\.append)\(")
# A break that ends nothing: after anything but the end of a sentence or another break.
MID_BREAK = re.compile(r"[^.!?:…\n»\"”)]\n(?!\n)")


def read(path):
    with open(path, encoding="utf-8") as f:
        return f.read()


def swift_files(root, rels):
    for rel in rels:
        for d, _, names in os.walk(os.path.join(root, rel)):
            for n in sorted(names):
                if n.endswith(".swift"):
                    yield os.path.join(d, n)


def code_part(line):
    """The line without its // comment (outside a string literal)."""
    inside = False
    i = 0
    while i < len(line):
        c = line[i]
        if c == "\\" and inside:
            i += 2
            continue
        if c == '"':
            inside = not inside
        elif not inside and line.startswith("//", i):
            return line[:i]
        i += 1
    return line


def load_allow(root):
    """{(term, file)}: from scripts/plain-words-allow.txt, `term | file | why` per line (# comments)."""
    allow, bad = set(), []
    path = os.path.join(root, "scripts/plain-words-allow.txt")
    if not os.path.exists(path):
        return allow, bad
    for n, raw in enumerate(read(path).split("\n"), 1):
        line = raw.split("#", 1)[0].strip() if not raw.lstrip().startswith("#") else ""
        if not line:
            continue
        parts = [p.strip() for p in line.split("|")]
        if len(parts) != 3 or not all(parts) or (parts[0] not in BANNED and parts[0] != "localizedDescription"):
            bad.append(f"plain-words-allow.txt:{n}: want `term | file | why` with a term from BANNED (or localizedDescription): {raw.strip()}")
            continue
        allow.add((parts[0], parts[1]))
    return allow, bad


def strings_in(code):
    """(start, text) of each string literal on a line of Swift, its interpolations "\\(...)" read as "%@" and the
    literals inside them yielded on their own. Raw (#"...") and multi-line literals are left out."""
    out = []

    def read(i):  # at an opening quote; returns (text, index after the closing quote)
        text, i = "", i + 1
        while i < len(code):
            c = code[i]
            if c == "\\" and code.startswith("\\(", i):
                depth, j = 1, i + 2
                while j < len(code) and depth:
                    if code[j] == '"':
                        at = j
                        inner, j = read(j)
                        out.append((at, inner))
                        continue
                    depth += {"(": 1, ")": -1}.get(code[j], 0)
                    j += 1
                text, i = text + "%@", j
            elif c == "\\":
                text, i = text + code[i:i + 2], i + 2
            elif c == '"':
                return text, i + 1
            else:
                text, i = text + c, i + 1
        return text, i

    i = 0
    while i < len(code):
        if code.startswith('#"', i):  # a raw string (a pattern): not words
            end = code.find('"#', i + 2)
            i = len(code) if end < 0 else end + 2
        elif code[i] == '"' and not code.startswith('"""', i):
            start = i
            text, i = read(i)
            out.append((start, text))
        else:
            i += 1
    return out


# A literal that is a name for the code, not words: a probe's, a frame's, a case value.
# A key into a dictionary (t["episodes"]) or an argument of a lowercase helper (n("entities")) is the code's too.
NOT_WORDS = re.compile(r"(probe:|[pP]robe\(|setupFrame\(|accessibilityIdentifier\(|\.tag\(|id:|forKey:|named:|systemName:|systemImage:"
                       r"|\w\[|(?<![\w.])[a-z]\w*\(|[=!]=)\s*$")


def literals(root):
    """(file, line number, text) of every UI literal in the apps' Swift."""
    for dirs, call in ((UI_DIRS, UI_CALL), (KIT_DIRS, KIT_CALL)):
        for path in swift_files(root, dirs):
            rel = os.path.relpath(path, root)
            for n, line in enumerate(read(path).split("\n"), 1):
                code = code_part(line)
                if code.lstrip().startswith("///") or not call.search(code):
                    continue
                is_case = code.lstrip().startswith("case ")
                for start, text in strings_in(code):
                    before = code[:start]
                    if NOT_WORDS.search(before):
                        continue
                    # `case "manual":` / `case "a", "b":` -- the value matched, not words shown.
                    if is_case and ":" not in re.sub(r'"(?:[^"\\]|\\.)*"', "", before.split("case ", 1)[-1]):
                        continue
                    yield rel, n, text


def key_pattern(key):
    """A catalog key as the regex of the Swift literal that makes it ("%@" / "%lld" are interpolations)."""
    out = ""
    for part in re.split(r"(%(?:\d+\$)?(?:@|l?l?d|f|\.\d+f))", key):
        if re.fullmatch(r"%(?:\d+\$)?(?:@|l?l?d|f|\.\d+f)", part or "x"):
            out += r"\\\(.*?\)"
        else:
            out += re.escape(json.dumps(part, ensure_ascii=False)[1:-1])
    return re.compile(out)


def check(root):
    allow, problems = load_allow(root)
    lits = list(literals(root))
    texts = {}
    for path in swift_files(root, UI_DIRS + KIT_DIRS):
        texts[os.path.relpath(path, root)] = read(path)

    def banned(text):
        return [t for t, r in BANNED_RE.items() if r.search(text)]

    for rel, n, text in lits:
        for t in banned(text):
            if (t, rel) not in allow:
                problems.append(f"{rel}:{n}: \"{t}\" in \"{text[:90]}\"")
        shown = text.replace("\\n", "\n")
        if MID_BREAK.search(shown):
            problems.append(f"{rel}:{n}: a line break inside a sentence in \"{text[:90]}\"")

    catalog = json.loads(read(os.path.join(root, CATALOG)))["strings"]
    for key in catalog:
        terms = banned(key)
        if terms:
            pat = key_pattern(key)
            made_in = [f for f, t in texts.items() if pat.search(t)]
            for t in terms:
                if not any((t, f) in allow for f in made_in):
                    problems.append(f"{CATALOG}: \"{t}\" in \"{key[:90]}\"" + (f" (from {', '.join(made_in)})" if made_in else ""))
        if MID_BREAK.search(key):
            problems.append(f"{CATALOG}: a line break inside a sentence in \"{key[:90]}\"")

    for rel, text in texts.items():
        if rel.endswith("SuslikKit/PlainWords.swift"):
            continue
        for n, line in enumerate(text.split("\n"), 1):
            code = code_part(line)
            if "localizedDescription" in code and not LOGGING.search(code) and ("localizedDescription", rel) not in allow:
                problems.append(f"{rel}:{n}: localizedDescription shown as it is: say it with PlainReason.of(error)")
    return problems


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--root", default=os.path.join(os.path.dirname(__file__), ".."))
    root = os.path.abspath(ap.parse_args().root)
    problems = check(root)
    for p in problems:
        print(p)
    if problems:
        print(f"\n{len(problems)} problem(s). Say it in plain words (CONTRIBUTING.md \"UI truth\"), or allow the term in "
              "scripts/plain-words-allow.txt with why.", file=sys.stderr)
        return 1
    print("plain words: ok")
    return 0


if __name__ == "__main__":
    sys.exit(main())
