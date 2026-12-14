#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""The jagajaga/suslik branch scripts/check-features.sh compares the vendored feature registry with.

The registry follows its channel. In CI the branch is the one named like the pull request's base (GITHUB_BASE_REF),
or like the pushed or manually run branch (GITHUB_REF_NAME) for anything else, when that name is one of
jagajaga/suslik's channel branches (CHANNELS); any other name (a pull request into a feature branch) compares
with main. features.py and features.yml are both read from that branch, and check-features.sh fails when it cannot
be read: the comparison is never weaker and never skipped. On a local run (no GITHUB_ACTIONS) the branch is
$SUSLIK_FEATURES_REF, or main.

  python3 scripts/features_ref.py     print the branch
Self-test: python3 scripts/test_features_ref.py. Python 3.9 standard library only.
"""
import os
import sys

# jagajaga/suslik's channel branches, each with its own registry (its docs/CHANNELS.md: stable and upstream are built
# from main, experimental from experimental). The one list: ci.yml sets no branch of its own.
CHANNELS = ("main", "experimental")
DEFAULT = "main"


def features_ref(event, base_ref, ref_name):
    """The branch for a CI run: a pull request's base, otherwise the run's own branch; main unless it is a channel."""
    branch = base_ref if event.startswith("pull_request") else ref_name
    return branch if branch in CHANNELS else DEFAULT


def from_env(env):
    if env.get("GITHUB_ACTIONS") == "true":
        return features_ref(env.get("GITHUB_EVENT_NAME", ""), env.get("GITHUB_BASE_REF", ""),
                            env.get("GITHUB_REF_NAME", ""))
    return env.get("SUSLIK_FEATURES_REF") or DEFAULT


if __name__ == "__main__":
    print(from_env(os.environ))
    sys.exit(0)
