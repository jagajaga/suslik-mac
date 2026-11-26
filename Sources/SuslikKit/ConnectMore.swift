import Foundation
import Observation

// feature: connect.list
/// More connectors (docs/API.md "Connections" → "More connectors", jagajaga/suslik): what the server can connect beyond
/// the six connections (Slack, Garmin, Fireflies, flight prices and whatever comes next, drawn from what the server
/// says, so a new one needs no new app), and the owner's own MCP servers on the internet. Like the six, a value typed
/// here (a token, a password, a key) goes into one request and is never kept or logged.

/// `more` of `GET /api/v1/connect`.
public struct MoreConnections: Hashable, Sendable {
  public var connectors: [MoreConnector]
  public var custom: [CustomServer]
  /// His own MCP servers can be added (`customWhy` says why not, otherwise).
  public var customAvailable: Bool
  public var customWhy: String

  public init(connectors: [MoreConnector], custom: [CustomServer] = [], customAvailable: Bool = false, customWhy: String = "") {
    self.connectors = connectors; self.custom = custom; self.customAvailable = customAvailable; self.customWhy = customWhy
  }

  init?(_ j: J) {
    guard j.v is [String: Any] else { return nil }
    self.init(connectors: j["connectors"].array.compactMap(MoreConnector.init), custom: j["custom"].array.compactMap(CustomServer.init),
              customAvailable: j["customAvailable"].bool ?? false, customWhy: j["customWhy"].string)
  }

  public subscript(_ id: String) -> MoreConnector? { connectors.first { $0.id == id } }

  /// The ones he has done something with (connected, waiting for him, failed): Settings ▸ Connections lists these;
  /// the rest are in the catalog.
  public var touched: [MoreConnector] { connectors.filter { $0.state == .connected || $0.state == .waiting || $0.state == .failed || !$0.accounts.isEmpty } }
}

/// One connector of the catalog (`Connector`).
public struct MoreConnector: Hashable, Sendable, Identifiable {
  /// form: Connect asks for `fields`; keys: it needs keys set in Settings ▸ Secrets.
  public enum Kind: String, Sendable { case form, keys }
  public enum State: String, Sendable { case off, connected, waiting, failed, unavailable }

  public struct Account: Hashable, Sendable, Identifiable {
    /// What the server knows it by (Disconnect sends it).
    public var label: String
    /// What to show ("Acme (ann)").
    public var name: String
    public var id: String { label }
    public init(label: String, name: String) { self.label = label; self.name = name }
  }

  /// One input of a connector's form.
  public struct Field: Hashable, Sendable, Identifiable {
    public var name: String
    public var label: String
    /// A secure field, emptied as soon as it is sent.
    public var secret: Bool
    public var placeholder: String
    /// What the server takes ("" = anything but nothing).
    public var pattern: String
    /// Under the field: what the pattern means.
    public var hint: String
    public var id: String { name }

    public init(name: String, label: String, secret: Bool = false, placeholder: String = "", pattern: String = "", hint: String = "") {
      self.name = name; self.label = label; self.secret = secret; self.placeholder = placeholder; self.pattern = pattern; self.hint = hint
    }

    init?(_ j: J) {
      guard let name = j["name"].str else { return nil }
      self.init(name: name, label: j["label"].str ?? name, secret: j["secret"].bool ?? false, placeholder: j["placeholder"].string,
                pattern: j["pattern"].string, hint: j["hint"].string)
    }

    /// What he typed, as it would be sent: a paste's surrounding spaces and line breaks dropped.
    public static func value(_ typed: String) -> String { typed.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// [typed] against the field's pattern: empty, fits, or not (as Settings ▸ Secrets checks a key).
    public func check(_ typed: String) -> SecretFormat { SecretFormat.check(Self.value(typed), pattern: pattern) }
  }

  public struct Link: Hashable, Sendable {
    public var title: String
    /// https only.
    public var url: URL
    public init(title: String, url: URL) { self.title = title; self.url = url }
  }

  public var id: String
  public var title: String
  /// One line: what it adds.
  public var blurb: String
  /// One line: what it can read or do.
  public var reads: String
  public var kind: Kind
  public var state: State
  /// One sentence, shown as it is.
  public var detail: String
  public var accounts: [Account]
  /// Another account can be added while connected (Slack workspaces).
  public var multiple: Bool
  public var fields: [Field]
  public var steps: [String]
  public var link: Link?
  /// kind keys: the keys still missing, for Settings ▸ Secrets.
  public var needsKeys: [Connection.NeededKey]

  public init(id: String, title: String, blurb: String = "", reads: String = "", kind: Kind = .form, state: State = .off, detail: String = "",
              accounts: [Account] = [], multiple: Bool = false, fields: [Field] = [], steps: [String] = [], link: Link? = nil,
              needsKeys: [Connection.NeededKey] = []) {
    let names = Dictionary(needsKeys.map { ($0.key, $0.label) }, uniquingKeysWith: { a, _ in a })
    self.id = id; self.title = title; self.blurb = blurb; self.reads = reads; self.kind = kind; self.state = state
    self.detail = KeyNames.words(in: detail) { names[$0] ?? KeyNames.name(key: $0) }
    self.accounts = accounts; self.multiple = multiple; self.fields = fields; self.steps = steps; self.link = link; self.needsKeys = needsKeys
  }

  init?(_ j: J) {
    guard let id = j["id"].str else { return nil }
    let fields = j["fields"].array.compactMap(Field.init)
    // A kind this app does not know yet: a form when it asks for something, else keys.
    let kind = Kind(rawValue: j["kind"].string) ?? (fields.isEmpty ? .keys : .form)
    let link = j["link"]["url"].str.flatMap(URL.init(string:)).flatMap { $0.scheme?.lowercased() == "https" ? $0 : nil }
      .map { Link(title: j["link"]["title"].str ?? $0.host ?? $0.absoluteString, url: $0) }
    self.init(id: id, title: j["title"].str ?? id, blurb: j["blurb"].string, reads: j["reads"].string, kind: kind,
              state: State(rawValue: j["state"].string) ?? .off, detail: j["detail"].string,
              accounts: j["accounts"].array.compactMap { a in
                let label = a["label"].string, name = a["name"].string
                return label.isEmpty && name.isEmpty ? nil : Account(label: label, name: name.isEmpty ? label : name)
              },
              multiple: j["multiple"].bool ?? false, fields: fields, steps: j["steps"].array.compactMap(\.str), link: link,
              needsKeys: j["needsKeys"].array.compactMap { k in k["key"].str.map { Connection.NeededKey(key: $0, label: k["label"].string) } })
  }

  public static func parse(_ d: Data) throws -> MoreConnector {
    guard let c = MoreConnector(try J.parse(d)) else { throw GatewayError(status: 500, message: "The server's answer could not be read") }
    return c
  }

  /// Connect (or connect another account) is offered: a form that is not connected yet, or takes another account.
  public var connectable: Bool {
    kind == .form && !fields.isEmpty && state != .unavailable && (state != .connected || multiple)
  }
}

/// One of his own MCP servers (`Custom`): the header's name only; its value never comes back.
public struct CustomServer: Hashable, Sendable, Identifiable {
  public enum State: String, Sendable { case connected, failed }
  public var id: String
  public var name: String
  public var url: String
  public var host: String
  public var header: String
  public var state: State
  public var detail: String
  public var tools: Int
  public var at: TimeInterval?

  public init(id: String, name: String, url: String, host: String, header: String = "", state: State, detail: String = "", tools: Int = 0, at: TimeInterval? = nil) {
    self.id = id; self.name = name; self.url = url; self.host = host; self.header = header; self.state = state; self.detail = detail
    self.tools = tools; self.at = at
  }

  init?(_ j: J) {
    guard let id = j["id"].str else { return nil }
    let url = j["url"].string
    self.init(id: id, name: j["name"].str ?? id, url: url, host: j["host"].str ?? URL(string: url)?.host ?? url, header: j["header"].string,
              state: State(rawValue: j["state"].string) ?? .failed, detail: j["detail"].string, tools: max(0, j["tools"].int ?? 0),
              at: j["at"].double)
  }

  public static func parse(_ d: Data) throws -> CustomServer {
    guard let c = CustomServer(try J.parse(d)) else { throw GatewayError(status: 500, message: "The server's answer could not be read") }
    return c
  }

  /// The form's checks: a name, an https address with a host, a header name without spaces or a colon.
  public static func validName(_ s: String) -> Bool {
    let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
    return !t.isEmpty && t.count <= 40
  }

  public static func validURL(_ s: String) -> Bool {
    guard let c = URLComponents(string: s.trimmingCharacters(in: .whitespacesAndNewlines)), c.scheme?.lowercased() == "https",
          let host = c.host, !host.isEmpty, c.fragment == nil else { return false }
    return true
  }

  public static func validHeader(_ s: String) -> Bool {
    let t = s.trimmingCharacters(in: .whitespaces)
    return t.isEmpty || t.range(of: #"^[A-Za-z0-9!#$%&'*+.^_`|~-]{1,64}$"#, options: .regularExpression) != nil
  }

  /// The header he gets before he changes it.
  public static let defaultHeader = "Authorization"
}

// MARK: - Calls

public extension SectionsBackend {
  /// Connects [id] with what its form asked for (field name → value); answers the connector (`waiting` with new fields
  /// when it asks for more, as Garmin's emailed code).
  func connectMore(_ id: String, values: [String: String]) async throws -> MoreConnector {
    try MoreConnector.parse(try await sectionsData("POST", "api/v1/connect/more/\(Self.moreId(id))", query: [],
                                                   body: JSONBody.data(["values": values])))
  }

  /// Disconnects [account] of [id] (all of it when nil).
  func disconnectMore(_ id: String, account: String?) async throws -> MoreConnector {
    try MoreConnector.parse(try await sectionsData("DELETE", "api/v1/connect/more/\(Self.moreId(id))",
                                                   query: account.map { [URLQueryItem(name: "account", value: $0)] } ?? [], body: nil))
  }

  /// Adds his own MCP server: the server connects to it and lists its tools first (up to about 45 s).
  func addCustomServer(name: String, url: String, header: String, value: String) async throws -> CustomServer {
    try CustomServer.parse(try await sectionsData("POST", "api/v1/connect/custom", query: [],
                                                  body: JSONBody.data(["name": name, "url": url, "header": header, "value": value])))
  }

  func removeCustomServer(_ id: String) async throws {
    _ = try await sectionsData("DELETE", "api/v1/connect/custom/\(Self.moreId(id))", query: [], body: nil)
  }

  /// Ids only ever go into a path as lowercase letters, digits, - and _.
  private static func moreId(_ id: String) -> String {
    String(id.lowercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") })
  }
}

// MARK: - What the form holds

/// What he typed into a connector's form, by field name, until it is sent: `take` hands the values over once and
/// empties the form (a secret is never kept), `clear` empties it when the sheet goes away.
@MainActor @Observable
public final class ConnectorEntry {
  public private(set) var values: [String: String] = [:]
  public init() {}

  public subscript(_ name: String) -> String {
    get { values[name] ?? "" }
    set { values[name] = newValue }
  }

  /// Every field filled in and as its pattern wants.
  public func ready(_ fields: [MoreConnector.Field]) -> Bool {
    !fields.isEmpty && fields.allSatisfy { $0.check(self[$0.name]) == .ok }
  }

  /// The values to send, trimmed; the form is empty afterwards.
  public func take(_ fields: [MoreConnector.Field]) -> [String: String] {
    let out = Dictionary(fields.map { ($0.name, MoreConnector.Field.value(self[$0.name])) }, uniquingKeysWith: { a, _ in a })
    clear()
    return out
  }

  public func clear() { values = [:] }
}

// MARK: - The page's state

public extension ConnectionsModel {
  /// [id]'s connector as last seen: the last answer to its Connect while it waits for more, else the list's.
  func connector(_ id: String) -> MoreConnector? { moreAnswers[id] ?? list?.more?[id] }

  /// Connect: the values go to the server once; its answer replaces the connector (a `waiting` one keeps its new fields
  /// for the sheet). nil when the server refused (`errors[moreKey(id)]` says why).
  @discardableResult
  func connectMore(_ id: String, values: [String: String]) async -> MoreConnector? {
    let key = Self.moreKey(id)
    errors[key] = nil
    begin(key)
    defer { end(key) }
    do {
      let c = try await backend.connectMore(id, values: values)
      take(c)
      return c
    } catch {
      errors[key] = Self.slowAnswer(error)
      return nil
    }
  }

  /// Disconnect, after his yes.
  func disconnectMore(_ id: String, account: String?) async {
    let key = Self.moreKey(id)
    errors[key] = nil
    begin(key)
    defer { end(key) }
    do { take(try await backend.disconnectMore(id, account: account)) } catch { errors[key] = ConnectProblem(error).message }
  }

  /// Adds his own MCP server; nil when the server refused it (`errors[customKey]`: its sentence, e.g. what the server
  /// answered instead of MCP).
  @discardableResult
  func addCustom(name: String, url: String, header: String, value: String) async -> CustomServer? {
    errors[Self.customKey] = nil
    begin(Self.customKey)
    defer { end(Self.customKey) }
    do {
      let c = try await backend.addCustomServer(name: name, url: url, header: header, value: value)
      await load()
      return c
    } catch {
      errors[Self.customKey] = Self.slowAnswer(error)
      return nil
    }
  }

  func removeCustom(_ id: String) async {
    let key = Self.customKey + "." + id
    errors[key] = nil
    begin(key)
    defer { end(key) }
    do {
      try await backend.removeCustomServer(id)
      await load()
    } catch {
      errors[key] = ConnectProblem(error).message
    }
  }

  /// Why a Connect or an Add did not go through. No answer at all (offline, or the server took longer than the
  /// request may: GatewayClient gives these two minutes and a half) is said plainly, not as the network's own words.
  static func slowAnswer(_ error: Error) -> String {
    if let g = error as? GatewayError, g.status == 0 {
      return String(localized: "No answer from your server. If you are offline, try again when you are back; otherwise it may still finish, so look here again in a minute.")
    }
    return ConnectProblem(error).message
  }

  /// Where a connector's errors and work in progress are kept (apart from the six's ids).
  static func moreKey(_ id: String) -> String { "more." + id }
  static let customKey = "custom"
}
