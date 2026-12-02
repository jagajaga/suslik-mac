#!/usr/bin/env python3
"""Tests for scripts/changelog_notes.py: the notes publish.sh sends with a Mac build."""
from __future__ import annotations

import json
import os
import subprocess
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import changelog_notes as cn  # noqa: E402


class Notes(unittest.TestCase):
    def test_none_is_skipped(self):
        self.assertEqual(cn.notes("fix(ci): pin the runner\n\nChangelog: none\n"), [])
        self.assertEqual(cn.notes("chore: x\n\nChangelog: None.\n"), [])

    def test_a_paragraph_runs_to_the_blank_line(self):
        msg = ("feat(chats): keep your place\n\nBody.\n\nChangelog: The chat list keeps your place\n"
               "when you come back to it.\n\nMore body.\n")
        self.assertEqual(cn.notes(msg), ["The chat list keeps your place when you come back to it."])

    def test_russian_text_is_untouched(self):
        msg = "feat: заметки\n\nChangelog: Заметки сохраняются «как есть» — даже ёлки.\n"
        self.assertEqual(cn.notes(msg), ["Заметки сохраняются «как есть» — даже ёлки."])

    def test_several_paragraphs_and_message_end(self):
        msg = "x\n\nChangelog: One\nChangelog: Two\ncontinues"
        self.assertEqual(cn.notes(msg), ["One", "Two continues"])

    def test_no_line_no_note(self):
        self.assertEqual(cn.notes("feat: x\n\nA changelog: is mentioned here only.\n"), [])

    def test_collect_dedupes_and_caps(self):
        msgs = ["Changelog: A", "Changelog: A", "Changelog: " + "x" * 400] + [f"Changelog: n{i}" for i in range(60)]
        out = cn.collect(msgs)
        self.assertEqual(out[0], "A")
        self.assertEqual(len(out[1]), cn.MAX_CHARS)
        self.assertTrue(out[1].endswith("…"))
        self.assertEqual(len(out), cn.MAX_NOTES)


class FromGit(unittest.TestCase):
    """The commits since the previous tag, read from a real repository."""

    def run_git(self, *args: str) -> None:
        subprocess.run(["git", "-c", "tag.gpgSign=false", "-c", "commit.gpgSign=false", *args], cwd=self.dir,
                       check=True, capture_output=True, env={**os.environ, "GIT_AUTHOR_NAME": "t", "GIT_AUTHOR_EMAIL": "t@example.com",
                            "GIT_COMMITTER_NAME": "t", "GIT_COMMITTER_EMAIL": "t@example.com"})

    def commit(self, msg: str) -> None:
        self.run_git("commit", "--allow-empty", "-q", "-m", msg)

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.dir = self.tmp.name
        self.run_git("init", "-q")

    def tearDown(self):
        self.tmp.cleanup()

    def notes(self) -> list[str]:
        out = subprocess.run([sys.executable, os.path.join(HERE, "changelog_notes.py")], cwd=self.dir, check=True,
                             capture_output=True, text=True, encoding="utf-8").stdout
        return json.loads(out)

    def test_since_the_previous_tag(self):
        self.commit("feat: old\n\nChangelog: Before the release")
        self.run_git("tag", "v2.1.0")
        self.commit("feat: a\n\nChangelog: First\nline two")
        self.commit("chore: b\n\nChangelog: none")
        self.commit("fix: c\n\nChangelog: Исправлено")
        self.assertEqual(self.notes(), ["Исправлено", "First line two"])
        # Tagged as this build's own release: still the notes since the one before.
        self.run_git("tag", "v2.1.1")
        self.assertEqual(self.notes(), ["Исправлено", "First line two"])

    def test_no_tag_reads_the_recent_commits(self):
        self.commit("feat: a\n\nChangelog: Recent")
        self.assertEqual(self.notes(), ["Recent"])


if __name__ == "__main__":
    unittest.main()
