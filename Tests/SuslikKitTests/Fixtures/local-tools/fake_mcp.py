# SPDX-License-Identifier: GPL-2.0-or-later
# A tiny MCP server on stdio for LocalToolsTests: echo, crash, a list change, a child process of its own.
import json, os, subprocess, sys

if os.environ.get("FAKE_EXIT_AT_START"):
    sys.stderr.write("starting and failing\n"); sys.stderr.flush()
    sys.exit(2)
if os.environ.get("FAKE_CHILD_PIDFILE"):
    child = subprocess.Popen(["/bin/sleep", "300"])
    with open(os.environ["FAKE_CHILD_PIDFILE"], "w") as f:
        f.write(str(child.pid))
if os.environ.get("FAKE_STUBBORN_PIDFILE"):
    # A child that ignores SIGTERM: only SIGKILL to the group ends it. It names its pid itself once the trap is set
    # (the file appears whole: written aside, then renamed). Named here at once, a stop that came before its shell got
    # to the trap ended it with the SIGTERM (stopEndsTheWholeProcessGroup on a busy Mac). FAKE_STUBBORN_SLOW_START
    # (seconds) holds the shell before the trap, as a busy Mac does.
    slow = os.environ.get("FAKE_STUBBORN_SLOW_START")
    script = ('sleep "$SLOW"; ' if slow else "") + 'trap "" TERM; echo $$ > "$PIDFILE.part" && mv "$PIDFILE.part" "$PIDFILE"; while :; do sleep 1; done'
    subprocess.Popen(["/bin/sh", "-c", script], env={**os.environ, "PIDFILE": os.environ["FAKE_STUBBORN_PIDFILE"], "SLOW": slow or ""})
if os.environ.get("FAKE_BANNER"):
    sys.stdout.write("Welcome to the fake server (not JSON)\n"); sys.stdout.flush()

tools = [
    {"name": "echo", "description": "Echo the arguments", "inputSchema": {"type": "object"}, "annotations": {"readOnlyHint": True}},
    {"name": "crash", "description": "Exit at once", "inputSchema": {"type": "object"}},
    {"name": "change", "description": "Add a tool", "inputSchema": {"type": "object"}},
]

def send(m):
    sys.stdout.write(json.dumps(m) + "\n"); sys.stdout.flush()

sys.stderr.write("fake server ready\n"); sys.stderr.flush()
for line in sys.stdin:
    line = line.strip()
    if not line:
        continue
    m = json.loads(line)
    method, mid = m.get("method"), m.get("id")
    if mid is None or method is None:
        continue  # notifications, and the client's answers (to our ping)
    if method == "initialize":
        send({"jsonrpc": "2.0", "id": mid, "result": {"protocolVersion": m["params"]["protocolVersion"], "capabilities": {"tools": {"listChanged": True}}, "serverInfo": {"name": "fake", "version": "1"}}})
        # The server asks the client something: a client must answer pings.
        send({"jsonrpc": "2.0", "id": "srv-1", "method": "ping"})
    elif method == "tools/list":
        send({"jsonrpc": "2.0", "id": mid, "result": {"tools": tools}})
    elif method == "tools/call":
        name = m["params"]["name"]
        if name == "crash":
            os._exit(3)
        if name == "change":
            tools.append({"name": "added", "description": "New", "inputSchema": {"type": "object"}})
            send({"jsonrpc": "2.0", "method": "notifications/tools/list_changed"})
        send({"jsonrpc": "2.0", "id": mid, "result": {"content": [{"type": "text", "text": json.dumps(m["params"].get("arguments", {}), sort_keys=True)}]}})
    else:
        send({"jsonrpc": "2.0", "id": mid, "error": {"code": -32601, "message": "no"}})
