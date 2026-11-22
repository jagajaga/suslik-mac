#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Tests for scripts/check_public_safety.py and the committed .public-safety/deny.hmac.
  python3 scripts/test_check_public_safety.py

Two tests need what only the owner has and are skipped elsewhere (CI included):
  PUBLIC_SAFETY_PLAINTEXT=/path/to/terms.txt   the plaintext terms (never committed)
  PUBLIC_SAFETY_KEY / PUBLIC_SAFETY_KEY_FILE   the key"""
import hashlib
import os
import re
import secrets
import shutil
import subprocess
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
GUARD = os.path.join(HERE, "check_public_safety.py")
LIST = os.path.join(ROOT, ".public-safety", "deny.hmac")
# An invented term, so that nothing private is written here: the tests add it to a scratch deny list.
TERM = "Quentin Marlowe-Vasquez"
KEY_ENV = ("PUBLIC_SAFETY_KEY", "PUBLIC_SAFETY_KEY_FILE", "PUBLIC_SAFETY_REQUIRE_KEY")

sys.path.insert(0, HERE)
import check_public_safety as cps  # noqa: E402


def plaintext_terms():
    p = os.environ.get("PUBLIC_SAFETY_PLAINTEXT", "")
    if not p or not os.path.isfile(p):
        return None
    with open(p, encoding="utf-8") as f:
        return [l.strip() for l in f if l.strip() and not l.lstrip().startswith("#")]


def committed_hashes():
    with open(LIST, encoding="utf-8") as f:
        lines = [l.strip() for l in f if l.strip() and not l.startswith("#")]
    return [l for l in lines if not l.startswith("key-id ")]


class Repo:
    def __init__(self, files):
        self.dir = tempfile.mkdtemp()
        for rel, text in files.items():
            p = os.path.join(self.dir, rel)
            os.makedirs(os.path.dirname(p), exist_ok=True)
            with open(p, "w", encoding="utf-8") as f:
                f.write(text)
        self.git("init", "-q")
        self.git("add", "-A")

    def git(self, *args):
        subprocess.run(["git", "-C", self.dir, *args], check=True, capture_output=True)

    def guard(self, *args, **env):
        base = {k: v for k, v in os.environ.items() if k not in KEY_ENV}
        return subprocess.run([sys.executable, GUARD, *args, "--root", self.dir], capture_output=True,
                              text=True, env={**base, **env})


class CommittedList(unittest.TestCase):
    def test_the_list_is_keyed_and_the_plain_list_is_gone(self):
        self.assertFalse(os.path.exists(os.path.join(ROOT, ".public-safety", "deny.sha256")))
        with open(LIST, encoding="utf-8") as f:
            self.assertEqual(len([l for l in f if l.startswith("key-id ")]), 1)
        hashes = committed_hashes()
        self.assertGreaterEqual(len(hashes), 14)
        self.assertTrue(all(re.fullmatch(r"[0-9a-f]{64}", h) for h in hashes))

    def test_no_line_is_the_plain_sha256_of_a_term(self):
        terms = plaintext_terms()
        if terms is None:
            self.skipTest("no PUBLIC_SAFETY_PLAINTEXT here (the owner's machine only)")
        forms = {f for t in terms for f in (t, t.strip(), t.lower(), t.strip().lower(), cps.norm(t))}
        plain = {hashlib.sha256(f.encode()).hexdigest() for f in forms if f}
        self.assertEqual(plain & set(committed_hashes()), set())
        self.assertGreater(len(terms), 14)

    def test_with_the_key_every_term_is_listed_and_a_planted_one_is_caught(self):
        terms = plaintext_terms()
        try:
            key = cps.read_key()
        except cps.BadKey as e:
            self.fail(str(e))
        if terms is None or key is None:
            self.skipTest("needs PUBLIC_SAFETY_PLAINTEXT and the key (the owner's machine only)")
        h = cps.Hasher(key)
        self.assertEqual({h(cps.norm(t)) for t in terms if cps.norm(t)} - set(committed_hashes()), set())
        planted = terms[0]
        repo = Repo({"notes.md": f"x {planted} y\n"})
        self.addCleanup(shutil.rmtree, repo.dir)
        os.makedirs(os.path.join(repo.dir, ".public-safety"))
        shutil.copy(LIST, os.path.join(repo.dir, ".public-safety", "deny.hmac"))
        repo.git("add", "-A")
        r = repo.guard(PUBLIC_SAFETY_KEY=key.hex())
        # no message on failure: the output names a real term
        self.assertTrue(r.returncode == 1 and "notes.md:1: private term" in r.stdout)


class Guard(unittest.TestCase):
    def setUp(self):
        self.key = secrets.token_hex(32)

    def planted(self):
        repo = Repo({"a.py": "x = 1\n", "notes/b.md": f"met {TERM.lower()} on Tuesday\n",
                     "quentin_marlowe/c.txt": "nothing\n"})
        self.addCleanup(shutil.rmtree, repo.dir)
        self.assertEqual(repo.guard("add", TERM, "quentin marlowe", PUBLIC_SAFETY_KEY=self.key).returncode, 0)
        return repo

    def test_a_planted_term_is_caught_in_a_file_and_in_a_path(self):
        repo = self.planted()
        r = repo.guard(PUBLIC_SAFETY_KEY=self.key)
        self.assertEqual(r.returncode, 1, r.stderr)
        self.assertIn("notes/b.md:1: private term", r.stdout)
        self.assertIn("quentin_marlowe/c.txt: private term in path", r.stdout)
        self.assertNotIn("a.py", r.stdout)

    def test_the_key_file_works_like_the_variable(self):
        repo = self.planted()
        kf = os.path.join(tempfile.mkdtemp(), "key")
        self.addCleanup(shutil.rmtree, os.path.dirname(kf))
        with open(kf, "w") as f:
            f.write(self.key + "\n")
        self.assertEqual(repo.guard(PUBLIC_SAFETY_KEY_FILE=kf).returncode, 1)
        self.assertEqual(repo.guard("--key-file", kf).returncode, 1)

    def test_the_list_holds_neither_the_term_nor_its_plain_hash(self):
        repo = self.planted()
        with open(os.path.join(repo.dir, ".public-safety", "deny.hmac"), encoding="utf-8") as f:
            text = f.read()
        self.assertNotIn("quentin", text.lower())
        self.assertNotIn(hashlib.sha256(cps.norm(TERM).encode()).hexdigest(), text)

    def test_without_a_key_it_says_so_and_passes(self):
        repo = self.planted()
        for env in ({}, {"PUBLIC_SAFETY_KEY": ""}):    # a fork's pull request gets an empty secret
            r = repo.guard(**env)
            self.assertEqual(r.returncode, 0, r.stdout)
            self.assertIn("no key", r.stderr)
            self.assertIn("did NOT run", r.stderr)
            self.assertEqual(r.stdout, "")

    def test_without_a_key_it_fails_where_the_key_is_required(self):
        r = self.planted().guard(PUBLIC_SAFETY_REQUIRE_KEY="1")
        self.assertEqual(r.returncode, 2)

    def test_another_key_is_an_error_not_a_pass(self):
        repo = self.planted()
        r = repo.guard(PUBLIC_SAFETY_KEY=secrets.token_hex(32))
        self.assertEqual(r.returncode, 2)
        self.assertIn("does not match", r.stderr)
        self.assertEqual(repo.guard("add", "x", PUBLIC_SAFETY_KEY=secrets.token_hex(32)).returncode, 2)

    def test_a_malformed_key_is_an_error(self):
        repo = self.planted()
        self.assertEqual(repo.guard(PUBLIC_SAFETY_KEY="not hex").returncode, 2)
        self.assertEqual(repo.guard(PUBLIC_SAFETY_KEY="ab" * 8).returncode, 2)

    def test_the_allow_list_lets_a_licence_file_name_the_holder(self):
        repo = Repo({"NOTICE": f"Copyright (C) 2026 {TERM}\n", ".public-safety/allow": "NOTICE\n"})
        self.addCleanup(shutil.rmtree, repo.dir)
        repo.guard("add", TERM, PUBLIC_SAFETY_KEY=self.key)
        self.assertEqual(repo.guard(PUBLIC_SAFETY_KEY=self.key).returncode, 0)
        with open(os.path.join(repo.dir, "README.md"), "w", encoding="utf-8") as f:
            f.write(f"by {TERM}\n")
        repo.git("add", "-A")
        self.assertEqual(repo.guard(PUBLIC_SAFETY_KEY=self.key).returncode, 1)


if __name__ == "__main__":
    unittest.main()
