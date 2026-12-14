#!/usr/bin/env python3
"""Tests for scripts/experimental-sync.sh: main is merged into experimental when it merges cleanly, pushed without
force and experimental.yml started; a conflict pushes nothing and opens one issue. Real git repositories in a
temporary folder (a bare one as the remote) and a local stub of the GitHub API; nothing reaches the network."""
from __future__ import annotations

import http.server
import json
import os
import shutil
import subprocess
import tempfile
import threading
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
SCRIPT = os.path.join(HERE, "experimental-sync.sh")
HANG = 300


class Stub(http.server.BaseHTTPRequestHandler):
    routes: dict = {}
    seen: list = []

    def _any(self):
        n = int(self.headers.get("Content-Length") or 0)
        body = self.rfile.read(n) if n else b""
        Stub.seen.append((self.command, self.path, body))
        code, obj = self.routes.get(f"{self.command} {self.path}", (404, {"message": "Not Found"}))
        data = json.dumps(obj).encode()
        self.send_response(code)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    do_GET = do_POST = do_PATCH = _any

    def log_message(self, *a):
        pass


class SyncTests(unittest.TestCase):
    def setUp(self):
        self.srv = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Stub)
        threading.Thread(target=self.srv.serve_forever, daemon=True).start()
        self.addCleanup(self.srv.server_close)
        self.addCleanup(self.srv.shutdown)
        Stub.routes = {"POST /repos/o/r/actions/workflows/experimental.yml/dispatches": (204, {}),
                       "GET /repos/o/r/issues?state=open&per_page=100&page=1": (200, []),
                       "POST /repos/o/r/issues": (201, {"number": 77})}
        Stub.seen = []
        self.dir = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, self.dir)
        self.env = {"PATH": os.environ["PATH"], "HOME": self.dir, "GIT_CONFIG_NOSYSTEM": "1",
                    "GIT_AUTHOR_NAME": "t", "GIT_AUTHOR_EMAIL": "t@example.com",
                    "GIT_COMMITTER_NAME": "t", "GIT_COMMITTER_EMAIL": "t@example.com"}
        self.remote = os.path.join(self.dir, "remote.git")
        self.git(self.dir, "init", "-q", "--bare", "-b", "main", self.remote)
        self.work = os.path.join(self.dir, "work")
        self.git(self.dir, "clone", "-q", self.remote, self.work)
        self.commit("a.txt", "one\n", "first")
        self.git(self.work, "push", "-q", "origin", "HEAD:main")

    def git(self, cwd, *args):
        return subprocess.run(["git", *args], cwd=cwd, env=self.env, capture_output=True, text=True, check=True).stdout.strip()

    def commit(self, name, text, msg, branch=None):
        if branch:
            self.git(self.work, "checkout", "-q", "-B", branch, f"origin/{branch}")
        with open(os.path.join(self.work, name), "w") as f:
            f.write(text)
        self.git(self.work, "add", name)
        self.git(self.work, "commit", "-q", "-m", msg)
        if branch:
            self.git(self.work, "push", "-q", "origin", f"HEAD:{branch}")

    def branch_experimental(self):
        self.git(self.work, "push", "-q", "origin", "main:experimental")
        self.git(self.work, "fetch", "-q", "origin")

    def tip(self, branch):
        return self.git(self.dir, "--git-dir", self.remote, "rev-parse", branch)

    def sync(self, **extra):
        # The runner's checkout: a clone of the remote on main (the script fetches what it needs).
        runner = os.path.join(self.dir, "runner")
        if not os.path.exists(runner):
            self.git(self.dir, "clone", "-q", self.remote, runner)
        env = {**self.env, "GITHUB_TOKEN": "t0ken", "GITHUB_REPOSITORY": "o/r",
               "GITHUB_API_URL": f"http://127.0.0.1:{self.srv.server_port}", **extra}
        return subprocess.run(["bash", SCRIPT], cwd=runner, env=env, capture_output=True, text=True, timeout=HANG)

    def posts(self, path_part):
        return [json.loads(b) if b else {} for m, p, b in Stub.seen if m == "POST" and path_part in p]

    def test_no_experimental_branch_does_nothing(self):
        r = self.sync()
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn("no experimental branch", r.stdout)
        self.assertEqual(Stub.seen, [])

    def test_up_to_date_does_nothing(self):
        self.branch_experimental()
        self.commit("x.txt", "feature\n", "feat: experimental only", branch="experimental")
        before = self.tip("experimental")
        r = self.sync()
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn("has main", r.stdout)
        self.assertEqual(self.tip("experimental"), before)
        self.assertEqual([m for m, _, _ in Stub.seen if m != "GET"], [], "no open conflict issue: nothing to close")

    def test_a_clean_merge_is_pushed_without_force_and_starts_the_build(self):
        self.branch_experimental()
        self.commit("x.txt", "feature\n", "feat: experimental only", branch="experimental")
        old = self.tip("experimental")
        self.commit("b.txt", "main\n", "fix: on main", branch="main")
        r = self.sync()
        self.assertEqual(r.returncode, 0, r.stderr + r.stdout)
        new = self.tip("experimental")
        # Both lines of history are in it: the old tip (no force) and main's.
        for c in (old, self.tip("main")):
            subprocess.run(["git", "--git-dir", self.remote, "merge-base", "--is-ancestor", c, new], check=True, env=self.env)
        self.assertIn("chore(experimental): merge main", self.git(self.dir, "--git-dir", self.remote, "log", "-1", "--format=%s", new))
        self.assertEqual(self.posts("/dispatches"), [{"ref": "experimental"}])
        self.assertEqual(self.posts("/issues"), [])
        # The runner's own checkout is left as it was (the merge was made in a worktree of its own).
        runner = os.path.join(self.dir, "runner")
        self.assertEqual(self.git(runner, "status", "--porcelain"), "")
        self.assertEqual(self.git(runner, "worktree", "list").count("\n"), 0)

    def test_a_conflict_pushes_nothing_and_opens_one_issue(self):
        self.branch_experimental()
        self.commit("a.txt", "experimental\n", "feat: experimental only", branch="experimental")
        before = self.tip("experimental")
        self.commit("a.txt", "main\n", "fix: on main", branch="main")
        r = self.sync()
        self.assertNotEqual(r.returncode, 0)
        self.assertEqual(self.tip("experimental"), before)
        issues = self.posts("/repos/o/r/issues")
        self.assertEqual(len(issues), 1)
        self.assertEqual(issues[0]["title"], "experimental: main does not merge cleanly")
        self.assertIn("`a.txt`", issues[0]["body"])
        self.assertEqual(self.posts("/dispatches"), [])
        # An open issue of that title: no second one.
        Stub.seen = []
        Stub.routes["GET /repos/o/r/issues?state=open&per_page=100&page=1"] = (
            200, [{"number": 77, "title": "experimental: main does not merge cleanly"}])
        r = self.sync()
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("#77 already", r.stderr)
        self.assertEqual(self.posts("/repos/o/r/issues"), [])
        self.assertEqual(self.tip("experimental"), before)

    def test_once_main_merges_again_the_open_conflict_issue_is_closed(self):
        open_issue = (200, [{"number": 77, "title": "experimental: main does not merge cleanly"},
                            {"number": 78, "title": "something else"}])
        closed = (200, {"number": 77, "state": "closed"})
        self.branch_experimental()
        self.commit("x.txt", "feature\n", "feat: experimental only", branch="experimental")
        self.commit("b.txt", "main\n", "fix: on main", branch="main")
        for case in ("clean merge", "merged by hand already"):
            Stub.seen = []
            Stub.routes.update({"GET /repos/o/r/issues?state=open&per_page=100&page=1": open_issue,
                                "POST /repos/o/r/issues/77/comments": (201, {}),
                                "PATCH /repos/o/r/issues/77": closed})
            r = self.sync()
            self.assertEqual(r.returncode, 0, r.stderr + r.stdout)
            self.assertIn("closed issue #77", r.stdout, case)
            self.assertEqual([p for m, p, _ in Stub.seen if m == "PATCH"], ["/repos/o/r/issues/77"], case)
            patch = next(json.loads(b) for m, p, b in Stub.seen if m == "PATCH")
            self.assertEqual(patch["state"], "closed")
            self.assertTrue(self.posts("/issues/77/comments")[0]["body"], case)
            self.assertNotIn("/repos/o/r/issues/78", " ".join(p for _, p, _ in Stub.seen), "another issue was touched")
        # A failure to close is said, and the sync still succeeds: experimental is right either way.
        Stub.routes["PATCH /repos/o/r/issues/77"] = (403, {"message": "no"})
        r = self.sync()
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn("closing issue #77 failed (HTTP 403)", r.stderr)

    def test_a_push_merges_only_once_main_has_waited_long_enough(self):
        # A push to main sets SYNC_MIN_LAG_HOURS: its own fresh commit waits for a later push, run or the schedule.
        self.branch_experimental()
        before = self.tip("experimental")
        self.commit("b.txt", "main\n", "fix: on main", branch="main")
        r = self.sync(SYNC_MIN_LAG_HOURS="12")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn("under 12 h", r.stdout)
        self.assertEqual(self.tip("experimental"), before)
        self.assertEqual(Stub.seen, [])
        # Once the oldest commit experimental lacks reached main 13 hours ago, the next push merges everything.
        old = str(int(__import__("time").time()) - 13 * 3600)
        self.git(self.work, "checkout", "-q", "-B", "main", "origin/main")
        self.git(self.work, "reset", "-q", "--hard", "HEAD~1")
        env, self.env = self.env, {**self.env, "GIT_COMMITTER_DATE": f"@{old} +0000"}
        self.commit("b.txt", "main\n", "fix: on main, long ago")
        self.env = env
        self.git(self.work, "push", "-q", "-f", "origin", "HEAD:main")
        self.commit("c.txt", "new\n", "fix: just now", branch="main")
        r = self.sync(SYNC_MIN_LAG_HOURS="12")
        self.assertEqual(r.returncode, 0, r.stderr + r.stdout)
        subprocess.run(["git", "--git-dir", self.remote, "merge-base", "--is-ancestor", self.tip("main"),
                        self.tip("experimental")], check=True, env=self.env)
        self.assertEqual(self.posts("/dispatches"), [{"ref": "experimental"}])

    def test_the_push_is_never_forced(self):
        with open(SCRIPT, encoding="utf-8") as f:
            pushes = [l for l in f if l.lstrip().startswith("git push")]
        self.assertEqual(len(pushes), 1, pushes)
        self.assertNotRegex(pushes[0], r"--force|\s-f\b|\s\+|:\+|--mirror|--delete")
        self.assertIn('"HEAD:refs/heads/experimental"', pushes[0])


if __name__ == "__main__":
    unittest.main()
