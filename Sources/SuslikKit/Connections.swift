import Foundation
import Observation

// feature: connect.list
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

  public struct NeededKey: Hashable, Sendable, Identifiable {
    /// The variable name: for navigation only.
    public var key: String
    /// What to show.
    public var label: String
    public var id: String { key }
    public init(key: String, label: String = "") { self.key = key; self.label = KeyNames.name(key: key, label: label) }
  }

  public init(id: String, title: String, blurb: String = "", kind: Kind, state: State, detail: String = "", needs: [String] = [],
              needsKeys: [NeededKey]? = nil, module: Module? = nil, accounts: [Account] = [], login: ConnectLogin? = nil) {
    // The server's detail in words even when it names a key by its variable ("Needs WHATSAPP_DECRYPTION_KEY").
    let labelled = needsKeys ?? needs.map { NeededKey(key: $0) }
    let names = Dictionary(labelled.map { ($0.key, $0.label) }, uniquingKeysWith: { a, _ in a })
    self.id = id; self.title = title; self.blurb = blurb; self.kind = kind; self.state = state
    self.detail = KeyNames.words(in: detail) { names[$0] ?? KeyNames.name(key: $0) }
    self.needs = needs; self.needsKeys = labelled
    self.module = module; self.accounts = accounts; self.login = login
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
              login: ConnectLogin(j["login"]))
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

/// A sign-in, running or just finished (`Login`).
public struct ConnectLogin: Hashable, Sendable {
  public enum State: String, Sendable {
    case starting, openURL = "open_url", qr, code, password, waiting, done, failed, cancelled
  }
  public var id: String
  public var state: State
  /// One sentence, shown as it is.
  public var message: String
  public var at: TimeInterval?
  /// open_url: where to go (https only).
  public var url: URL?
  public var qr: ConnectQR?
  /// qr: unix seconds; a new code replaces it by itself.
  public var expires: TimeInterval?
  /// password: the account's password hint ("" when none).
  public var hint: String?

  public init(id: String, state: State, message: String = "", at: TimeInterval? = nil, url: URL? = nil, qr: ConnectQR? = nil,
              expires: TimeInterval? = nil, hint: String? = nil) {
    self.id = id; self.state = state; self.message = message; self.at = at; self.url = url; self.qr = qr; self.expires = expires; self.hint = hint
  }

  init?(_ j: J) {
    guard j.exists, let s = State(rawValue: j["state"].string) else { return nil }
    // Only https leaves the app for a browser or a web view; the bot's t.me link is https too.
    let url = j["url"].str.flatMap(URL.init(string:)).flatMap { $0.scheme?.lowercased() == "https" ? $0 : nil }
    self.init(id: j["id"].string, state: s, message: j["message"].string, at: j["at"].double, url: url, qr: ConnectQR(j["qr"]),
              expires: j["expires"].double, hint: j["hint"].v == nil ? nil : j["hint"].string)
  }

  public static func parse(_ d: Data) throws -> ConnectLogin {
    guard let l = ConnectLogin(try J.parse(d)) else { throw GatewayError(status: 500, message: "The server's answer could not be read") }
    return l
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

  public init(connections: [Connection], busy: Busy? = nil) { self.connections = connections; self.busy = busy }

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
                       busy: b["id"].str.map { Busy(id: $0, message: b["message"].string, at: b["at"].double) })
  }

  public subscript(_ id: String) -> Connection? { connections.first { $0.id == id } }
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

  // feature: connect.telegram
  /// A phone number for Telegram's sign-in as he types it ("+44 7700 900123", "+7 (916) 123-45-67"): "+" and its
  /// digits, nil unless it has 7 to 15 digits and nothing but spaces, dashes, dots and brackets between them.
  public static func telegramPhone(_ s: String) -> String? {
    let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
    guard t.allSatisfy({ ($0.isASCII && $0.isNumber) || " -.()+".contains($0) }), t.filter({ $0 == "+" }).count <= 1,
          !t.contains("+") || t.hasPrefix("+") else { return nil }
    let digits = t.filter { $0.isASCII && $0.isNumber }
    return (7...15).contains(digits.count) ? "+" + digits : nil
  }

  /// The login code Telegram sent, from what he typed or pasted ("12345", "Login code: 12345. Do not give this
  /// code to anyone…"): the first run of 5 or 6 digits, alone (not part of a longer number); nil when there is none.
  public static func telegramCode(_ s: String) -> String? {
    var runs: [String] = [], run = ""
    for ch in s + " " {
      if ch.isASCII && ch.isNumber { run.append(ch) } else { if !run.isEmpty { runs.append(run) }; run = "" }
    }
    return runs.first { (5...6).contains($0.count) }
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
    guard let g = e as? GatewayError else { self = .failed(e.localizedDescription); return }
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
  func connections() async throws -> Connections { try Connections.parse(try await sectionsData("GET", "api/v1/connect", query: [], body: nil)) }

  /// Switches the connection's module on or off; answers the connection (`switching` while it runs).
  func setConnectModule(_ id: String, on: Bool) async throws -> Connection {
    let d = try await sectionsData("PUT", "api/v1/connect/\(Self.connectId(id))/module", query: [], body: JSONBody.data(["on": on]))
    guard let c = Connection(try J.parse(d)) else { throw GatewayError(status: 500, message: "The server's answer could not be read") }
    return c
  }

  /// Starts a sign-in: [body] per connection (google `{label, redirectUri}`, whatsapp `{email, numbers}`, bot `{token}`,
  /// telegram `{}` for the QR code or `{method: "phone", phone}`, tailnet `{}`).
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

  /// The login code Telegram sent to the Telegram app or by SMS (its digits).
  func sendTelegramCode(_ code: String) async throws -> ConnectLogin {
    try ConnectLogin.parse(try await sectionsData("POST", "api/v1/connect/telegram/code", query: [], body: JSONBody.data(["code": code])))
  }

  /// The Telegram account's two-step password.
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
  public private(set) var list: Connections?
  /// Why the list could not be read (nil while it loads or when it did).
  public private(set) var loadProblem: ConnectProblem?
  /// The sign-ins followed here, by connection: fresher than the list's `login`.
  public private(set) var logins: [String: ConnectLogin] = [:]
  /// What the server said when a switch or a sign-in was refused, by connection.
  public var errors: [String: String] = [:]
  /// Switches sent and not answered yet.
  public private(set) var sending: Set<String> = []

  @ObservationIgnored public let backend: SectionsBackend
  /// Between two looks while something moves (a switch, a sign-in), and while nothing does.
  @ObservationIgnored let fast: Double
  @ObservationIgnored let slow: Double
  @ObservationIgnored private var following: [String: Task<Void, Never>] = [:]

  public init(backend: SectionsBackend, fast: Double = 1.5, slow: Double = 10) {
    self.backend = backend; self.fast = fast; self.slow = slow
  }

  public var unavailable: Bool { loadProblem == .unavailable }

  public subscript(_ id: String) -> Connection? { list?[id] }

  /// The sign-in of [id] as last seen: the one followed here, else the list's.
  public func login(_ id: String) -> ConnectLogin? { logins[id] ?? list?[id]?.login }

  /// Anything moving: poll fast.
  public var moving: Bool {
    list?.busy != nil || (list?.connections.contains(where: \.moving) ?? false) || logins.values.contains { !$0.finished }
  }

  public func load() async {
    do {
      let l = try await backend.connections()
      // A switch on its way keeps what the page shows until the server answers it.
      var shown = l
      for id in sending { if let c = list?[id], let i = shown.connections.firstIndex(where: { $0.id == id }) { shown.connections[i] = c } }
      list = shown
      loadProblem = nil
    } catch {
      loadProblem = ConnectProblem(error)
    }
  }

  /// Reads the list while the page is open: every [fast] seconds while something moves, else every [slow].
  public func poll() async {
    while !Task.isCancelled {
      await load()
      if unavailable { return }
      let wait = moving ? fast : slow
      try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
    }
  }

  /// The module switch: shown at once, sent, and put back with the server's words when it refuses.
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

  private func replace(_ c: Connection) {
    guard let i = list?.connections.firstIndex(where: { $0.id == c.id }) else { return }
    list?.connections[i] = c
  }

  /// Starts [id]'s sign-in and follows it until it is final.
  @discardableResult
  public func start(_ id: String, _ body: [String: String] = [:]) async -> ConnectLogin? {
    errors[id] = nil
    unfollow(id)
    logins[id] = nil
    do {
      let l = try await backend.startConnectLogin(id, body)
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

  /// Forgets a finished sign-in, so the sheet opens on its form again.
  public func clearLogin(_ id: String) { if logins[id]?.finished == true || logins[id] == nil { logins[id] = nil } }

  /// The page went away.
  public func stop() { for t in following.values { t.cancel() }; following = [:] }
}
