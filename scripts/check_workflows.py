#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Fails when a workflow could run untrusted code on a self-hosted runner (the Macs that build this app).

Rules, for every file in .github/workflows/:
  - no `pull_request_target` anywhere (it runs with the base's secrets on a fork's code);
  - a workflow with a self-hosted job is triggered only by push, pull_request, workflow_dispatch and schedule (no
    issue_comment, workflow_run or anything else a stranger can set off);
  - every self-hosted job has
        if: github.repository_owner == 'jagajaga' && (github.event_name != 'pull_request' ||
            github.event.pull_request.head.repo.full_name == github.repository)
    (on one line; more conditions after it are fine: they only make it stricter). A pull request from a branch of
    this repo (pushed by someone who can write to it) runs there; one from a fork never does.

No YAML library: workflows here are plain block YAML, read by indentation.
  check_workflows.py [DIR]     DIR defaults to .github/workflows
"""
import os
import re
import sys

GUARD = ("github.repository_owner == 'jagajaga' && (github.event_name != 'pull_request' || "
         "github.event.pull_request.head.repo.full_name == github.repository)")
SELF_HOSTED_TRIGGERS = {"push", "pull_request", "workflow_dispatch", "schedule"}


def strip_comment(line):
    out, q = [], None
    for ch in line:
        if q:
            q = None if ch == q else q
        elif ch in "'\"":
            q = ch
        elif ch == "#":
            break
        out.append(ch)
    return "".join(out).rstrip()


def block(lines, start, indent):
    """The lines after `start` indented deeper than `indent` (blank lines included)."""
    out = []
    for line in lines[start + 1:]:
        if line.strip() and len(line) - len(line.lstrip()) <= indent:
            break
        out.append(line)
    return out


def triggers(lines):
    for i, line in enumerate(lines):
        m = re.match(r"^(on|\"on\"|'on'|true):\s*(.*)$", line)
        if not m:
            continue
        rest = m.group(2).strip()
        if rest.startswith("["):
            return {t.strip().strip("'\"") for t in rest.strip("[]").split(",") if t.strip()}
        if rest:
            return {rest.strip("'\"")}
        names = set()
        for sub in block(lines, i, 0):
            mm = re.match(r"^  (?:- )?([\w-]+):?\s*", sub)
            if mm and len(sub) - len(sub.lstrip()) == 2:
                names.add(mm.group(1))
        return names
    return set()


def jobs(lines):
    for i, line in enumerate(lines):
        if re.match(r"^jobs:\s*$", line):
            body = block(lines, i, 0)
            for j, sub in enumerate(body):
                m = re.match(r"^  ([\w-]+):\s*$", sub)
                if m:
                    yield m.group(1), block(body, j, 2)
            return


def job_key(job_lines, key):
    """The value of a 4-space key in a job, joined with its continuation lines (lists, `>-` blocks)."""
    for i, line in enumerate(job_lines):
        m = re.match(r"^    %s:\s*(.*)$" % re.escape(key), line)
        if m:
            rest = [l.strip() for l in block(job_lines, i, 4) if l.strip()]
            return " ".join([m.group(1).strip()] + rest).strip()
    return None


# The CI build server's disk is shared with other tenants and filled on 7 Dec (jagajaga/suslik): a container, image or
# volume a workflow makes there carries the label suslik.ci=<run id> (a cleanup by it can touch nothing of anyone
# else's) and is removed by the job itself (--rm, or `docker compose down -v`). The macOS runners have no Docker, but the
# repository's Linux jobs run on the build server; the first one that makes something must say how it is cleaned up.
DOCKER_MAKES = re.compile(r"(?<![\w-])docker\s+(?:run|build|create|volume\s+create)\b|\bcompose\b[^\n]*\bup\b")


def docker_errors(path, code):
    errors = []
    joined = re.sub(r"\\\n\s*", " ", "\n".join(code))
    for line in joined.splitlines():
        if not DOCKER_MAKES.search(line):
            continue
        if "suslik.ci" not in line:
            errors.append(f"{path}: `{line.strip()[:80]}` makes something on the shared daemon without the label suslik.ci=<run id>")
        if re.search(r"docker\s+run\b", line) and "--rm" not in line:
            errors.append(f"{path}: `{line.strip()[:80]}` runs a container without --rm")
        if re.search(r"\bcompose\b.*\bup\b", line) and "down -v" not in joined:
            errors.append(f"{path}: `{line.strip()[:80]}` brings a stack up that no `docker compose down -v` takes down")
    return errors


def check_file(path):
    errors = []
    with open(path, encoding="utf-8") as f:
        raw = f.read()
    if "pull_request_target" in raw:
        errors.append(f"{path}: uses pull_request_target")
    lines = [strip_comment(l) for l in raw.splitlines()]
    on = triggers(lines)
    for name, body in jobs(lines):
        runs_on = job_key(body, "runs-on") or ""
        if "self-hosted" not in runs_on:
            continue
        bad = on - SELF_HOSTED_TRIGGERS
        if bad:
            errors.append(f"{path}: job {name} runs self-hosted but the workflow is also triggered by {sorted(bad)}")
        cond = (job_key(body, "if") or "").strip()
        if len(cond) > 1 and cond[0] == cond[-1] and cond[0] in "'\"":
            cond = cond[1:-1]
        cond = re.sub(r"^\$\{\{\s*(.*?)\s*\}\}$", r"\1", cond)
        if not (cond == GUARD or cond.startswith(GUARD + " && ")):
            errors.append(f"{path}: self-hosted job {name} lacks `if: {GUARD}`")
    errors += docker_errors(path, lines)
    return errors


def main():
    d = sys.argv[1] if len(sys.argv) > 1 else ".github/workflows"
    files = sorted(os.path.join(d, f) for f in os.listdir(d) if f.endswith((".yml", ".yaml")))
    errors = [e for f in files for e in check_file(f)]
    for e in errors:
        print(e)
    print(f"check_workflows: {len(files)} workflow(s), {len(errors)} problem(s)", file=sys.stderr)
    return 1 if errors else 0


if __name__ == "__main__":
    sys.exit(main())
