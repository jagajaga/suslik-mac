#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""A stand-in Suslik server for scripts/ios-upgrade.sh: a sign-in, a chat list and a Connections answer with saved
sign-ins and his own MCP servers, on 127.0.0.1. Nothing real: test names and example.* addresses only.

    scripts/upgrade_gateway.py PORT

GET /__test/state: the token it gave and the Authorization of the last API request. POST /__test/down and /__test/up:
answer 503 to every API request (the server away) or not.
"""
import json
import sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

TOKEN = "upgrade-test-token-0001"
CONNECT = {
    "connections": [
        {"id": "google", "title": "Google", "kind": "signin", "state": "connected",
         "accounts": [{"label": "work", "email": "tester@example.org"}]},
        {"id": "telegram", "title": "Telegram", "kind": "signin", "state": "ready",
         "login": {"id": "l1", "state": "waiting", "message": "Waiting for Telegram"}},
        {"id": "tailnet", "title": "Tailscale", "kind": "toggle", "state": "ready", "module": {"on": True},
         "login": {"id": "l2", "state": "open_url", "url": "https://login.example.com/a/upgrade"}},
    ],
    "more": {"connectors": [], "customAvailable": True, "custom": [
        {"id": "c1", "name": "Plain", "url": "https://mcp.example.org/k3y", "host": "mcp.example.org", "state": "ready", "tools": 3},
        {"id": "c2", "name": "No host", "url": "https://tools.example.net/sse", "state": "ready", "tools": 1},
        {"id": "c3", "name": "Blank host", "url": "https://spaces.example.com/x", "host": "   ", "state": "ready", "tools": 2},
    ]},
}
state = {"issued": TOKEN, "lastAuth": None, "down": False}


class H(BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def send(self, code, body):
        b = json.dumps(body).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(b)))
        self.end_headers()
        self.wfile.write(b)

    def route(self, method):
        path = self.path.split("?")[0]
        n = int(self.headers.get("Content-Length") or 0)
        if n:
            self.rfile.read(n)
        if path == "/__test/state":
            return self.send(200, state)
        if path in ("/__test/down", "/__test/up"):
            state["down"] = path.endswith("down")
            return self.send(200, state)
        if state["down"]:
            return self.send(503, {"error": "away"})
        state["lastAuth"] = self.headers.get("Authorization")
        if path == "/api/v1/auth/login" and method == "POST":
            return self.send(200, {"token": TOKEN, "owner": {"name": "Upgrade Tester"}, "bot": {"name": "Суслик"}})
        if path == "/api/v1/chats":
            return self.send(200, {"chats": []})
        if path == "/api/v1/connect":
            return self.send(200, CONNECT)
        return self.send(404, {"error": "not here"})

    def do_GET(self):
        self.route("GET")

    def do_POST(self):
        self.route("POST")


if __name__ == "__main__":
    ThreadingHTTPServer(("127.0.0.1", int(sys.argv[1])), H).serve_forever()
