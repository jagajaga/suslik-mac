import CoreGraphics
import CryptoKit
import Foundation
import ImageIO

// feature: secrets.keys
/// The demo's Settings ▸ Secrets: the gateway's `/api/v1/secrets` routes in memory, checking changes the way the
/// gateway does (a real P-256 signature over the payload, this device, 5 minutes, one nonce, a set-up key) so that
/// `--demo` and the tests meet the same refusals as the live server. Values are never kept: a set key keeps its last 4.
/// The demo's stand-in for this Mac's Secure Enclave key: a software key, one for the app's run, that signs without a
/// prompt (the demo's history import sets the WhatsApp key with it).
public final class DemoSigner: SecretsSigner, @unchecked Sendable {
  public static let shared = DemoSigner()
  private let key = P256.Signing.PrivateKey()
  public init() {}
  public func publicKey() async -> String? { SecretsOps.spki(x963: key.publicKey.x963Representation)?.base64EncodedString() }
  public func ensureKey() async throws -> String { await publicKey() ?? "" }
  public func sign(_ payload: String, reason: String) async throws -> String? {
    try key.signature(for: Data(payload.utf8)).derRepresentation.base64EncodedString()
  }
  public func forget() async {}
}

public struct DemoSecrets: @unchecked Sendable {
  public static let code = "123456"
  public static let deviceId: Int64 = 31

  struct Key { var key: String, label = "", description: String, required = false, set = false, last4: String? = nil, kind = "secret", restarts = true
               var hint = "", pattern = "", changedAt: TimeInterval? = nil, changedBy: String? = nil }

  var keys: [Key]
  var google: [[String: Any]]
  var slack: [[String: Any]]
  var devices: [[String: Any]] = []
  var deviceKeys: [String: String] = [:]   // key id → SPKI base64
  var apply: [String: Any]?
  var payments: [String: Any]
  var selfadmin: [String: Any]
  var nonces: Set<String> = []
  var changes: [String: [String: Any]] = [:]
  var polls: [String: Int] = [:]
  /// For tests: refuse the next change with this gateway error (status, code, extra).
  public var nextError: (Int, String, [String: Any])?
  /// For tests: how many changes were taken.
  public private(set) var taken = 0
  /// As a server set up from the setup page answers: API keys only (`only: ["keys"]`), payments and requests unpublished.
  /// It runs on a Claude subscription: no key of its own is required, only the keys of the modules switched on
  /// ([moduleKeys], from Settings ▸ Connections' demo).
  var onlyKeys = false
  /// The Google setup's client, once saved (path, type): the connections' setup reads it.
  var googleClient: (path: String, type: String)?
  /// A signed `connector.*` change it took, for the demo's connectors to apply (DemoMore.apply): its id, op and args.
  var connectorChange: (id: String, op: String, args: [String: Any], secret: String?)?
  /// A backup key change just taken, for the demo's backups to apply (DemoBackups.swift): its id, op and the groups typed.
  var keyChange: (id: String, op: String, secret: String?)?
  /// Where backups go, just taken, for the demo's backups to check (DemoBackups.swift): its id, args and secret key.
  var destinationChange: (id: String, args: [String: Any], secret: String)?
  var moduleKeys: Set<String> = []

  init(now: TimeInterval = Date().timeIntervalSince1970) {
    let day = 86_400.0
    keys = [
      // An Anthropic-key server: its own key is the one required (the full demo); nothing else is until a module is on.
      Key(key: "ANTHROPIC_API_KEY", description: "The assistant's model (Claude). Get one at console.anthropic.com → API Keys.", required: true, set: true, last4: "x9Qa",
          changedAt: now - 12 * day, changedBy: "web:alex"),
      Key(key: "TELEGRAM_BOT_TOKEN", description: "The Telegram bot you write to, from @BotFather (/newbot).", set: true, last4: "Hk2w"),
      Key(key: "OPENAI_API_KEY", description: "Speech to text and image understanding.", set: true, last4: "7fQe",
          changedAt: now - 3 * 3600, changedBy: "app:Pixel 9 Pro"),
      Key(key: "ELEVENLABS_API_KEY", description: "Voice-note transcription and read aloud.", set: true, last4: "b81c"),
      Key(key: "DEEPSEEK_API_KEY", description: "The cheap model for background summaries.", set: false),
      Key(key: "TG_API_ID", description: "MODULE telegram — your own Telegram application, for the backup (my.telegram.org → API development tools).", set: false),
      Key(key: "WHATSAPP_DECRYPTION_KEY", description: "MODULE whatsapp — the 64-character key that unlocks your WhatsApp end-to-end encrypted backup (WhatsApp ▸ Settings ▸ Chats ▸ Chat backup ▸ End-to-end encrypted backup ▸ “Use 64-digit encryption key instead”).",
          set: false, hint: ConnectFormat.whatsAppKeyHint, pattern: ConnectFormat.whatsAppKeyPattern),
      // feature: connect.whatsapp
      // Each further WhatsApp phone's own backup key (DemoConnections' phones), by its number's last four digits.
      Key(key: "WHATSAPP_DECRYPTION_KEY_447700900456", label: "WhatsApp backup key (+0456)",
          description: "MODULE whatsapp — the 64-character key that unlocks the backup of your WhatsApp number ending in 0456.", set: true, last4: "3307",
          hint: ConnectFormat.whatsAppKeyHint, pattern: ConnectFormat.whatsAppKeyPattern),
      Key(key: "WHATSAPP_DECRYPTION_KEY_447700900789", label: "WhatsApp backup key (+0789)",
          description: "MODULE whatsapp — the 64-character key that unlocks the backup of your WhatsApp number ending in 0789.", set: false,
          hint: ConnectFormat.whatsAppKeyHint, pattern: ConnectFormat.whatsAppKeyPattern),
      Key(key: "TEST_DUMMY_KEY", label: "Test key", description: "A throwaway key for trying changes: saving it restarts nothing.", set: false, restarts: false),
      Key(key: "GOOGLE_OAUTH_CLIENT_ID", description: "GOOGLE OAUTH — the OAuth client of your Google Cloud project.", set: true, last4: ".com",
          hint: "the OAuth client's Client ID: ends with .apps.googleusercontent.com", pattern: "^.+\\.apps\\.googleusercontent\\.com$"),
      Key(key: "GOOGLE_OAUTH_CLIENT_SECRET", description: "", set: true, last4: "Qz0P", hint: "the OAuth client's Client secret (not the Client ID, not an access or refresh token)"),
      Key(key: "GOOGLE_REFRESH_TOKEN_PERSONAL", description: "Auto-managed OAuth refresh token.", set: true, last4: "Tg9w", kind: "google_token"),
      Key(key: "GOOGLE_REFRESH_TOKEN_WORK", description: "Auto-managed OAuth refresh token.", set: false, kind: "google_token"),
      Key(key: "SLACK_USER_TOKEN_ACME", description: "Slack «acme»: the User OAuth Token (xoxp-…).", set: true, last4: "e41d", kind: "slack_user_token", restarts: false,
          hint: "the User OAuth Token: starts with xoxp- (Slack app → OAuth & Permissions, after Install to Workspace)", pattern: "^xoxp-[A-Za-z0-9-]{20,250}$"),
      Key(key: "SLACK_CLIENT_ID_ACME", description: "Slack «acme», only for the sign-in alternative.", set: false, kind: "slack_client_id", restarts: false,
          hint: "the Slack app's Client ID, like 1234567890.1234567890 (Basic Information)", pattern: "^\\d+\\.\\d+$"),
      Key(key: "SLACK_CLIENT_SECRET_ACME", description: "Slack «acme», only for the sign-in alternative.", set: false, kind: "slack_client_secret", restarts: false,
          hint: "the Slack app's Client Secret: 32 characters 0-9 a-f", pattern: "^[0-9a-f]{32}$"),
    ]
    // The keys the catalogue's services need, not set: a server lists every key its extensions name, so the
    // services' "Set the …" buttons open a key the demo has (the iPhone's key page, the Mac's Secrets).
    for e in Extensions.bundled?.extensions ?? [] {
      for n in e.needs where !keys.contains(where: { $0.key == n.key }) {
        keys.append(Key(key: n.key, label: n.label, description: "Used by \(e.title).", restarts: false))
      }
    }
    google = [
      ["label": "personal", "email": "alex@example.com", "linked": true, "linkedAt": now - 40 * day, "tokenKey": "GOOGLE_REFRESH_TOKEN_PERSONAL",
       "reloginUrl": "https://suslik.example.com/secrets/?oauth=start&label=personal"],
      ["label": "work", "email": "alex@acme.example", "linked": false, "linkedAt": now - 9 * day, "tokenKey": "GOOGLE_REFRESH_TOKEN_WORK",
       "reloginUrl": "https://suslik.example.com/secrets/?oauth=start&label=work"],
    ]
    slack = [
      ["label": "acme", "linked": true, "team": "Acme", "user": "alex", "linkedAt": now - 2 * day, "scopes": 31, "canWrite": true,
       "lastResult": ["ok": true, "message": "linked: Acme / alex, 31 scopes, write yes", "at": now - 2 * day], "connectUrl": NSNull()],
      ["label": "family", "linked": false, "team": "", "user": "", "linkedAt": NSNull(), "scopes": 0, "canWrite": false,
       "lastResult": ["ok": false, "message": "this is an app-level token (xapp-…): not needed here and can be revoked; a User OAuth Token starts with xoxp- (Slack app → OAuth & Permissions)", "at": now - 3600],
       "connectUrl": NSNull()],
    ]
    apply = ["state": "applied", "at": now - 3 * 3600, "keys": ["OPENAI_API_KEY"], "message": "applied (the assistant restarted)", "source": "app"]
    payments = [
      "published": true, "enabled": true,
      "card": ["brand": "Visa", "last4": "4242", "exp": "12/30", "hasName": true, "hasAddress": true, "updatedAt": now - 30 * day],
      "limits": ["perPayment": "200.00", "monthly": "400.00", "currency": "EUR"], "spent": "60.00", "lastChange": NSNull(),
      "attempts": [
        ["at": now - 3600, "ref": "PAY-7Q2M", "site": "www.acme.example", "amount": "25.00", "currency": "EUR", "result": "paid", "why": "", "whyText": ""],
        ["at": now - 4 * day, "ref": "PAY-K3D9", "site": "shop.example.com", "amount": "420.00", "currency": "EUR", "result": "refused", "why": "total_over",
         "whyText": "the total was higher than approved"],
      ],
    ]
    selfadmin = [
      "published": true, "enabled": true, "locked": false, "mode": "totp", "enrolled": true,
      "pending": [
        ["id": "5e7f0000000000000a01", "sentence": "change its own code: retry Slack searches after a rate limit", "verb": "code.apply",
         "args": ["branch": "fix/slack-retry", "commit": "a1b2c3d"], "reason": "Two searches failed this morning with 429 and I gave up instead of waiting.",
         "tier": "high", "risk": "HIGH risk: read it twice", "expires": now + 47 * 60, "digest": "d1", "canAlways": false, "error": NSNull(),
         "summary": ["title": "Retry Slack searches after a rate limit", "diffstat": "2 files changed, 41 insertions(+), 6 deletions(-)", "tests": "12 passed",
                     "commit": "a1b2c3d", "files": ["slack/search.py": "waits Retry-After, at most 3 times", "tests/test_search.py": "two new tests"],
                     "risk": ["Changes how every Slack search behaves."]],
         "hasDiff": true, "purchase": NSNull()],
        ["id": "5e7f0000000000000a02", "sentence": "pay 25.00 EUR on www.acme.example", "verb": "pay.confirm", "args": ["ref": "PAY-8RT2", "amount": "25.00"],
         "reason": "You asked me to order the desk lamp bulb.", "tier": "high", "risk": "HIGH risk: read it twice", "expires": now + 12 * 60, "digest": "d2",
         "canAlways": false, "error": NSNull(), "summary": NSNull(), "hasDiff": false,
         "purchase": ["site": "www.acme.example", "url": "https://www.acme.example/checkout", "button": "Pay now", "amountSeen": true,
                      "amounts": ["25.00 EUR"], "hasShot": true]],
        ["id": "5e7f0000000000000a03", "sentence": "restart the service graph-tools", "verb": "service.restart", "args": ["service": "graph-tools"],
         "reason": "The knowledge graph stopped answering 10 minutes ago.", "tier": "low", "risk": "low risk", "expires": now + 18 * 60, "digest": "d3",
         "canAlways": true, "error": NSNull(), "summary": NSNull(), "hasDiff": false, "purchase": NSNull()],
      ],
      "grants": [["id": "a1b2c3d4", "kind": "service.restart:graph-tools", "uses": 9, "created": now - 12 * day]],
      "history": ["2026-01-01 10:00 approved service.restart graph-tools (always)", "2026-01-01 09:00 denied code.apply fix/notes-sync"],
    ]
  }

  static let diff = """
  diff --git a/slack/search.py b/slack/search.py
  --- a/slack/search.py
  +++ b/slack/search.py
  @@ -40,7 +40,14 @@ def search(query, limit=20):
  -    r = client.search_messages(query=query, count=limit)
  -    return r["messages"]["matches"]
  +    for attempt in range(3):
  +        try:
  +            r = client.search_messages(query=query, count=limit)
  +            return r["messages"]["matches"]
  +        except SlackApiError as e:
  +            if e.response.status_code != 429:
  +                raise
  +            time.sleep(int(e.response.headers.get("Retry-After", "5")))
  +    raise RateLimited(query)
  """

  // MARK: The routes

  mutating func handle(_ method: String, _ path: String, body: Data?, device: Int64, deviceName: String, now: Date) throws -> Data {
    let parts = path.split(separator: "/").map(String.init)   // api v1 secrets …
    let rest = Array(parts.dropFirst(3))
    switch (method, rest.count, rest.first) {
    case ("GET", 0, _):
      var o = overview(device: device, deviceName: deviceName, now: now)
      if onlyKeys { o["only"] = ["keys"] }
      return json(o)
    case ("GET", 1, "payments"): return json(onlyKeys ? ["published": false] : payments)
    case ("GET", 1, "selfadmin"): return json(onlyKeys ? ["published": false] : selfadmin)
    case ("GET", 3, "selfadmin"):
      let id = rest[1]
      guard let p = (selfadmin["pending"] as? [[String: Any]])?.first(where: { $0["id"] as? String == id }) else { throw err(404, "not_found", "No such request") }
      if rest[2] == "diff", p["hasDiff"] as? Bool == true { return Data(Self.diff.utf8) }
      if rest[2] == "shot", (p["purchase"] as? [String: Any])?["hasShot"] as? Bool == true { return Self.shot() }
      throw err(404, "not_found", "No such request")
    case ("POST", 1, "changes"): return json(try change(body, device: device, now: now))
    case ("GET", 2, "changes"):
      guard var c = changes[rest[1]] else { throw err(404, "not_found", "No such change") }
      polls[rest[1], default: 0] += 1
      if var a = c["apply"] as? [String: Any], let s = a["state"] as? String, s != "applied" && s != "failed" {
        a["state"] = s == "staged" ? "applying" : "applied"
        a["message"] = a["state"] as? String == "applied" ? "applied (nothing restarted)" : "applying"
        c["apply"] = a
        changes[rest[1]] = c
        if a["state"] as? String == "applied" { apply = a.merging(["source": "app"]) { $1 } }
      }
      return json(c)
    default: throw err(404, "not_found", "Not found")
    }
  }

  func overview(device: Int64, deviceName: String, now: Date) -> [String: Any] {
    [
      "generated": now.timeIntervalSince1970, "panelUrl": "https://suslik.example.com/secrets/",
      "thisDevice": ["id": device, "name": deviceName],
      "secrets": keys.map { k -> [String: Any] in
        ["key": k.key, "label": k.label.isEmpty ? KeyNames.catalog[k.key] ?? "" : k.label, "description": k.description,
         "required": onlyKeys ? moduleKeys.contains(k.key) : k.required, "set": k.set, "last4": k.last4 as Any? ?? NSNull(), "kind": k.kind,
         "restartsAssistant": k.restarts, "format": ["hint": k.hint, "pattern": k.pattern],
         "changed": k.changedAt.map { ["at": $0, "by": k.changedBy ?? "host"] as [String: Any] } as Any? ?? NSNull()]
      },
      "google": [
        "configured": true, "scopes": ["calendar", "gmail", "tasks", "contacts", "docs", "drive.file"],
        "connectUrl": "https://suslik.example.com/secrets/?oauth=start&label={label}", "labelPattern": SecretsLabel.pattern,
        "labelHint": "a short nickname: lowercase letters, digits and _, up to 16 (not your email)", "needs": [] as [String],
        "lastResult": ["ok": true, "message": "Google account «personal» linked (alex@example.com)", "at": now.timeIntervalSince1970 - 40 * 86_400],
        "accounts": google.map { g in g.merging(["linked": keys.first { $0.key == g["tokenKey"] as? String }?.set ?? false]) { $1 } },
      ],
      "slack": [
        "createAppUrl": "https://api.slack.com/apps?new_app=1",
        "steps": ["Create the Slack app (pick the workspace, then Create).", "In the app: OAuth & Permissions → Install to Workspace, then Allow.",
                  "Copy the User OAuth Token (starts with xoxp-) from the same page.", "Paste it as this workspace's User OAuth Token and save."],
        "notNeeded": "Not needed: the app-level token (xapp-…, Basic Information → App-Level Tokens): revoke it if you made one. Client ID / Client Secret are only for the Connect alternative.",
        "labelPattern": SecretsLabel.pattern, "labelHint": "a short nickname: lowercase letters, digits and _, up to 16 (not your email)",
        "workspaces": slack.map { w -> [String: Any] in
          let l = (w["label"] as? String ?? "").uppercased()
          var out = w
          out["keys"] = ["userToken": "SLACK_USER_TOKEN_\(l)", "clientId": "SLACK_CLIENT_ID_\(l)", "clientSecret": "SLACK_CLIENT_SECRET_\(l)"]
          return out
        },
      ],
      "apply": apply ?? NSNull(), "devices": devices,
      "stepUp": ["windowSec": 300, "unsigned": Array(SecretsOps.unsigned).sorted(), "enroll": "totp"],
    ]
  }

  // MARK: Changes, checked as the gateway checks them

  mutating func change(_ body: Data?, device: Int64, now: Date) throws -> [String: Any] {
    if let (s, c, extra) = nextError {
      nextError = nil
      throw err(s, c, "refused by the test (\(c))", extra)
    }
    guard let body, let b = try? JSONSerialization.jsonObject(with: body) as? [String: Any], let payload = b["payload"] as? String,
          let key = b["key"] as? String, let p = try? JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any],
          let id = p["id"] as? String, id.range(of: "^[a-f0-9]{16,32}$", options: .regularExpression) != nil,
          let op = p["op"] as? String, let args = p["args"] as? [String: Any] else { throw err(400, "bad_request", "bad request") }
    guard SecretsOps.all.contains(op) else { throw err(400, "unknown_op", "Unknown change '\(op)'", ["ops": SecretsOps.all]) }
    guard (p["device"] as? NSNumber)?.int64Value == device else { throw err(403, "wrong_device", "This change was signed for another signed-in device") }
    guard let ts = (p["ts"] as? NSNumber)?.int64Value, abs(Double(ts) / 1000 - now.timeIntervalSince1970) <= 300 else {
      throw err(400, "step_up_expired", "This confirmation is too old; confirm again")
    }
    guard let nonce = p["nonce"] as? String, nonce.range(of: "^[A-Za-z0-9_-]{16,64}$", options: .regularExpression) != nil else { throw err(400, "bad_request", "bad request") }
    let sig = b["sig"] as? String
    let keyId = SecretsOps.keyId(keyB64: key) ?? ""
    if op == "device.enroll" {
      guard (args["code"] as? String)?.range(of: "^[0-9]{6}$", options: .regularExpression) != nil else {
        throw err(400, "bad_request", "Setting a device up needs the 6-digit code of your authenticator")
      }
      guard let sig, Self.verify(payload, key: key, sig: sig) else { throw err(401, "step_up_invalid", "The request is not signed by the key it brings") }
    } else if SecretsOps.unsigned.contains(op) && sig == nil {
    } else {
      guard let sig else { throw err(401, "step_up_required", "Confirm on this device first (fingerprint, face or passcode)") }
      guard deviceKeys[keyId] == key else { throw err(401, "device_not_enrolled", "This device is not set up for changes; set it up with your authenticator code first") }
      guard Self.verify(payload, key: key, sig: sig) else { throw err(401, "step_up_invalid", "The confirmation does not match this change; confirm again") }
    }
    // A token travels beside the signed payload and is named inside it only by its SHA-256 (docs/API.md "Changing").
    let secret = b["secret"] as? String
    if op == "connector.approve" || op == "backup.destination" {
      // Where backups go always brings its secret key; a connector only when it needs a token.
      let hash = args["secretHash"] as? String
      let bad = args["secret"] != nil || (secret == nil) != (hash == nil) || (op == "backup.destination" && secret == nil)
        || secret.map { s in SHA256.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined() != hash } == true
      if bad { throw err(400, "bad_secret", "The secret does not match the hash that was signed") }
    } else if op == "backup.key.export" || op == "backup.key.confirm" {
      // No arguments; the groups typed back come beside the payload (confirm only).
      guard args.isEmpty, (op == "backup.key.confirm") == (secret != nil) else { throw err(400, "bad_request", "The backup key's changes have no arguments") }
    } else if secret != nil {
      throw err(400, "bad_secret", "Only a connector's approval and where backups go carry a secret")
    }
    guard !nonces.contains(nonce), changes[id] == nil else { throw err(409, "replayed", "This confirmation was used already") }
    nonces.insert(nonce)
    taken += 1
    let at = now.timeIntervalSince1970
    func done(_ ok: Bool, _ m: String, apply keys: [String]? = nil) -> [String: Any] {
      var out: [String: Any] = ["id": id, "state": "done", "ok": ok, "message": m, "at": at]
      if ok, let keys { out["apply"] = ["state": "staged", "keys": keys, "at": at, "message": "waiting for the host to apply it"] }
      changes[id] = out
      return out
    }
    switch op {
    case "device.enroll":
      guard args["code"] as? String == Self.code else { return done(false, "not set up: the code is wrong") }
      deviceKeys[keyId] = key
      devices.append(["id": keyId, "name": args["name"] as? String ?? "Mac", "enrolled": at])
      return done(true, (args["name"] as? String ?? "").hasPrefix("iPhone") ? "This iPhone is set up." : "This Mac is set up.")
    case "device.forget":
      let d = args["device"] as? String ?? ""
      guard deviceKeys.removeValue(forKey: d) != nil else { return done(false, "no such device key") }
      devices.removeAll { $0["id"] as? String == d }
      return done(true, "The device key was removed.")
    case "secret.set", "secret.clear":
      let k = args["key"] as? String ?? ""
      if op == "secret.set" {
        let v = args["value"] as? String ?? ""
        guard SecretFormat.check(v, pattern: "") == .ok else { return done(false, "that value cannot be saved (empty, too long or with control characters)") }
        if let i = keys.firstIndex(where: { $0.key == k }), SecretFormat.check(v, pattern: keys[i].pattern) == .mismatch {
          return done(false, keys[i].hint.isEmpty ? "that value does not fit this key" : keys[i].hint)
        }
        if k.hasPrefix("GOOGLE_REFRESH_TOKEN_") { return done(false, "a Google token is set by signing in, not by pasting it") }
        if let i = keys.firstIndex(where: { $0.key == k }) {
          keys[i].set = true; keys[i].last4 = v.count > 4 ? String(v.suffix(4)) : nil; keys[i].changedAt = at; keys[i].changedBy = "app:Mac"
        } else if k.range(of: "^SLACK_(USER_TOKEN|CLIENT_ID|CLIENT_SECRET)_[A-Z][A-Z0-9_]{0,15}$", options: .regularExpression) != nil {
          let label = String(k.split(separator: "_").dropFirst(3).joined(separator: "_")).lowercased()
          if !slack.contains(where: { $0["label"] as? String == label }) {
            slack.append(["label": label, "linked": false, "team": "", "user": "", "linkedAt": NSNull(), "scopes": 0, "canWrite": false, "lastResult": NSNull(), "connectUrl": NSNull()])
          }
          keys.append(Key(key: k, description: "Slack «\(label)»", set: true, last4: v.count > 4 ? String(v.suffix(4)) : nil, kind: "slack_user_token", restarts: false, changedAt: at, changedBy: "app:Mac"))
        } else { return done(false, "no such key") }
        let restarts = keys.first { $0.key == k }?.restarts ?? false
        return done(true, restarts ? "Saved. The bot is reloading with the new values." : "Saved (the assistant is not restarted).", apply: [k])
      }
      guard let i = keys.firstIndex(where: { $0.key == k }) else { return done(false, "no such key") }
      keys[i].set = false; keys[i].last4 = nil; keys[i].changedAt = at; keys[i].changedBy = "app:Mac"
      return done(true, "Cleared.", apply: [k])
    case "backup.key.export", "backup.key.confirm":
      // Applied by the demo's backups (DemoBackups.swift), which answer with the key or the refusal.
      keyChange = (id, op, secret)
      return done(true, "Done.")
    case "backup.destination":
      // Checked by the demo's backups (DemoBackups.swift): a test file written, read and deleted, then the answer.
      destinationChange = (id, args, secret ?? "")
      changes[id] = ["id": id, "state": "waiting"]
      return ["id": id, "state": "waiting"]
    case "connector.approve", "connector.on", "connector.delete", "addon.rollback", "backup.copy.on", "backup.copy.pause":
      // Applied by the demo's connectors (DemoMore.apply), which may still refuse it (an old digest).
      connectorChange = (id, op, args, b["secret"] as? String)
      return done(true, "Done.")
    case "google.client":
      // As the connector: Google is asked whether the ID and the secret belong together ("GOCSPX-wrong…" is the
      // demo's secret that does not), then both are saved at once.
      let cid = args["clientId"] as? String ?? "", secret = args["clientSecret"] as? String ?? ""
      guard GoogleClientFile.validId(cid) else { return done(false, "Not saved: the Google OAuth client ID ends with .apps.googleusercontent.com.") }
      guard GoogleClientFile.validSecret(secret) else { return done(false, "Not saved: that is not a client secret.") }
      if secret.hasPrefix("GOCSPX-wrong") { return done(false, "Not saved: this secret is not the client's secret. Copy it again, or add a new secret to the client and use that") }
      for (k, v) in [("GOOGLE_OAUTH_CLIENT_ID", cid), ("GOOGLE_OAUTH_CLIENT_SECRET", secret)] {
        if let i = keys.firstIndex(where: { $0.key == k }) { keys[i].set = true; keys[i].last4 = String(v.suffix(4)); keys[i].changedAt = at; keys[i].changedBy = "app:Mac" }
      }
      googleClient = (args["path"] as? String ?? "", args["type"] as? String ?? "")
      return done(true, "Google knows this client; saved.", apply: ["GOOGLE_OAUTH_CLIENT_ID", "GOOGLE_OAUTH_CLIENT_SECRET"])
    case "google.unlink":
      let l = args["label"] as? String ?? ""
      guard let g = google.firstIndex(where: { $0["label"] as? String == l }) else { return done(false, "no such account") }
      let tk = google[g]["tokenKey"] as? String
      google.remove(at: g)
      keys.removeAll { $0.key == tk }
      return done(true, "Unlinked «\(l)»; the token was revoked at Google.", apply: tk.map { [$0] } ?? [])
    case "slack.unlink":
      let l = args["label"] as? String ?? ""
      guard let w = slack.firstIndex(where: { $0["label"] as? String == l }) else { return done(false, "no such workspace") }
      slack[w]["linked"] = false; slack[w]["team"] = ""; slack[w]["user"] = ""
      if let i = keys.firstIndex(where: { $0.key == "SLACK_USER_TOKEN_\(l.uppercased())" }) { keys[i].set = false; keys[i].last4 = nil }
      return done(true, "Unlinked «\(l)».", apply: ["SLACK_USER_TOKEN_\(l.uppercased())"])
    case "grant.revoke":
      var g = selfadmin["grants"] as? [[String: Any]] ?? []
      g.removeAll { $0["id"] as? String == args["grant"] as? String }
      selfadmin["grants"] = g
      return done(true, "Permission removed.")
    case "approval.approve", "approval.always", "approval.deny":
      if selfadmin["locked"] as? Bool == true && op != "approval.deny" { return done(false, "Self-administration is locked: unlock it first.") }
      var pending = selfadmin["pending"] as? [[String: Any]] ?? []
      guard let i = pending.firstIndex(where: { $0["id"] as? String == args["id"] as? String && $0["digest"] as? String == args["digest"] as? String }) else {
        return done(false, "This request is no longer waiting: it was decided, cancelled or it expired.")
      }
      if op == "approval.always" && pending[i]["canAlways"] as? Bool != true { return done(false, "This kind cannot be always allowed.") }
      pending.remove(at: i)
      selfadmin["pending"] = pending
      return done(true, op == "approval.deny" ? "Denied." : op == "approval.always" ? "Approved; this kind is now always allowed." : "Approved and done.")
    case "selfadmin.lock", "selfadmin.unlock":
      selfadmin["locked"] = op == "selfadmin.lock"
      return done(true, op == "selfadmin.lock" ? "Locked: every request is refused until you unlock." : "Unlocked.")
    case "pay.on", "pay.off":
      if op == "pay.on" && !(payments["card"] is [String: Any]) { return done(false, "add a card first") }
      payments["enabled"] = op == "pay.on"
      return done(true, op == "pay.on" ? "Payments are ON." : "Payments are OFF.")
    case "card.delete":
      payments["card"] = NSNull(); payments["enabled"] = false
      return done(true, "Card deleted; payments are OFF.")
    case "pay.limits", "pay.save", "card.save":
      var limits = payments["limits"] as? [String: Any] ?? [:]
      for (k, out) in [("per_payment", "perPayment"), ("monthly", "monthly")] {
        guard let v = args[k] as? String else { continue }
        if v.isEmpty { limits[out] = NSNull(); continue }
        guard v.range(of: "^[0-9]{1,6}([.,][0-9]{1,2})?$", options: .regularExpression) != nil, let n = Double(v.replacingOccurrences(of: ",", with: ".")) else {
          return done(false, "limits are amounts like 200 or 49.90")
        }
        limits[out] = String(format: "%.2f", n)
      }
      if let c = args["card"] as? [String: Any] {
        let number = c["number"] as? String ?? ""
        guard Self.luhn(number) else { return done(false, "the card number is not valid (check the digits)") }
        guard (c["cvc"] as? String)?.range(of: "^[0-9]{3,4}$", options: .regularExpression) != nil else { return done(false, "the CVC is 3 or 4 digits") }
        payments["card"] = ["brand": number.hasPrefix("4") ? "Visa" : number.hasPrefix("5") ? "Mastercard" : "Card", "last4": String(number.suffix(4)),
                            "exp": c["exp"] as? String ?? "", "hasName": !(c["name"] as? String ?? "").isEmpty, "hasAddress": true, "updatedAt": at]
      }
      payments["limits"] = limits
      if let e = args["enabled"] as? Bool { payments["enabled"] = e }
      return done(true, "Saved.")
    default:
      return done(false, "unknown change")
    }
  }

  static func verify(_ payload: String, key: String, sig: String) -> Bool {
    guard let k = Data(base64Encoded: key), let s = Data(base64Encoded: sig),
          let pub = try? P256.Signing.PublicKey(derRepresentation: k), let sg = try? P256.Signing.ECDSASignature(derRepresentation: s) else { return false }
    return pub.isValidSignature(sg, for: Data(payload.utf8))
  }

  static func luhn(_ n: String) -> Bool {
    let d = n.compactMap(\.wholeNumberValue)
    guard (12...19).contains(d.count) else { return false }
    let sum = d.reversed().enumerated().reduce(0) { s, e in
      let v = e.offset % 2 == 1 ? e.element * 2 : e.element
      return s + (v > 9 ? v - 9 : v)
    }
    return sum % 10 == 0
  }

  func err(_ status: Int, _ code: String, _ message: String, _ extra: [String: Any] = [:]) -> GatewayError {
    var b: [String: Any] = ["error": message, "code": code]
    b.merge(extra) { $1 }
    return GatewayError(status: status, message: message, body: try? JSONSerialization.data(withJSONObject: b))
  }

  func json(_ o: [String: Any]) -> Data { (try? JSONSerialization.data(withJSONObject: o)) ?? Data("{}".utf8) }

  /// A stand-in for the host's screenshot of a checkout page: a page, its lines, and the button outlined in red.
  static func shot() -> Data {
    let w = 640, h = 400
    guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return Data() }
    ctx.setFillColor(CGColor(red: 0.97, green: 0.97, blue: 0.98, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
    ctx.setFillColor(CGColor(red: 0.12, green: 0.12, blue: 0.14, alpha: 1)); ctx.fill(CGRect(x: 0, y: h - 48, width: w, height: 48))
    ctx.setFillColor(CGColor(red: 0.8, green: 0.8, blue: 0.83, alpha: 1))
    for (i, len) in [420, 300, 360, 250].enumerated() { ctx.fill(CGRect(x: 40, y: h - 100 - i * 34, width: len, height: 14)) }
    ctx.setFillColor(CGColor(red: 0.18, green: 0.45, blue: 0.95, alpha: 1)); ctx.fill(CGRect(x: 40, y: 60, width: 200, height: 44))
    ctx.setStrokeColor(CGColor(red: 0.9, green: 0.1, blue: 0.1, alpha: 1)); ctx.setLineWidth(4); ctx.stroke(CGRect(x: 32, y: 52, width: 216, height: 60))
    guard let img = ctx.makeImage() else { return Data() }
    let out = NSMutableData()
    guard let dest = CGImageDestinationCreateWithData(out, "public.png" as CFString, 1, nil) else { return Data() }
    CGImageDestinationAddImage(dest, img, nil)
    CGImageDestinationFinalize(dest)
    return out as Data
  }
}

extension DemoBackend {
  func secretsData(_ method: String, _ path: String, body: Data?) throws -> Data {
    account.secrets.moduleKeys = account.connect.moduleKeys
    settleBackupDestination(now: Date().timeIntervalSince1970)
    var out = try account.secrets.handle(method, path, body: body, device: DemoSecrets.deviceId, deviceName: "Mac · Alex's MacBook Pro", now: Date())
    if let c = account.secrets.connectorChange {
      account.secrets.connectorChange = nil
      let t = Date().timeIntervalSince1970
      let r: (ok: Bool, message: String, code: String)
      // A copy of the backup's own changes go to its copy; approving or removing a copy's add-on makes or drops its record.
      if c.op.hasPrefix("backup.copy.") {
        r = account.connect.copies.apply(c.op, c.args, now: t)
      } else {
        let made = c.op == "connector.approve" ? account.connect.more.proposals.first { $0.id == c.args["id"] as? String } : nil
        r = account.connect.more.apply(c.op, c.args, secret: c.secret, now: t)
        if r.ok, let p = made, let kind = p.copyKind, let cid = p.connectorId { account.connect.copies.make(cid, kind: kind) }
        if r.ok, c.op == "connector.delete", let id = c.args["id"] as? String { account.connect.copies.remove(id) }
      }
      account.connect.more.sync(account.connect.copies)
      // Within the first seconds a change the connector refuses as changed since he read it is a 409 stale.
      if r.code == "stale" {
        account.secrets.changes[c.id] = nil
        throw GatewayError(status: 409, message: r.message, body: try? JSONSerialization.data(withJSONObject: ["error": r.message, "code": "stale"]))
      }
      if var answer = account.secrets.changes[c.id] {
        answer["ok"] = r.ok
        answer["message"] = r.message
        if !r.code.isEmpty { answer["code"] = r.code }
        account.secrets.changes[c.id] = answer
        out = (try? JSONSerialization.data(withJSONObject: answer)) ?? out
      }
    }
    out = applyBackupKeyChange(out)
    out = checkBackupDestination(out, now: Date().timeIntervalSince1970)
    if let c = account.secrets.googleClient {
      account.secrets.googleClient = nil
      account.connect.google.path = c.path
      account.connect.google.type = c.type
      account.connect.google.check = nil
      account.connect.google.checkedRedirects = false
      if let i = account.connect.index("google"), account.connect.items[i].state == "needs_keys" { account.connect.items[i].state = "ready" }
    }
    return out
  }

  /// For tests: refuse the next change with a gateway error.
  public func refuseNextChange(status: Int, code: String, extra: [String: any Sendable] = [:]) { account.secrets.nextError = (status, code, extra as [String: Any]) }
  /// Settings ▸ Secrets as a server set up from the setup page answers it (API keys only), or as a full one.
  public func demoSecretsOnlyKeys(_ on: Bool) { account.secrets.onlyKeys = on }

  /// For tests: how many changes the demo server took.
  public var secretsChangesTaken: Int { account.secrets.taken }
}
