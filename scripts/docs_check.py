#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Keep the documents in step with the code.

  generated blocks   tables that mirror the code are written between `<!-- generated:NAME -->` and
                     `<!-- /generated:NAME -->` by this script; a block that differs from the code is drift:
                       workflows   every workflow, its triggers and the first sentence of its header comment
                       features    this app's standing in the feature registry (features.yml)
  references         every relative link and #anchor resolves; every repository path in backticks exists
                     (or is git-ignored runtime state)

    python3 scripts/docs_check.py            check; exit 1 with the problems
    python3 scripts/docs_check.py --write    rewrite the generated blocks from the code

Nothing here looks for words: documents are compared with the code only. Python 3.9 standard library.
Self-test: python3 scripts/test_docs_check.py.
"""
from __future__ import annotations

import os
import re
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
FIX = "python3 scripts/docs_check.py --write"
# Vendored upstream code keeps its own documents.
UPSTREAM = ("Vendor/",)
# Paths a document names before they exist. Each must not exist yet: once it does, the check asks for it to go.
NOT_YET: set = set()

BLOCK = re.compile(r"(<!-- generated:([a-z-]+) -->\n)(.*?)(<!-- /generated:\2 -->)", re.S)
LINK = re.compile(r"\]\(([^)\s]+)(?:\s+\"[^\"]*\")?\)")
TICK = re.compile(r"`([^`\n]+)`")
REPO_PATH = re.compile(r"^\.{0,2}/?[\w.@-]+(?:/[\w.@-]+)+/?$")
# What a path to check ends in: source, documents, workflows, a directory. Other files a document names
# (settings, state, outputs) are made at run time and are not part of the tree.
CHECKED = re.compile(r"(/|\.(py|sh|mjs|js|ts|ya?ml|toml|swift|kt|kts|java|go|md|html|css|gradle|xml|c|h|cpp))$|"
                     r"(^|/)(Dockerfile|Makefile|Package\.swift|parity-report)$")


def read(root: str, rel: str) -> str:
    with open(os.path.join(root, rel), encoding="utf-8") as f:
        return f.read()


# ---------------------------------------------------------------- generated blocks

def workflow_summary(text: str) -> tuple:
    """(the header comment's first sentence, the trigger names) of one workflow file."""
    comment = []
    for line in text.splitlines():
        if not line.startswith("#"):
            if comment:
                break
            if not line.strip() or re.match(r"^(name|run-name):", line):
                continue          # the header comment may come after the workflow's name
            break
        body = line[1:].strip()
        if body.startswith("SPDX-License-Identifier"):
            continue
        if not body:
            if comment:
                break
            continue
        comment.append(body)
    joined = " ".join(comment)
    m = re.match(r"(.+?\.)(\s|$)", joined)
    first = (m.group(1) if m else joined).strip()
    if len(first) > 200:
        first = first[:200].rsplit(" ", 1)[0]
        if first.count("`") % 2:
            first = first[:first.rindex("`")].rstrip()
        first += " …"
    triggers, on = [], False
    for line in text.splitlines():
        if re.match(r"^on:\s*$", line):
            on = True
            continue
        if on:
            if line and not line.startswith(" "):
                break
            t = re.match(r"^  ([a-z_]+):", line)
            if t:
                triggers.append(t.group(1))
    return first, triggers


def gen_workflows(root: str) -> str:
    rows = ["| Workflow | Triggers | What |", "|---|---|---|"]
    wf = os.path.join(root, ".github", "workflows")
    for name in sorted(n for n in os.listdir(wf) if n.endswith(".yml")):
        first, triggers = workflow_summary(read(root, ".github/workflows/" + name))
        what = first.replace("|", "\\|").replace("<", "&lt;") or "—"
        rows.append("| `%s` | %s | %s |" % (name, ", ".join(triggers) or "—", what))
    return "\n".join(rows) + "\n"


def platform(root: str) -> str:
    return "mac" if os.path.exists(os.path.join(root, "Package.swift")) else "android"


def gen_features(root: str) -> str:
    sys.dont_write_bytecode = True
    sys.path.insert(0, os.path.join(root, "scripts"))
    try:
        import features as reg
    finally:
        sys.path.pop(0)
    feats, _ = reg.parse(os.path.join(root, "features.yml"))
    me = platform(root)
    other = "android" if me == "mac" else "mac"
    counts: dict = {}
    for f in feats:
        counts[f.get(me, "?")] = counts.get(f.get(me, "?"), 0) + 1
    order = ["done", "partial", "missing", "n/a"]
    rows = ["| Status on this app | Features |", "|---|---|"]
    rows += ["| %s | %d |" % (s, counts[s]) for s in order + sorted(set(counts) - set(order)) if s in counts]
    behind = sorted(f["id"] for f in feats if f.get(me) == "missing" and f.get(other) in ("done", "partial"))
    text = "\n".join(rows) + "\n\n%d features in the registry. " % len(feats)
    text += ("Missing here, present on the %s app: %s.\n" % ("Mac" if other == "mac" else "Android",
                                                            ", ".join("`%s`" % i for i in behind))
             if behind else "Nothing the other app has is missing here.\n")
    return text


GENERATORS = {"workflows": gen_workflows, "features": gen_features}


def regenerate(text: str, root: str) -> tuple:
    unknown = []

    def sub(m):
        gen = GENERATORS.get(m.group(2))
        if gen is None:
            unknown.append(m.group(2))
            return m.group(0)
        return m.group(1) + gen(root) + m.group(4)
    return BLOCK.sub(sub, text), unknown


# ---------------------------------------------------------------- references

def tree(root: str) -> list:
    out = subprocess.run(["git", "ls-files", "-z", "--cached", "--others", "--exclude-standard"], cwd=root,
                         capture_output=True, text=True, check=True).stdout
    return [p for p in out.split("\0") if p]


def ignored(root: str, paths: list) -> set:
    paths = [p for p in paths if not p.startswith("..")]
    if not paths:
        return set()
    r = subprocess.run(["git", "check-ignore", "--no-index", "--stdin", "-z"], cwd=root, input="\0".join(paths),
                       capture_output=True, text=True)
    return {p for p in r.stdout.split("\0") if p}


def slug(heading: str) -> str:
    h = re.sub(r"`|\*\*|\[|\]\([^)]*\)", "", heading.strip().lower())
    h = re.sub(r"[^\w\- ]", "", h)
    return h.replace(" ", "-")


def anchors_of(text: str) -> set:
    out, seen, fence = set(), {}, False
    for line in text.splitlines():
        if line.lstrip().startswith("```"):
            fence = not fence
        m = None if fence else re.match(r"^#{1,6}\s+(.*?)\s*#*\s*$", line)
        if m:
            s = slug(m.group(1))
            n = seen.get(s, 0)
            seen[s] = n + 1
            out.add(s if n == 0 else "%s-%d" % (s, n))
    return out | set(re.findall(r'<a (?:name|id)="([^"]+)"', text))


def prose(text: str) -> list:
    out, fence = [], False
    for n, line in enumerate(text.splitlines(), 1):
        if line.lstrip().startswith("```"):
            fence = not fence
        elif not fence:
            out.append((n, line))
    return out


def check(root: str = ROOT, write: bool = False) -> list:
    files = set(tree(root))
    dirs = set()
    for p in files:
        d = os.path.dirname(p)
        while d and d not in dirs:
            dirs.add(d)
            d = os.path.dirname(d)
    under: dict = {}
    for p in files | dirs:
        d, name = os.path.split(p)
        under.setdefault(d, set()).add(name)
    docs = sorted(p for p in files if p.endswith(".md") and not p.startswith(UPSTREAM)
                  and os.path.isfile(os.path.join(root, p)))
    texts = {p: read(root, p) for p in docs}
    problems = []
    for rel in docs:
        new, unknown = regenerate(texts[rel], root)
        problems += ["%s: unknown generated block %r (known: %s)" % (rel, u, ", ".join(sorted(GENERATORS)))
                     for u in unknown]
        if new != texts[rel]:
            if write:
                with open(os.path.join(root, rel), "w", encoding="utf-8") as f:
                    f.write(new)
                texts[rel] = new
            else:
                problems.append("%s: a generated block differs from the code. Fix: %s" % (rel, FIX))
    anchors = {p: anchors_of(t) for p, t in texts.items()}
    unsure = []
    for rel in docs:
        here = os.path.dirname(rel)
        bases, d = [], here
        while True:
            bases.append(d)
            if not d:
                break
            d = os.path.dirname(d)
        for n, line in prose(texts[rel]):
            for m in LINK.finditer(line):
                target = m.group(1)
                if re.match(r"[a-z][a-z0-9+.-]*:", target) or not re.search(r"[./#]", target):
                    continue
                path, _, frag = target.partition("#")
                dest = (os.path.normpath(path.lstrip("/")) if path.startswith("/") else
                        os.path.normpath(os.path.join(here, path))) if path else rel
                if path and dest not in files and dest not in dirs:
                    problems.append("%s:%d: link to %s: no such file" % (rel, n, target))
                elif frag and dest in anchors and frag not in anchors[dest]:
                    problems.append("%s:%d: link to %s: no heading #%s in %s" % (rel, n, target, frag, dest))
            for m in TICK.finditer(line):
                tok = m.group(1).strip()
                if not REPO_PATH.match(tok) or tok.startswith("/") or "//" in tok or not CHECKED.search(tok):
                    continue
                slash = "/" if tok.endswith("/") else ""
                cands = [os.path.normpath(os.path.join(b, tok.rstrip("/"))) + slash for b in bases]
                if any(c.rstrip("/") in files or c.rstrip("/") in dirs for c in cands):
                    continue
                first = tok.rstrip("/").lstrip("./").split("/")[0]
                if any(first in under.get(b, set()) for b in bases):
                    unsure.append((rel, n, tok, cands))
    ign = ignored(root, sorted({c for *_, cands in unsure for c in cands}))
    problems += ["scripts/docs_check.py: %s exists now; take it out of NOT_YET" % p for p in sorted(NOT_YET & files)]
    for rel, n, tok, cands in unsure:
        if not any(c in ign or c in NOT_YET for c in cands):
            problems.append("%s:%d: `%s` names a path that is not in the repository" % (rel, n, tok))
    return problems


def main(argv: list) -> int:
    problems = check(ROOT, write="--write" in argv)
    for p in problems:
        print(p, file=sys.stderr)
    if problems:
        print("docs_check: %d problem(s). Generated blocks: %s; anything else is fixed in the document "
              "(or the code it names)" % (len(problems), FIX), file=sys.stderr)
        return 1
    print("docs_check: the documents match the code")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
