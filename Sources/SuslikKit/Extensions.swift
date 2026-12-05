// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation
import Synchronization

// feature: connect.list
/// The one extension standard's model (docs/API.md "Extensions", jagajaga/suslik; spec §6 and §7): every service is an
/// extension, drawn by one row and one sheet chosen by its kinds (the sign-in kind, facets, state, run role), never by
/// its id. GET /api/v1/connect adds `extensions[]`, `accounts[]`, `destinations[]` and `backup`; an older server sends
/// none of them, and then `Extensions.parse` answers nil and the old `connections`/`more` fields are read
/// (Connections.swift, ConnectMore.swift).
///
/// The kinds are the server's schema enums, shipped as Resources/connect/enums.json (the server's generated
/// connectors/enums.json, scripts/sync-catalog.sh, which also checks the raw values here equal it): a value enums.json
/// does not list, or one it lists that has no case here, reads as `.unknown` (a state is drawn as unavailable). The
/// catalogue the app ships (Resources/connect/catalog.json) is `Extensions.bundled`: every extension off, for the first
/// paint before the server answers, offline included. A sign-in's address, code and link are never kept (ConnectCache).

// MARK: - The kinds (connectors/schema.json $defs)

/// One of the schema's enums: its raw values are the wire's, in enums.json's order, then `unknown` ("" is never a wire
/// value).
public protocol WireKind: RawRepresentable, CaseIterable, Hashable, Sendable where RawValue == String {
  /// A value this app does not know.
  static var unknown: Self { get }
  /// Its list in enums.json.
  static var enumsKey: String { get }
}

public extension WireKind {
  /// [wire] as this app reads it: a value enums.json lists and this app has a case for, else `.unknown`.
  static func of(_ wire: String?) -> Self {
    guard let wire, let v = Self(rawValue: wire), v != .unknown else { return .unknown }
    guard let listed = ExtensionEnums.bundled?[enumsKey] else { return v }
    return listed.contains(wire) ? v : .unknown
  }

  /// The value on the wire; nil for `.unknown`.
  var wire: String? { self == .unknown ? nil : rawValue }

  /// The cases this app knows, in enums.json's order.
  static var known: [Self] { allCases.filter { $0 != .unknown } }
}

/// The schema's enums as this app ships them (Resources/connect/enums.json), read once; nil when the file is missing.
enum ExtensionEnums {
  static let bundled: [String: [String]]? = ConnectResources.data("enums.json")
    .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }?
    .compactMapValues { $0 as? [String] }
}

/// facets[]: what an extension has.
public enum Facet: String, WireKind {
  case fetch, adapter, runs, service, tools, upload, memory, backup, channel, skill, network, destination
  case unknown = ""
  public static let enumsKey = "facet"
}

/// state: where an extension (an account, a destination) stands.
public enum ExtState: String, WireKind {
  case off, needsKeys = "needs_keys", needsSignin = "needs_signin", connecting, connected, running, late, failed, unavailable
  case unknown = ""
  public static let enumsKey = "state"

  /// The state its row draws: one this app does not know is drawn as unavailable.
  public var drawn: ExtState { self == .unknown ? .unavailable : self }
}

/// runs[].role: what a run does.
public enum Role: String, WireKind {
  case signin, copy, sync, `import`, memory, check
  case unknown = ""
  public static let enumsKey = "role"
}

// MARK: - Signing in

/// signin: the ways in (one block per way, drawn by its kind) and the sign-in under way.
public struct SignIn: Hashable, Sendable {
  /// auth[].kind: how one signs in. `needsNothing` is the wire's "none" (switched on and off).
  public enum Kind: String, WireKind {
    case needsNothing = "none", keys, token, form, oauth2, deviceLink = "device-link", embeddedWeb = "embedded-web"
    case unknown = ""
    public static let enumsKey = "authKind"
  }

  /// The one thing a device-link sign-in asks after its code (a two-step password).
  public struct Input: Hashable, Sendable {
    /// What it is sent back as (`values: {name: text}`).
    public var name: String
    public var label: String
    /// A secure field, emptied once sent.
    public var secret: Bool
    public init(name: String, label: String, secret: Bool) { self.name = name; self.label = label; self.secret = secret }

    init?(_ j: J) {
      guard let name = j["name"].str else { return nil }
      self.init(name: name, label: j["label"].str ?? name, secret: j["secret"].bool ?? false)
    }
  }

  /// One of an owner client's setup checks: its name (POST …/signin/setup/:name) and what to call it.
  public struct Check: Hashable, Sendable, Identifiable {
    public var name: String
    /// What the sheet shows; "" from an older server, which sent the name alone.
    public var label: String
    public var id: String { name }
    public init(name: String, label: String = "") { self.name = name; self.label = label }

    /// `{name, label}`, or a bare name (an older server's).
    init?(_ j: J) {
      if let n = j.str { self.init(name: n); return }
      guard let n = j["name"].str else { return nil }
      self.init(name: n, label: j["label"].string)
    }

    /// Its label; "Setup check" when it has none (an older server's): its name is a machine's word, never shown.
    public var shown: String { label.isEmpty ? String(localized: "Setup check") : label }
  }

  /// One way in. Its optional parts come only on their kind and are empty (false) otherwise.
  public struct Way: Hashable, Sendable, Identifiable {
    public var kind: Kind
    /// The kind as sent (what POST …/signin's `way` names; the only trace of an unknown one).
    public var wire: String
    public var label: String
    public var steps: [String]
    /// token, form: what it asks for.
    public var fields: [MoreConnector.Field]
    /// keys: the names of the keys it declares (never a value), set in Settings ▸ Secrets.
    public var keys: [String]
    /// oauth2: the guided setup of the owner's own client, then a sign-in per account.
    public var ownerClient: Bool
    /// oauth2 with the owner's client: its setup checks, in order (POST …/signin/setup/:name).
    public var checks: [Check]
    /// embedded-web: the page its web view opens (https only) and the cookie it waits for; nil when the server sends
    /// none (the sign-in's own `login.url` and `login.input` say them then).
    public var url: URL?
    public var cookie: String?
    public var id: String { wire + "|" + label }

    public init(kind: Kind, wire: String? = nil, label: String = "", steps: [String] = [], fields: [MoreConnector.Field] = [],
                keys: [String] = [], ownerClient: Bool = false, checks: [Check] = [], url: URL? = nil, cookie: String? = nil) {
      self.kind = kind; self.wire = wire ?? kind.rawValue; self.label = label; self.steps = steps; self.fields = fields
      self.keys = keys; self.ownerClient = ownerClient; self.checks = checks
      self.url = url.flatMap { $0.scheme == "https" && $0.host() != nil ? $0 : nil }
      self.cookie = cookie.flatMap { $0.range(of: "^[A-Za-z0-9._-]{1,64}$", options: .regularExpression) != nil ? $0 : nil }
    }

    init(_ j: J) {
      self.init(kind: .of(j["kind"].str), wire: j["kind"].string, label: j["label"].string, steps: j["steps"].array.compactMap(\.str),
                fields: j["fields"].array.compactMap(MoreConnector.Field.init), keys: j["keys"].array.compactMap(\.str),
                ownerClient: j["client"].string == "owner", checks: j["checks"].array.compactMap(Check.init),
                url: j["url"].str.flatMap(URL.init(string:)), cookie: j["cookie"].str)
    }
  }

  /// The sign-in under way (signin.login). Its address, code and link are secrets: never logged, never kept on this
  /// device (ConnectCache drops it).
  public struct Login: Hashable, Sendable {
    /// open_url: open `url`; input: send `fields` (a form), or a device-link's one `input`; qr: draw `qr`, offer
    /// `link`; done: signed in (the extension's own view says as whom).
    public enum State: String, Sendable { case openURL = "open_url", input, qr, done, unknown = "" }
    public var kind: Kind
    public var state: State
    public var detail: String
    public var fields: [MoreConnector.Field]
    /// open_url: the page to open, https only.
    public var url: URL?
    /// qr: the code (nil when none, or not a real one: square, 21 to 177 modules).
    public var qr: ConnectQR?
    /// qr: the code's text, a link with a scheme (another app's, as tg://…); nil when none or malformed. Only its form
    /// is checked here: the screens never open it blindly (they show it, copy it, or hand it to the one app it is for).
    public var link: String?
    /// input, device-link: the one thing it asks for.
    public var input: Input?
    /// qr: when the code stops working (unix seconds; a new one replaces it).
    public var expires: TimeInterval?

    public init(kind: Kind, state: State, detail: String = "", fields: [MoreConnector.Field] = [], url: URL? = nil, qr: ConnectQR? = nil,
                link: String? = nil, input: Input? = nil, expires: TimeInterval? = nil) {
      self.kind = kind; self.state = state; self.detail = detail; self.fields = fields; self.url = url; self.qr = qr
      self.link = link.flatMap(Self.link); self.input = input; self.expires = expires
    }

    init?(_ j: J) {
      guard j.v is [String: Any] else { return nil }
      let url = j["url"].str.flatMap(URL.init(string:)).flatMap { $0.scheme == "https" && $0.host() != nil ? $0 : nil }
      // The code as {qr: {size, rows}}; a bare rows (and size) beside it is read too.
      let qr = j["qr"].exists ? ConnectQR(j["qr"]) : (j["rows"].v is [Any] ? ConnectQR(j) : nil)
      self.init(kind: .of(j["kind"].str), state: State(rawValue: j["state"].string) ?? .unknown, detail: j["detail"].string,
                fields: j["fields"].array.compactMap(MoreConnector.Field.init), url: url, qr: qr, link: j["link"].str,
                input: Input(j["input"]), expires: j["expires"].double.flatMap { $0 > 0 ? $0 : nil })
    }

    /// [s] when it is a link with a scheme and nothing unprintable in it (no whitespace, control or format character).
    static func link(_ s: String) -> String? {
      s.range(of: #"^[a-z][a-z0-9+.\-]{0,31}://[^\s\p{Cc}\p{Cf}\p{Z}]{1,2048}\z"#, options: .regularExpression) != nil ? s : nil
    }
  }

  public var ways: [Way]
  public var login: Login?
  public init(ways: [Way] = [], login: Login? = nil) { self.ways = ways; self.login = login }

  init(_ j: J) { self.init(ways: j["ways"].array.map(Way.init), login: Login(j["login"])) }
}

// MARK: - One extension

/// One extension, as GET /api/v1/connect and GET …/ext/:id answer it.
public struct Extension: Hashable, Sendable, Identifiable {
  /// The actions it may offer (`actions[]`); a run's is "<role>-now".
  public enum Action {
    public static let signin = "signin", on = "on", off = "off", nowSuffix = "-now"
  }

  public struct Icon: Hashable, Sendable {
    /// The SF Symbol this app draws.
    public var sf: String
    public var material: String
    public init(sf: String, material: String) { self.sf = sf; self.material = material }
  }

  /// A page that helps set it up (where to create its app), https only.
  public struct Link: Hashable, Sendable {
    public var title: String
    public var url: URL
    public init?(title: String, url: URL?) {
      guard let url, url.scheme == "https", url.host() != nil else { return nil }
      self.title = title; self.url = url
    }
  }

  /// builtin: the catalogue's; custom: his own.
  public enum Source: String, Sendable { case builtin, custom }

  /// What it is signed in as (DELETE …/accounts/:label removes one).
  public struct Account: Hashable, Sendable, Identifiable {
    public var label: String
    public var name: String
    public var id: String { label }
    public init(label: String, name: String) { self.label = label; self.name = name }
  }

  /// "What Suslik keeps": what, never where; sealed: encrypted at rest.
  public struct Store: Hashable, Sendable {
    public var what: String
    public var sealed: Bool
    public init(what: String, sealed: Bool) { self.what = what; self.sealed = sealed }
  }

  /// When something ran (unix seconds) and whether it worked.
  public struct AtOk: Hashable, Sendable {
    public var at: TimeInterval
    public var ok: Bool
    /// What it brought, or why it failed, in the server's words (newer servers; empty otherwise).
    public var message: String
    /// How it ended: a newer server's `state`, `reason` and `result`; an older one's `ok` (RunEnd's one fallback).
    public var end: RunEnd
    public init(at: TimeInterval, ok: Bool, message: String = "", end: RunEnd? = nil) {
      self.at = at; self.ok = ok; self.message = message
      self.end = end ?? RunEnd(state: ok ? .done : .failed, reason: ok || message.isEmpty ? nil : message)
    }
    init?(_ j: J) {
      guard let at = j["at"].double else { return nil }
      let ok = j["ok"].bool ?? false
      let message = j["reason"].str ?? j["message"].str ?? j["result"].str ?? ""
      self.init(at: at, ok: ok, message: message, end: RunEnd(j, ok: ok, reason: message.isEmpty ? nil : message))
    }
  }

  /// One of its runs: the last (nil: never ran) and the next start (nil: not known).
  public struct Run: Hashable, Sendable, Identifiable {
    public var id: String
    /// nil: the run has no role.
    public var role: Role?
    public var last: AtOk?
    public var next: TimeInterval?
    public init(id: String, role: Role?, last: AtOk? = nil, next: TimeInterval? = nil) { self.id = id; self.role = role; self.last = last; self.next = next }

    /// Its action in `actions[]` ("copy-now"); nil without a role this app knows.
    public var action: String? { role?.wire.map { $0 + Action.nowSuffix } }
  }

  /// Its memory: on, the episodes in memory, and what is fetched and ready to import.
  public struct Memory: Hashable, Sendable {
    public var source: String
    public var on: Bool
    public var episodes: Int
    public var ready: Int
    public init(source: String, on: Bool, episodes: Int = 0, ready: Int = 0) { self.source = source; self.on = on; self.episodes = episodes; self.ready = ready }
  }

  /// Its backup: on, the schedule (nil: none), the last run, and where the copies go (destination ids).
  public struct Backup: Hashable, Sendable {
    public var on: Bool
    public var schedule: String?
    public var last: AtOk?
    public var destinations: [String]
    public init(on: Bool, schedule: String?, last: AtOk?, destinations: [String]) {
      self.on = on; self.schedule = schedule; self.last = last; self.destinations = destinations
    }
  }

  /// A setting it declares, drawn as a field row of its type.
  public struct Setting: Hashable, Sendable, Identifiable {
    public enum Kind: String, Sendable { case text, digits, number, `switch`, choice, accounts, email, unknown = "" }
    public var key: String
    public var label: String
    public var type: Kind
    public var value: String
    public var id: String { key }
    public init(key: String, label: String, type: Kind, value: String) { self.key = key; self.label = label; self.type = type; self.value = value }
  }

  public var id: String
  public var title: String
  public var blurb: String
  /// One line: what it can read or do ("" when its description has none).
  public var reads: String
  public var link: Link?
  public var icon: Icon?
  public var source: Source
  /// The shared sign-in (`Extensions.accounts`) it uses; nil when its own.
  public var account: String?
  /// Its place among the others (the server's lists are in order already).
  public var order: Int?
  public var facets: [Facet]
  public var state: ExtState
  /// One sentence for the owner, shown as it is.
  public var detail: String
  /// Usable: switched on, signed in, or its keys set.
  public var on: Bool
  /// Keys it still needs ("Needs: …" rows that open Settings ▸ Secrets).
  public var needs: [Connection.NeededKey]
  public var signin: SignIn
  public var accounts: [Account]
  public var stores: [Store]
  public var runs: [Run]
  public var memory: Memory?
  public var backup: Backup?
  public var settings: [Setting]
  public var actions: [String]
  /// GET …/ext/:id only: what it does, in the server's plain words.
  public var summary: ConnectorSummary?

  public init(id: String, title: String, blurb: String = "", reads: String = "", link: Link? = nil, icon: Icon? = nil, source: Source = .builtin, account: String? = nil, order: Int? = nil,
              facets: [Facet] = [], state: ExtState = .off, detail: String = "", on: Bool = false, needs: [Connection.NeededKey] = [],
              signin: SignIn = SignIn(), accounts: [Account] = [], stores: [Store] = [], runs: [Run] = [], memory: Memory? = nil,
              backup: Backup? = nil, settings: [Setting] = [], actions: [String] = [], summary: ConnectorSummary? = nil) {
    self.id = id; self.title = title; self.blurb = blurb; self.reads = reads; self.link = link; self.icon = icon; self.source = source; self.account = account; self.order = order
    self.facets = facets; self.state = state; self.detail = detail; self.on = on; self.needs = needs; self.signin = signin
    self.accounts = accounts; self.stores = stores; self.runs = runs; self.memory = memory; self.backup = backup; self.settings = settings
    self.actions = actions; self.summary = summary
  }

  /// One extension (GET/PUT …/ext/:id and the sign-in routes' answers too); nil without an id.
  init?(_ j: J) {
    guard j.v is [String: Any], let id = j["id"].str else { return nil }
    let icon = j["icon"]
    let m = j["memory"], b = j["backup"]
    self.init(
      id: id, title: j["title"].str ?? id, blurb: j["blurb"].string, reads: j["reads"].string,
      link: Link(title: j["link"]["title"].string, url: j["link"]["url"].str.flatMap(URL.init(string:))),
      icon: icon.v is [String: Any] ? Icon(sf: icon["sf"].string, material: icon["material"].string) : nil,
      source: Source(rawValue: j["source"].string) ?? .builtin, account: j["account"].str, order: j["order"].int,
      facets: j["facets"].array.map { Facet.of($0.v as? String) }, state: .of(j["state"].v as? String), detail: j["detail"].string,
      on: j["on"].bool ?? false,
      needs: j["needs"].array.compactMap { n in n["key"].str.map { Connection.NeededKey(key: $0, label: n["label"].string) } },
      signin: SignIn(j["signin"]),
      accounts: j["accounts"].array.compactMap { a in
        let label = a["label"].string, name = a["name"].string
        return label.isEmpty && name.isEmpty ? nil : Account(label: label, name: name.isEmpty ? label : name)
      },
      stores: j["stores"].array.compactMap { s in s["what"].str.map { Store(what: $0, sealed: s["sealed"].bool ?? false) } },
      runs: j["runs"].array.compactMap { r in
        r["id"].str.map { Run(id: $0, role: r["role"].exists ? Role.of(r["role"].v as? String) : nil, last: AtOk(r["lastRun"]), next: r["next"].double) }
      },
      memory: m.v is [String: Any] ? Memory(source: m["source"].string, on: m["on"].bool ?? false, episodes: max(0, m["episodes"].int ?? 0),
                                            ready: max(0, m["ready"].int ?? 0)) : nil,
      backup: b.v is [String: Any] ? Backup(on: b["on"].bool ?? false, schedule: b["schedule"].str, last: AtOk(b["last"]),
                                            destinations: b["destinations"].array.compactMap(\.str)) : nil,
      settings: j["settings"].array.compactMap { s in
        s["key"].str.map { Setting(key: $0, label: s["label"].str ?? $0, type: Setting.Kind(rawValue: s["type"].string) ?? .unknown, value: s["value"].string) }
      },
      actions: j["actions"].array.compactMap(\.str), summary: ConnectorSummary(j["summary"]))
  }

  public static func parse(_ d: Data) throws -> Extension {
    guard let e = Extension(try J.parse(d)) else { throw GatewayError(status: 500, message: "The server's answer could not be read") }
    return e
  }

  public var ways: [SignIn.Way] { signin.ways }
  public var login: SignIn.Login? { signin.login }
  /// One of his own, not the catalogue's.
  public var custom: Bool { source == .custom }
  public func has(_ f: Facet) -> Bool { facets.contains(f) }

  /// The server offers [action]; the sheet shows nothing it does not offer.
  public func offers(_ action: String) -> Bool { actions.contains(action) }

  /// The runs it may start now ("Copy now"), in its order: those whose action the server offers.
  public var runsNow: [Run] { runs.filter { $0.role != .signin && $0.action.map(offers) == true } }

  /// Its sign-in kind: the first of its ways whose kind this app knows (a keys extension has a keys way). Without ways,
  /// `needsNothing` when the server switches it on and off; otherwise, or when no way's kind is known, `.unknown` (drawn
  /// as unavailable). Never keys by default.
  public var kind: SignIn.Kind {
    if let k = ways.first(where: { $0.kind != .unknown })?.kind { return k }
    if ways.isEmpty && (offers(Action.on) || offers(Action.off)) { return .needsNothing }
    return .unknown
  }

  /// Its way of [kind]; nil when it has none.
  public func way(_ kind: SignIn.Kind) -> SignIn.Way? { ways.first { $0.kind == kind } }
}

// MARK: - The whole answer

/// GET /api/v1/connect's extension fields.
public struct Extensions: Hashable, Sendable {
  /// A shared sign-in (one account several extensions use); `labels` are its accounts.
  public struct Account: Hashable, Sendable, Identifiable {
    public var id: String
    public var title: String
    public var state: ExtState
    public var labels: [String]
    public var extensions: [String]
    public init(id: String, title: String, state: ExtState, labels: [String], extensions: [String]) {
      self.id = id; self.title = title; self.state = state; self.labels = labels; self.extensions = extensions
    }
  }

  /// Where backups go; every one off until backups are extensions (step 2).
  public struct Destination: Hashable, Sendable, Identifiable {
    public var id: String
    public var title: String
    public var blurb: String
    public var icon: Extension.Icon?
    public var state: ExtState
    public init(id: String, title: String, blurb: String, icon: Extension.Icon?, state: ExtState) {
      self.id = id; self.title = title; self.blurb = blurb; self.icon = icon; self.state = state
    }
  }

  /// The Backups page's summary.
  public struct BackupSummary: Hashable, Sendable {
    public var keyExported: Bool
    public var offServer: Bool
    public var last: Extension.AtOk?
    public init(keyExported: Bool, offServer: Bool, last: Extension.AtOk?) { self.keyExported = keyExported; self.offServer = offServer; self.last = last }
  }

  public var extensions: [Extension]
  public var accounts: [Account]
  public var destinations: [Destination]
  /// nil when the answer has none (the bundled catalogue).
  public var backup: BackupSummary?
  /// The catalogue this app ships: the server has not said where anything stands yet.
  public var isBundled: Bool

  public init(extensions: [Extension], accounts: [Account] = [], destinations: [Destination] = [], backup: BackupSummary? = nil, isBundled: Bool = false) {
    self.extensions = extensions; self.accounts = accounts; self.destinations = destinations; self.backup = backup; self.isBundled = isBundled
  }

  /// The extension fields of GET /api/v1/connect; nil when it has no `extensions` list (an older server: the old fields
  /// are read instead).
  static func parse(_ j: J, bundled: Bool = false) -> Extensions? {
    guard j["extensions"].v is [Any] else { return nil }
    let b = j["backup"]
    return Extensions(
      extensions: j["extensions"].array.compactMap(Extension.init),
      accounts: j["accounts"].array.compactMap { a in
        a["id"].str.map {
          Account(id: $0, title: a["title"].str ?? $0, state: .of(a["state"].v as? String), labels: a["accounts"].array.compactMap { $0["label"].str },
                  extensions: a["extensions"].array.compactMap(\.str))
        }
      },
      destinations: j["destinations"].array.compactMap { d in
        d["id"].str.map {
          let icon = d["icon"]
          return Destination(id: $0, title: d["title"].str ?? $0, blurb: d["blurb"].string,
                             icon: icon.v is [String: Any] ? Extension.Icon(sf: icon["sf"].string, material: icon["material"].string) : nil,
                             state: .of(d["state"].v as? String))
        }
      },
      backup: b.v is [String: Any] ? BackupSummary(keyExported: b["keyExported"].bool ?? false, offServer: b["offServer"].bool ?? false, last: Extension.AtOk(b["last"])) : nil,
      isBundled: bundled)
  }

  /// [d] read; nil when it is not JSON or has no `extensions` list.
  public static func parse(_ d: Data) -> Extensions? { (try? J.parse(d)).flatMap { parse($0) } }

  /// The catalogue this app ships (Resources/connect/catalog.json), every extension off; nil if the file is missing or
  /// broken.
  public static let bundled: Extensions? = ConnectResources.data("catalog.json").flatMap { try? J.parse($0) }.flatMap { parse($0, bundled: true) }

  public subscript(_ id: String) -> Extension? { extensions.first { $0.id == id } }

  /// Something is moving (a switch, a sign-in): the page polls quickly.
  public var moving: Bool { extensions.contains { $0.state == .connecting || $0.login != nil } }
}

// MARK: - Calls

public extension SectionsBackend {
  /// One extension, with its `summary`.
  func extensionDetail(_ id: String) async throws -> Extension {
    try Extension.parse(try await sectionsData("GET", "api/v1/connect/ext/\(Self.moreId(id))", query: [], body: nil))
  }

  /// PUT …/ext/:id with one of `{on}`, `{memory: {on}}`, `{settings: {KEY: text}}`.
  func changeExtension(_ id: String, _ body: [String: Any]) async throws -> Extension {
    try Extension.parse(try await sectionsData("PUT", "api/v1/connect/ext/\(Self.moreId(id))", query: [], body: JSONBody.data(body)))
  }

  /// Starts [way]'s sign-in with what its fields asked for (passed once, never kept); the answer carries
  /// `signin.login` while it waits.
  func startExtensionSignIn(_ id: String, way: String, values: [String: String] = [:], label: String? = nil) async throws -> Extension {
    var body: [String: Any] = ["way": way]
    if !values.isEmpty { body["values"] = values }
    if let label { body["label"] = label }
    return try Extension.parse(try await sectionsData("POST", "api/v1/connect/ext/\(Self.moreId(id))/signin", query: [], body: JSONBody.data(body)))
  }

  /// The sign-in under way (`{ways, login}`).
  func extensionSignIn(_ id: String) async throws -> SignIn {
    SignIn(try J.parse(try await sectionsData("GET", "api/v1/connect/ext/\(Self.moreId(id))/signin", query: [], body: nil)))
  }

  /// Stops the sign-in under way; what is signed in stays.
  func cancelExtensionSignIn(_ id: String) async throws -> SignIn {
    SignIn(try J.parse(try await sectionsData("DELETE", "api/v1/connect/ext/\(Self.moreId(id))/signin", query: [], body: nil)))
  }

  /// What the sign-in waits for (an emailed code, a two-step password), passed once.
  func sendExtensionInput(_ id: String, values: [String: String]) async throws -> Extension {
    try Extension.parse(try await sectionsData("POST", "api/v1/connect/ext/\(Self.moreId(id))/signin/input", query: [],
                                               body: JSONBody.data(["values": values])))
  }

  /// One of an owner client's setup checks (`Way.checks`).
  func runExtensionSetupCheck(_ id: String, check: String) async throws -> Extension {
    try Extension.parse(try await sectionsData("POST", "api/v1/connect/ext/\(Self.moreId(id))/signin/setup/\(Self.moreId(check))", query: [],
                                               body: JSONBody.data([:])))
  }

  /// Removes one account it is signed in as.
  func removeExtensionAccount(_ id: String, label: String) async throws -> Extension {
    try Extension.parse(try await sectionsData("DELETE", "api/v1/connect/ext/\(Self.moreId(id))/accounts/\(Self.moreId(label))", query: [], body: nil))
  }

  /// Starts one of its runs now ("Copy now"); its next runs follow its schedule.
  func runExtension(_ id: String, run: String) async throws {
    _ = try await sectionsData("POST", "api/v1/connect/ext/\(Self.moreId(id))/run/\(Self.moreId(run))", query: [], body: JSONBody.data([:]))
  }
}

// MARK: - A service's description, where the page's model is not at hand

public extension Extensions {
  /// The server's list as ConnectionsModel last read it (never the bundled catalogue's stand-in).
  private static let lastRead = Mutex<Extensions?>(nil)

  /// Kept by ConnectionsModel whenever its list changes, and when one is made (a new server, or signed in again):
  /// nil or the bundled stand-in forgets the last server's, so nothing of another server's is ever named.
  static func remember(_ x: Extensions?) {
    lastRead.withLock { $0 = x?.isBundled == false ? x : nil }
  }

  /// The list a name or an icon is taken from: the server's as last read, else the bundled catalogue.
  static var described: Extensions? { lastRead.withLock { $0 } ?? bundled }

  /// [id]'s description: the server's, else the bundled catalogue's.
  static func described(_ id: String) -> Extension? { lastRead.withLock { $0 }?[id] ?? bundled?[id] }
}

