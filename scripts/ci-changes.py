#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Decides which Mac jobs a CI run needs (.github/workflows/ci.yml).

    ci-changes.py --event EVENT [--base SHA] [--head SHA] [--summary FILE]

Prints `key=value` lines for $GITHUB_OUTPUT:

    test     true/false   `swift test` on the Mac builder
    bundle   true/false   the release build and Suslik.app (scripts/bundle.sh) on the Mac builder
    ios      true/false   the iPhone app and its tests built for the simulator (scripts/ios-test.sh) on the Mac builder
    ios_test true/false   ... and its unit tests run on a booted simulator
    ios_flows true/false  ... and its tapped flows (scripts/ios-flows.sh: a "Set the … key" opens that key) on the
                          smallest iPhone, light
    tree     <tree>-<compiler>   what the tests' result and the release are kept under (the commit's tree, the compiler)
    release  <folder>     the kept release of this tree, signed and notarized, when there is one of the next version

The guards job (gitleaks, the workflow guard, the feature registry) is not decided here: it
runs for every pull request and push.

Anything that is not a pull request (a push to main, a manual run), or a pull request whose base cannot be read,
runs everything (a push to main boots no simulator: ios-nightly.yml does, every night). For a pull request the changed files are `git diff --name-only BASE...HEAD` (the whole pull
request, not the last push), and:

    test     Sources/, Tests/, Vendor/, Package.swift, Package.resolved, an unknown file, or CI's own plumbing
    bundle   what the app is made of besides the code: Package.*, Vendor/, Resources/, Sources/Suslik/Resources/,
             the bundle and release scripts, VERSION, or CI's own plumbing
    ios      what the iPhone app is made of: iOS/, the shared code (Sources/SuslikKit/, Sources/SuslikUI/), Package.*,
             the shared string catalog and picture, its scripts, or CI's own plumbing. A change to iOS/ alone runs
             nothing of the Mac's.
    ios_test iOS/ itself or its test script: the shared code is only built for the iPhone (a booted simulator is a
             hundred processes on a shared Mac; the nightly run tests it all).
    ios_flows what ios_test runs on, the flows' script, and the shared code the flows go through (Settings ▸
             Connections, Secrets, the extensions and the demo they run on): a key button there that stops opening its
             key on the iPhone is caught before the merge.

A tree whose tests passed already (`--passed DIR` holds a file `test-<tree>` for it, written by the test job: the same
commit tree and the same compiler, in any run, so a pull request's merge result is main's tree once squashed) does not
run them again: test is false and the summary names the run that passed. Nor does a commit that changes nothing the
tests read on top of a parent whose tree passed (the plan writes its mark).

Every merge to main is published, so a pull request that changes the Mac app (any code of it, Sources/ shared with
the iPhone included, but not Tests/, not iOS/, not docs or guards) builds, signs and notarizes the release of its merge
result, kept by the release job under `--releases DIR/<tree>` with its version; for any other pull request main builds
it once, after the merge, instead of every push of it. A run
whose tree has a kept release of the next version (`--version`, scripts/next-version.sh mac) does not build it again:
bundle is false and `release` names the folder, which main's publish job uploads. `--no-reuse` (a clean run) builds
and tests anyway.

Nothing on the Mac for docs (*.md, docs/, LICENSE, NOTICE), for the checks that run on Linux (the guard
scripts and their configs, the feature registry) and for the manual workflows (looks.yml, build.yml,
crash-hunt.yml, the screen-session scripts they use). Stdlib only.
"""
from __future__ import annotations

import argparse
import hashlib
import os
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

# CI's own plumbing: a change to it runs every job, so the change is tested by the jobs it moves.
CI_FILES = {".github/workflows/ci.yml", "scripts/ci-changes.py", "scripts/ci-scratch.sh", "scripts/ci-test.sh",
            "scripts/runner/slot.py", "scripts/runner/protected-files.py"}
DOCS_FILES = {"LICENSE", "NOTICE"}
# Run on Linux in the guards job, whatever the pull request touches.
LINUX_FILES = {".gitleaks.toml", "features.yml", "gateway-calls-mac.txt", "gateway-calls-ios.txt", "scripts/features.py", "scripts/check-features.sh",
               "scripts/sync-features.sh", "scripts/check_workflows.py", "scripts/test_check_workflows.py", "scripts/check_hosts.py",
               "scripts/test_check_hosts.py", "scripts/test_ci_changes.py", "scripts/check_shared_ui.py",
                "scripts/test_check_shared_ui.py", "scripts/test_log_mask.py", "scripts/test_ios_signing.py", "scripts/test_ios_testflight.py",
                "scripts/test_update_path.py", "scripts/test_dmg_layout.py", ".gitignore",
                "scripts/test_changelog_notes.py", "scripts/check_plain_words.py", "scripts/test_check_plain_words.py",
                "scripts/plain-words-allow.txt", "scripts/test_release_channel.py", "scripts/test_slots.py",
                "scripts/test_exp_app.py", "scripts/test_experimental_sync.py", "scripts/features_ref.py",
                "scripts/test_features_ref.py", "scripts/test_ci_test.py"}
# Only the manual workflows use these (on demand: Actions > Looks / Build / Crash hunt / Local setup).
MANUAL_FILES = {".github/workflows/looks.yml", ".github/workflows/ios-nightly.yml", "scripts/ios-shots.sh",
                "scripts/runner/setup.sh", "scripts/runner/job-hook.sh", "scripts/runner/watchdog.sh", ".github/workflows/build.yml", ".github/workflows/crash-hunt.yml",
                ".github/workflows/local-setup.yml", ".github/workflows/ios-testflight.yml", "scripts/ios-testflight.sh", "scripts/ios-signing.py", "scripts/log-mask.sh",
                "scripts/looks.sh", "scripts/screen-session.sh",
                ".github/workflows/cancel-closed.yml",
                ".github/workflows/promote.yml", "scripts/promote.sh",
                # Suslik Exp's build and the experimental branch's sync: only on the experimental branch, on a schedule
                # or by hand (docs/EXPERIMENTAL.md); their scripts' tests run in the guards.
                ".github/workflows/experimental.yml", ".github/workflows/experimental-sync.yml", "scripts/experimental-sync.sh"}   # promote to stable: GitHub's API only, no build   # runs nothing: it only cancels a closed pull request's runs
TEST_PREFIXES = ("Sources/", "Tests/", "Vendor/", "Package.swift", "Package.resolved")
IOS_PREFIXES = ("iOS/", "Sources/SuslikKit/", "Sources/SuslikUI/", "Package.swift", "Package.resolved",
                "Sources/Suslik/Resources/Localizable.xcstrings", "Resources/suslik-avatar.jpg",
                "scripts/ios-test.sh", "scripts/ios-flows.sh", "scripts/make-ios-icon.sh")
# The iPhone app's own files: they run its job and nothing of the Mac's.
IOS_ONLY = ("iOS/", "scripts/ios-test.sh", "scripts/ios-flows.sh", "scripts/make-ios-icon.sh")
BUNDLE_PREFIXES = ("Package.swift", "Package.resolved", "Vendor/", "Resources/", "Sources/Suslik/Resources/",
                   "scripts/bundle.sh", "scripts/next-version.sh", "scripts/publish.sh",
                   "scripts/update_path.py", "scripts/changelog_notes.py",
                   "scripts/sign-lib.sh", "scripts/notarize.sh", "scripts/github-release.sh",
                   "scripts/make-dmg.sh", "scripts/dmg_layout.py", "scripts/dmg-background.swift",
                   "scripts/make-icon.swift", "scripts/exp_app.py", "VERSION")


def area(path: str) -> str:
    """docs, linux, manual, ci or code: where a changed file is checked."""
    if path in CI_FILES:
        return "ci"
    if path.endswith(".md") or path.startswith("docs/") or path in DOCS_FILES:
        return "docs"
    if path in LINUX_FILES:
        return "linux"
    if path in MANUAL_FILES:
        return "manual"
    return "code"


IOS_TEST = ("iOS/", "scripts/ios-test.sh")
# What the tapped flows (iOS/Flows) go through besides iOS/.
IOS_FLOWS = ("scripts/ios-flows.sh", "Sources/SuslikUI/Connections", "Sources/SuslikUI/Secrets", "Sources/SuslikKit/Connect",
             "Sources/SuslikKit/Extensions", "Sources/SuslikKit/Secrets", "Sources/SuslikKit/Demo",
             "Sources/SuslikKit/Resources/connect/")


def plan(changed: list[str] | None, event: str = "pull_request") -> dict:
    """What to run. `changed` is None when everything runs (not a pull request, or no base)."""
    if changed is None:
        return {"test": True, "bundle": True, "ios": True, "ios_test": event != "push", "ios_flows": event != "push"}
    ios = ci_change(changed) or any(p.startswith(IOS_PREFIXES) for p in changed if area(p) == "code")
    code = [p for p in changed if area(p) == "code" and not p.startswith(IOS_ONLY)]
    ci = any(area(p) == "ci" for p in changed)
    known = TEST_PREFIXES + BUNDLE_PREFIXES
    return {
        # An unknown file (a new script, a new top-level file) runs the tests: cheaper than a miss.
        "test": ci or any(p.startswith(TEST_PREFIXES) or not p.startswith(known) for p in code),
        # Main publishes every merge: a pull request builds the release when the app it changes is the Mac's.
        "bundle": ci or any(p.startswith(BUNDLE_PREFIXES) for p in code)
                  or (event == "pull_request" and any(not p.startswith("Tests/") for p in code)),
        "ios": ios,
        "ios_test": ci or any(p.startswith(IOS_TEST) for p in changed),
        "ios_flows": ci or any(p.startswith(IOS_TEST + IOS_FLOWS) for p in changed),
    }


def ci_change(changed: list[str]) -> bool:
    return any(area(p) == "ci" for p in changed)


def why(changed: list[str] | None, p: dict) -> list[str]:
    if changed is None:
        return ["Not a pull request (or its base could not be read): every job runs."]
    lines = [f"{len(changed)} changed file(s):"]
    lines += [f"- `{f}` ({area(f)})" for f in changed[:60]]
    if len(changed) > 60:
        lines.append(f"- ... and {len(changed) - 60} more")
    lines.append("")
    lines += [f"- **{k}**: {'runs' if v else 'skipped'}" for k, v in p.items()]
    return lines


def tree_key() -> str:
    """The checked-out commit's tree and the Swift compiler (as scripts/ci-scratch.sh names its directories)."""
    tree = subprocess.run(["git", "-C", ROOT, "rev-parse", "HEAD^{tree}"], capture_output=True, text=True,
                          check=True).stdout.strip()
    try:
        swift = subprocess.run(["swift", "--version"], capture_output=True, text=True, check=True).stdout
    except (OSError, subprocess.CalledProcessError):
        return ""
    return f"{tree}-{hashlib.sha1(swift.encode()).hexdigest()[:10]}"


def git(*args: str) -> str:
    return subprocess.run(["git", "-C", ROOT, *args], capture_output=True, text=True, check=True).stdout


def read_meta(path: str) -> dict:
    try:
        with open(path, encoding="utf-8") as f:
            return dict(l.rstrip("\n").split("=", 1) for l in f if "=" in l)
    except OSError:
        return {}


def main(argv: list[str]) -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--event", required=True)
    ap.add_argument("--base", default="")
    ap.add_argument("--head", default="HEAD")
    ap.add_argument("--summary")
    ap.add_argument("--passed", help="the folder of trees whose tests passed")
    ap.add_argument("--releases", help="the folder of release builds kept by tree (the bundle job's)")
    ap.add_argument("--version", default="", help="the next release's version (scripts/next-version.sh mac)")
    ap.add_argument("--no-reuse", action="store_true", help="run everything even for a tree that passed")
    a = ap.parse_args(argv)
    changed = None
    if a.event == "pull_request" and a.base:
        try:
            changed = [p for p in git("diff", "--name-only", f"{a.base}...{a.head}").splitlines() if p]
        except subprocess.CalledProcessError as e:
            print(f"ci-changes: cannot read the base {a.base} ({e.stderr.strip()}); running everything", file=sys.stderr)
    p = plan(changed, a.event)
    notes = []
    key = tree_key() if a.passed or a.releases else ""
    reuse = key and not a.no_reuse
    if reuse and a.passed and p["test"]:
        mark = os.path.join(a.passed, f"test-{key}")
        if os.path.exists(mark):
            with open(mark, encoding="utf-8") as f:
                notes.append(f"The tests already passed for this tree and compiler ({f.read().strip() or 'an earlier run'}): "
                             "not run again.")
            p["test"] = False
        else:
            # The parent commit's tree passed and this commit changes nothing the tests read (docs, the guards'
            # files): its result holds for this tree too.
            try:
                parent = git("rev-parse", "HEAD^1^{tree}").strip()
                own = [f for f in git("diff", "--name-only", "HEAD^1", "HEAD").splitlines() if f]
            except subprocess.CalledProcessError:
                parent, own = "", []
            pmark = os.path.join(a.passed, f"test-{parent}-{key.split('-', 1)[1]}") if parent else ""
            if own and pmark and os.path.exists(pmark) and not plan(own)["test"]:
                with open(mark, "w", encoding="utf-8") as f:
                    f.write(f"the parent tree's ({open(pmark, encoding='utf-8').read().strip()})\n")
                notes.append("This commit changes nothing the tests read and its parent's tree passed them: not run again.")
                p["test"] = False
    release = ""
    if reuse and a.releases and a.version and p["bundle"]:
        d = os.path.join(a.releases, key)
        meta = read_meta(os.path.join(d, "meta"))
        if meta.get("version") == a.version and all(os.path.exists(os.path.join(d, f)) for f in ("Suslik.zip", "Suslik.dmg")):
            release = d
            p["bundle"] = False
            notes.append(f"Its release {a.version} (build {meta.get('build', '?')}) is built, signed and notarized already "
                         f"({meta.get('run', 'an earlier run')}): not built again.")
    for k, v in p.items():
        print(f"{k}={'true' if v else 'false'}")
    print(f"tree={key}")
    print(f"release={release}")
    if a.summary:
        lines = why(changed, p) + ([""] + notes if notes else [])
        with open(a.summary, "a", encoding="utf-8") as f:
            f.write("### What runs on the Mac builder\n\n" + "\n".join(lines) + "\n")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
