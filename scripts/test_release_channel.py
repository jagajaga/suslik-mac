#!/usr/bin/env python3
"""Tests for the release channels: every main build is published as a prerelease (scripts/github-release.sh), the
next version counts prereleases and tags (scripts/next-version.sh), and promote.sh makes one the stable release.
Suslik Exp's builds (the experimental channel, docs/EXPERIMENTAL.md) are prereleases exp-<version> that carry
sparkle-exp.json and never sparkle.json, are never the latest, and are never promoted.
Each script runs against a local stub of the GitHub API; nothing reaches the network."""
from __future__ import annotations

import http.server
import json
import os
import shutil
import subprocess
import tempfile
import threading
import unittest

# Only a bound on a hung script (they talk to a local stub, nothing waits): a swapping CI Mac took over 60 s
# to run promote.sh (2026-12-13), so it is generous.
HANG = 600

HERE = os.path.dirname(os.path.abspath(__file__))


def rel(tag, id=1, prerelease=False, draft=False):
    return {"id": id, "tag_name": tag, "prerelease": prerelease, "draft": draft, "assets": []}


class Stub(http.server.BaseHTTPRequestHandler):
    """The GitHub API: answers from `routes` ("METHOD /path?query" -> (status, json)), records every request."""
    routes: dict = {}
    seen: list = []

    def _any(self):
        n = int(self.headers.get("Content-Length") or 0)
        body = self.rfile.read(n) if n else b""
        Stub.seen.append((self.command, self.path, body, self.headers.get("Authorization")))
        code, obj = self.routes.get(f"{self.command} {self.path}", (404, {"message": "Not Found"}))
        data = json.dumps(obj).encode()
        self.send_response(code)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    do_GET = do_POST = do_PATCH = do_DELETE = _any

    def log_message(self, *a):
        pass


class Base(unittest.TestCase):
    def setUp(self):
        self.srv = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Stub)
        threading.Thread(target=self.srv.serve_forever, daemon=True).start()
        self.addCleanup(self.srv.server_close)
        self.addCleanup(self.srv.shutdown)
        self.api = f"http://127.0.0.1:{self.srv.server_port}"
        Stub.routes, Stub.seen = {}, []
        self.dir = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, self.dir)

    def run_script(self, args, cwd=None):
        env = {"PATH": os.environ["PATH"], "HOME": self.dir, "GITHUB_TOKEN": "t0ken", "GITHUB_REPOSITORY": "o/r",
               "GITHUB_API_URL": self.api, "GITHUB_UPLOAD_URL": self.api, "GIT_CONFIG_NOSYSTEM": "1"}
        return subprocess.run(args, capture_output=True, text=True, env=env, cwd=cwd or self.dir, timeout=HANG)


class NextVersion(Base):
    """One patch above the highest release, stable or not, or tag; drafts are not counted."""

    def setUp(self):
        super().setUp()
        # A copy of the script beside a VERSION and a git repository of its own (not this checkout's tags).
        os.makedirs(os.path.join(self.dir, "repo", "scripts"))
        self.script = os.path.join(self.dir, "repo", "scripts", "next-version.sh")
        shutil.copy(os.path.join(HERE, "next-version.sh"), self.script)
        with open(os.path.join(self.dir, "repo", "VERSION"), "w") as f:
            f.write("2.1.4\n")
        git = lambda *a: subprocess.run(["git", "-C", os.path.join(self.dir, "repo"), *a], check=True, capture_output=True,
                                        env={"PATH": os.environ["PATH"], "HOME": self.dir, "GIT_CONFIG_NOSYSTEM": "1"})
        git("init", "-q")
        git("-c", "user.name=t", "-c", "user.email=t@example.invalid", "commit", "-q", "--allow-empty", "-m", "x")
        self.git = git

    def page(self, n, releases):
        Stub.routes[f"GET /repos/o/r/releases?per_page=100&page={n}"] = (200, releases)

    def next(self, mode="mac"):
        r = self.run_script(["sh", self.script, mode])
        self.assertEqual(r.returncode, 0, r.stderr)
        return r.stdout.strip()

    def test_suslik_exp_releases_never_count_for_suslik(self):
        self.page(1, [rel("exp-2.1.120", prerelease=True), rel("v2.1.93", prerelease=True)])
        self.git("tag", "exp-2.1.130")
        self.assertEqual(self.next(), "2.1.94")

    def test_suslik_exp_counts_its_own_and_keeps_up_with_suslik(self):
        # One above its own highest...
        self.page(1, [rel("exp-2.1.120", prerelease=True), rel("exp-2.1.97", prerelease=True), rel("v2.1.93", prerelease=True)])
        self.assertEqual(self.next("exp"), "2.1.121")
        # ... a tag without a release too ...
        self.git("tag", "exp-2.1.125")
        self.assertEqual(self.next("exp"), "2.1.126")
        # ... and never below Suslik's next.
        self.page(1, [rel("exp-2.1.120", prerelease=True), rel("v2.1.200", prerelease=True)])
        self.assertEqual(self.next("exp"), "2.1.201")
        # Nothing of its own yet: Suslik's next.
        self.page(1, [rel("v2.1.93")])
        self.git("tag", "-d", "exp-2.1.125")
        self.assertEqual(self.next("exp"), "2.1.94")

    def test_an_unknown_channel_is_refused(self):
        self.page(1, [])
        r = self.run_script(["sh", self.script, "beta"])
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("usage", r.stderr)

    def test_a_prerelease_above_the_latest_stable_counts(self):
        self.page(1, [rel("v2.1.99", draft=True), rel("v2.1.93", prerelease=True), rel("v2.1.92", prerelease=True),
                      rel("v2.1.90")])
        self.assertEqual(self.next(), "2.1.94")
        self.assertTrue(all(a == "Bearer t0ken" for *_, a in Stub.seen))

    def test_every_page_is_read(self):
        self.page(1, [rel(f"v2.1.{i}") for i in range(200, 100, -1)])
        self.page(2, [rel("v2.1.300", prerelease=True)])
        self.assertEqual(self.next(), "2.1.301")

    def test_a_tag_without_a_release_is_taken_too(self):
        self.page(1, [rel("v2.1.90")])
        self.git("tag", "v2.1.95")
        self.assertEqual(self.next(), "2.1.96")

    def test_nothing_yet_and_version_wins_when_higher(self):
        self.page(1, [])
        self.assertEqual(self.next(), "2.1.4")
        self.page(1, [rel("v2.0.7", prerelease=True)])
        self.assertEqual(self.next(), "2.1.4")

    def test_an_unreadable_repository_fails(self):
        r = self.run_script(["sh", self.script, "mac"])
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("HTTP 404", r.stderr)


class GithubRelease(Base):
    """A new release is created as a prerelease that is not the latest (the upstream channel)."""

    def test_a_new_release_is_a_prerelease_not_the_latest(self):
        z = os.path.join(self.dir, "Suslik.zip")
        with open(z, "wb") as f:
            f.write(b"zip")
        Stub.routes = {"POST /repos/o/r/releases": (201, rel("v2.1.5", id=7, prerelease=True)),
                       "GET /repos/o/r/releases/7/assets?per_page=100": (200, []),
                       "POST /repos/o/r/releases/7/assets?name=Suslik-2.1.5.zip": (201, {"size": 3}),
                       "POST /repos/o/r/releases/7/assets?name=Suslik.zip": (201, {"size": 3})}
        r = self.run_script(["bash", os.path.join(HERE, "github-release.sh"), z, "2.1.5"])
        self.assertEqual(r.returncode, 0, r.stderr + r.stdout)
        created = [json.loads(b) for m, p, b, _ in Stub.seen if (m, p) == ("POST", "/repos/o/r/releases")]
        self.assertEqual(len(created), 1)
        self.assertEqual((created[0]["tag_name"], created[0]["prerelease"], created[0]["make_latest"]), ("v2.1.5", True, "false"))
        self.assertIn("prerelease", r.stdout)


class GithubReleaseExp(Base):
    """Suslik Exp's release (SUSLIK_EXP=1): exp-<version>, a prerelease never the latest, sparkle-exp.json and never
    sparkle.json (a stable or upstream server builds Suslik's appcast from every release with one)."""

    def setUp(self):
        super().setUp()
        self.zip = self.file("SuslikExp-2.1.195_20301201101500.zip", b"zip")
        # Named sparkle.json on disk on purpose: the release must still get it as sparkle-exp.json.
        self.meta = self.file("sparkle.json", b"{}")
        self.sums = self.file("SHA256SUMS", b"ab  SuslikExp-2.1.195_20301201101500.zip\n")

    def file(self, name, data):
        p = os.path.join(self.dir, name)
        with open(p, "wb") as f:
            f.write(data)
        return p

    def release(self, *extra, zip_path=None, existing=None):
        Stub.routes = {"GET /repos/o/r/releases/tags/exp-2.1.195": existing or (404, {"message": "Not Found"}),
                       "POST /repos/o/r/releases": (201, rel("exp-2.1.195", id=7, prerelease=True)),
                       "GET /repos/o/r/releases/7/assets?per_page=100": (200, [{"id": 70, "name": "sparkle-exp.json"}]),
                       "DELETE /repos/o/r/releases/assets/70": (204, {})}
        for name, size in (("SuslikExp-2.1.195_20301201101500.zip", 3), ("SHA256SUMS", 41), ("sparkle-exp.json", 2),
                           ("Suslik.zip", 3)):
            Stub.routes[f"POST /repos/o/r/releases/7/assets?name={name}"] = (201, {"size": size})
        env_script = ["env", "SUSLIK_EXP=1", "bash", os.path.join(HERE, "github-release.sh"), zip_path or self.zip, "2.1.195",
                      "", self.meta, self.sums, *extra]
        return self.run_script(env_script)

    def uploads(self):
        return [p.split("name=", 1)[1] for m, p, _, _ in Stub.seen if m == "POST" and "/assets?name=" in p]

    def test_an_exp_release_is_a_prerelease_never_the_latest_with_sparkle_exp_json_last(self):
        r = self.release()
        self.assertEqual(r.returncode, 0, r.stderr + r.stdout)
        created = [json.loads(b) for m, p, b, _ in Stub.seen if (m, p) == ("POST", "/repos/o/r/releases")]
        self.assertEqual(len(created), 1)
        c = created[0]
        self.assertEqual((c["tag_name"], c["name"], c["prerelease"], c["make_latest"]),
                         ("exp-2.1.195", "Suslik Exp 2.1.195", True, "false"))
        self.assertEqual(self.uploads(), ["SuslikExp-2.1.195_20301201101500.zip", "SHA256SUMS", "sparkle-exp.json"])
        # The old sparkle-exp.json was taken down before anything was uploaded.
        deleted = [i for i, (m, *_) in enumerate(Stub.seen) if m == "DELETE"]
        first_upload = next(i for i, (m, p, *_) in enumerate(Stub.seen) if m == "POST" and "/assets?name=" in p)
        self.assertTrue(deleted and deleted[0] < first_upload)

    def test_never_an_asset_named_sparkle_json_or_suslik_zip(self):
        self.assertEqual(self.release().returncode, 0)
        names = set(self.uploads())
        self.assertFalse(names & {"sparkle.json", "Suslik.zip", "Suslik.dmg"}, names)
        self.assertFalse(any(n.startswith("Suslik-") for n in names), names)
        # A zip under Suslik's name is refused before anything is created or uploaded.
        Stub.seen = []
        r = self.release(zip_path=self.file("Suslik.zip", b"zip"))
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("SuslikExp-", r.stderr)
        self.assertEqual([x for x in Stub.seen if x[0] != "GET"], [])

    def test_a_zip_name_a_server_would_not_take_is_refused(self):
        r = self.release(zip_path=self.file("SuslikExp 2.1.195.zip", b"zip"))
        self.assertNotEqual(r.returncode, 0)
        self.assertEqual(self.uploads(), [])

    def test_an_exp_release_made_a_full_release_is_not_published_to(self):
        r = self.release(existing=(200, rel("exp-2.1.195", id=7, prerelease=False)))
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("not a prerelease", r.stderr)
        self.assertEqual(self.uploads(), [])

    def test_suslik_never_gets_sha256sums_or_an_exp_tag(self):
        # Without SUSLIK_EXP the same files are Suslik's release v<version>, which takes no SHA256SUMS.
        r = self.run_script(["bash", os.path.join(HERE, "github-release.sh"), self.zip, "2.1.195", "", self.meta, self.sums])
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("SUSLIK_EXP", r.stderr)
        self.assertEqual(Stub.seen, [])


class Promote(Base):
    """promote.sh flips a published prerelease to a full release and the latest; a missing tag or a draft is refused."""

    def promote(self, *args):
        return self.run_script(["bash", os.path.join(HERE, "promote.sh"), *args])

    def patches(self):
        return [(p, json.loads(b)) for m, p, b, _ in Stub.seen if m == "PATCH"]

    def test_the_named_tag_becomes_stable_and_latest(self):
        Stub.routes = {"GET /repos/o/r/releases/tags/v2.1.92": (200, rel("v2.1.92", id=42, prerelease=True)),
                       "PATCH /repos/o/r/releases/42": (200, rel("v2.1.92", id=42))}
        r = self.promote("v2.1.92")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(self.patches(), [("/repos/o/r/releases/42", {"prerelease": False, "make_latest": "true"})])
        self.assertIn("promoted v2.1.92", r.stdout)

    def test_without_a_tag_the_newest_prerelease_by_version(self):
        Stub.routes = {"GET /repos/o/r/releases?per_page=100&page=1": (200, [
                           rel("v2.1.99", id=9, prerelease=True, draft=True), rel("v2.1.10", id=4, prerelease=True),
                           rel("v2.1.100", id=5, prerelease=True), rel("v2.1.101", id=6), rel("nightly", id=8, prerelease=True),
                           # Suslik Exp's, of a higher version: never promoted.
                           rel("exp-2.1.300", id=10, prerelease=True)]),
                       "GET /repos/o/r/releases/tags/v2.1.100": (200, rel("v2.1.100", id=5, prerelease=True)),
                       "PATCH /repos/o/r/releases/5": (200, rel("v2.1.100", id=5))}
        r = self.promote()
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual([p for p, _ in self.patches()], ["/repos/o/r/releases/5"])

    def test_no_prerelease_no_change(self):
        Stub.routes = {"GET /repos/o/r/releases?per_page=100&page=1": (200, [rel("v2.1.90")])}
        r = self.promote("")
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("no prerelease", r.stderr)
        self.assertEqual(self.patches(), [])

    def test_a_missing_tag_a_draft_and_a_bad_name_are_refused(self):
        r = self.promote("v9.9.9")
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("no published release", r.stderr)
        Stub.routes = {"GET /repos/o/r/releases/tags/v2.1.92": (200, rel("v2.1.92", id=42, prerelease=True, draft=True))}
        r = self.promote("v2.1.92")
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("draft", r.stderr)
        r = self.promote("v2.1.92; echo hi")
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("not a tag", r.stderr)
        # Suslik Exp's release is never made stable or the latest, even when named.
        Stub.routes = {"GET /repos/o/r/releases/tags/exp-2.1.300": (200, rel("exp-2.1.300", id=10, prerelease=True))}
        r = self.promote("exp-2.1.300")
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("not a tag", r.stderr)
        self.assertEqual(self.patches(), [])

    def test_only_suslik_exp_prereleases_means_nothing_to_promote(self):
        Stub.routes = {"GET /repos/o/r/releases?per_page=100&page=1": (200, [rel("exp-2.1.300", id=10, prerelease=True),
                                                                              rel("v2.1.90")])}
        r = self.promote()
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("no prerelease", r.stderr)
        self.assertEqual(self.patches(), [])


if __name__ == "__main__":
    unittest.main()
