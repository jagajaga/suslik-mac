import CryptoKit
import Foundation
import Observation

// feature: secrets.keys
// feature: secrets.step_up
// feature: secrets.apply_status
/// Settings ▸ Secrets (owner only): everything the gateway's secrets web panel shows and changes, through
/// the gateway's `/api/v1/secrets` (the gateway's docs/API.md "Secrets"). Reading is plain;
/// every change is a payload `{id, op, args, ts, nonce, device}` signed on this Mac by its Secure Enclave key right after
/// Touch ID or the Mac's password. The gateway checks it to fail fast; the host checks it again and applies it. No answer
/// ever holds a secret value: a key is `set` and its last 4, the card its brand and last 4.
public enum SecretsOps {
  /// What only takes power away: no signature (and no prompt), as on the web panel.
  public static let unsigned: Set<String> = ["pay.off", "approval.deny", "selfadmin.lock"]
  /// Every change the gateway knows (an unknown one is refused with `unknown_op`).
  public static let all: [String] = ["device.enroll", "device.forget", "secret.set", "secret.clear", "google.client", "google.unlink", "slack.unlink",
                                     "grant.revoke", "card.save", "card.delete", "pay.save", "pay.limits", "pay.on", "pay.off",
                                     "approval.approve", "approval.always", "approval.deny", "selfadmin.lock", "selfadmin.unlock",
                                     // His own connectors (spec §5): approve a proposal, turn one on again, delete one.
                                     "connector.approve", "connector.on", "connector.delete",
                                     // His add-ons: back to the version before the last update.
                                     "addon.rollback",
                                     // A copy of his backups (an add-on): turned on as he checked it, and paused (it lowers protection).
                                     "backup.copy.on", "backup.copy.pause",
                                     // Settings ▸ Backups: the backup key shown once to this device, then confirmed by typing groups of it.
                                     "backup.key.export", "backup.key.confirm",
                                     // Settings ▸ Backups: where backups go (the storage's secret key beside the payload).
                                     "backup.destination"]

  public static func needsSignature(_ op: String) -> Bool { !unsigned.contains(op) }

  /// 20 lowercase hex characters (the gateway takes 16–32): the change's id, new for every payload.
  public static func newId() -> String { (0..<10).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined() }

  /// 24 characters of A-Z a-z 0-9 _ - (the gateway takes 16–64), used once.
  public static func newNonce() -> String {
    Data((0..<18).map { _ in UInt8.random(in: 0...255) }).base64EncodedString()
      .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
  }

  /// The exact text that is signed and sent: compact JSON, keys sorted, slashes unescaped. The gateway and the host
  /// verify the signature over these bytes and parse the same text, so nothing may re-encode it after signing.
  public static func payload(id: String, op: String, args: [String: Any], ts: Int64, nonce: String, device: Int64) -> String {
    let obj: [String: Any] = ["id": id, "op": op, "args": args, "ts": ts, "nonce": nonce, "device": device]
    let d = (try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data()
    return String(decoding: d, as: UTF8.self)
  }

  /// DER of SubjectPublicKeyInfo { id-ecPublicKey, prime256v1 } up to the BIT STRING holding the point.
  public static let spkiHeader = Data([0x30, 0x59, 0x30, 0x13, 0x06, 0x07, 0x2a, 0x86, 0x48, 0xce, 0x3d, 0x02, 0x01, 0x06, 0x08, 0x2a,
                                       0x86, 0x48, 0xce, 0x3d, 0x03, 0x01, 0x07, 0x03, 0x42, 0x00])

  /// The public key as the gateway and the host read it (SPKI DER), from the raw 65-byte X9.63 point that
  /// `SecKeyCopyExternalRepresentation` (or CryptoKit's `x963Representation`) gives. nil for anything else.
  public static func spki(x963 point: Data) -> Data? {
    guard point.count == 65, point.first == 0x04 else { return nil }
    return spkiHeader + point
  }

  /// The host's name for a device key (`devices[].id`): the first 16 hex of SHA-256 over its SPKI.
  public static func keyId(spki: Data) -> String { SHA256.hash(data: spki).prefix(8).map { String(format: "%02x", $0) }.joined() }

  public static func keyId(keyB64: String) -> String? { Data(base64Encoded: keyB64).map { keyId(spki: $0) } }
}

// MARK: - What the gateway answers

/// One key of the panel (`secrets[]`).
public struct SecretKey: Hashable, Sendable, Identifiable {
  /// The variable name: for calls and navigation only, never shown (`name` is).
  public var key: String
  /// What to call it ("" from the web panel's server).
  public var label: String
  public var description: String
  public var required: Bool
  public var set: Bool
  public var last4: String?
  /// secret | google_token | slack_user_token | slack_client_id | slack_client_secret
  public var kind: String
  public var restartsAssistant: Bool
  public var hint: String
  /// "" = anything (the host has the last word).
  public var pattern: String
  public var changedAt: TimeInterval?
  /// "app:Pixel 9", "web:alex", "host".
  public var changedBy: String?
  public var id: String { key }

  public init(key: String, label: String = "", description: String = "", required: Bool = false, set: Bool = false, last4: String? = nil, kind: String = "secret",
              restartsAssistant: Bool = false, hint: String = "", pattern: String = "", changedAt: TimeInterval? = nil, changedBy: String? = nil) {
    self.key = key; self.label = label; self.description = description; self.required = required; self.set = set; self.last4 = last4; self.kind = kind
    self.restartsAssistant = restartsAssistant; self.hint = hint; self.pattern = pattern; self.changedAt = changedAt; self.changedBy = changedBy
  }

  init(_ j: J) {
    self.init(key: j["key"].string, label: j["label"].string, description: j["description"].string, required: j["required"].bool ?? false, set: j["set"].bool ?? false,
              last4: j["last4"].str, kind: j["kind"].str ?? "secret", restartsAssistant: j["restartsAssistant"].bool ?? false,
              hint: j["format"]["hint"].string, pattern: j["format"]["pattern"].string,
              changedAt: j["changed"]["at"].double, changedBy: j["changed"]["by"].str)
  }

  /// What the owner reads for it (KeyNames): its label, never the variable name.
  public var name: String { KeyNames.name(key: key, label: label, description: description) }
  /// Its description as shown: without the web panel's marker ("REQUIRED —"), any variable name in it put in words;
  /// empty when it says no more than the name.
  public var shownDescription: String {
    let d = KeyNames.words(in: KeyNames.withoutMarker(description))
    return d.trimmingCharacters(in: CharacterSet(charactersIn: " .")).lowercased() == name.lowercased() ? "" : d
  }
}

public struct ResultLine: Hashable, Sendable {
  public var ok: Bool
  public var message: String
  public var at: TimeInterval?
  public init(ok: Bool, message: String, at: TimeInterval?) { self.ok = ok; self.message = message; self.at = at }
  init?(_ j: J) {
    guard j.exists, let m = j["message"].str else { return nil }
    self.init(ok: j["ok"].bool ?? false, message: m, at: j["at"].double)
  }
}

public struct GoogleAccount: Hashable, Sendable, Identifiable {
  public var label: String
  public var email: String
  public var linked: Bool
  public var linkedAt: TimeInterval?
  public var tokenKey: String
  public var reloginUrl: URL?
  public var id: String { label }
  public init(label: String, email: String, linked: Bool, linkedAt: TimeInterval? = nil, tokenKey: String = "", reloginUrl: URL? = nil) {
    self.label = label; self.email = email; self.linked = linked; self.linkedAt = linkedAt; self.tokenKey = tokenKey; self.reloginUrl = reloginUrl
  }
}

public struct GoogleInfo: Hashable, Sendable {
  public var configured: Bool
  public var scopes: [String]
  /// "…?oauth=start&label={label}"
  public var connectTemplate: String?
  public var labelPattern: String
  public var labelHint: String
  /// The keys to set before an account can be connected.
  public var needs: [String]
  public var lastResult: ResultLine?
  public var accounts: [GoogleAccount]

  public init(configured: Bool = false, scopes: [String] = [], connectTemplate: String? = nil, labelPattern: String = SecretsLabel.pattern,
              labelHint: String = "", needs: [String] = [], lastResult: ResultLine? = nil, accounts: [GoogleAccount] = []) {
    self.configured = configured; self.scopes = scopes; self.connectTemplate = connectTemplate; self.labelPattern = labelPattern
    self.labelHint = labelHint; self.needs = needs; self.lastResult = lastResult; self.accounts = accounts
  }

  /// The sign-in page for a new account named [label] (nil while the label is not valid or Google is not set up).
  public func connectURL(label: String) -> URL? {
    guard let t = connectTemplate, SecretsLabel.valid(label, pattern: labelPattern) else { return nil }
    return URL(string: t.replacingOccurrences(of: "{label}", with: label.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? label))
  }
}

public struct SlackWorkspace: Hashable, Sendable, Identifiable {
  public var label: String
  public var linked: Bool
  public var team: String
  public var user: String
  public var linkedAt: TimeInterval?
  public var scopes: Int
  public var canWrite: Bool
  public var lastResult: ResultLine?
  public var connectUrl: URL?
  public var userTokenKey: String
  public var clientIdKey: String
  public var clientSecretKey: String
  public var id: String { label }

  public init(label: String, linked: Bool = false, team: String = "", user: String = "", linkedAt: TimeInterval? = nil, scopes: Int = 0,
              canWrite: Bool = false, lastResult: ResultLine? = nil, connectUrl: URL? = nil) {
    self.label = label; self.linked = linked; self.team = team; self.user = user; self.linkedAt = linkedAt; self.scopes = scopes
    self.canWrite = canWrite; self.lastResult = lastResult; self.connectUrl = connectUrl
    let keys = SlackWorkspace.keys(label)
    userTokenKey = keys.userToken; clientIdKey = keys.clientId; clientSecretKey = keys.clientSecret
  }

  /// The three keys of a workspace named [label] (what a new one is made of).
  public static func keys(_ label: String) -> (userToken: String, clientId: String, clientSecret: String) {
    let l = label.uppercased()
    return ("SLACK_USER_TOKEN_\(l)", "SLACK_CLIENT_ID_\(l)", "SLACK_CLIENT_SECRET_\(l)")
  }
}

public struct SlackInfo: Hashable, Sendable {
  public var createAppUrl: URL?
  public var steps: [String]
  public var notNeeded: String
  public var labelPattern: String
  public var labelHint: String
  public var workspaces: [SlackWorkspace]
  public init(createAppUrl: URL? = nil, steps: [String] = [], notNeeded: String = "", labelPattern: String = SecretsLabel.pattern,
              labelHint: String = "", workspaces: [SlackWorkspace] = []) {
    self.createAppUrl = createAppUrl; self.steps = steps; self.notNeeded = notNeeded; self.labelPattern = labelPattern
    self.labelHint = labelHint; self.workspaces = workspaces
  }
}

/// The last apply of any change (web or app), or one change's apply (`ChangeState.apply`).
public struct ApplyState: Hashable, Sendable {
  /// staged | applying | applied | failed | rejected
  public var state: String
  public var keys: [String]
  public var at: TimeInterval?
  public var message: String
  /// app | web | app+web | host (the overview's last apply only)
  public var source: String?
  public init(state: String, keys: [String] = [], at: TimeInterval? = nil, message: String = "", source: String? = nil) {
    self.state = state; self.keys = keys; self.at = at; self.message = message; self.source = source
  }
  init?(_ j: J) {
    guard let s = j["state"].str else { return nil }
    self.init(state: s, keys: j["keys"].array.compactMap(\.str), at: j["at"].double, message: j["message"].string, source: j["source"].str)
  }
  /// Nothing more will happen to it.
  public var finished: Bool { ["applied", "failed", "rejected"].contains(state) }
  public var failed: Bool { state == "failed" || state == "rejected" }
}

/// A device key set up for changes (`devices[]`); its id is `SecretsOps.keyId` of its public key.
public struct DeviceKey: Hashable, Sendable, Identifiable {
  public var id: String
  public var name: String
  public var enrolled: TimeInterval?
  public init(id: String, name: String, enrolled: TimeInterval? = nil) { self.id = id; self.name = name; self.enrolled = enrolled }
}

public struct SecretsOverview: Hashable, Sendable {
  public var generated: TimeInterval?
  public var panelUrl: URL?
  /// This signed-in device: its id goes in every payload.
  public var deviceId: Int64
  public var deviceName: String
  public var secrets: [SecretKey]
  public var google: GoogleInfo
  public var slack: SlackInfo
  public var apply: ApplyState?
  public var devices: [DeviceKey]
  public var unsigned: Set<String>
  public var windowSec: Int
  /// The pages this server publishes (`only: ["keys"]` on a server set up from the setup page, where only API keys
  /// exist); nil = all of them.
  public var only: Set<String>?

  public init(deviceId: Int64, deviceName: String = "", secrets: [SecretKey] = [], google: GoogleInfo = GoogleInfo(), slack: SlackInfo = SlackInfo(),
              apply: ApplyState? = nil, devices: [DeviceKey] = [], unsigned: Set<String> = SecretsOps.unsigned, windowSec: Int = 300,
              generated: TimeInterval? = nil, panelUrl: URL? = nil) {
    self.deviceId = deviceId; self.deviceName = deviceName; self.secrets = secrets; self.google = google; self.slack = slack; self.apply = apply
    self.devices = devices; self.unsigned = unsigned; self.windowSec = windowSec; self.generated = generated; self.panelUrl = panelUrl
  }

  /// Whether the server publishes [page] ("keys", "google", "slack", "payments", "selfadmin").
  public func publishes(_ page: String) -> Bool { only?.contains(page) ?? true }

  public static func parse(_ d: Data) throws -> SecretsOverview {
    let j = try J.parse(d)
    guard let device = j["thisDevice"]["id"].int64 else { throw GatewayError(status: 500, message: "The server's answer could not be read") }
    let g = j["google"], s = j["slack"]
    let google = GoogleInfo(
      configured: g["configured"].bool ?? false, scopes: g["scopes"].array.compactMap(\.str), connectTemplate: g["connectUrl"].str,
      labelPattern: g["labelPattern"].str ?? SecretsLabel.pattern, labelHint: g["labelHint"].string, needs: g["needs"].array.compactMap(\.str),
      lastResult: ResultLine(g["lastResult"]),
      accounts: g["accounts"].array.compactMap { a in
        a["label"].str.map { GoogleAccount(label: $0, email: a["email"].string, linked: a["linked"].bool ?? false, linkedAt: a["linkedAt"].double,
                                           tokenKey: a["tokenKey"].string, reloginUrl: a["reloginUrl"].str.flatMap(URL.init(string:))) }
      })
    let slack = SlackInfo(
      createAppUrl: s["createAppUrl"].str.flatMap(URL.init(string:)), steps: s["steps"].array.compactMap(\.str), notNeeded: s["notNeeded"].string,
      labelPattern: s["labelPattern"].str ?? SecretsLabel.pattern, labelHint: s["labelHint"].string,
      workspaces: s["workspaces"].array.compactMap { w in
        guard let label = w["label"].str else { return nil }
        var ws = SlackWorkspace(label: label, linked: w["linked"].bool ?? false, team: w["team"].string, user: w["user"].string,
                                linkedAt: w["linkedAt"].double, scopes: w["scopes"].int ?? 0, canWrite: w["canWrite"].bool ?? false,
                                lastResult: ResultLine(w["lastResult"]), connectUrl: w["connectUrl"].str.flatMap(URL.init(string:)))
        if let k = w["keys"]["userToken"].str { ws.userTokenKey = k }
        if let k = w["keys"]["clientId"].str { ws.clientIdKey = k }
        if let k = w["keys"]["clientSecret"].str { ws.clientSecretKey = k }
        return ws
      })
    let unsigned = j["stepUp"]["unsigned"].array.compactMap(\.str)
    var o = SecretsOverview(
      deviceId: device, deviceName: j["thisDevice"]["name"].string,
      secrets: j["secrets"].array.map(SecretKey.init).filter { !$0.key.isEmpty }, google: google, slack: slack, apply: ApplyState(j["apply"]),
      devices: j["devices"].array.compactMap { d in d["id"].str.map { DeviceKey(id: $0, name: d["name"].string, enrolled: d["enrolled"].double) } },
      unsigned: unsigned.isEmpty ? SecretsOps.unsigned : Set(unsigned), windowSec: j["stepUp"]["windowSec"].int ?? 300,
      generated: j["generated"].double, panelUrl: j["panelUrl"].str.flatMap(URL.init(string:)))
    if j["only"].v is [Any] { o.only = Set(j["only"].array.compactMap(\.str)) }
    return o
  }

  /// The plain API keys (the web page's list before the Google and Slack cards).
  public var apiKeys: [SecretKey] { secrets.filter { $0.kind == "secret" } }
  public func key(_ name: String) -> SecretKey? { secrets.first { $0.key == name } }
  /// The key Set opens for [name]: a listed one, or a WhatsApp phone's backup key this list does not have yet (a phone
  /// added since the server last listed its keys; the server takes it), checked as the server checks it.
  public func settable(_ name: String) -> SecretKey? {
    if let k = key(name) { return k }
    guard ConnectFormat.isWhatsAppKey(name) else { return nil }
    return SecretKey(key: name, restartsAssistant: true, hint: ConnectFormat.whatsAppKeyHint, pattern: ConnectFormat.whatsAppKeyPattern)
  }
  /// What the owner reads for [key] (KeyNames), listed here or not.
  public func name(of key: String) -> String { self.key(key)?.name ?? KeyNames.name(key: key) }
  /// Google tokens that no account lists (cleared with `secret.clear`).
  public var strayGoogleTokens: [SecretKey] {
    let known = Set(google.accounts.map(\.tokenKey))
    return secrets.filter { $0.kind == "google_token" && !known.contains($0.key) }
  }
  /// Whether this Mac's key (SPKI, base64) is set up on the host.
  public func enrolled(keyB64: String?) -> Bool {
    guard let id = keyB64.flatMap(SecretsOps.keyId(keyB64:)) else { return false }
    return devices.contains { $0.id == id }
  }
}

// feature: secrets.payments
public struct SecretsPayments: Hashable, Sendable {
  public struct Card: Hashable, Sendable {
    public var brand: String, last4: String, exp: String
    public var hasName: Bool, hasAddress: Bool
    public var updatedAt: TimeInterval?
    public init(brand: String, last4: String, exp: String, hasName: Bool = false, hasAddress: Bool = false, updatedAt: TimeInterval? = nil) {
      self.brand = brand; self.last4 = last4; self.exp = exp; self.hasName = hasName; self.hasAddress = hasAddress; self.updatedAt = updatedAt
    }
  }
  public struct Attempt: Hashable, Sendable {
    public var at: TimeInterval?
    public var ref: String, site: String, amount: String, currency: String, result: String, why: String, whyText: String
    public init(at: TimeInterval?, ref: String = "", site: String = "", amount: String = "", currency: String = "", result: String = "", why: String = "", whyText: String = "") {
      self.at = at; self.ref = ref; self.site = site; self.amount = amount; self.currency = currency; self.result = result; self.why = why; self.whyText = whyText
    }
  }
  public var published: Bool
  public var enabled: Bool
  public var card: Card?
  /// nil = no limit
  public var perPayment: String?
  public var monthly: String?
  public var currency: String
  public var spent: String
  public var lastChange: ResultLine?
  public var attempts: [Attempt]

  public init(published: Bool = true, enabled: Bool = false, card: Card? = nil, perPayment: String? = nil, monthly: String? = nil, currency: String = "EUR",
              spent: String = "0", lastChange: ResultLine? = nil, attempts: [Attempt] = []) {
    self.published = published; self.enabled = enabled; self.card = card; self.perPayment = perPayment; self.monthly = monthly
    self.currency = currency; self.spent = spent; self.lastChange = lastChange; self.attempts = attempts
  }

  /// "12.50" whether the server sends text or a number (60 → "60.00").
  static func amount(_ j: J) -> String? {
    if let s = j.v as? String { return s.isEmpty ? nil : s }
    return j.double.map { String(format: "%.2f", $0) }
  }

  public static func parse(_ d: Data) throws -> SecretsPayments {
    let j = try J.parse(d), c = j["card"], l = j["limits"]
    return SecretsPayments(
      published: j["published"].bool ?? true, enabled: j["enabled"].bool ?? false,
      card: c["last4"].str.map { Card(brand: c["brand"].str ?? "Card", last4: $0, exp: c["exp"].string, hasName: c["hasName"].bool ?? false,
                                      hasAddress: c["hasAddress"].bool ?? false, updatedAt: c["updatedAt"].double) },
      perPayment: amount(l["perPayment"]), monthly: amount(l["monthly"]), currency: l["currency"].str ?? "EUR", spent: amount(j["spent"]) ?? "0.00",
      lastChange: ResultLine(j["lastChange"]),
      attempts: j["attempts"].array.map { a in
        Attempt(at: a["at"].double, ref: a["ref"].string, site: a["site"].string, amount: a["amount"].str ?? "", currency: a["currency"].string,
                result: a["result"].string, why: a["why"].string, whyText: a["whyText"].string)
      })
  }
}

// feature: secrets.selfadmin
public struct SelfAdminView: Hashable, Sendable {
  public struct Summary: Hashable, Sendable {
    public var title: String, diffstat: String, tests: String, commit: String
    public var files: [(path: String, note: String)]
    public var risk: [String]
    public init(title: String = "", diffstat: String = "", tests: String = "", commit: String = "", files: [(path: String, note: String)] = [], risk: [String] = []) {
      self.title = title; self.diffstat = diffstat; self.tests = tests; self.commit = commit; self.files = files; self.risk = risk
    }
    public static func == (a: Summary, b: Summary) -> Bool {
      a.title == b.title && a.diffstat == b.diffstat && a.tests == b.tests && a.commit == b.commit && a.risk == b.risk
        && a.files.map(\.path) == b.files.map(\.path) && a.files.map(\.note) == b.files.map(\.note)
    }
    public func hash(into h: inout Hasher) { h.combine(title); h.combine(commit); h.combine(files.map(\.path)) }
  }
  public struct Purchase: Hashable, Sendable {
    public var site: String, url: String, button: String
    public var amountSeen: Bool
    public var amounts: [String]
    public var hasShot: Bool
    public init(site: String, url: String = "", button: String = "", amountSeen: Bool = false, amounts: [String] = [], hasShot: Bool = false) {
      self.site = site; self.url = url; self.button = button; self.amountSeen = amountSeen; self.amounts = amounts; self.hasShot = hasShot
    }
  }
  public struct Pending: Hashable, Sendable, Identifiable {
    public var id: String
    public var sentence: String, verb: String
    /// The request's arguments as compact JSON ("Exactly: <verb> <args>").
    public var args: String
    public var reason: String
    /// low | high
    public var tier: String
    public var risk: String
    public var expires: TimeInterval?
    public var digest: String
    public var canAlways: Bool
    public var error: String?
    public var summary: Summary?
    public var hasDiff: Bool
    public var purchase: Purchase?
    public init(id: String, sentence: String, verb: String = "", args: String = "", reason: String = "", tier: String = "low", risk: String = "",
                expires: TimeInterval? = nil, digest: String = "", canAlways: Bool = false, error: String? = nil, summary: Summary? = nil,
                hasDiff: Bool = false, purchase: Purchase? = nil) {
      self.id = id; self.sentence = sentence; self.verb = verb; self.args = args; self.reason = reason; self.tier = tier; self.risk = risk
      self.expires = expires; self.digest = digest; self.canAlways = canAlways; self.error = error; self.summary = summary
      self.hasDiff = hasDiff; self.purchase = purchase
    }
    public var high: Bool { tier == "high" }
  }
  public struct Grant: Hashable, Sendable, Identifiable {
    public var id: String, kind: String
    public var uses: Int
    public var created: TimeInterval?
    public init(id: String, kind: String, uses: Int = 0, created: TimeInterval? = nil) { self.id = id; self.kind = kind; self.uses = uses; self.created = created }
  }

  public var published: Bool
  public var enabled: Bool
  public var locked: Bool
  public var pending: [Pending]
  public var grants: [Grant]
  public var history: [String]

  public init(published: Bool = true, enabled: Bool = true, locked: Bool = false, pending: [Pending] = [], grants: [Grant] = [], history: [String] = []) {
    self.published = published; self.enabled = enabled; self.locked = locked; self.pending = pending; self.grants = grants; self.history = history
  }

  public static func parse(_ d: Data) throws -> SelfAdminView {
    let j = try J.parse(d)
    guard j["published"].bool == true else { return SelfAdminView(published: false, enabled: false) }
    return SelfAdminView(
      enabled: j["enabled"].bool ?? false, locked: j["locked"].bool ?? false,
      pending: j["pending"].array.compactMap { p in
        guard let id = p["id"].str else { return nil }
        let s = p["summary"], b = p["purchase"]
        let args: String = {
          guard let v = p["args"].v, JSONSerialization.isValidJSONObject(v),
                let d = try? JSONSerialization.data(withJSONObject: v, options: [.sortedKeys, .withoutEscapingSlashes]) else { return p["args"].str ?? "" }
          return String(decoding: d, as: UTF8.self)
        }()
        return Pending(
          id: id, sentence: p["sentence"].string, verb: p["verb"].string, args: args, reason: p["reason"].string, tier: p["tier"].str ?? "low",
          risk: p["risk"].string, expires: p["expires"].double, digest: p["digest"].string, canAlways: p["canAlways"].bool ?? false, error: p["error"].str,
          summary: s.exists ? Summary(title: s["title"].string, diffstat: s["diffstat"].string, tests: s["tests"].string, commit: s["commit"].string,
                                      files: s["files"].object.map { ($0.key, $0.value.string) }.sorted { $0.0 < $1.0 },
                                      risk: s["risk"].array.compactMap(\.str)) : nil,
          hasDiff: p["hasDiff"].bool ?? false,
          purchase: b.exists ? Purchase(site: b["site"].string, url: b["url"].string, button: b["button"].string, amountSeen: b["amountSeen"].bool ?? false,
                                        amounts: b["amounts"].array.compactMap(\.str), hasShot: b["hasShot"].bool ?? false) : nil)
      },
      grants: j["grants"].array.compactMap { g in g["id"].str.map { Grant(id: $0, kind: g["kind"].string, uses: g["uses"].int ?? 0, created: g["created"].double) } },
      history: j["history"].array.compactMap(\.str))
  }
}

/// The answer to a change (`POST /changes`, `GET /changes/:id`).
public struct ChangeState: Hashable, Sendable {
  public var id: String
  /// The host has not answered yet: poll.
  public var waiting: Bool
  public var ok: Bool
  /// The host's sentence, written for the owner: shown as it is.
  public var message: String
  public var at: TimeInterval?
  /// Secret ops only: staged → applying → applied | failed.
  public var apply: ApplyState?
  /// A refusal's code the app acts on ("stale", "mismatch", "lost", "unknown", …); "" when there is none.
  public var code: String
  public init(id: String, waiting: Bool, ok: Bool = false, message: String = "", at: TimeInterval? = nil, apply: ApplyState? = nil, code: String = "") {
    self.id = id; self.waiting = waiting; self.ok = ok; self.message = message; self.at = at; self.apply = apply; self.code = code
  }
  public static func parse(_ d: Data) throws -> ChangeState {
    let j = try J.parse(d)
    return ChangeState(id: j["id"].string, waiting: j["state"].str != "done", ok: j["ok"].bool ?? false, message: j["message"].string,
                       at: j["at"].double, apply: ApplyState(j["apply"]), code: j["code"].string)
  }
}

/// Labels of Google accounts and Slack workspaces: lowercase, short, never the email.
public enum SecretsLabel {
  public static let pattern = "^[a-z][a-z0-9_]{0,15}$"
  /// As the server reads what he typed: lowercase, `-` → `_`, no spaces around.
  public static func normalize(_ s: String) -> String {
    s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().replacingOccurrences(of: "-", with: "_")
  }
  public static func valid(_ s: String, pattern: String = pattern) -> Bool {
    (try? NSRegularExpression(pattern: pattern)).map { $0.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil } ?? false
  }
}

/// The check made as he types a value. The host has the last word (and the precise sentence): this only stops a value
/// it would refuse anyway from costing a confirmation.
public enum SecretFormat: Equatable, Sendable {
  case empty, ok
  /// Too long, or with control characters or line/paragraph separators (the host never saves those).
  case unusable
  /// Does not match the key's `format.pattern`.
  case mismatch

  public static let maxLength = 8192

  public static func check(_ value: String, pattern: String) -> SecretFormat {
    if value.isEmpty { return .empty }
    if value.count > maxLength || value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) || $0 == "\u{2028}" || $0 == "\u{2029}" }) {
      return .unusable
    }
    guard !pattern.isEmpty, let re = try? NSRegularExpression(pattern: pattern) else { return .ok }
    return re.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)) != nil ? .ok : .mismatch
  }
}

// MARK: - Errors

/// What went wrong with a call, as the screen acts on it (docs/API.md "Secrets", error codes). `message` is the
/// gateway's own sentence when it sent one: shown as it is.
public enum SecretsProblem: Hashable, Sendable {
  /// 501 not_enabled / 403 owner_only: the section is hidden.
  case unavailable
  /// device_not_enrolled: offer "Set Up This Mac".
  case notEnrolled(String)
  /// step_up_expired, replayed: build a new payload and confirm again.
  case confirmAgain(String)
  /// step_up_invalid, step_up_required, wrong_device: the confirmation does not fit the change.
  case refused(String)
  /// 429: wait this long.
  case rateLimited(String, seconds: Int)
  /// panel_error, panel_unreachable, offline: try again later.
  case tryLater(String)
  /// 401 without a code: the session ended.
  case signedOut(String)
  /// 409 stale: the connector changed since he read it; read it again.
  case stale(String)
  /// bad_request, unknown_op, 404 and the rest.
  case failed(String)

  public init(_ e: Error) {
    guard let g = e as? GatewayError else { self = .failed(PlainReason.of(e)); return }
    let body = g.body.flatMap { try? J.parse($0) }
    let code = body?["code"].str ?? ""
    let m = g.message
    switch (g.status, code) {
    // No answer in time, or no network: the contract's words (feature: offline.cache); never kept, so never "updated…".
    case (0, _): self = .tryLater(Freshness.text(Freshness.problem(g)))
    case (409, "stale"): self = .stale(m)
    case (501, _), (403, "owner_only"): self = .unavailable
    case (_, "device_not_enrolled"): self = .notEnrolled(m)
    case (_, "step_up_expired"), (_, "replayed"): self = .confirmAgain(m)
    case (_, "step_up_invalid"), (_, "step_up_required"), (_, "wrong_device"): self = .refused(m)
    case (429, _):
      self = .rateLimited(m, seconds: body?["retryAfterSec"].int ?? 60)
    case (502, _), (503, _), (504, _): self = .tryLater(m)
    case (401, _): self = .signedOut(m)
    default: self = .failed(m)
    }
  }

  public var message: String {
    switch self {
    case .unavailable: String(localized: "Secrets are not available on this server.")
    case .notEnrolled(let m), .confirmAgain(let m), .refused(let m), .rateLimited(let m, _), .tryLater(let m), .signedOut(let m), .stale(let m), .failed(let m): m
    }
  }
}

// MARK: - Calls

public extension SectionsBackend {
  func secretsOverview() async throws -> SecretsOverview { try SecretsOverview.parse(try await sectionsData("GET", "api/v1/secrets", query: [], body: nil)) }
  func secretsPayments() async throws -> SecretsPayments { try SecretsPayments.parse(try await sectionsData("GET", "api/v1/secrets/payments", query: [], body: nil)) }
  func secretsSelfAdmin() async throws -> SelfAdminView { try SelfAdminView.parse(try await sectionsData("GET", "api/v1/secrets/selfadmin", query: [], body: nil)) }

  /// The full diff of a waiting code change (text).
  func selfAdminDiff(id: String) async throws -> String {
    String(decoding: try await sectionsData("GET", "api/v1/secrets/selfadmin/\(Self.hexId(id))/diff", query: [], body: nil), as: UTF8.self)
  }

  /// The host's screenshot of the page it is asked to pay on (PNG).
  func selfAdminShot(id: String) async throws -> Data {
    try await sectionsData("GET", "api/v1/secrets/selfadmin/\(Self.hexId(id))/shot", query: [], body: nil)
  }

  /// Sends a change: the payload exactly as signed, this Mac's public key, the signature (nil for the unsigned ops).
  /// [secret]: the token a `connector.approve` carries, as a top-level field outside the signed payload.
  func secretsChange(payload: String, key: String, sig: String?, secret: String? = nil) async throws -> ChangeState {
    var body: [String: Any] = ["payload": payload, "key": key]
    if let sig { body["sig"] = sig }
    if let secret { body["secret"] = secret }
    return try ChangeState.parse(try await sectionsData("POST", "api/v1/secrets/changes", query: [], body: JSONBody.data(body)))
  }

  func secretsChangeState(id: String) async throws -> ChangeState {
    try ChangeState.parse(try await sectionsData("GET", "api/v1/secrets/changes/\(Self.hexId(id))", query: [], body: nil))
  }

  /// A change whose answer may carry a key (`backup.key.export`): the answer, and its `key` apart from it, so the key
  /// never sits in a `ChangeState` (a status, a log line). [poll]: the change's id to read again; else [body] is sent.
  func secretsKeyAnswer(sending body: [String: Any]? = nil, poll id: String? = nil) async throws -> (ChangeState, String?) {
    let d = if let id { try await sectionsData("GET", "api/v1/secrets/changes/\(Self.hexId(id))", query: [], body: nil) }
            else { try await sectionsData("POST", "api/v1/secrets/changes", query: [], body: JSONBody.data(body ?? [:])) }
    let a = try ChangeState.parse(d)
    return (a, a.waiting || !a.ok ? nil : (try? J.parse(d))?["key"].str)
  }

  /// Ids only ever go into a path as hex.
  private static func hexId(_ id: String) -> String { String(id.lowercased().unicodeScalars.filter { CharacterSet(charactersIn: "0123456789abcdef").contains($0) }.map(Character.init)) }
}

// MARK: - Changes

/// This Mac's signing key, as the screen needs it (the app's MacKey: Secure Enclave behind Touch ID or the password;
/// tests and the demo use a software key).
public protocol SecretsSigner: Sendable {
  /// SPKI DER, standard base64; nil before a key is made.
  func publicKey() async -> String?
  /// The public key, made first when there is none.
  func ensureKey() async throws -> String
  /// The DER signature (standard base64) of [payload]'s UTF-8 bytes, right after the OS prompt saying [reason];
  /// nil when he cancelled.
  func sign(_ payload: String, reason: String) async throws -> String?
  /// Drops the key from this Mac.
  func forget() async
}

/// One change as the screen asks for it. Secret values and card numbers pass through here once, into the signed
/// payload, and are not kept anywhere.
public struct SecretChange: Sendable {
  public var op: String
  /// JSON-compatible values only (String, Bool, nested dictionaries of them).
  public var args: [String: any Sendable]
  /// What the OS prompt says ("Set OPENAI_API_KEY").
  public var reason: String
  /// A token that goes beside the signed payload, never inside it (`connector.approve`: the payload holds only its
  /// SHA-256, `secretHash`). Sent once, kept nowhere.
  public var secret: String?
  public init(_ op: String, _ args: [String: any Sendable] = [:], reason: String, secret: String? = nil) {
    self.op = op; self.args = args; self.reason = reason; self.secret = secret
  }

  public static func setSecret(_ key: String, value: String, reason: String) -> SecretChange { SecretChange("secret.set", ["key": key, "value": value], reason: reason) }
  /// Whether its answer comes with an apply to follow (staged → applied).
  public var applies: Bool { op == "secret.set" || op == "secret.clear" || op == "google.client" || op == "google.unlink" || op == "slack.unlink" }
}

/// The card form's values (`Card` in docs/API.md). Never kept after sending: `clear()`.
@MainActor @Observable
public final class CardEntry {
  public var number = ""
  public var exp = ""
  public var cvc = ""
  public var name = ""
  public var line1 = ""
  public var line2 = ""
  public var city = ""
  public var postal = ""
  public var country = ""
  public init() {}

  public var isEmpty: Bool { [number, exp, cvc, name, line1, line2, city, postal, country].allSatisfy { $0.isEmpty } }
  /// What the form can check before the host: the number's digits (12–23 with spaces or dashes), MM/YY, a 3–4 digit CVC.
  public var problem: String? {
    let digits = number.filter(\.isNumber)
    if number.range(of: #"^[0-9 -]{12,23}$"#, options: .regularExpression) == nil || digits.count < 12 { return String(localized: "The card number is 12 to 19 digits.") }
    if exp.range(of: #"^(0[1-9]|1[0-2])/[0-9]{2}$"#, options: .regularExpression) == nil { return String(localized: "The expiry is MM/YY.") }
    if cvc.range(of: #"^[0-9]{3,4}$"#, options: .regularExpression) == nil { return String(localized: "The CVC is 3 or 4 digits.") }
    if [name, line1, city, postal, country].contains(where: { $0.trimmingCharacters(in: .whitespaces).isEmpty }) { return String(localized: "Fill in the name and the billing address.") }
    if [number, exp, cvc, name, line1, line2, city, postal, country].contains(where: { $0.count > 120 }) { return String(localized: "A field is too long.") }
    return nil
  }
  /// The `Card` argument.
  public var card: [String: any Sendable] {
    ["number": number.filter(\.isNumber), "exp": exp, "cvc": cvc, "name": name,
     "address": ["line1": line1, "line2": line2, "city": city, "postal": postal, "country": country] as [String: any Sendable]]
  }
  public func clear() { number = ""; exp = ""; cvc = ""; name = ""; line1 = ""; line2 = ""; city = ""; postal = ""; country = "" }
}

/// A typed secret value (a SecureField's text). Never kept after sending: `clear()`.
@MainActor @Observable
public final class SecretEntry {
  public var value = ""
  public init() {}
  public func clear() { value = "" }
}

/// Settings ▸ Secrets: what the server shows, and one change at a time with its answer and apply.
@MainActor @Observable
public final class SecretsModel {
  public private(set) var overview: SecretsOverview?
  public private(set) var payments: SecretsPayments?
  public private(set) var selfAdmin: SelfAdminView?
  /// Why the overview could not be read (nil while it loads or when it did).
  public private(set) var loadProblem: SecretsProblem?
  /// 403/501: the section is hidden.
  public var unavailable: Bool { loadProblem == .unavailable }
  /// This Mac's public key, once read.
  public private(set) var publicKey: String?
  public private(set) var busy = false
  /// The last change, as the bar at the bottom says it.
  public private(set) var status: Status?
  /// Set when a change was refused because this Mac is not set up: the screen offers to set it up.
  public var wantsEnrollment = false
  /// No change before this (429).
  public private(set) var retryAt: Date?

  public struct Status: Hashable, Sendable {
    public var op: String
    public var ok: Bool
    public var message: String
    public var apply: ApplyState?
    /// Still waiting for the host's answer or its apply.
    public var working: Bool
    /// The refusal's code, when the app acts on it (see `ChangeState.code`; "stale" also from a 409).
    public var code: String = ""
  }

  public enum Outcome: Equatable, Sendable {
    /// He cancelled the prompt: nothing was sent.
    case cancelled
    /// Sent; the host said yes (or is still applying).
    case done
    /// Sent or tried; refused (status says why).
    case refused
  }

  @ObservationIgnored public let backend: SectionsBackend
  @ObservationIgnored let signer: SecretsSigner
  /// Between two looks at a change's apply.
  @ObservationIgnored let pollEvery: Double
  /// How long a change's apply is followed (the assistant restarts in about a minute).
  @ObservationIgnored let pollFor: Double
  @ObservationIgnored let now: @Sendable () -> Date
  @ObservationIgnored private var follow: Task<Void, Never>?

  public init(backend: SectionsBackend, signer: SecretsSigner, pollEvery: Double = 1.5, pollFor: Double = 180, now: @escaping @Sendable () -> Date = { Date() }) {
    self.backend = backend; self.signer = signer; self.pollEvery = pollEvery; self.pollFor = pollFor; self.now = now
  }

  public var enrolled: Bool { overview?.enrolled(keyB64: publicKey) ?? false }
  public var thisKeyId: String? { publicKey.flatMap(SecretsOps.keyId(keyB64:)) }

  public func load() async {
    publicKey = await signer.publicKey()
    do {
      overview = try await backend.secretsOverview()
      loadProblem = nil
    } catch {
      loadProblem = SecretsProblem(error)
      return
    }
    // A set-up server publishes API keys only: its payments and requests are not asked for.
    let backend = backend
    let pays = overview?.publishes("payments") != false, asks = overview?.publishes("selfadmin") != false
    async let p: SecretsPayments? = { () async -> SecretsPayments? in if pays { try? await backend.secretsPayments() } else { nil } }()
    async let s: SelfAdminView? = { () async -> SelfAdminView? in if asks { try? await backend.secretsSelfAdmin() } else { nil } }()
    let (pay, sa) = await (p, s)
    if let pay { payments = pay }
    if let sa { selfAdmin = sa }
  }

  public func reloadPayments() async { if let p = try? await backend.secretsPayments() { payments = p } }
  public func reloadSelfAdmin() async { if let s = try? await backend.secretsSelfAdmin() { selfAdmin = s } }

  /// Seconds until changes are taken again after a 429 (0 = now).
  public var waitSeconds: Int { retryAt.map { max(0, Int($0.timeIntervalSince(now()).rounded(.up))) } ?? 0 }

  /// Sets this Mac up with the 6-digit code of his authenticator: a key is made (in the Secure Enclave) and the
  /// enrolment is signed by it.
  public func enroll(code: String, name: String, reason: String) async -> Outcome {
    let c = code.filter(\.isNumber)
    guard c.count == 6 else { status = Status(op: "device.enroll", ok: false, message: String(localized: "The code is 6 digits."), working: false); return .refused }
    return await send(SecretChange("device.enroll", ["code": c, "name": String(name.prefix(60))], reason: reason))
  }

  /// One change: built, confirmed (the OS prompt) when it needs a signature, sent, its answer awaited and, for secret
  /// changes, its apply followed. A refused confirmation (`step_up_expired`, `replayed`) is built and confirmed once
  /// more. Nothing of the change is kept: not the payload, not its arguments.
  @discardableResult
  public func send(_ change: SecretChange) async -> Outcome { await exchange(change, keyed: false).0 }

  /// `backup.key.export` (or another key's export): sent as `send` sends a change, and the key its answer carries for
  /// this device, apart from the status (whose words are the server's sentence, never the key). Nothing here keeps it:
  /// the caller shows it and drops it.
  public func exportKey(_ change: SecretChange) async -> (Outcome, String?) { await exchange(change, keyed: true) }

  /// The key comes back only with a change the server took.
  private func exchange(_ change: SecretChange, keyed: Bool) async -> (Outcome, String?) {
    let (outcome, key) = await exchangeOnce(change, keyed: keyed)
    return (outcome, outcome == .done ? key : nil)
  }

  private func exchangeOnce(_ change: SecretChange, keyed: Bool) async -> (Outcome, String?) {
    guard !busy else { return (.refused, nil) }
    if waitSeconds > 0 {
      status = Status(op: change.op, ok: false, message: String(localized: "Too many changes; try again in \(waitSeconds) s."), working: false)
      return (.refused, nil)
    }
    guard let overview else { return (.refused, nil) }
    busy = true
    defer { busy = false }
    let signed = change.op == "device.enroll" || !overview.unsigned.contains(change.op)
    if signed && change.op != "device.enroll" && !enrolled {
      wantsEnrollment = true
      #if os(macOS)
      let first = String(localized: "Set up this Mac first, with your authenticator code.")
      #else
      let first = String(localized: "Set up this iPhone first, with your authenticator code.")
      #endif
      status = Status(op: change.op, ok: false, message: first, working: false)
      return (.refused, nil)
    }
    status = Status(op: change.op, ok: true, message: String(localized: "Sending…"), working: true)
    for attempt in 0..<2 {
      do {
        let key = try await signer.ensureKey()
        publicKey = key
        let id = SecretsOps.newId()
        let payload = SecretsOps.payload(id: id, op: change.op, args: change.args as [String: Any], ts: Int64(now().timeIntervalSince1970 * 1000),
                                         nonce: SecretsOps.newNonce(), device: overview.deviceId)
        var sig: String?
        if signed {
          guard let s = try await signer.sign(payload, reason: change.reason) else {
            status = Status(op: change.op, ok: false, message: String(localized: "Not changed: it was not confirmed."), working: false)
            return (.cancelled, nil)
          }
          sig = s
        }
        var answer: ChangeState, shown: String?
        if keyed {
          var body: [String: Any] = ["payload": payload, "key": key]
          if let sig { body["sig"] = sig }
          (answer, shown) = try await backend.secretsKeyAnswer(sending: body)
        } else {
          answer = try await backend.secretsChange(payload: payload, key: key, sig: sig, secret: change.secret)
        }
        let started = now()
        while answer.waiting && now().timeIntervalSince(started) < pollFor {
          try await Task.sleep(nanoseconds: UInt64(pollEvery * 1_000_000_000))
          if keyed { (answer, shown) = try await backend.secretsKeyAnswer(poll: id) } else { answer = try await backend.secretsChangeState(id: id) }
        }
        return (await finish(change, answer), shown)
      } catch {
        let p = SecretsProblem(error)
        if case .confirmAgain = p, attempt == 0 { continue }
        if case .rateLimited(_, let s) = p { retryAt = now().addingTimeInterval(TimeInterval(s)) }
        if case .notEnrolled = p { wantsEnrollment = true }
        var code = ""
        if case .stale = p { code = "stale" }
        status = Status(op: change.op, ok: false, message: p.message, working: false, code: code)
        return (.refused, nil)
      }
    }
    return (.refused, nil)
  }

  /// A refused change's words: the ones that mean "sign again" are this app's own, the rest the server's.
  static func refusal(_ a: ChangeState) -> String {
    switch a.code {
    case "stale": String(localized: "Not changed: it changed after you read it. Read it again, then sign again.")
    case "mismatch": String(localized: "Not changed: what was signed is not what the server saw. Sign again.")
    case "lost": String(localized: "Not changed: your server restarted before it could finish. Sign again.")
    default: a.message
    }
  }

  private func finish(_ change: SecretChange, _ answer: ChangeState) async -> Outcome {
    if answer.waiting {
      status = Status(op: change.op, ok: false, message: String(localized: "The server has not answered yet; look again in a minute."), working: false)
      return .refused
    }
    let following = answer.ok && answer.apply.map { !$0.finished } == true
    status = Status(op: change.op, ok: answer.ok, message: answer.ok ? answer.message : Self.refusal(answer), apply: answer.apply, working: following,
                    code: answer.ok ? "" : answer.code)
    if answer.ok && change.op == "device.forget", let forgotten = change.args["device"] as? String, forgotten == thisKeyId {
      await signer.forget()
      publicKey = nil
    }
    await reload(after: change.op)
    if following { followApply(id: answer.id, op: change.op) }
    return answer.ok ? .done : .refused
  }

  private func reload(after op: String) async {
    if let o = try? await backend.secretsOverview() { overview = o }
    if op.hasPrefix("pay.") || op.hasPrefix("card.") { await reloadPayments() }
    if op.hasPrefix("approval.") || op.hasPrefix("selfadmin.") || op == "grant.revoke" { await reloadSelfAdmin() }
  }

  /// Polls the change until the host applied it or gave up, then reads the keys again (their `changed` and last 4).
  private func followApply(id: String, op: String) {
    follow?.cancel()
    follow = Task { [weak self] in
      guard let self else { return }
      let started = now()
      while !Task.isCancelled && now().timeIntervalSince(started) < pollFor {
        try? await Task.sleep(nanoseconds: UInt64(pollEvery * 1_000_000_000))
        guard !Task.isCancelled, let s = try? await backend.secretsChangeState(id: id) else { continue }
        if let a = s.apply, status?.op == op {
          status?.apply = a
          status?.working = !a.finished
          if a.finished {
            if a.failed { status?.ok = false }
            await reload(after: op)
            return
          }
        }
      }
      if status?.op == op && status?.working == true {
        status?.working = false
        status?.message = String(localized: "Still applying on the server; look again in a minute.")
      }
    }
  }

  /// Sets [key] to what was typed into [entry], and empties the entry once the value was sent (or refused): it is
  /// kept only while he has not confirmed yet, so a cancelled prompt does not make him type it again.
  public func setSecret(_ key: String, from entry: SecretEntry, reason: String) async -> Outcome {
    // A WhatsApp backup key goes as its 64 lower-case hex characters, without the separators of WhatsApp's groups.
    let outcome = await send(.setSecret(key, value: ConnectFormat.secretValue(key: key, entry.value), reason: reason))
    if outcome != .cancelled { entry.clear() }
    return outcome
  }

  /// The card form: `card.save` with the card alone, `pay.save` with [extra] (limits, payments on) and the card when
  /// one was typed. The entry is emptied once sent.
  public func saveCard(_ card: CardEntry, extra: [String: any Sendable], reason: String) async -> Outcome {
    var args = extra
    if !card.isEmpty { args["card"] = card.card }
    let outcome = await send(SecretChange(extra.isEmpty ? "card.save" : "pay.save", args, reason: reason))
    if outcome != .cancelled { card.clear() }
    return outcome
  }

  public func dismissStatus() { if status?.working != true { status = nil } }

  /// Stops following an apply (the screen went away).
  public func stop() { follow?.cancel() }
}
