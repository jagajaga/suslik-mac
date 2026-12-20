#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Mutants for scripts/check_shared_ui.py: a screen copied per platform, or AppKit/UIKit in a shared screen, fails it.
  python3 scripts/test_check_shared_ui.py"""
import os
import shutil
import subprocess
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.join(HERE, "..")
CHECK = os.path.join(HERE, "check_shared_ui.py")


class Mutants(unittest.TestCase):
    def run_on(self, path=None, text=None):
        d = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, d)
        for top in ["Sources", "iOS"]:
            if os.path.isdir(os.path.join(ROOT, top)):
                shutil.copytree(os.path.join(ROOT, top), os.path.join(d, top), ignore=shutil.ignore_patterns(".build", "*.xcodeproj"))
        if path:
            p = os.path.join(d, path)
            os.makedirs(os.path.dirname(p), exist_ok=True)
            with open(p, "a", encoding="utf-8") as f:
                f.write(text)
        return subprocess.run([sys.executable, CHECK, "--root", d], capture_output=True, text=True)

    def test_cards_widgets_and_agent_results_share_the_native_gallery(self):
        for source, count in (("CardView.swift", 1), ("WidgetView.swift", 2), ("PersonalAgents.swift", 2)):
            with self.subTest(source=source):
                with open(os.path.join(ROOT, "Sources", "SuslikUI", source), encoding="utf-8") as file:
                    view = file.read()
                self.assertEqual(view.count("MediaGallery(items:"), count)
                self.assertNotIn(".quickLookPreview(", view)

    def test_the_tree_passes(self):
        r = self.run_on()
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)

    def test_appkit_import_in_a_shared_screen(self):
        r = self.run_on("Sources/SuslikUI/Extra.swift", "import AppKit\n")
        self.assertEqual(r.returncode, 1)
        self.assertIn("imports AppKit", r.stdout)

    def test_platform_type_in_a_shared_screen(self):
        r = self.run_on("Sources/SuslikUI/Extra.swift", "func f() { NSWorkspace.shared.open(u) }\n")
        self.assertEqual(r.returncode, 1)
        self.assertIn("NSWorkspace", r.stdout)

    def test_platform_type_inside_an_os_block_passes(self):
        r = self.run_on("Sources/SuslikUI/Extra.swift", "#if os(iOS)\nfunc f() { UIApplication.shared.open(u) }\n#endif\n")
        self.assertEqual(r.returncode, 0, r.stdout)

    def test_a_shared_screen_copied_into_the_phone_app(self):
        r = self.run_on("iOS/App/Copy.swift", "// iOS only: a copy\nstruct PhoneConnectionsSettings: View {\n}\n")
        self.assertEqual(r.returncode, 1)
        self.assertIn("is also ConnectionsSettings", r.stdout)

    def test_a_shared_screen_copied_into_the_mac_app(self):
        r = self.run_on("Sources/Suslik/Copy.swift", "struct MemoryCapSheetMac: View {\n}\n")
        self.assertEqual(r.returncode, 1)

    def test_a_phone_view_without_its_reason(self):
        r = self.run_on("iOS/App/Tabs.swift", "struct TabsShell: View {\n}\n")
        self.assertEqual(r.returncode, 1)
        self.assertIn("iOS only", r.stdout)

    def test_a_phone_view_with_its_reason_passes(self):
        r = self.run_on("iOS/App/Tabs.swift", "// iOS only: the tab bar is the iPhone's top level\nstruct TabsShell: View {\n}\n")
        self.assertEqual(r.returncode, 0, r.stdout)

    def test_an_emoji_for_the_brand(self):
        r = self.run_on("Sources/SuslikUI/Extra.swift", 'let mark = Text("\U0001F439")\n')
        self.assertEqual(r.returncode, 1)
        self.assertIn("BrandMark", r.stdout)

    def test_the_brand_in_the_phone_app(self):
        r = self.run_on("iOS/App/Extra.swift", 'let a = Avatar(emoji: "\U0001F439")\n')
        self.assertEqual(r.returncode, 1)


if __name__ == "__main__":
    unittest.main()
