#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Tests for check_plain_words.py: each rule fails on a small tree that breaks it, and passes once it is said plainly."""
import json
import os
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.dirname(__file__))
import check_plain_words as cpw  # noqa: E402


class PlainWordsTest(unittest.TestCase):
    def tree(self, swift, catalog=(), allow=""):
        root = tempfile.mkdtemp()
        for rel, text in swift.items():
            os.makedirs(os.path.join(root, os.path.dirname(rel)), exist_ok=True)
            with open(os.path.join(root, rel), "w", encoding="utf-8") as f:
                f.write(text)
        os.makedirs(os.path.join(root, "Sources/Suslik/Resources"), exist_ok=True)
        with open(os.path.join(root, cpw.CATALOG), "w", encoding="utf-8") as f:
            json.dump({"strings": {k: {} for k in catalog}}, f)
        os.makedirs(os.path.join(root, "scripts"), exist_ok=True)
        with open(os.path.join(root, "scripts/plain-words-allow.txt"), "w", encoding="utf-8") as f:
            f.write(allow)
        return root

    def test_a_banned_word_on_screen_fails(self):
        for text in ['Text("12 episodes in memory")', 'Text("Not in the graph yet")', 'Label("Stray namespaces", systemImage: "x")',
                     '.help("Failed: HTTP 502")', 'String(localized: "It ended with status 1")', 'Text("As written")']:
            root = self.tree({"Sources/SuslikUI/A.swift": text + "\n"})
            self.assertTrue(cpw.check(root), text)

    def test_the_catalog_is_read_too(self):
        root = self.tree({}, catalog=["%lld episodes"])
        self.assertEqual(len(cpw.check(root)), 1)

    def test_code_is_not_words(self):
        swift = "\n".join([
            'Text("\\(m.episodes) days in memory")',              # a property in an interpolation
            'Text(t["entities"].map { "\\($0)" } ?? "—")',         # a dictionary key
            'case "manual": (String(localized: "No schedule"), .off)',  # a case value
            'SecretsBadge(text: s, tone: .off, probe: "care container")',  # a probe's name
            '.help(source.status == "manual" ? "Never behind." : "")',     # a comparison
            'Text(n.range(of: #"^\\d+ episodes$"#) == nil ? "Yes" : "No")',  # a raw pattern
        ])
        root = self.tree({"Sources/SuslikUI/A.swift": swift + "\n"})
        self.assertEqual(cpw.check(root), [])

    def test_the_allowlist_allows_a_word_in_one_file_only(self):
        allow = "MCP | Sources/SuslikUI/A.swift | the protocol's own name\n"
        root = self.tree({"Sources/SuslikUI/A.swift": 'Text("Your own MCP server")\n',
                          "Sources/SuslikUI/B.swift": 'Text("MCP servers")\n'},
                         catalog=["Your own MCP server", "MCP servers"], allow=allow)
        problems = cpw.check(root)
        self.assertEqual(len(problems), 2, problems)
        self.assertTrue(all("MCP servers" in p for p in problems))

    def test_an_allowlist_line_needs_its_reason(self):
        root = self.tree({}, allow="MCP | Sources/SuslikUI/A.swift\n")
        self.assertIn("want `term | file | why`", cpw.check(root)[0])

    def test_a_break_inside_a_sentence_fails(self):
        root = self.tree({"Sources/SuslikUI/A.swift": 'Text("What goes first under the\\nAI cap?")\n'},
                         catalog=["A source waits\nuntil the next run."])
        self.assertEqual(len(cpw.check(root)), 2)
        ok = self.tree({"Sources/SuslikUI/A.swift": 'Text("First paragraph.\\n\\nSecond one.\\nThird: yes.")\n'},
                       catalog=["One.\n\nTwo:\n- three"])
        self.assertEqual(cpw.check(ok), [])

    def test_an_error_reaches_the_screen_only_in_plain_words(self):
        bad = self.tree({"Sources/Suslik/A.swift": "} catch { problem = error.localizedDescription }\n"})
        self.assertEqual(len(cpw.check(bad)), 1)
        logged = self.tree({"Sources/Suslik/A.swift": 'NSLog("failed: %@", error.localizedDescription)\n'
                                                    'trace("x \\(error.localizedDescription)")\n'})
        self.assertEqual(cpw.check(logged), [])

    def test_the_apps_are_plain_now(self):
        root = os.path.join(os.path.dirname(__file__), "..")
        self.assertEqual(cpw.check(os.path.abspath(root)), [])


if __name__ == "__main__":
    unittest.main()
