import Foundation

// feature: setup.local_mac
/// What the end-to-end check (SuslikCheck --local-setup) prints about the VM before it removes it: the containers, the
/// logs of the Suslik gateway, OpenClaw and Graphiti, the setup journal and OpenClaw's config with its secrets masked.
/// Everything goes through [redact] first, so no secret value and nothing shaped like an API key reaches the log.
public enum SetupDiagnostics {
  /// Runs as root in the VM (LocalVM.root). Every command is bounded, so a stuck docker cannot hold the run.
  public static func script(lines: Int = 300) -> String {
    #"""
    set +e
    n=\#(max(1, lines))
    echo "== docker ps -a"
    timeout 60 docker ps -a --format '{{.Names}}\t{{.Status}}\t{{.Image}}' 2>&1
    echo "== restarts and OOM kills"
    for c in $(timeout 30 docker ps -aq 2>/dev/null); do
      timeout 10 docker inspect -f '{{.Name}} restarts={{.RestartCount}} oomkilled={{.State.OOMKilled}} exit={{.State.ExitCode}} started={{.State.StartedAt}}' "$c" 2>&1
    done
    timeout 10 free -m 2>&1
    timeout 10 dmesg 2>/dev/null | grep -iE "out of memory|oom-kill|killed process" | tail -20
    for pat in suslik-gateway openclaw-gateway graphiti-mcp; do
      for c in $(timeout 30 docker ps -a --format '{{.Names}}' 2>/dev/null | grep -- "$pat"); do
        echo "== docker logs --tail $n $c"
        timeout 60 docker logs --timestamps --tail "$n" "$c" 2>&1
      done
    done
    echo "== journalctl -u suslik-setup (last $n)"
    timeout 60 journalctl -u suslik-setup -n "$n" --no-pager -o short-iso 2>&1
    echo "== openclaw.json (secrets masked)"
    f=$(ls /opt/suslik/openclaw/openclaw.json 2>/dev/null || find /opt/suslik /srv /var/lib -maxdepth 5 -name openclaw.json 2>/dev/null | head -1)
    if [ -n "$f" ]; then
      echo "($f)"
      timeout 30 python3 - "$f" <<'PY' 2>&1
    import json, re, sys
    SECRET = re.compile(r"key|token|secret|password|passwd|credential|auth|cookie|bearer", re.I)
    def mask(v, k=""):
        if isinstance(v, dict):
            return {kk: mask(vv, kk) for kk, vv in v.items()}
        if isinstance(v, list):
            return [mask(x, k) for x in v]
        if isinstance(v, str) and SECRET.search(k) and v and not v.startswith("${"):
            return "***(%d chars)" % len(v)
        return v
    try:
        print(json.dumps(mask(json.load(open(sys.argv[1]))), indent=1, ensure_ascii=False))
    except Exception as e:
        print("could not read it as JSON: %s" % type(e).__name__)
    PY
    else
      echo "no openclaw.json found"
    fi
    """#
  }

  /// The error text when a bot message is the gateway's error bubble (bridge.js: `⚠️ <why>`), nil for a real reply.
  public static func botError(_ text: String) -> String? {
    let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard t.hasPrefix("⚠️") || t.hasPrefix("⚠") else { return nil }
    let rest = t.unicodeScalars.drop(while: { $0 == "\u{26A0}" || $0 == "\u{FE0F}" || $0 == " " })
    return String(String(String.UnicodeScalarView(rest)).prefix(300))
  }

  /// [text] with every one of [secrets] (and the parts of a TOTP URI) replaced by `***`, and anything shaped like a
  /// key masked: `sk-…`, `tskey-…`, `Bearer …`, `NAME_KEY=…`-style assignments and JSON fields named like secrets.
  public static func redact(_ text: String, secrets: [String]) -> String {
    var out = text
    var values: [String] = []
    for s in secrets {
      let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
      guard t.count >= 4 else { continue }
      values.append(t)
      // otpauth://totp/...?secret=BASE32&...: the secret on its own may appear too.
      if let c = URLComponents(string: t), let sec = c.queryItems?.first(where: { $0.name.lowercased() == "secret" })?.value, sec.count >= 4 {
        values.append(sec)
      }
    }
    for v in values.sorted(by: { $0.count > $1.count }) { out = out.replacingOccurrences(of: v, with: "***") }
    let patterns: [(String, String)] = [
      (#"sk-[A-Za-z0-9_\-]{6,}"#, "sk-***"),
      (#"tskey-[A-Za-z0-9_\-]+"#, "tskey-***"),
      (#"(?i)(bearer\s+)[A-Za-z0-9._~+/=\-]{6,}"#, "$1***"),
      (#"\b([A-Z0-9_]*(?:KEY|TOKEN|SECRET|PASSWORD|PASSWD)[A-Z0-9_]*)=([^\s"']+)"#, "$1=***"),
      (#"(?i)("[^"]*(?:key|token|secret|password|passwd)[^"]*"\s*:\s*)"[^"*][^"]*""#, "$1\"***\""),
    ]
    for (p, r) in patterns {
      out = out.replacingOccurrences(of: p, with: r, options: .regularExpression)
    }
    return out
  }
}
