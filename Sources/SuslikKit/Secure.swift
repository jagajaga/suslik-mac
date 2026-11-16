import CryptoKit
import Foundation

// feature: settings.secrets
/// Settings ▸ Secrets & Payments (owner only): the host's view (GET /api/v1/secure) and one change at a time (POST
/// /api/v1/secure/ops), signed by this Mac's key after Touch ID. The gateway only carries it; the host (suslik
/// selfadmin/appops.py) checks the signature against the keys the owner enrolled with his authenticator code, the time
/// (5 minutes) and that the nonce is new. The same protocol as the phone (SecureOps.java).
public enum SecureOps {
  /// What only takes power away: no signature needed (and no Touch ID asked).
  public static let unsigned: Set<String> = ["pay.off", "approval.deny"]

  public static func needsSignature(_ op: String) -> Bool { !unsigned.contains(op) }

  /// 20 hex characters: the request's file name on the host.
  public static func newId() -> String { (0..<10).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined() }

  public static func newNonce() -> String {
    Data((0..<18).map { _ in UInt8.random(in: 0...255) }).base64EncodedString()
      .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
  }

  /// The exact text that is signed and that the host parses.
  public static func payload(id: String, op: String, args: [String: Any], ts: Int64, nonce: String) -> String {
    let obj: [String: Any] = ["id": id, "op": op, "args": args, "ts": ts, "nonce": nonce]
    let d = (try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data()
    return String(decoding: d, as: UTF8.self)
  }

  /// The host's name for a device key: SHA-256 of its SubjectPublicKeyInfo, 16 hex characters.
  public static func fingerprint(spki: Data) -> String { SHA256.hash(data: spki).prefix(8).map { String(format: "%02x", $0) }.joined() }

  public static func fingerprint(keyB64: String) -> String? { Data(base64Encoded: keyB64).map { fingerprint(spki: $0) } }

  /// Whether the host lists this key among those that may make changes.
  public static func enrolled(_ view: JSONValue, fingerprint: String?) -> Bool {
    guard let fingerprint else { return false }
    return (view["devices"]?.array ?? []).contains { $0["id"]?.string == fingerprint }
  }
}

/// The host's answer to one request.
public struct SecureAnswer: Hashable, Sendable {
  public var id: String
  public var done: Bool
  public var ok: Bool
  public var message: String
  public init(id: String, done: Bool, ok: Bool, message: String) { self.id = id; self.done = done; self.ok = ok; self.message = message }

  init(_ obj: [String: Any]) {
    id = obj["id"] as? String ?? ""
    done = obj["state"] as? String == "done"
    ok = obj["ok"] as? Bool ?? false
    message = obj["message"] as? String ?? ""
  }
}

public extension JSONValue {
  var bool: Bool? { if case .bool(let b) = self { return b } else { return nil } }
  var number: Double? { if case .number(let n) = self { return n } else { return nil } }
  /// A string or a number, as text ("200.00", 60).
  var text: String? {
    switch self {
    case .string(let s): s
    case .number(let n): n == n.rounded() ? String(Int64(n)) : String(n)
    default: nil
    }
  }
}

extension GatewayClient {
  public func secureView() async throws -> JSONValue { try JSONDecoder().decode(JSONValue.self, from: try await call(try request("api/v1/secure"))) }

  public func secureSubmit(payload: String, key: String, sig: String?) async throws -> SecureAnswer {
    var body: [String: Any] = ["payload": payload, "key": key]
    if let sig { body["sig"] = sig }
    let d = try await call(try request("api/v1/secure/ops", method: "POST", json: body))
    return SecureAnswer(try JSONSerialization.jsonObject(with: d) as? [String: Any] ?? [:])
  }

  public func secureResult(id: String) async throws -> SecureAnswer {
    SecureAnswer(try JSONSerialization.jsonObject(with: try await call(try request("api/v1/secure/ops/\(id)"))) as? [String: Any] ?? [:])
  }
}

/// The demo's Secrets & Payments (the phone's DemoSecure): the same view and answers in memory. It does not verify
/// signatures, but refuses an unsigned change that needs one, and one from a Mac that is not set up.
public struct DemoSecure: Sendable {
  public static let code = "123456"
  var view: JSONValue

  init(now: TimeInterval = Date().timeIntervalSince1970) {
    let json = """
    {"available":true,"generated":\(Int(now)),"devices":[],
     "secrets":[{"key":"ANTHROPIC_API_KEY","description":"The assistant's model (Claude). Format: sk-ant-…","required":true,"set":true},
                {"key":"TELEGRAM_BOT_TOKEN","description":"The Telegram bot you write to, from @BotFather","required":true,"set":true},
                {"key":"OPENAI_API_KEY","description":"Speech to text and image understanding","required":false,"set":true},
                {"key":"ELEVENLABS_API_KEY","description":"Read aloud voices","required":false,"set":true},
                {"key":"DEEPSEEK_API_KEY","description":"The cheap model for background summaries","required":false,"set":false}],
     "google":[{"label":"personal","email":"REDACTED","linked":true,"linked_at":\(Int(now) - 40 * 86_400)}],
     "grants":[{"id":"a1b2c3d4","kind":"job.run:health-summary","created":\(Int(now) - 12 * 86_400),"uses":9}],
     "payments":{"enabled":true,"card":{"brand":"Visa","last4":"4242","exp":"12/30"},
                 "limits":{"per_payment":"200.00","monthly":"400.00","currency":"EUR"},"spent":60.0,
                 "log":[{"at":\(Int(now) - 3600),"event":"paid","result":"paid","site":"https://www.acme.example","amount":"25.00","currency":"EUR"},
                        {"at":\(Int(now) - 4 * 86_400),"event":"refused","result":"refused","site":"https://shop.example.com","amount":"420.00","currency":"EUR","why":"over_limit"}]},
     "selfadmin":{"enabled":true,"locked":false,"pending":[
       {"id":"5e7f000000000000000a","verb":"restart","tier":"low","sentence":"Restart the service graph-tools",
        "reason":"The knowledge graph stopped answering 10 minutes ago.","expires":\(Int(now) + 18 * 60),"digest":"d2"}]}}
    """
    view = (try? JSONDecoder().decode(JSONValue.self, from: Data(json.utf8))) ?? .null
  }

  mutating func submit(payload: String, key: String, sig: String?) -> SecureAnswer {
    guard let p = (try? JSONSerialization.jsonObject(with: Data(payload.utf8))) as? [String: Any],
          let op = p["op"] as? String, let id = p["id"] as? String else { return SecureAnswer(id: "", done: true, ok: false, message: "bad request") }
    let a = p["args"] as? [String: Any] ?? [:]
    func answer(_ ok: Bool, _ m: String) -> SecureAnswer { SecureAnswer(id: id, done: true, ok: ok, message: m) }
    let fp = SecureOps.fingerprint(keyB64: key)
    if SecureOps.needsSignature(op) && (sig ?? "").isEmpty { return answer(false, "not signed") }
    if op == "device.enroll" {
      guard a["code"] as? String == DemoSecure.code, let fp else { return answer(false, "not set up: wrong code") }
      edit("devices") { $0 + [.object(["id": .string(fp), "name": .string(a["name"] as? String ?? "Mac")])] }
      return answer(true, "This Mac is set up.")
    }
    if SecureOps.needsSignature(op) && !SecureOps.enrolled(view, fingerprint: fp) {
      return answer(false, "this device is not set up for changes; set it up with your code first")
    }
    switch op {
    case "pay.on", "pay.off":
      setPayments("enabled", .bool(op == "pay.on"))
      return answer(true, op == "pay.on" ? "Payments are ON." : "Payments are OFF.")
    case "pay.limits":
      var l = view["payments"]?["limits"] ?? .object([:])
      for k in ["per_payment", "monthly"] {
        guard let v = (a[k] as? String)?.replacingOccurrences(of: ",", with: ".") else { continue }
        guard let n = Double(v), v.range(of: #"^\d{1,6}(\.\d{1,2})?$"#, options: .regularExpression) != nil else {
          return answer(false, "limits are amounts like 200 or 49.90")
        }
        if case .object(var o) = l { o[k] = .string(String(format: "%.2f", n)); l = .object(o) }
      }
      setPayments("limits", l)
      return answer(true, "Saved.")
    case "secret.set", "secret.clear":
      let key = a["key"] as? String ?? ""
      if op == "secret.set" && (a["value"] as? String ?? "").isEmpty { return answer(false, "that value cannot be saved") }
      edit("secrets") { list in list.map { s in
        guard s["key"]?.string == key, case .object(var o) = s else { return s }
        o["set"] = .bool(op == "secret.set"); return .object(o)
      } }
      return answer(true, op == "secret.set" ? "Saved. The assistant restarts with it in a minute." : "Removed. The assistant restarts in a minute.")
    case "card.delete":
      setPayments("card", .null); setPayments("enabled", .bool(false))
      return answer(true, "Card deleted; payments are OFF.")
    case "google.unlink":
      edit("google") { $0.filter { $0["label"]?.string != a["label"] as? String } }
      return answer(true, "Unlinked.")
    case "grant.revoke":
      edit("grants") { $0.filter { $0["id"]?.string != a["grant"] as? String } }
      return answer(true, "Permission removed.")
    case "approval.approve", "approval.deny":
      guard case .object(var sa) = view["selfadmin"] ?? .null else { return answer(false, "!") }
      let pending = sa["pending"]?.array ?? []
      guard pending.contains(where: { $0["id"]?.string == a["id"] as? String && $0["digest"]?.string == a["digest"] as? String }) else {
        return answer(false, "nothing like that is waiting (decided or expired)")
      }
      sa["pending"] = .array(pending.filter { $0["id"]?.string != a["id"] as? String })
      if case .object(var v) = view { v["selfadmin"] = .object(sa); view = .object(v) }
      return answer(true, op == "approval.approve" ? "Approved and done." : "Denied.")
    case "device.forget":
      edit("devices") { $0.filter { $0["id"]?.string != a["device"] as? String } }
      return answer(true, "This Mac can no longer make changes.")
    default: return answer(false, "unknown change")
    }
  }

  private mutating func edit(_ key: String, _ f: ([JSONValue]) -> [JSONValue]) {
    guard case .object(var v) = view else { return }
    v[key] = .array(f(v[key]?.array ?? []))
    view = .object(v)
  }

  private mutating func setPayments(_ key: String, _ value: JSONValue) {
    guard case .object(var v) = view, case .object(var p) = v["payments"] ?? .object([:]) else { return }
    p[key] = value
    v["payments"] = .object(p)
    view = .object(v)
  }
}

extension DemoBackend {
  public func secureView() async throws -> JSONValue { account.secure.view }
  public func secureSubmit(payload: String, key: String, sig: String?) async throws -> SecureAnswer {
    account.secure.submit(payload: payload, key: key, sig: sig)
  }
  public func secureResult(id: String) async throws -> SecureAnswer { SecureAnswer(id: id, done: false, ok: false, message: "") }
}
