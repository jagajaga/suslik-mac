#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""The disk image's Finder layout (scripts/dmg_layout.py): what make-dmg.sh writes reads back as the window it means,
both icons and their names sit inside the window's content, and the background's alias names the picture."""
import os
import re
import struct
import subprocess
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import dmg_layout  # noqa: E402


def make_dmg_settings():
    """W, H, ICON, APP_X, APPS_X, ICON_Y as make-dmg.sh sets them."""
    text = open(os.path.join(HERE, "make-dmg.sh")).read()
    m = re.search(r"^W=(\d+) H=(\d+) ICON=(\d+) APP_X=(\d+) APPS_X=(\d+) ICON_Y=(\d+)$", text, re.M)
    assert m, "make-dmg.sh's layout line changed: update this test"
    return [int(v) for v in m.groups()]


class Layout(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.vol = self.tmp.name
        os.makedirs(os.path.join(self.vol, ".background"))
        open(os.path.join(self.vol, ".background", "background.tiff"), "wb").close()
        self.w, self.h, self.icon, self.app_x, self.apps_x, self.icon_y = make_dmg_settings()
        rc = subprocess.run([sys.executable, os.path.join(HERE, "dmg_layout.py"), self.vol, "--volume-name", "Suslik",
                             "--background", ".background/background.tiff", "--window", f"{self.w}x{self.h}",
                             "--icon-size", str(self.icon), "--item", f"Suslik.app={self.app_x},{self.icon_y}",
                             "--item", f"Applications={self.apps_x},{self.icon_y}"]).returncode
        self.assertEqual(rc, 0)
        with open(os.path.join(self.vol, ".DS_Store"), "rb") as f:
            self.data = f.read()
        self.d = dmg_layout.read_ds_store(self.data)

    def tearDown(self):
        self.tmp.cleanup()

    def test_the_window_is_the_background_plus_its_title_bar_with_no_bars(self):
        b = self.d["."]["bwsp"]
        x, y, w, h = (int(v) for v in re.findall(r"-?\d+", b["WindowBounds"]))
        self.assertEqual((w, h), (self.w, self.h + dmg_layout.TITLE_BAR))
        for bar in ("ShowToolbar", "ShowSidebar", "ShowStatusBar", "ShowPathbar", "ShowTabView", "ContainerShowSidebar"):
            self.assertIs(b[bar], False, bar)
        v = self.d["."]["icvp"]
        self.assertEqual((v["backgroundType"], v["iconSize"], v["arrangeBy"]), (2, float(self.icon), "none"))
        self.assertEqual(self.d["."]["icvl"], "icnv")

    def test_icons_and_names_are_inside_the_content_and_apart(self):
        size = self.icon
        label = 4 + 2 * self.d["."]["icvp"]["textSize"]  # gap and up to two lines of the name
        for name in ("Suslik.app", "Applications"):
            x, y = self.d[name]["Iloc"]
            self.assertGreaterEqual(x - size / 2, 24, name)
            self.assertLessEqual(x + size / 2, self.w - 24, name)
            self.assertGreaterEqual(y - size / 2, 24, name)
            # Above the background's plain last 40 points, the most a taller title bar may hide.
            self.assertLessEqual(y + size / 2 + label, self.h - 40, name)
        self.assertGreater(self.d["Applications"]["Iloc"][0] - self.d["Suslik.app"]["Iloc"][0], size + 120)

    def test_the_background_alias_names_the_picture_on_the_volume(self):
        alias = self.d["."]["icvp"]["backgroundImageAlias"]
        self.assertEqual(struct.unpack_from(">H", alias, 4)[0], len(alias))
        self.assertEqual(struct.unpack_from(">h", alias, 6)[0], 2)
        self.assertEqual(alias[10:11 + 6], b"\x06Suslik")
        self.assertIn(b"/.background/background.tiff", alias)
        self.assertIn(b"/Volumes/Suslik", alias)
        self.assertTrue(alias.endswith(b"\xff\xff\x00\x00"))

    def test_the_file_is_a_well_formed_bud1_store(self):
        self.assertEqual(self.data[:8], b"\0\0\0\1Bud1")
        self.assertEqual(len(self.data), 4 + 8192)
        root_off, root_size, root_off2 = struct.unpack_from(">III", self.data, 8)
        self.assertEqual((root_off, root_off2), (2048, 2048))
        self.assertEqual(sorted(self.d), [".", "Applications", "Suslik.app"])


if __name__ == "__main__":
    unittest.main()
