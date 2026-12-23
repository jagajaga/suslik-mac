import Foundation
import Observation

/// Settings ▸ Connections (owner only): the sign-ins and switches a server set up from the setup page needs after the
/// fact, without a terminal: Gmail and Calendar, the WhatsApp backup, the Telegram account, the Telegram bot, meeting
/// notes and Tailscale (docs/API.md "Connections", jagajaga/suslik). The server asks the stack's connector; values (a
/// token, a password, a Google code) pass through here once, into one request, and are never kept or logged.

/// One of the six connections (`Connection`).
public struct Connection: Hashable, Sendable, Identifiable {
  public enum Kind: String, Sendable { case signin, token, toggle }
  public enum State: String, Sendable {
    case needsKeys = "needs_keys", off, switching, ready, connected, failed
  }
  public struct Module: Hashable, Sendable {
    public var name: String
    public var on: Bool
    public init(name: String, on: Bool) { self.name = name; self.on = on }
  }
  public struct Account: Hashable, Sendable, Identifiable {
    public var label: String
    public var email: String
    public var id: String { label + "|" + email }
    public init(label: String, email: String) { self.label = label; self.email = email }
  }

  /// google | whatsapp | telegram | bot | meetings | tailnet
  public var id: String
  public var title: String
  public var blurb: String
  public var kind: Kind
  public var state: State
  /// One sentence for the owner, shown as it is.
  public var detail: String
  /// Keys still missing (set in Settings ▸ Secrets): variable names, for navigation only.
  public var needs: [String]
  /// The same with what to call each one (`needsKeys`; from this app's names on a server that sends none).
  public var needsKeys: [NeededKey]
  public var module: Module?
  public var accounts: [Account]
  public var login: ConnectLogin?
  /// telegram, whatsapp: the history import (nil for the rest, and from a server older than it).
  public var history: History?
  /// whatsapp: each of his WhatsApp phones (nil for the rest, and from a server older than them: no Phones section).
  public var phones: [WhatsAppPhone]?

  /// The history import of a Telegram or WhatsApp connection: off until he opts in by signing in; the server then
  /// starts the first import at once (`connecting`, `importing`) and new messages follow daily (`done`).
  public struct History: Hashable, Sendable {
    public enum State: String, Sendable { case off, connecting, importing, done, failed }
    public var state: State
    /// One sentence, shown as it is ("" when the server has none).
    public var message: String
    public var at: TimeInterval?
    public init(state: State, message: String = "", at: TimeInterval? = nil) { self.state = state; self.message = message; self.at = at }

    init?(_ j: J) {
      guard j.exists, let s = State(rawValue: j["state"].string) else { return nil }
      self.init(state: s, message: j["message"].string, at: j["at"].double.flatMap { $0 > 0 ? $0 : nil })
    }

    /// Signed in, or on its way: the import is his choice already.
    public var on: Bool { state != .off }
  }

  public struct NeededKey: Hashable, Sendable, Identifiable {
    /// The variable name: for navigation only.
    public var key: String
    /// What to show.
    public var label: String
    public var id: String { key }
    public init(key: String, label: String = "") { self.key = key; self.label = KeyNames.name(key: key, label: label) }
  }

  public init(id: String, title: String, blurb: String = "", kind: Kind, state: State, detail: String = "", needs: [String] = [],
              needsKeys: [NeededKey]? = nil, module: Module? = nil, accounts: [Account] = [], login: ConnectLogin? = nil, history: History? = nil,
              phones: [WhatsAppPhone]? = nil) {
    // The server's detail in words even when it names a key by its variable ("Needs WHATSAPP_DECRYPTION_KEY").
    let labelled = needsKeys ?? needs.map { NeededKey(key: $0) }
    let names = Dictionary(labelled.map { ($0.key, $0.label) }, uniquingKeysWith: { a, _ in a })
    self.id = id; self.title = title; self.blurb = blurb; self.kind = kind; self.state = state
    self.detail = KeyNames.words(in: detail) { names[$0] ?? KeyNames.name(key: $0) }
    self.needs = needs; self.needsKeys = labelled
    self.module = module; self.accounts = accounts; self.login = login; self.history = history; self.phones = phones
  }

  init?(_ j: J) {
    guard let id = j["id"].str else { return nil }
    let kind = Kind(rawValue: j["kind"].string) ?? Connection.defaultKind(id)
    let m = j["module"]
    self.init(id: id, title: j["title"].str ?? id, blurb: j["blurb"].string, kind: kind,
              state: State(rawValue: j["state"].string) ?? .off, detail: j["detail"].string,
              needs: j["needs"].array.compactMap(\.str),
              needsKeys: j["needsKeys"].v is [Any] ? j["needsKeys"].array.compactMap { k in k["key"].str.map { NeededKey(key: $0, label: k["label"].string) } } : nil,
              module: m["name"].str.map { Module(name: $0, on: m["on"].bool ?? false) },
              accounts: j["accounts"].array.compactMap { a in
                let label = a["label"].string, email = a["email"].string
                return label.isEmpty && email.isEmpty ? nil : Account(label: label, email: email)
              },
              login: ConnectLogin(j["login"]), history: History(j["history"]),
              phones: j["phones"].v is [Any] ? j["phones"].array.compactMap(WhatsAppPhone.init) : nil)
  }

  /// The contract's kinds, for an answer that leaves `kind` out.
  static func defaultKind(_ id: String) -> Kind {
    switch id {
    case "bot": .token
    case "meetings", "tailnet": .toggle
    default: .signin
    }
  }

  /// Still moving: the page polls quickly.
  public var moving: Bool { state == .switching || (login.map { !$0.finished } ?? false) }
}

/// One of his WhatsApp phones (`Phone`, in WHATSAPP_NUMBERS's order): the Google account its backup goes to and whether
/// the importer is signed in to it, whether it is a WhatsApp Business number, and its backup key. The first is the main
/// phone (the shared key and account). Shown by its last four digits only; the full number is for calls.
public struct WhatsAppPhone: Hashable, Sendable, Identifiable {
  /// Digits with the country code: for calls only, never shown.
  public var number: String
  public var last4: String
  /// The main phone: its account and key are the connection's own.
  public var first: Bool
  /// The Google account it backs up to; [ownEmail]: its own, not the main phone's.
  public var email: String
  public var ownEmail: Bool
  /// The importer has a token for that account.
  public var signedIn: Bool
  public var business: Bool
  /// Its backup key's variable (navigation only), whether one is set for it (its own or the shared one), and whether
  /// that is its own.
  public var key: String
  public var keySet: Bool
  public var ownKey: Bool
  public var id: String { number }

  public init(number: String, first: Bool = false, email: String = "", ownEmail: Bool = false, signedIn: Bool = false, business: Bool = false,
              key: String = "", keySet: Bool = false, ownKey: Bool = false) {
    self.number = number; self.last4 = String(number.suffix(4)); self.first = first; self.email = email; self.ownEmail = ownEmail
    self.signedIn = signedIn; self.business = business; self.key = key; self.keySet = keySet; self.ownKey = ownKey
  }

  init?(_ j: J) {
    guard let n = j["number"].str, ConnectFormat.matches(n, Self.numberPattern) else { return nil }
    let k = j["key"].string
    self.init(number: n, first: j["first"].bool ?? false, email: j["email"].string, ownEmail: j["ownEmail"].bool ?? false,
              signedIn: j["signedIn"].bool ?? false, business: j["business"].bool ?? false,
              key: ConnectFormat.matches(k, Self.keyPattern) ? k : "", keySet: j["keySet"].bool ?? false, ownKey: j["ownKey"].bool ?? false)
  }

  public static let numberPattern = #"^[0-9]{7,15}$"#
  /// The first phone's key, or another's by its number.
  public static let keyPattern = #"^WHATSAPP_DECRYPTION_KEY(_[0-9]{7,15})?$"#

  /// `POST /api/v1/connect/whatsapp/phone`: [email] its own Google account ("" = the main phone's; nil: unchanged),
  /// [business] whether it is a WhatsApp Business number (nil: unchanged).
  public static func settingsBody(number: String, email: String? = nil, business: Bool? = nil) -> [String: Any] {
    var b: [String: Any] = ["number": number]
    if let email { b["email"] = email.trimmingCharacters(in: .whitespaces) }
    if let business { b["business"] = business }
    return b
  }

  /// `POST /api/v1/connect/whatsapp/login` for this phone: the WhatsApp sign-in to the account it backs up to.
  public static func signInBody(number: String, email: String? = nil) -> [String: String] {
    var b = ["number": number]
    if let email, !email.trimmingCharacters(in: .whitespaces).isEmpty { b["email"] = email.trimmingCharacters(in: .whitespaces) }
    return b
  }
}

/// A sign-in, running or just finished (`Login`).
public struct ConnectLogin: Hashable, Sendable {
  public enum State: String, Sendable {
    case starting, openURL = "open_url", qr, password, waiting, done, failed, cancelled
  }
  public var id: String
  public var state: State
  /// One sentence, shown as it is.
  public var message: String
  public var at: TimeInterval?
  /// open_url: where to go (https only).
  public var url: URL?
  public var qr: ConnectQR?
  /// qr, telegram: Telegram's login link (`tg://login?token=…`), the QR code's text: opened on the device Telegram runs
  /// on, Telegram asks to log the server in.
  public var link: URL?
  /// qr: unix seconds; a new code replaces it by itself.
  public var expires: TimeInterval?
  /// password: the account's password hint ("" when none).
  public var hint: String?

  public init(id: String, state: State, message: String = "", at: TimeInterval? = nil, url: URL? = nil, qr: ConnectQR? = nil,
              link: URL? = nil, expires: TimeInterval? = nil, hint: String? = nil) {
    self.id = id; self.state = state; self.message = message; self.at = at; self.url = url; self.qr = qr; self.link = link
    self.expires = expires; self.hint = hint
  }

  init?(_ j: J) {
    guard j.exists, let s = State(rawValue: j["state"].string) else { return nil }
    // Only https leaves the app for a browser or a web view; the bot's t.me link is https too.
    let url = j["url"].str.flatMap(URL.init(string:)).flatMap { $0.scheme?.lowercased() == "https" ? $0 : nil }
    self.init(id: j["id"].string, state: s, message: j["message"].string, at: j["at"].double, url: url, qr: ConnectQR(j["qr"]),
              link: j["link"].str.flatMap(ConnectLogin.telegramLink), expires: j["expires"].double, hint: j["hint"].v == nil ? nil : j["hint"].string)
  }

  public static func parse(_ d: Data) throws -> ConnectLogin {
    guard let l = ConnectLogin(try J.parse(d)) else { throw GatewayError(status: 500, message: "The server's answer could not be read") }
    return l
  }

  /// Telegram's login link as the server checks it (`tg://login?token=` and the token's characters); nil for anything
  /// else, so only that link is ever opened.
  public static func telegramLink(_ s: String) -> URL? {
    guard s.range(of: #"^tg://login\?token=[A-Za-z0-9_=-]{8,512}$"#, options: .regularExpression) != nil else { return nil }
    return URL(string: s)
  }

  /// done, failed and cancelled are final.
  public var finished: Bool { state == .done || state == .failed || state == .cancelled }
}

/// A QR code as the server sends it: its modules row by row, "1" dark, no quiet zone.
public struct ConnectQR: Hashable, Sendable {
  public var rows: [String]
  /// [row][column], true = dark.
  public var modules: [[Bool]]
  public var size: Int { modules.count }

  /// nil unless it is a square of "0" and "1" (21 to 177 modules a side, as QR codes are).
  public init?(rows: [String]) {
    let n = rows.count
    guard (21...177).contains(n), rows.allSatisfy({ $0.count == n && $0.allSatisfy { $0 == "0" || $0 == "1" } }) else { return nil }
    self.rows = rows
    modules = rows.map { $0.map { $0 == "1" } }
  }

  init?(_ j: J) {
    guard j.exists else { return nil }
    let rows = j["rows"].array.compactMap { $0.v as? String }
    if let size = j["size"].int, size != rows.count { return nil }
    self.init(rows: rows)
  }
}

/// `GET /api/v1/connect`.
public struct Connections: Hashable, Sendable {
  public struct Busy: Hashable, Sendable {
    public var id: String
    public var message: String
    public var at: TimeInterval?
    public init(id: String, message: String, at: TimeInterval? = nil) { self.id = id; self.message = message; self.at = at }
  }
  public var connections: [Connection]
  /// A switch is running (one at a time).
  public var busy: Busy?
  /// The connectors beyond the six and his own MCP servers (`more`); nil from a server older than them: no catalog
  /// beyond the six, no MCP server of his own.
  public var more: MoreConnections?
  /// The one extension standard's fields (Extensions.swift); nil from a server older than them: the fields above are
  /// all there is.
  public var extensions: Extensions?

  public init(connections: [Connection], busy: Busy? = nil, more: MoreConnections? = nil, extensions: Extensions? = nil) {
    self.connections = connections; self.busy = busy; self.more = more; self.extensions = extensions
  }

  /// The contract's order, whatever the server's: google, whatsapp, telegram, bot, meetings, tailnet; ids this app
  /// does not know yet come after them.
  public static let order = ["google", "whatsapp", "telegram", "bot", "meetings", "tailnet"]

  public static func parse(_ d: Data) throws -> Connections {
    let j = try J.parse(d)
    guard let list = j["connections"].v as? [Any] else { throw GatewayError(status: 500, message: "The server's answer could not be read") }
    let all = list.map(J.init).compactMap(Connection.init)
    let known = order.compactMap { id in all.first { $0.id == id } }
    let b = j["busy"]
    return Connections(connections: known + all.filter { !order.contains($0.id) },
                       busy: b["id"].str.map { Busy(id: $0, message: b["message"].string, at: b["at"].double) },
                       more: MoreConnections(j["more"]), extensions: Extensions.parse(j))
  }

  public subscript(_ id: String) -> Connection? { connections.first { $0.id == id } }

  /// GET /api/v1/connect's answer as this device keeps it (ConnectCache, ResponseCache): every sign-in under way
  /// dropped, a connection's `login` (its QR code, Telegram login link, address to open, hint) and an extension's
  /// `signin.login` (its address, code, device link, state): they are secrets and stale by the next launch. His own MCP
  /// servers keep their `host` only, never `url` (a copy drawn from it shows `https://<host>/`). An answer
  /// that is not a JSON object is kept as it is (it does not parse either way).
  public static func withoutSignIns(_ d: Data) -> Data {
    guard var o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else { return d }
    var changed = false
    if let list = o["connections"] as? [Any] {
      o["connections"] = list.map { item -> Any in
        guard var c = item as? [String: Any], c["login"] != nil else { return item }
        c["login"] = nil
        changed = true
        return c
      }
    }
    if let list = o["extensions"] as? [Any] {
      o["extensions"] = list.map { item -> Any in
        guard var e = item as? [String: Any], var s = e["signin"] as? [String: Any], s["login"] != nil else { return item }
        s["login"] = nil
        e["signin"] = s
        changed = true
        return e
      }
    }
    // A one-time owner ticket can be present in both representations of the account control.
    func stripTicket(_ list: [Any]) -> [Any] {
      list.map { item -> Any in
        guard var entry = item as? [String: Any], entry["id"] as? String == AIAccount.controlID, entry["link"] != nil else { return item }
        entry["link"] = nil
        changed = true
        return entry
      }
    }
    if let list = o["extensions"] as? [Any] { o["extensions"] = stripTicket(list) }
    if var more = o["more"] as? [String: Any], let list = more["connectors"] as? [Any] {
      more["connectors"] = stripTicket(list)
      o["more"] = more
    }
    // His own MCP servers: the host only. The server shows a short path as it is, and a short segment could be a key.
    if var more = o["more"] as? [String: Any], let list = more["custom"] as? [Any] {
      more["custom"] = list.map { item -> Any in
        guard var c = item as? [String: Any], let url = c["url"] else { return item }
        // The host the list shows for it, as CustomServer reads a full answer (a blank host: the address's), so a
        // kept copy draws the same line as the answer it was kept from.
        let j = J(c)
        c["host"] = j["host"].str ?? URL(string: j["url"].string)?.host ?? ""
        c["url"] = nil
        changed = true
        return c
      }
      o["more"] = more
    }
    guard changed else { return d }
    return (try? JSONSerialization.data(withJSONObject: o)) ?? Data("{}".utf8)
  }
}

// MARK: - What he types, checked before it is sent

public enum ConnectFormat {
  /// A Google account's nickname: as Settings ▸ Secrets labels (SecretsLabel).
  public static let labelPattern = SecretsLabel.pattern
  /// The token @BotFather gives.
  public static let botTokenPattern = #"^\d{5,12}:[A-Za-z0-9_-]{30,}$"#
  /// WhatsApp numbers as the server takes them: digits with the country code, several separated by one space.
  public static let numbersPattern = #"^\d{7,15}( \d{7,15})*$"#

  public static func matches(_ s: String, _ pattern: String) -> Bool { s.range(of: pattern, options: .regularExpression) != nil }

  /// The pasted token without the spaces and line breaks a copy brings along.
  public static func botToken(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines) }
  public static func validBotToken(_ s: String) -> Bool { matches(botToken(s), botTokenPattern) }

  /// "+44 7700 900123, +7 916 123-45-67" → "447700900123 79161234567": numbers are separated by commas, semicolons
  /// or new lines; inside one, anything but digits (+, spaces, dashes, brackets) is dropped. nil when one of them is
  /// not 7 to 15 digits, or there is none.
  public static func numbers(_ s: String) -> String? {
    let parts = s.components(separatedBy: CharacterSet(charactersIn: ",;\n"))
      .map { String($0.filter(\.isASCII).filter(\.isNumber)) }
      .filter { !$0.isEmpty }
    let out = parts.joined(separator: " ")
    return !parts.isEmpty && matches(out, numbersPattern) ? out : nil
  }

  /// The WhatsApp backup's key as he pastes or types it: its 64 characters (hex: 0-9 and a-f, in either case), in
  /// groups with spaces, dashes or line breaks between them as WhatsApp shows and a copy brings them. Anything else in
  /// it (other letters, other signs) is not a key.
  public enum WhatsAppKey: Equatable, Sendable {
    case empty
    /// Exactly 64 hex characters: the key, lower-case and without the separators (as the server saves it).
    case key(String)
    /// Only hex characters and separators, but not 64 of them.
    case characters(Int)
    /// Something else than hex characters and separators.
    case notAKey

    public init(_ s: String) {
      guard !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { self = .empty; return }
      let separators = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "-\u{2010}\u{2011}\u{2012}\u{2013}\u{2014}"))
      let hex = CharacterSet(charactersIn: "0123456789abcdefABCDEF")
      guard s.unicodeScalars.allSatisfy({ hex.contains($0) || separators.contains($0) }) else { self = .notAKey; return }
      let key = String(s.unicodeScalars.filter { hex.contains($0) }.map(Character.init)).lowercased()
      self = key.count == 64 ? .key(key) : .characters(key.count)
    }

    /// The 64 characters, lower-case, when it is the key.
    public var value: String? { if case .key(let k) = self { k } else { nil } }
  }

  /// The pattern the server gives the apps for the key: 64 hex characters, with spaces, dashes or line breaks.
  public static let whatsAppKeyPattern = #"^[\s-]*(?:[0-9A-Fa-f][\s-]*){64}$"#
  /// The server's hint beside that pattern.
  public static let whatsAppKeyHint = "64 characters, 0-9 and a-f"

  /// A WhatsApp backup key's variable: the first phone's, or a further phone's by its number.
  public static func isWhatsAppKey(_ key: String) -> Bool {
    key == "WHATSAPP_DECRYPTION_KEY" || matches(key, #"^WHATSAPP_DECRYPTION_KEY_[0-9]{7,15}$"#)
  }

  /// A value as it is checked and sent: a WhatsApp backup key's hex characters, lower-case, without the separators of
  /// WhatsApp's groups (which Settings ▸ Secrets would otherwise refuse as line breaks), so a short one reads as not
  /// 64; anything else as it is.
  public static func secretValue(key: String, _ value: String) -> String {
    guard isWhatsAppKey(key) else { return value }
    switch WhatsAppKey(value) {
    case .key, .characters: return String(value.unicodeScalars.filter { $0.properties.isASCIIHexDigit }.map(Character.init)).lowercased()
    case .empty, .notAKey: return value
    }
  }

  public static func validEmail(_ s: String) -> Bool {
    matches(s.trimmingCharacters(in: .whitespaces), #"^[^@\s]+@[^@\s]+\.[^@\s]+$"#)
  }
}

// MARK: - Errors

/// What went wrong with a call, as the page acts on it (docs/API.md "Connections", error codes). `message` is the
/// server's own sentence: shown as it is.
public enum ConnectProblem: Hashable, Sendable {
  /// 501 not_enabled / 403 owner_only: the tab is hidden.
  case unavailable
  /// 400 needs_keys: set these first.
  case needsKeys(String, [String])
  /// 409 busy: another switch is running.
  case busy(String)
  /// connector_error, connector_unreachable, offline: try again later.
  case tryLater(String)
  /// 401: the session ended.
  case signedOut(String)
  /// bad_request, wrong_state, unknown, no_login and the rest.
  case failed(String)

  public init(_ e: Error) {
    guard let g = e as? GatewayError else { self = .failed(PlainReason.of(e)); return }
    let body = g.body.flatMap { try? J.parse($0) }
    let code = body?["code"].str ?? ""
    let m = g.message
    switch (g.status, code) {
    case (0, _): self = .tryLater(m)
    case (501, _), (403, "owner_only"): self = .unavailable
    case (_, "needs_keys"): self = .needsKeys(m, body?["needs"].array.compactMap(\.str) ?? [])
    case (409, "busy"): self = .busy(m)
    case (502, _), (503, _), (504, _): self = .tryLater(m)
    case (401, _): self = .signedOut(m)
    default: self = .failed(m)
    }
  }

  public var message: String {
    switch self {
    case .unavailable: String(localized: "Connections are not available on this server.")
    // The server's words; a key named by its variable in them is put in words (an older server's "Set X first").
    case .needsKeys(let m, _), .busy(let m), .tryLater(let m), .signedOut(let m), .failed(let m): KeyNames.words(in: m)
    }
  }
}

// MARK: - Calls

public extension SectionsBackend {
  func connections() async throws -> Connections { try Connections.parse(try await connectionsData()) }

  /// The list as the server sent it (what ConnectCache keeps).
  func connectionsData() async throws -> Data { try await sectionsData("GET", "api/v1/connect", query: [], body: nil) }

  /// Switches the connection's module on or off; answers the connection (`switching` while it runs).
  func setConnectModule(_ id: String, on: Bool) async throws -> Connection {
    let d = try await sectionsData("PUT", "api/v1/connect/\(Self.connectId(id))/module", query: [], body: JSONBody.data(["on": on]))
    guard let c = Connection(try J.parse(d)) else { throw GatewayError(status: 500, message: "The server's answer could not be read") }
    return c
  }

  /// Starts a sign-in: [body] per connection (google `{label, redirectUri}`, whatsapp `{email, numbers}`, bot `{token}`,
  /// telegram `{}`: its QR code and login link, never a phone number; tailnet `{}`).
  func startConnectLogin(_ id: String, _ body: [String: String] = [:]) async throws -> ConnectLogin {
    try ConnectLogin.parse(try await sectionsData("POST", "api/v1/connect/\(Self.connectId(id))/login", query: [], body: JSONBody.data(body)))
  }

  func connectLogin(_ id: String) async throws -> ConnectLogin {
    try ConnectLogin.parse(try await sectionsData("GET", "api/v1/connect/\(Self.connectId(id))/login", query: [], body: nil))
  }

  func cancelConnectLogin(_ id: String) async throws -> ConnectLogin {
    try ConnectLogin.parse(try await sectionsData("DELETE", "api/v1/connect/\(Self.connectId(id))/login", query: [], body: nil))
  }

  /// Google's redirect: its `state` and `code`.
  func sendGoogleCode(state: String, code: String) async throws -> ConnectLogin {
    try ConnectLogin.parse(try await sectionsData("POST", "api/v1/connect/google/code", query: [], body: JSONBody.data(["state": state, "code": code])))
  }

  /// The `oauth_token` cookie Google set in the WhatsApp sign-in's web view.
  func sendWhatsAppToken(_ token: String) async throws -> ConnectLogin {
    try ConnectLogin.parse(try await sectionsData("POST", "api/v1/connect/whatsapp/token", query: [], body: JSONBody.data(["token": token])))
  }

  /// A WhatsApp phone's own Google account and Business switch ([body]: WhatsAppPhone.settingsBody); answers every phone.
  func setWhatsAppPhone(_ body: [String: Any]) async throws -> [WhatsAppPhone] {
    let j = try J.parse(try await sectionsData("POST", "api/v1/connect/whatsapp/phone", query: [], body: JSONBody.data(body)))
    guard j["phones"].v is [Any] else { throw GatewayError(status: 500, message: "The server's answer could not be read") }
    return j["phones"].array.compactMap(WhatsAppPhone.init)
  }

  /// The Telegram account's cloud password: the one thing its sign-in asks for, when the account has one.
  func sendTelegramPassword(_ password: String) async throws -> ConnectLogin {
    try ConnectLogin.parse(try await sectionsData("POST", "api/v1/connect/telegram/password", query: [], body: JSONBody.data(["password": password])))
  }

  /// Ids only ever go into a path as lowercase letters.
  private static func connectId(_ id: String) -> String { String(id.lowercased().filter { $0.isASCII && $0.isLetter }) }
}

// MARK: - The page's state

/// Settings ▸ Connections: the six connections, polled while the page is open, the module switches (at once on the
/// screen, put back when the server refuses) and the sign-in each sheet follows.
@MainActor @Observable
public final class ConnectionsModel {
  public internal(set) var list: Connections? { didSet { Extensions.remember(list?.extensions) } }
  /// Why the list could not be read (nil while it loads or when it did).
  public private(set) var loadProblem: ConnectProblem?
  /// The sign-ins followed here, by connection: fresher than the list's `login`.
  public private(set) var logins: [String: ConnectLogin] = [:]
  /// What the server said when a switch or a sign-in was refused, by connection.
  public var errors: [String: String] = [:]
  /// Switches sent and not answered yet.
  public private(set) var sending: Set<String> = []
  /// More connectors (ConnectMore.swift): calls on their way, by `moreKey` / `customKey`.
  public private(set) var working: Set<String> = []
  /// What went through, said once, by key (a module's Restart: `restartKey`).
  public internal(set) var notes: [String: String] = [:]
  /// A connector's answer while it waits for more from him (its new fields), by id.
  public private(set) var moreAnswers: [String: MoreConnector] = [:]
  /// Connectors whose sign-in page is open in the browser: the list is read fast until the server's callback has
  /// connected them, failed, or the page's 10 minutes are over. By id: when it opened.
  public internal(set) var browsing: [String: Date] = [:]

  /// Where the list on screen comes from: nothing yet, the catalog this app ships (no states), the last answer kept on
  /// this Mac, or the server in this run.
  public enum Source: Sendable { case none, bundled, cached, server }
  public private(set) var source: Source = .none
  /// Polling gave up after failing several times in a row: the page says so and offers Try Again.
  public private(set) var stalled = false
  /// The server's last answer in this visit of the page was read (a read-only row's state is shown only then): false
  /// before it, after a failed look, and once the page is left (`stop`), until a look asked after that answers.
  public private(set) var confirmed = false
  /// The page's visit, bumped when it is left: an answer to a look asked before that confirms nothing.
  @ObservationIgnored private var visit = 0

  @ObservationIgnored public let backend: SectionsBackend
  /// Between two looks while something moves (a switch, a sign-in), and while nothing does.
  @ObservationIgnored let fast: Double
  @ObservationIgnored let slow: Double
  @ObservationIgnored let cache: ConnectCache?
  @ObservationIgnored private var following: [String: Task<Void, Never>] = [:]

  /// [cache]: the last answer kept on this Mac, drawn at once and replaced by the server's; [bundled]: without one, the
  /// catalog this app ships (states unknown); [seed]: an answer just read (the first run's step, offered after it).
  public init(backend: SectionsBackend, fast: Double = 1.5, slow: Double = 10, cache: ConnectCache? = nil, bundled: Bool = false,
              seed: Connections? = nil) {
    self.backend = backend; self.fast = fast; self.slow = slow; self.cache = cache
    if let seed {
      list = seed; source = .server; confirmed = true
    } else if let d = cache?.read(), let l = try? Connections.parse(d) {
      list = l; source = .cached
    } else if bundled {
      list = .bundled; source = .bundled
    }
    // (didSet does not run in init) A new model is a new server's or a new session's: what it has, or nothing.
    Extensions.remember(list?.extensions)
  }

  public var unavailable: Bool { loadProblem == .unavailable }

  /// The states on screen are the server's (from this run, or kept from the last): false for the shipped catalog,
  /// whose rows say "Checking…" and offer nothing yet.
  public var known: Bool { source == .cached || source == .server }

  /// The server could not be reached (offline, or it is down): what is on screen is the last list known.
  public var offline: Bool { if case .tryLater = loadProblem { true } else { false } }

  public subscript(_ id: String) -> Connection? { list?[id] }

  /// The sign-in of [id] as last seen: the one followed here, else the list's.
  public func login(_ id: String) -> ConnectLogin? { logins[id] ?? list?[id]?.login }

  /// Anything moving: poll fast.
  public var moving: Bool {
    list?.busy != nil || (list?.connections.contains(where: \.moving) ?? false) || logins.values.contains { !$0.finished } || !browsing.isEmpty
      || (list?.extensions?.moving ?? false)
  }

  public func load() async {
    let asked = visit
    do {
      let d = try await backend.connectionsData()
      let l = try Connections.parse(d)
      cache?.write(d)
      source = .server
      if asked == visit { confirmed = true }
      // A switch on its way keeps what the page shows until the server answers it.
      var shown = l
      for id in sending { if let c = list?[id], let i = shown.connections.firstIndex(where: { $0.id == id }) { shown.connections[i] = c } }
      list = shown
      // A connector no longer waiting for him (connected, or given up on elsewhere): its sheet starts over.
      for id in moreAnswers.keys where l.more?[id]?.state != .waiting { moreAnswers[id] = nil }
      // Signed in through the browser: connected (or failed) now.
      for (id, at) in browsing where Date().timeIntervalSince(at) > 600
        || (l.more?[id].map { ($0.state == .connected && !$0.needsSignin) || $0.state == .failed } ?? true) { browsing[id] = nil }
      loadProblem = nil
    } catch {
      loadProblem = ConnectProblem(error)
      if asked == visit { confirmed = false }
    }
  }

  /// Reads the list while the page is open: every [fast] seconds while something moves, else every [slow]. Three
  /// failures in a row stop it (`stalled`): the page says why and offers Try Again, which polls again.
  public func poll() async {
    var failures = 0
    stalled = false
    while !Task.isCancelled {
      await load()
      if unavailable { return }
      failures = loadProblem == nil ? 0 : failures + 1
      if failures >= Self.giveUpAfter { stalled = true; return }
      let wait = moving ? fast : slow
      try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
    }
  }

  /// The module switch: shown at once, sent, and put back with the server's words when it refuses.
  static let giveUpAfter = 3

  /// Bumped by Try Again: the page's polling task (`.task(id: round)`) starts over.
  public private(set) var round = 0
  public func retry() { stalled = false; loadProblem = nil; round += 1 }

  public func setModule(_ id: String, on: Bool) async {
    guard var list, let i = list.connections.firstIndex(where: { $0.id == id }), list.connections[i].module != nil else { return }
    let before = list.connections[i]
    list.connections[i].module?.on = on
    list.connections[i].state = .switching
    self.list = list
    errors[id] = nil
    sending.insert(id)
    do {
      let c = try await backend.setConnectModule(id, on: on)
      replace(c)
      sending.remove(id)
      await load()
    } catch {
      if let j = self.list?.connections.firstIndex(where: { $0.id == id }) { self.list?.connections[j] = before }
      errors[id] = ConnectProblem(error).message
      sending.remove(id)
    }
  }

  func begin(_ key: String) { working.insert(key) }
  func end(_ key: String) { working.remove(key) }

  /// A connector's answer: in the list at once, and kept for its sheet while it waits for more.
  func take(_ c: MoreConnector) {
    moreAnswers[c.id] = c.state == .waiting ? c : nil
    guard let i = list?.more?.connectors.firstIndex(where: { $0.id == c.id }) else { return }
    list?.more?.connectors[i] = c
  }

  /// Forgets a connector's waiting answer (its sheet closed): the next Connect starts with its first fields.
  public func forgetAnswer(_ id: String) { moreAnswers[id] = nil }

  private func replace(_ c: Connection) {
    guard let i = list?.connections.firstIndex(where: { $0.id == c.id }) else { return }
    list?.connections[i] = c
  }

  /// Starts [id]'s sign-in and follows it until it is final.
  @discardableResult
  public func start(_ id: String, _ body: [String: String] = [:]) async -> ConnectLogin? {
    let backend = backend
    return await start(id) { try await backend.startConnectLogin(id, body) }
  }

  /// Starts [id]'s sign-in with [call] (a body that is not only text: the Google setup's parts and switches) and
  /// follows it until it is final.
  @discardableResult
  public func start(_ id: String, with call: () async throws -> ConnectLogin) async -> ConnectLogin? {
    errors[id] = nil
    unfollow(id)
    logins[id] = nil
    do {
      let l = try await call()
      logins[id] = l
      follow(id)
      return l
    } catch {
      errors[id] = ConnectProblem(error).message
      return nil
    }
  }

  /// Follows the sign-in already running for [id] (one a sheet opened on).
  public func follow(_ id: String) {
    following[id]?.cancel()
    following[id] = Task { [weak self] in
      guard let self else { return }
      while !Task.isCancelled {
        try? await Task.sleep(nanoseconds: UInt64(fast * 1_000_000_000))
        guard !Task.isCancelled else { return }
        do {
          let l = try await backend.connectLogin(id)
          // Unfollowed while asking (a cancel, a new sign-in): this answer is stale.
          guard !Task.isCancelled else { return }
          logins[id] = l
          if l.finished { await load(); return }
        } catch {
          let p = ConnectProblem(error)
          if case .tryLater = p { continue }
          errors[id] = p.message
          return
        }
      }
    }
  }

  /// [id]'s sign-in once it has a page to open (a sign-in switches its module on first, `starting`, up to a few
  /// minutes the first time), or once it is over; nil when the wait was cancelled or the sign-in is not followed.
  public func page(_ id: String) async -> ConnectLogin? {
    while !Task.isCancelled {
      guard let l = logins[id] else { return nil }
      if l.url != nil || l.finished { return l }
      if following[id] == nil { follow(id) }
      try? await Task.sleep(nanoseconds: 250_000_000)
    }
    return nil
  }

  /// Stops following [id]'s sign-in here (its sheet closed); the server's own goes on.
  public func unfollow(_ id: String) { following[id]?.cancel(); following[id] = nil }

  /// Cancels [id]'s sign-in on the server.
  public func cancel(_ id: String) async {
    unfollow(id)
    if let l = try? await backend.cancelConnectLogin(id) { logins[id] = l }
    await load()
  }

  /// An answer to a sign-in (a code, a token, a password): taken as the new state and followed.
  public func answer(_ id: String, _ send: () async throws -> ConnectLogin) async {
    errors[id] = nil
    do {
      logins[id] = try await send()
      follow(id)
    } catch {
      errors[id] = ConnectProblem(error).message
    }
  }

  /// The key of a WhatsApp phone's call in `working` and `errors`.
  public static func phoneKey(_ number: String) -> String { "whatsapp-phone-" + number }

  /// A WhatsApp phone's own Google account ([email], "" = the main phone's) or Business switch: shown at once, sent,
  /// and put back with the server's words when it refuses.
  public func setPhone(_ number: String, email: String? = nil, business: Bool? = nil) async {
    let key = Self.phoneKey(number)
    guard !working.contains(key), let w = list?.connections.firstIndex(where: { $0.id == "whatsapp" }) else { return }
    let before = list?.connections[w].phones
    if let business, let p = before?.firstIndex(where: { $0.number == number }) { list?.connections[w].phones?[p].business = business }
    errors[key] = nil
    begin(key)
    defer { end(key) }
    do {
      let phones = try await backend.setWhatsAppPhone(WhatsAppPhone.settingsBody(number: number, email: email, business: business))
      if let i = list?.connections.firstIndex(where: { $0.id == "whatsapp" }) { list?.connections[i].phones = phones }
    } catch {
      if let i = list?.connections.firstIndex(where: { $0.id == "whatsapp" }) { list?.connections[i].phones = before }
      errors[key] = ConnectProblem(error).message
    }
  }

  /// Forgets a finished sign-in, so the sheet opens on its form again.
  public func clearLogin(_ id: String) { if logins[id]?.finished == true || logins[id] == nil { logins[id] = nil } }

  /// The page went away.
  public func stop() {
    for t in following.values { t.cancel() }
    following = [:]
    // Left: nothing is confirmed until a look asked after this answers.
    visit += 1
    confirmed = false
  }
}
