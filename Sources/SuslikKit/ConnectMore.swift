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
  /// Connectors the assistant (or he) proposed, waiting for his signed approval (spec §5); [] from a server without
  /// the connector framework.
  public var proposals: [ConnectorProposal.Pending]

  public init(connectors: [MoreConnector], custom: [CustomServer] = [], customAvailable: Bool = false, customWhy: String = "",
              proposals: [ConnectorProposal.Pending] = []) {
    self.connectors = connectors; self.custom = custom; self.customAvailable = customAvailable; self.customWhy = customWhy
    self.proposals = proposals
  }

  init?(_ j: J) {
    guard j.v is [String: Any] else { return nil }
    self.init(connectors: j["connectors"].array.compactMap(MoreConnector.init), custom: j["custom"].array.compactMap(CustomServer.init),
              customAvailable: j["customAvailable"].bool ?? false, customWhy: j["customWhy"].string,
              proposals: j["proposals"].array.compactMap(ConnectorProposal.Pending.init))
  }

  public subscript(_ id: String) -> MoreConnector? { connectors.first { $0.id == id } }

  /// The ones he has done something with (connected, waiting for him, failed, his own, switched off, asking to sign
  /// in again): Settings ▸ Connections' "Your Connectors" lists these; the rest are in the catalog.
  public var touched: [MoreConnector] {
    // His add-ons are listed apart ("Your add-ons").
    connectors.filter { $0.addon == nil }.filter {
      $0.state == .connected || $0.state == .waiting || $0.state == .failed || !$0.accounts.isEmpty || $0.source == .custom || $0.needsSignin
        || $0.on == false
    }
  }

  /// The catalog's connectors (everyone's), as the server orders them; his own are apart.
  public var catalog: [MoreConnector] { connectors.filter { $0.source != .custom } }
  /// His own connectors (approved custom definitions); his add-ons are apart.
  public var own: [MoreConnector] { connectors.filter { $0.source == .custom && $0.addon == nil } }
  /// A proposal waiting for him, by id.
  public func proposal(_ id: String) -> ConnectorProposal.Pending? { proposals.first { $0.id == id } }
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

  /// Where a connector comes from (spec §10): the catalog everyone has, or his own approved definition.
  public enum Source: String, Sendable { case catalog, custom }

  /// One way to sign in, in the order the sheet offers them (spec §3 `auth[]`).
  public struct Auth: Hashable, Sendable, Identifiable {
    /// oauth2: the service's sign-in page in the browser; token: a pasted token; form: the connector's fields
    /// (Garmin's email and password); none: nothing to give. A kind this app does not know yet is left out.
    public enum Kind: String, Sendable { case oauth2, token, form, none }
    public var kind: Kind
    /// What the server calls it ("Sign in with Oura", "Use a personal token").
    public var label: String
    /// kind token: its one field (name `token`, secure).
    public var field: Field?
    public var id: String { kind.rawValue }

    public init(kind: Kind, label: String, field: Field? = nil) {
      self.kind = kind; self.label = label
      self.field = kind == .token ? (field ?? Self.tokenField(label: "", pattern: "")) : nil
    }

    init?(_ j: J) {
      guard let kind = Kind(rawValue: j["kind"].string) else { return nil }
      let f = j["field"]
      self.init(kind: kind, label: j["label"].str ?? "",
                field: kind == .token ? Self.tokenField(label: f["label"].string, pattern: f["pattern"].string, placeholder: f["placeholder"].string,
                                                        hint: f["hint"].string) : nil)
    }

    /// The token's secure field: what the server calls it, else "Personal access token".
    static func tokenField(label: String, pattern: String, placeholder: String = "", hint: String = "") -> Field {
      Field(name: "token", label: label.isEmpty ? String(localized: "Personal access token") : label, secret: true, placeholder: placeholder,
            pattern: pattern, hint: hint)
    }
  }

  /// Its memory (spec §8): off until he turns it on; what is in memory, and what is fetched and ready to import.
  public struct Memory: Hashable, Sendable {
    public var on: Bool
    /// Episodes in memory.
    public var episodes: Int
    /// Fetched and ready to import (days, entries), counted by the server.
    public var ready: Int
    public init(on: Bool, episodes: Int = 0, ready: Int = 0) { self.on = on; self.episodes = episodes; self.ready = ready }
    init?(_ j: J) {
      guard j.v is [String: Any] else { return nil }
      self.init(on: j["on"].bool ?? false, episodes: max(0, j["episodes"].int ?? 0), ready: max(0, j["ready"].int ?? 0))
    }
  }

  // feature: connect.modules
  /// A setting the server declares for it (`settings[]`, an instance setting such as GOOGLE_ACTIONS_SEND): a switch is
  /// drawn as one, its value "true" or "false"; other types are not drawn yet.
  public struct Setting: Hashable, Sendable, Identifiable {
    public var key: String
    public var label: String
    public var type: String
    public var value: String
    public var id: String { key }
    public var isSwitch: Bool { type == "switch" }
    public var on: Bool { ["true", "on", "1", "yes"].contains(value.lowercased()) }
    public init(key: String, label: String, type: String = "switch", value: String) {
      self.key = key; self.label = label; self.type = type; self.value = value
    }
    init?(_ j: J) {
      guard let key = j["key"].str, !key.isEmpty else { return nil }
      self.init(key: key, label: j["label"].str ?? key, type: j["type"].string, value: j["value"].str ?? (j["value"].bool.map { $0 ? "true" : "false" } ?? ""))
    }
  }

  /// Its last fetch, in the server's words ("3 requests to api.ouraring.com").
  public struct Run: Hashable, Sendable {
    public var at: TimeInterval?
    public var ok: Bool
    public var message: String
    /// How it ended: a newer server's `state`, `reason` and `result`; an older one's `ok` (RunEnd's one fallback).
    public var end: RunEnd
    public init(at: TimeInterval?, ok: Bool = true, message: String = "", end: RunEnd? = nil) {
      self.at = at; self.ok = ok; self.message = message
      self.end = end ?? RunEnd(state: ok ? .done : .failed, reason: ok || message.isEmpty ? nil : message)
    }
    init?(_ j: J) {
      if let s = j.str { self.init(at: nil, message: s); return }
      guard j.v is [String: Any], j["at"].double != nil || j["message"].str != nil else { return nil }
      let ok = j["ok"].bool ?? true
      self.init(at: j["at"].double, ok: ok, message: j["message"].string, end: RunEnd(j, ok: ok, reason: j["message"].str))
    }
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
  // The connector framework's fields (spec §10); nil / empty / false from an older server.
  public var source: Source?
  public var auth: [Auth]
  /// Switched on (nil: the server does not say; it runs when connected).
  public var on: Bool?
  public var memory: Memory?
  public var lastRun: Run?
  /// Its sign-in expired: he signs in again.
  public var needsSignin: Bool
  /// What it does, in the server's plain words (built from its definition).
  public var summary: ConnectorSummary?
  /// His own connector: the digest of what is installed (`connector.on` signs it).
  public var digest: String
  /// The settings it declares ([] from an older server).
  public var settings: [Setting]
  /// One of his own modules that is on: Restart restarts it on the server (`POST /api/v1/connect/:id/restart`).
  public var restartable: Bool
  /// One of his own modules: its resources, what was done to it and the fixes waiting for him (nil: nothing to show).
  public var care: ModuleCare?
  /// One of his add-ons (ConnectAddons.swift); nil for anything else, and from an older server.
  public var addon: Addon?
  /// Its switches, drawn on/off in its sheet.
  public var switches: [Setting] { settings.filter(\.isSwitch) }

  public init(id: String, title: String, blurb: String = "", reads: String = "", kind: Kind = .form, state: State = .off, detail: String = "",
              accounts: [Account] = [], multiple: Bool = false, fields: [Field] = [], steps: [String] = [], link: Link? = nil,
              needsKeys: [Connection.NeededKey] = [], source: Source? = nil, auth: [Auth] = [], on: Bool? = nil, memory: Memory? = nil,
              lastRun: Run? = nil, needsSignin: Bool = false, summary: ConnectorSummary? = nil, digest: String = "",
              settings: [Setting] = [], restartable: Bool = false, care: ModuleCare? = nil, addon: Addon? = nil) {
    let names = Dictionary(needsKeys.map { ($0.key, $0.label) }, uniquingKeysWith: { a, _ in a })
    self.id = id; self.title = title; self.blurb = blurb; self.reads = reads; self.kind = kind; self.state = state
    self.detail = KeyNames.words(in: detail) { names[$0] ?? KeyNames.name(key: $0) }
    self.accounts = accounts; self.multiple = multiple; self.fields = fields; self.steps = steps; self.link = link; self.needsKeys = needsKeys
    self.source = source; self.auth = auth; self.on = on; self.memory = memory; self.lastRun = lastRun; self.needsSignin = needsSignin
    self.summary = summary; self.digest = digest; self.settings = settings; self.restartable = restartable
    self.care = care; self.addon = addon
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
              needsKeys: j["needsKeys"].array.compactMap { k in k["key"].str.map { Connection.NeededKey(key: $0, label: k["label"].string) } },
              source: Source(rawValue: j["source"].string), auth: j["auth"].array.compactMap(Auth.init), on: j["on"].bool,
              memory: Memory(j["memory"]), lastRun: Run(j["lastRun"]), needsSignin: j["needsSignin"].bool ?? false,
              summary: ConnectorSummary(j["summary"]), digest: j["digest"].string,
              settings: j["settings"].array.compactMap(Setting.init), restartable: j["restartable"].bool ?? false,
              care: ModuleCare(j["care"]).flatMap { $0.isEmpty ? nil : $0 }, addon: Addon(j["addon"]))
  }

  public static func parse(_ d: Data) throws -> MoreConnector {
    guard let c = MoreConnector(try J.parse(d)) else { throw GatewayError(status: 500, message: "The server's answer could not be read") }
    return c
  }

  /// Connect (or connect another account) is offered: a form that is not connected yet, or takes another account; a
  /// framework connector with a way to sign in, not connected yet or asking to sign in again.
  public var connectable: Bool {
    guard state != .unavailable else { return false }
    if !auth.isEmpty { return state != .connected || needsSignin || multiple }
    return kind == .form && !fields.isEmpty && (state != .connected || multiple)
  }

  /// The ways to sign in the sheet offers, in order: the server's `auth`, else (an older server) its form.
  public var ways: [Auth] {
    if !auth.isEmpty { return auth }
    return kind == .form && !fields.isEmpty ? [Auth(kind: .form, label: "")] : []
  }

  /// What its sheet's Connect sends for [way]: the token's one field, or the form's.
  public func fields(for way: Auth) -> [Field] {
    switch way.kind {
    case .token: way.field.map { [$0] } ?? []
    case .form: fields
    case .oauth2, .none: []
    }
  }

  /// His own connector, switched off: it fetches nothing until he turns it on again (signed).
  public var off: Bool { on == false }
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
    // A kept copy has no url (Connections.withoutSignIns): its host stands for it.
    let host = j["host"].str, url = j["url"].str ?? host.map { "https://\($0)/" } ?? ""
    self.init(id: id, name: j["name"].str ?? id, url: url, host: host ?? URL(string: url)?.host ?? url, header: j["header"].string,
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

  /// A pasted personal token (`POST /api/v1/connect/more/:id/token`): checked against its field's pattern, then sealed by the
  /// server; never answered back.
  func connectMoreToken(_ id: String, token: String) async throws -> MoreConnector {
    try MoreConnector.parse(try await sectionsData("POST", "api/v1/connect/more/\(Self.moreId(id))/token", query: [], body: JSONBody.data(["token": token])))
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

  /// Sign in with the service's page (oauth2): the address to open in the browser; the server's callback finishes it.
  /// [account]: the account it is for, when the page knows (Google Drive from an account's row on the Google page).
  func connectorSignInPage(_ id: String, account: String? = nil) async throws -> URL {
    let j = try J.parse(try await sectionsData("POST", "api/v1/connect/more/\(Self.moreId(id))/oauth",
                                               query: account.map { [URLQueryItem(name: "account", value: $0)] } ?? [], body: JSONBody.data([:])))
    guard let u = j["url"].str.flatMap(URL.init(string:)), u.scheme?.lowercased() == "https" else {
      throw GatewayError(status: 500, message: "The server's answer could not be read")
    }
    return u
  }

  /// Switches [id] off (unsigned: it only takes power away). Turning it on again is a signed `connector.on`.
  func switchConnectorOff(_ id: String) async throws -> MoreConnector {
    try MoreConnector.parse(try await sectionsData("PUT", "api/v1/connect/more/\(Self.moreId(id))", query: [], body: JSONBody.data(["on": false])))
  }

  /// One of its switches on or off (`PUT /api/v1/connect/ext/:id {settings: {KEY: "true"|"false"}}`): the server writes
  /// the instance setting and restarts only the service that reads it.
  func setConnectorSwitch(_ id: String, key: String, on: Bool) async throws {
    _ = try await sectionsData("PUT", "api/v1/connect/ext/\(Self.moreId(id))", query: [], body: JSONBody.data(["settings": [key: on ? "true" : "false"]]))
  }

  /// Its memory on or off (`PUT /api/v1/connect/more/:id {memory}`): on, what it fetched goes into memory under the cap.
  func setConnectorMemory(_ id: String, on: Bool) async throws {
    _ = try await sectionsData("PUT", "api/v1/connect/more/\(Self.moreId(id))", query: [], body: JSONBody.data(["memory": on]))
  }

  /// A proposal in full: the server's summary of it, its digest (what Approve signs), the definition and its script.
  func connectorProposal(_ id: String) async throws -> ConnectorProposal {
    try ConnectorProposal.parse(try await sectionsData("GET", "api/v1/connect/proposals/\(Self.moreId(id))", query: [], body: nil))
  }

  /// Rejects a proposal (unsigned: nothing runs).
  func rejectConnectorProposal(_ id: String) async throws {
    _ = try await sectionsData("DELETE", "api/v1/connect/proposals/\(Self.moreId(id))", query: [], body: nil)
  }

  /// Restarts one of his own modules on the server (`POST /api/v1/connect/:id/restart`): its containers start again and
  /// the server forgets that it stopped answering. Answers the services restarted.
  @discardableResult
  func restartModule(_ id: String) async throws -> [String] {
    let j = try J.parse(try await sectionsData("POST", "api/v1/connect/\(Self.moreId(id))/restart", query: [], body: JSONBody.data([:])))
    return j["restarted"].array.compactMap(\.str)
  }

  /// Ids only ever go into a path as lowercase letters, digits, - and _.
  static func moreId(_ id: String) -> String {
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
      // A pasted token has its own route; a form's values (Slack's nickname and token, Garmin's email) go to the form's.
      let c: MoreConnector
      if Array(values.keys) == ["token"], let t = values["token"], connector(id)?.auth.contains(where: { $0.kind == .token }) == true {
        c = try await backend.connectMoreToken(id, token: t)
      } else {
        c = try await backend.connectMore(id, values: values)
      }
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

  /// Sign in with the service's page: the server gives the address, the browser opens it ([open]), the server's
  /// callback finishes it; the page reads the list until it is connected. nil when the server refused.
  @discardableResult
  func signInPage(_ id: String, account: String? = nil, open: (URL) -> Void) async -> URL? {
    let key = Self.moreKey(id)
    errors[key] = nil
    begin(key)
    defer { end(key) }
    do {
      let u = try await backend.connectorSignInPage(id, account: account)
      browsing[id] = Date()
      open(u)
      return u
    } catch {
      errors[key] = Self.slowAnswer(error)
      return nil
    }
  }

  /// Switches his own connector off (unsigned).
  func switchOff(_ id: String) async {
    let key = Self.moreKey(id)
    errors[key] = nil
    begin(key)
    defer { end(key) }
    do { take(try await backend.switchConnectorOff(id)) } catch { errors[key] = ConnectProblem(error).message }
  }

  /// "Add to memory": on, what it fetched goes into memory under his cap; off, nothing more does (what is in stays).
  /// Shown at once, put back with the server's words when it refuses.
  func setMemory(_ id: String, on: Bool) async {
    let key = Self.memoryKey(id)
    guard let i = list?.more?.connectors.firstIndex(where: { $0.id == id }), let before = list?.more?.connectors[i].memory else { return }
    errors[key] = nil
    list?.more?.connectors[i].memory?.on = on
    begin(key)
    defer { end(key) }
    do {
      try await backend.setConnectorMemory(id, on: on)
      await load()
    } catch {
      if let j = list?.more?.connectors.firstIndex(where: { $0.id == id }) { list?.more?.connectors[j].memory = before }
      errors[key] = ConnectProblem(error).message
    }
  }

  /// One of a connector's switches ([key]) on or off: shown at once, put back with the server's words when it refuses.
  func setSwitch(_ id: String, key: String, on: Bool) async {
    let k = Self.switchKey(id)
    func at() -> (Int, Int)? {
      guard let i = list?.more?.connectors.firstIndex(where: { $0.id == id }),
            let s = list?.more?.connectors[i].settings.firstIndex(where: { $0.key == key }) else { return nil }
      return (i, s)
    }
    guard let (i, s) = at(), let before = list?.more?.connectors[i].settings[s].value else { return }
    errors[k] = nil
    list?.more?.connectors[i].settings[s].value = on ? "true" : "false"
    begin(k)
    defer { end(k) }
    do {
      try await backend.setConnectorSwitch(id, key: key, on: on)
      await load()
    } catch {
      if let (i, s) = at() { list?.more?.connectors[i].settings[s].value = before }
      errors[k] = ConnectProblem(error).message
    }
  }

  /// Restart one of his own modules, after his yes: "Restarting…" while it runs and until it answers again
  /// (`working` has `restartKey`; the list is read every few seconds), then `notes[restartKey]` says it is back, or
  /// `errors[restartKey]` says why not: the server refused, or it did not answer again within [wait] seconds.
  @discardableResult
  func restart(_ id: String, wait: Double = 90, every: Double = 5) async -> Bool {
    let key = Self.restartKey(id)
    errors[key] = nil
    notes[key] = nil
    begin(key)
    defer { end(key) }
    do {
      try await backend.restartModule(id)
    } catch {
      errors[key] = Self.slowAnswer(error)
      return false
    }
    // Restarted is said only once it answers again (the server's own check: connected).
    let until = Date().addingTimeInterval(wait)
    repeat {
      await load()
      if connector(id)?.state == .connected { notes[key] = String(localized: "Restarted: it answers again"); return true }
      if Task.isCancelled { return false }
      try? await Task.sleep(for: .seconds(every))
    } while Date() < until
    let why = connector(id).map { PlainText.flow($0.detail) } ?? ""
    errors[key] = String(localized: "It did not answer again within \(Int(wait)) seconds.") + (why.isEmpty ? "" : " " + why)
    return false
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
  static func memoryKey(_ id: String) -> String { "memory." + id }
  static func switchKey(_ id: String) -> String { "switch." + id }
  static func restartKey(_ id: String) -> String { "restart." + id }
  static let customKey = "custom"
}
