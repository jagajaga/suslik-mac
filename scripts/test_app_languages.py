#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""scripts/app_languages.py, and the lines of scripts/bundle.sh that use it: only the String Catalog's languages go
into Suslik.app, and that's checked before any signing.

bundle.sh's own lines, from choosing the resource folder up to the signing, run in a temporary folder with invented
files, stand-ins for xcrun and next-version.sh, and commands that must not be called. No build, signing, network or
real app. The stand-ins don't show what SwiftPM or xcstringstool really write.
  python3 scripts/test_app_languages.py"""
import json
import os
import shutil
import subprocess
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
CATALOG = "Sources/Suslik/Resources/Localizable.xcstrings"
START = 'RES="$(dirname "$BIN")/Suslik_Suslik.bundle"'
SIGNING = ". scripts/sign-lib.sh"
COPY = 'python3 scripts/app_languages.py copy "$RES" "$APP/Contents/Resources" $APP_LANGUAGES'
CHECK = 'python3 scripts/app_languages.py check "$APP/Contents/Resources" $APP_LANGUAGES'
# The copy before this check existed.
OLD_COPY = 'for l in "$RES"/*.lproj; do [ -d "$l" ] && cp -R "$l" "$APP/Contents/Resources/"; done'
FORBIDDEN = ("codesign", "security", "swift", "curl", "ditto", "pkill", "killall")


def catalog(*codes, source="en"):
    loc = {c: {"stringUnit": {"state": "translated", "value": "x"}} for c in codes}
    return json.dumps({"sourceLanguage": source, "version": "1.0",
                       "strings": {"Plain": {}, "%lld things": {"localizations": loc} if loc else {}}})


class Case(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = os.path.realpath(tmp.name)
        self.bundle = "build/Suslik_Suslik.bundle"
        self.resources = "out/Suslik.app/Contents/Resources"
        os.makedirs(self.path(self.resources))
        self.write(CATALOG, catalog("en"))
        # bundle.sh copies the extension catalogue into the app between the languages and the check.
        self.write("Sources/SuslikKit/Resources/connect/catalog.json", "{}")
        self.write("Sources/SuslikKit/Resources/drawing/lucide.json", "{}")
        # What the runner's own settings could change (its home, git configuration, TMPDIR...) is left out.
        self.env = {"PATH": self.path("bin") + os.pathsep + os.environ.get("PATH", "/usr/bin:/bin"),
                    "HOME": self.root, "LC_ALL": "C", "GIT_CONFIG_GLOBAL": os.devnull, "GIT_CONFIG_NOSYSTEM": "1",
                    "GIT_CEILING_DIRECTORIES": os.path.dirname(self.root), "FAKE_LANGUAGES": "en"}
        shutil.copy(os.path.join(HERE, "app_languages.py"), self.path("scripts/app_languages.py", parents=True))
        self.script("scripts/next-version.sh", "echo 9.9.9")
        self.script("bin/xcrun", 'echo "$*" > "$HOME/xcrun-called"\n'
                                 'for l in $FAKE_LANGUAGES; do mkdir "$5/$l.lproj" &&'
                                 ' echo compiled > "$5/$l.lproj/a.strings"; done')
        for name in FORBIDDEN:
            self.script("bin/" + name, 'echo called >> "$HOME/forbidden"; exit 1')

    def path(self, rel, parents=False):
        p = os.path.join(self.root, rel)
        if parents:
            os.makedirs(os.path.dirname(p), exist_ok=True)
        return p

    def write(self, rel, text):
        with open(self.path(rel, parents=True), "wb") as f:
            f.write(text if isinstance(text, bytes) else text.encode("utf-8"))

    def script(self, rel, body):
        self.write(rel, "#!/bin/sh\n" + body + "\n")
        os.chmod(self.path(rel), 0o755)

    def language(self, folder, where=None):
        self.write(f"{where or self.bundle}/{folder}/Localizable.strings", folder)

    def files(self, rel):
        """Every file under rel, with its contents, links as links."""
        found = {}
        for d, dirs, names in os.walk(self.path(rel)):
            for n in dirs + names:
                p = os.path.join(d, n)
                if os.path.islink(p):
                    found[os.path.relpath(p, self.root)] = "link to " + os.readlink(p)
                elif os.path.isfile(p):
                    with open(p, "rb") as f:
                        found[os.path.relpath(p, self.root)] = f.read()
        return found

    def app(self):
        return sorted(n for n in os.listdir(self.path(self.resources)) if n.lower().endswith(".lproj"))

    def helper(self, *args):
        return subprocess.run(["python3", "scripts/app_languages.py", *args], cwd=self.root, env=self.env,
                              capture_output=True, text=True)

    def git(self, *args):
        subprocess.run(["git", "-c", "user.name=ci", "-c", "user.email=ci@example.invalid", "-c", "commit.gpgsign=false", *args],
                       cwd=self.root, env=self.env, capture_output=True, check=True)

    def commit(self):
        self.git("init", "-q")
        self.git("add", CATALOG)
        self.git("commit", "-q", "-m", "catalog")

    def lines(self):
        with open(os.path.join(HERE, "bundle.sh"), encoding="utf-8") as f:
            lines = f.read().splitlines()
        self.assertEqual((lines.count(START), lines.count(SIGNING)), (1, 1), "bundle.sh's markers moved")
        return lines

    def build(self, change=lambda text: text, **env):
        """Runs bundle.sh's lines from START up to SIGNING; returns the result and whether signing was reached."""
        if os.path.exists(self.path("signing-reached")):
            os.remove(self.path("signing-reached"))
        lines = self.lines()
        text = change("\n".join(lines[lines.index(START):lines.index(SIGNING)]))
        # Suslik's identity, as bundle.sh's head sets it (SUSLIK_EXP unset).
        before = ('set -euo pipefail\nBIN="$PWD/build/Suslik"; APP=out/Suslik.app; VERSION=1.0.0; BUILD=1; SU_PUBLIC_KEY=x\n'
                  'APP_NAME=Suslik BUNDLE_ID=me.jagajaga.suslik.mac LINK_NAME=me.jagajaga.suslik.link LINK_SCHEME=suslik '
                  'SERVICE_PORT=Suslik CHANNEL=mac\n')
        r = subprocess.run(["/usr/bin/env", "bash", "-c", before + text + '\necho > "$HOME/signing-reached"\n'],
                           cwd=self.root, env={**self.env, **env}, capture_output=True, text=True)
        self.assertFalse(os.path.exists(self.path("forbidden")), "a command that must not run was called")
        return r, os.path.exists(self.path("signing-reached"))

    def assertBuilds(self, result):
        r, reached = result
        self.assertEqual((r.returncode, reached), (0, True), r.stderr)

    def assertStops(self, result, message):
        r, reached = result
        self.assertNotEqual(r.returncode, 0)
        self.assertFalse(reached, "signing was reached")
        self.assertIn(message, r.stderr)
        self.assertNotIn(self.root, r.stderr)
        self.assertNotIn("Traceback", r.stderr)


class Bundle(Case):
    def test_the_check_is_the_last_step_before_the_first_signing(self):
        lines = [l for l in self.lines() if l.strip() and not l.lstrip().startswith("#")]
        signing = lines.index(SIGNING)
        self.assertEqual(lines[signing - 1], CHECK)
        self.assertEqual(lines.count(COPY), 1)
        for l in lines[:signing]:
            for word in ("codesign", "sign_all", "sign_app", "notarize.sh"):
                self.assertNotIn(word, l)
        self.assertTrue(any("codesign" in l for l in lines[signing:]))

    def test_english_is_copied_and_the_tool_is_not_needed(self):
        self.language("en.lproj")
        self.assertBuilds(self.build())
        self.assertEqual(self.app(), ["en.lproj"])
        with open(self.path(self.resources + "/en.lproj/Localizable.strings")) as f:
            self.assertEqual(f.read(), "en.lproj")
        self.assertFalse(os.path.exists(self.path("xcrun-called")))

    def test_an_old_language_is_not_copied_and_its_folder_is_not_changed(self):
        for layout in (self.bundle, self.bundle + "/Contents/Resources"):   # the second one is used once it's there
            with self.subTest(layout):
                shutil.rmtree(self.path(self.resources))
                os.makedirs(self.path(self.resources))
                self.language("en.lproj", layout)
                self.language("ru.lproj", layout)
                before = self.files("build")
                self.assertBuilds(self.build())
                self.assertEqual(self.app(), ["en.lproj"])
                self.assertEqual(self.files("build"), before)

    def test_the_old_copy_takes_the_old_language_and_the_check_stops_it(self):
        self.language("en.lproj")
        self.language("ru.lproj")
        self.assertIn(COPY, "\n".join(self.lines()))
        old = lambda text: text.replace(COPY, OLD_COPY)
        self.assertStops(self.build(old), "missing: none; unexpected entries: 1")
        self.assertEqual(self.app(), ["en.lproj", "ru.lproj"])
        # With neither, nothing stops it: the case above fails for this reason without the new lines.
        self.assertBuilds(self.build(lambda text: old(text).replace(CHECK, "")))
        self.assertEqual(self.app(), ["en.lproj", "ru.lproj"])

    def test_the_contents_layout_is_preferred(self):
        self.language("en.lproj")
        self.write(self.bundle + "/Contents/Resources/en.lproj/Localizable.strings", "nested")
        self.assertBuilds(self.build())
        with open(self.path(self.resources + "/en.lproj/Localizable.strings")) as f:
            self.assertEqual(f.read(), "nested")

    def test_the_fallback_compiles_the_same_catalog(self):
        for had in ("no resource folder", "only an old language"):
            with self.subTest(had):
                shutil.rmtree(self.path(self.resources))
                os.makedirs(self.path(self.resources))
                if had == "only an old language":
                    self.language("ru.lproj")
                self.assertBuilds(self.build())
                self.assertEqual(self.app(), ["en.lproj"])
                with open(self.path("xcrun-called")) as f:
                    self.assertEqual(f.read().strip(), f"xcstringstool compile {CATALOG} --output-directory {self.resources}")
                os.remove(self.path("xcrun-called"))

    def test_a_link_or_another_case_is_not_copied(self):
        self.language("en.lproj", "elsewhere")
        os.makedirs(self.path(self.bundle))
        os.symlink(self.path("elsewhere/en.lproj"), self.path(self.bundle + "/en.lproj"))
        before = self.files("build")
        self.assertBuilds(self.build())   # by the fallback
        self.assertTrue(os.path.exists(self.path("xcrun-called")))
        self.assertEqual(self.files("build"), before)
        shutil.rmtree(self.path(self.resources))
        os.makedirs(self.path(self.resources))
        os.remove(self.path(self.bundle + "/en.lproj"))
        os.remove(self.path("xcrun-called"))
        self.language("EN.lproj")
        self.assertBuilds(self.build())
        self.assertEqual(self.app(), ["en.lproj"])
        self.assertTrue(os.path.exists(self.path("xcrun-called")))

    def test_no_english_anywhere_stops_the_build(self):
        r, reached = self.build(FAKE_LANGUAGES="")
        self.assertNotEqual(r.returncode, 0)
        self.assertFalse(reached)
        self.assertIn("no compiled strings", r.stderr)   # today's message

    def test_an_extra_language_in_the_app_stops_the_build(self):
        self.assertStops(self.build(FAKE_LANGUAGES="en ru"), "missing: none; unexpected entries: 1")
        shutil.rmtree(self.path(self.resources))
        self.language("en.lproj")
        self.language("fr.lproj", self.resources)
        self.assertStops(self.build(), "missing: none; unexpected entries: 1")

    def test_a_listed_language_that_was_not_built_stops_the_build(self):
        self.write(CATALOG, catalog("en", "fr"))
        self.language("en.lproj")
        self.assertStops(self.build(), "missing: fr.lproj; unexpected entries: 0")

    def test_every_listed_language_is_copied(self):
        self.write(CATALOG, catalog("fr"))
        for folder in ("en.lproj", "fr.lproj", "ru.lproj"):
            self.language(folder)
        self.assertBuilds(self.build())
        self.assertEqual(self.app(), ["en.lproj", "fr.lproj"])

    def test_a_bad_catalog_stops_the_build(self):
        self.language("en.lproj")
        self.write(CATALOG, "{")
        self.assertStops(self.build(), "the string catalog can't be read")
        self.assertEqual(self.app(), [])

    def test_a_release_takes_the_catalog_of_the_commit(self):
        self.language("en.lproj")
        self.commit()
        self.assertBuilds(self.build(SUSLIK_NEXT_VERSION="1"))

    def test_a_changed_catalog_stops_a_release_but_not_a_local_build(self):
        self.language("en.lproj")
        self.language("fr.lproj")
        self.commit()
        self.write(CATALOG, catalog("en", "fr"))
        for staged in (False, True):
            with self.subTest(staged=staged):
                if staged:
                    self.git("add", CATALOG)
                self.assertStops(self.build(SUSLIK_NEXT_VERSION="1"), "differs from the commit")
                self.assertEqual(self.app(), [])
        self.assertBuilds(self.build())
        self.assertEqual(self.app(), ["en.lproj", "fr.lproj"])

    def test_a_release_whose_catalog_cannot_be_compared_stops(self):
        self.language("en.lproj")   # no repository here
        self.assertStops(self.build(SUSLIK_NEXT_VERSION="1"), "could not be compared")

    def test_sparkles_own_languages_are_left_alone(self):
        sparkle = "out/Suslik.app/Contents/Frameworks/Sparkle.framework"
        for folder in ("en.lproj", "ru.lproj"):
            self.language(folder, sparkle + "/Versions/B/Resources")
        self.language("en.lproj")
        before = self.files(sparkle)
        self.assertBuilds(self.build())
        self.assertEqual(self.files(sparkle), before)


class Catalog(Case):
    def assertRefused(self, text, *hidden):
        self.write(CATALOG, text)
        r = self.helper("list", CATALOG)
        self.assertEqual((r.returncode, r.stdout), (1, ""))
        self.assertTrue(r.stderr.startswith("app_languages: "), r.stderr)
        self.assertEqual(len(r.stderr.splitlines()), 1, r.stderr)
        for h in (self.root, *hidden):
            self.assertNotIn(h, r.stderr)

    def test_the_source_language_and_every_localization_are_listed_once(self):
        for text, want in ((catalog(), "en\n"), (catalog("en"), "en\n"),
                           (catalog("pt-BR", "zh-Hans", "en"), "en\npt-BR\nzh-Hans\n"),
                           (catalog("en", source="fr"), "en\nfr\n")):
            with self.subTest(want):
                self.write(CATALOG, text)
                r = self.helper("list", CATALOG)
                self.assertEqual((r.returncode, r.stdout, r.stderr), (0, want, ""))

    def test_a_missing_catalog_is_refused(self):
        os.remove(self.path(CATALOG))
        r = self.helper("list", CATALOG)
        self.assertEqual((r.returncode, r.stdout, r.stderr), (1, "", "app_languages: the string catalog can't be read\n"))
        os.mkdir(self.path(CATALOG))
        self.assertEqual(self.helper("list", CATALOG).returncode, 1)

    def test_an_empty_or_malformed_catalog_is_refused(self):
        entry = '{"sourceLanguage": "en", "strings": {"a": %s}}'
        for text in ("", "{", "[]", "{}", "null", b"\xff\xfe", "[" * 200000,
                     '{"strings": {"a": {}}}', '{"sourceLanguage": "en"}', '{"sourceLanguage": "en", "strings": {}}',
                     '{"sourceLanguage": "en", "strings": ["a"]}', '{"sourceLanguage": null, "strings": {"a": {}}}',
                     '{"sourceLanguage": ["en"], "strings": {"a": {}}}', entry % "null", entry % "[]",
                     entry % '{"localizations": null}', entry % '{"localizations": {}}', entry % '{"localizations": ["en"]}',
                     entry % '{"localizations": {"en": null}}', entry % '{"localizations": {"en": {}}}'):
            with self.subTest(text[:60]):
                self.assertRefused(text)

    def test_a_repeated_name_is_refused(self):
        x = '{"x": 1}'
        for text in ('{"sourceLanguage": "en", "sourceLanguage": "en", "strings": {"a": {}}}',
                     '{"sourceLanguage": "en", "strings": {"a": {"localizations": {"fr": %s}}, "a": {}}}' % x,
                     '{"sourceLanguage": "en", "strings": {"a": {"localizations": {"fr": %s}, "localizations": {"en": %s}}}}' % (x, x)):
            with self.subTest(text):
                self.assertRefused(text)

    def test_an_unsafe_or_unexpected_code_is_refused_and_not_shown(self):
        for code in ("", " ", ".", "..", "*", "e", "Base", "en_US", "en ", "en\n", "en\nru", "-en", "en-", "/private-name",
                     "../private-name", "en/../private-name", "en.lproj", "private;name", "$(touch private-name)",
                     "`touch private-name`", "--private-name", chr(0x435) + "n", "en" + chr(0)):
            with self.subTest(repr(code)):
                self.assertRefused(catalog(code), "private")
                self.assertRefused(catalog("en", source=code), "private")
        self.assertFalse(os.path.exists(self.path("private-name")))

    def test_codes_that_differ_only_in_case_are_refused(self):
        self.assertRefused(catalog("pt-BR", "pt-br"))
        self.assertRefused(catalog("EN"))

    def test_copy_and_check_refuse_an_unsafe_code_or_none(self):
        self.language("en.lproj")
        for codes in ((), ("../en",), ("en", "/"), ("en\n",), ("en", "EN")):
            with self.subTest(codes):
                self.assertEqual(self.helper("copy", self.bundle, self.resources, *codes).returncode, 1)
                self.assertEqual(self.helper("check", self.resources, *codes).returncode, 1)
        self.assertEqual(self.app(), [])


class Check(Case):
    """The check alone, on an app's Contents/Resources."""

    def assertCheck(self, want, *codes):
        r = self.helper("check", self.resources, *(codes or ("en",)))
        if want is None:
            self.assertEqual((r.returncode, r.stdout, r.stderr), (0, "", ""))
        else:
            self.assertEqual((r.returncode, r.stdout), (1, ""))
            self.assertEqual(r.stderr, f"app_languages: the app's language folders are not the string catalog's: {want}\n")

    def test_exactly_the_listed_folders_pass(self):
        self.write(self.resources + "/AppIcon.icns", "icon")
        self.language("en.lproj", self.resources)
        self.assertCheck(None)
        self.assertCheck("missing: fr.lproj; unexpected entries: 0", "en", "fr")

    def test_no_folder_at_all_is_a_clear_failure(self):
        self.assertCheck("missing: en.lproj; unexpected entries: 0")
        os.rmdir(self.path(self.resources))
        r = self.helper("check", self.resources, "en")
        self.assertEqual((r.returncode, r.stderr), (1, "app_languages: a folder could not be read, or cp could not run\n"))

    def test_a_link_or_a_file_is_not_a_language_folder(self):
        self.language("en.lproj", "elsewhere")
        p = self.path(self.resources + "/en.lproj")
        for target in (self.path("elsewhere/en.lproj"), self.path("nothing")):
            os.symlink(target, p)
            self.assertCheck("missing: en.lproj; unexpected entries: 1")
            os.remove(p)
        self.write(self.resources + "/en.lproj", "a file")
        self.assertCheck("missing: en.lproj; unexpected entries: 1")

    def test_another_case_is_not_the_listed_name(self):
        for name in ("EN.lproj", "en.LPROJ"):
            with self.subTest(name):
                self.language(name, self.resources)
                self.assertCheck("missing: en.lproj; unexpected entries: 1")
                shutil.rmtree(self.path(self.resources + "/" + name))

    def test_an_unexpected_entry_fails_and_is_not_shown(self):
        self.language("en.lproj", self.resources)
        for name in ("ru.lproj", "private-name.LPROJ", ".lproj"):
            with self.subTest(name):
                p = self.path(self.resources + "/" + name)
                os.mkdir(p)
                self.assertCheck("missing: none; unexpected entries: 1")
                os.rmdir(p)
                self.write(self.resources + "/" + name, "a file")
                self.assertCheck("missing: none; unexpected entries: 1")
                os.remove(p)
                os.symlink(self.path("nothing"), p)
                self.assertCheck("missing: none; unexpected entries: 1")
                os.remove(p)

    def test_what_is_inside_a_language_folder_is_not_checked(self):
        self.language("ru.lproj", self.resources + "/en.lproj")
        self.assertCheck(None)
        shutil.rmtree(self.path(self.resources))
        os.makedirs(self.path(self.resources + "/en.lproj"))   # empty: the names are right
        self.assertCheck(None)


if __name__ == "__main__":
    unittest.main()
