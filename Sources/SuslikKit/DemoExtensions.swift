// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation

/// The demo's extensions (docs/API.md "Extensions"): GET /api/v1/connect's `extensions[]` built from the catalogue
/// this app ships (Resources/connect/catalog.json), and the /api/v1/connect/ext/:id routes, answered by one state
/// machine per sign-in kind (`SignIn.Kind`), never by id, as the Android app's demo does:
///
/// - needsNothing (none): switched on, connecting, then connected; off at once.
/// - keys: as the server's live view: off (every key in `needs`) while none of the keys its keys way names is set in the
///   demo's Secrets, connected (the keys still unset in `needs`) once any is; never needs_keys, never switched, never
///   signed in.
/// - token, form: connected once what is typed passes the fields' patterns.
/// - oauth2: the browser's address (connecting), then connected (the demo plays the callback).
/// - device-link: a QR code and its link, then the one thing the service asks (a password), then connected.
/// - embedded-web: the web view's address and the cookie it waits for (login.input; connecting), then connected once
///   the cookie is sent (or by itself, a step later).
///
/// As the real server: `{on}` is refused for the kinds whose on-state is their sign-in or keys, `{backup}` is 501
/// not_enabled, and POST …/signin of a kind it has not built (`unbuilt`) or of an oauth2 way with the owner's own client
/// is 501 not_enabled (a state of that block only); a setup check is 501 for an owner-client way and 400 for any other.
/// Two demo-only switches, as the Android app's: `everyKind` lists one demo extension per kind (ids "demo-<kind>",
/// titled "Demo: …") and the owner-client variant, so every kind's block can be seen (turned off, they go; on again,
/// they start afresh); `allBuilt` lifts those 501s, as a server that has built every kind. It keeps no token, password
/// or code. A catalogue extension the old demo also lists (DemoMore's connectors: the same service there, matched by
/// its id) starts where that one stands (`seed`), so Your Connectors' row and the sheet it opens agree.
struct DemoExtensions: Sendable {
  /// The kinds the server answers 501 not_enabled for (not built there yet).
  static let unbuilt: Set<SignIn.Kind> = [.deviceLink, .embeddedWeb]
  /// How long each step of a sign-in or a switch takes.
  static let step: TimeInterval = 3
  /// The key the demo's keys extension needs (the demo Secrets' key for trying a change).
  static let demoKey = "TEST_DUMMY_KEY"
  /// The demo's device link: invented, and what its QR code holds.
  static let demoLink = "chat://login?token=DemoLinkNotReal0042"
  static let demoQR = ConnectQR(rows: DemoConnections.qrRows(for: demoLink))

  /// Where one extension stands now.
  struct Item: Sendable {
    var base: Extension
    var kind: SignIn.Kind
    var on = false
    var memoryOn = false
    var state: ExtState = .off
    var detail = ""
    var accounts: [Extension.Account] = []
    var login: SignIn.Login?
    /// The next step of a switch or a sign-in, and when (nil: it waits for him); `nextInput`: a device-link's code
    /// was scanned and the service asks for its input.
    var nextAt: TimeInterval?
    var nextInput = false
    var settings: [String: String] = [:]
    var lastRuns: [String: Extension.AtOk] = [:]

    init(_ base: Extension) {
      self.base = base; kind = base.kind
      // A read-only row (a service shown before it moves) stands where its description says: nothing here changes it.
      if ExtensionLayout.readOnly(base) { on = base.on; state = base.state; detail = base.detail }
    }
  }

  /// false: answers as a server older than the extension standard (no `extensions`).
  var on = true
  private(set) var everyKind = false
  /// Demo only: every sign-in kind built (no 501 for device-link, embedded-web or an owner client).
  var allBuilt = false
  /// Demo only: the owner client's setup checks that fail, by name (each says why, as a server's would).
  var failingChecks: Set<String> = []
  private(set) var items: [Item]

  init(catalogue: [Extension] = (Extensions.bundled?.extensions ?? []) + DemoExtensions.shown()) {
    items = catalogue.map(Item.init)
  }

  /// Each extension the old demo also has, connected there, starts connected here as that one is: its accounts and its
  /// memory switch (keys extensions follow the demo's Secrets instead).
  mutating func seed(from connectors: [MoreConnector]) {
    for c in connectors where c.state == .connected {
      guard let i = index(c.id), items[i].kind != .keys else { continue }
      items[i].accounts = c.accounts.map { .init(label: $0.label, name: $0.name) }
      items[i].memoryOn = c.memory?.on ?? false
      Self.connected(&items[i])
      if !c.detail.isEmpty { items[i].detail = c.detail }
    }
  }

  /// The demo kinds listed, or gone again.
  mutating func setEveryKind(_ on: Bool) {
    guard on != everyKind else { return }
    everyKind = on
    let demos = Self.demos()
    if on { items += demos.filter { d in !items.contains { $0.base.id == d.id } }.map(Item.init) }
    else { items.removeAll { i in demos.contains { $0.id == i.base.id } } }
  }

  private func index(_ id: String) -> Int? { items.firstIndex { $0.base.id == id } }
  func knows(_ id: String) -> Bool { index(id) != nil }

  // MARK: The machines

  /// The time moved: switches and sign-ins take their next step; keys set in the demo's Secrets count.
  mutating func settle(_ t: TimeInterval, missing: (String) -> Bool) {
    for i in items.indices {
      if items[i].kind == .keys { Self.keys(&items[i], missing) }
      guard let at = items[i].nextAt, t >= at else { continue }
      items[i].nextAt = nil
      if items[i].nextInput, var l = items[i].login {
        // device-link: the code was scanned; the service asks for what it needs
        items[i].nextInput = false
        l.state = .input
        l.detail = "The account has a two-step password: enter it to finish linking."
        l.input = SignIn.Input(name: "password", label: "Two-step password", secret: true)
        l.qr = nil; l.link = nil; l.expires = nil
        items[i].login = l
      } else {
        Self.connected(&items[i])
      }
    }
  }

  /// The key names its keys way declares.
  static func keys(of s: Item) -> [String] { s.base.way(.keys)?.keys ?? [] }

  /// needs[]: the keys not set yet, each with the label the catalogue gives it.
  static func missing(_ s: Item, _ missing: (String) -> Bool) -> [Connection.NeededKey] {
    keys(of: s).filter(missing).map { k in Connection.NeededKey(key: k, label: s.base.needs.first { $0.key == k }?.label ?? "") }
  }

  /// keys: on (connected) once any key its keys way names is set, off while none is; the unset ones stay in `needs`.
  static func keys(_ s: inout Item, _ isMissing: (String) -> Bool) {
    let all = keys(of: s)
    guard !all.isEmpty else { return }
    s.on = missing(s, isMissing).count < all.count
    s.state = s.on ? .connected : .off
    s.detail = s.on ? "On" : ""
  }

  static func connected(_ s: inout Item) {
    if s.kind != .needsNothing && s.accounts.isEmpty { s.accounts.append(signed("account")) }
    s.login = nil
    s.on = true
    s.state = .connected
    s.detail = s.kind == .needsNothing ? "On" : "Connected: " + (s.accounts.last?.name ?? "")
  }

  static func signed(_ label: String) -> Extension.Account { .init(label: label, name: "Ann Example (\(label))") }

  // MARK: The answers

  /// GET /api/v1/connect's fields.
  func overview(_ missing: (String) -> Bool) -> [String: Any] {
    let cat = Extensions.bundled
    return [
      "extensions": items.map { Self.json(view($0, missing)) },
      "accounts": (cat?.accounts ?? []).map { a -> [String: Any] in
        ["id": a.id, "title": a.title, "state": a.state.rawValue, "accounts": a.labels.map { ["label": $0] }, "extensions": a.extensions]
      },
      "destinations": (cat?.destinations ?? []).map { d -> [String: Any] in
        ["id": d.id, "title": d.title, "blurb": d.blurb, "icon": Self.json(d.icon), "state": d.state.rawValue]
      },
      // Settings ▸ Backups' summary (DemoConnections' list puts the demo's own state here).
      "backup": DemoBackups().summary(Date().timeIntervalSince1970),
    ]
  }

  /// One extension as the server answers it now.
  func view(_ s: Item, _ missing: (String) -> Bool) -> Extension {
    var e = s.base
    e.state = s.state; e.detail = s.detail; e.on = s.on; e.needs = Self.missing(s, missing); e.accounts = s.accounts
    e.signin.login = s.login
    e.memory?.on = s.memoryOn
    e.settings = e.settings.map { var x = $0; x.value = s.settings[x.key] ?? x.value; return x }
    e.runs = e.runs.map { var r = $0; r.last = s.lastRuns[r.id] ?? r.last; return r }
    var actions: [String] = []
    // A keys way never offers a sign-in: its keys are set in Secrets.
    if e.ways.contains(where: { $0.kind != .keys }) && (s.accounts.isEmpty || Self.several(s)) { actions.append(Extension.Action.signin) }
    if s.kind == .needsNothing { actions.append(s.on ? Extension.Action.off : Extension.Action.on) }
    if s.on { actions += e.runs.filter { $0.role != .signin }.compactMap(\.action) }
    e.actions = actions
    return e
  }

  /// It takes one sign-in for each of several accounts: a way asks for a nickname (the server's label field).
  static func several(_ s: Item) -> Bool { s.base.ways.contains { $0.fields.contains { $0.name == "label" } } }

  /// An /api/v1/connect/ext/… request; [rest] is the path after `ext`.
  mutating func handle(_ method: String, _ rest: [String], body b: [String: Any], missing: (String) -> Bool, now t: TimeInterval) throws -> [String: Any] {
    settle(t, missing: missing)
    guard let id = rest.first, id.range(of: "^[a-z][a-z0-9-]{1,23}$", options: .regularExpression) != nil, let i = index(id) else {
      throw Self.err(404, "unknown", "No such extension")
    }
    let tail = Array(rest.dropFirst())
    switch (method, tail.first, tail.count) {
    case ("GET", nil, _):
      var v = Self.json(view(items[i], missing))
      v["summary"] = Self.summary(items[i])
      return v
    case ("PUT", nil, _): return try put(i, b, missing, t)
    case ("POST", .some("signin"), 1): return try signin(i, b, missing, t)
    case ("GET", .some("signin"), 1): return signinOf(i, missing)
    case ("DELETE", .some("signin"), 1):
      items[i].login = nil
      items[i].nextAt = nil
      items[i].nextInput = false
      if items[i].state == .connecting {
        items[i].state = items[i].accounts.isEmpty ? .off : .connected
        items[i].detail = ""
      }
      return signinOf(i, missing)
    case ("POST", .some("signin"), 2) where tail[1] == "input": return try input(i, b, missing)
    case ("POST", .some("signin"), 3) where tail[1] == "setup":
      guard let w = items[i].base.ways.first(where: \.ownerClient) else { throw Self.err(400, "bad_request", items[i].base.title + " has no setup.") }
      guard allBuilt else { throw Self.err(501, "not_enabled", "The guided setup of your own client is not built yet") }
      guard w.checks.contains(where: { $0.name == tail[2] }) else { throw Self.err(404, "unknown", "No such check") }
      if failingChecks.contains(tail[2]) {
        throw Self.err(409, "check_failed", "The address http://127.0.0.1/callback is not among your client's redirect addresses. Add it, then check again.")
      }
      return Self.json(view(items[i], missing))
    case ("DELETE", .some("accounts"), 2): return try remove(i, tail[1], missing)
    case ("POST", .some("run"), 2): return try run(i, tail[1], t)
    default: throw Self.err(404, "unknown", "Not found")
    }
  }

  private mutating func put(_ i: Int, _ b: [String: Any], _ missing: (String) -> Bool, _ t: TimeInterval) throws -> [String: Any] {
    let title = items[i].base.title
    guard b.count == 1 else { throw Self.err(400, "bad_request", "Send one of on, settings, memory or backup.") }
    if let v = b["on"] {
      guard let on = v as? Bool else { throw Self.err(400, "bad_request", "on is true or false.") }
      switch items[i].kind {
      case .needsNothing:
        if on && !items[i].on && items[i].state != .connecting {
          items[i].state = .connecting; items[i].detail = "Switching on…"; items[i].nextAt = t + Self.step; items[i].nextInput = false
        } else if !on {
          items[i].on = false; items[i].nextAt = nil; items[i].state = .off; items[i].detail = ""
        }
        return Self.json(view(items[i], missing))
      case .keys: throw Self.err(400, "bad_request", "\(title) is on while its keys are set (Settings ▸ Secrets).")
      default: throw Self.err(400, "bad_request", "\(title) is on while it is signed in: remove its accounts to turn it off.")
      }
    }
    if let v = b["memory"] {
      guard let m = v as? [String: Any], m.count == 1, let on = m["on"] as? Bool else { throw Self.err(400, "bad_request", "memory is {\"on\": true|false}.") }
      guard items[i].base.memory != nil else { throw Self.err(400, "bad_request", "\(title) puts nothing into memory.") }
      items[i].memoryOn = on
      return Self.json(view(items[i], missing))
    }
    if let v = b["settings"] {
      guard let values = v as? [String: Any], !values.isEmpty else { throw Self.err(400, "bad_request", "settings is {KEY: text}.") }
      var next: [String: String] = [:]
      for (key, value) in values {
        guard let text = value as? String else { throw Self.err(400, "bad_request", "settings is {KEY: text}.") }
        guard items[i].base.settings.contains(where: { $0.key == key }) else { throw Self.err(400, "not_its_setting", "\(title) has no setting \(key).") }
        next[key] = text
      }
      items[i].settings.merge(next) { $1 }
      return Self.json(view(items[i], missing))
    }
    if b["backup"] != nil { throw Self.err(501, "not_enabled", "Changing a backup is not built yet") }
    throw Self.err(400, "bad_request", "Send one of on, settings, memory or backup.")
  }

  /// POST …/signin {way, values?, label?}: the way's kind's machine starts.
  private mutating func signin(_ i: Int, _ b: [String: Any], _ missing: (String) -> Bool, _ t: TimeInterval) throws -> [String: Any] {
    let e = items[i].base
    guard let way = e.ways.first(where: { $0.wire == b["way"] as? String }) else {
      throw Self.err(400, "bad_request", e.ways.isEmpty ? "\(e.title) needs no sign-in." : "\(e.title) has no such way in.")
    }
    if way.kind == .keys { throw Self.err(400, "bad_request", "Set its key in Settings ▸ Secrets") }
    if (Self.unbuilt.contains(way.kind) || way.ownerClient) && !allBuilt { throw Self.err(501, "not_enabled", "This way of signing in is not built yet") }
    let values = (b["values"] as? [String: Any] ?? [:]).compactMapValues { $0 as? String }
    switch way.kind {
    case .token, .form:
      for f in way.fields {
        let v = f.name == "label" && values["label"] == nil ? b["label"] as? String ?? "" : values[f.name] ?? ""
        guard f.check(v) == .ok else { throw Self.err(400, "bad_value", f.label + ": " + (f.hint.isEmpty ? "fill it in" : f.hint)) }
      }
      var label = MoreConnector.Field.value(values["label"] ?? b["label"] as? String ?? "")
      if label.isEmpty { label = "account" }
      guard !items[i].accounts.contains(where: { $0.label == label }) else { throw Self.err(400, "bad_value", "«\(label)» is signed in already") }
      items[i].accounts.append(Self.signed(label))
      Self.connected(&items[i])
      return Self.json(view(items[i], missing))
    case .oauth2:
      let url = URL(string: "https://auth.example.com/demo/authorize?state=demo" + String(Int(t), radix: 16))
      return started(i, SignIn.Login(kind: way.kind, state: .openURL, detail: "Choose your account and allow access", url: url), input: false, missing, t)
    case .embeddedWeb:
      // the way's page, and what the sign-in waits for from it: the way's cookie, sent once with signin/input
      let page = way.url ?? URL(string: "https://accounts.example.com/demo/web-sign-in")
      return started(i, SignIn.Login(kind: way.kind, state: .openURL, detail: "Sign in in the page that opens", url: page,
                                     input: SignIn.Input(name: way.cookie ?? "session_token", label: "The page's sign-in", secret: true)), input: false, missing, t)
    case .deviceLink:
      return started(i, SignIn.Login(kind: way.kind, state: .qr, detail: "Scan the code with the app on your phone, or open the link there",
                                     qr: Self.demoQR, link: Self.demoLink), input: true, missing, t)
    case .needsNothing, .keys, .unknown:
      throw Self.err(400, "bad_request", "\(e.title) needs no sign-in.")
    }
  }

  private mutating func started(_ i: Int, _ l: SignIn.Login, input: Bool, _ missing: (String) -> Bool, _ t: TimeInterval) -> [String: Any] {
    items[i].login = l
    items[i].state = .connecting
    items[i].detail = "Signing in…"
    items[i].nextAt = t + Self.step
    items[i].nextInput = input
    return Self.json(view(items[i], missing))
  }

  /// POST …/signin/input {values}: what a waiting sign-in asked for.
  private mutating func input(_ i: Int, _ b: [String: Any], _ missing: (String) -> Bool) throws -> [String: Any] {
    guard let raw = b["values"] as? [String: Any] else { throw Self.err(400, "bad_request", "values is {name: text}.") }
    let values = raw.compactMapValues { $0 as? String }
    // A device-link's or a form's input, or an embedded-web page's cookie (asked while its page is open).
    guard let l = items[i].login, l.state == .input || (l.state == .openURL && l.kind == .embeddedWeb && l.input != nil) else {
      throw Self.err(409, "wrong_state", "No sign-in is waiting for anything.")
    }
    for f in l.fields where f.check(values[f.name] ?? "") != .ok { throw Self.err(400, "bad_value", f.label + ": fill it in") }
    if let asked = l.input, MoreConnector.Field.value(values[asked.name] ?? "").isEmpty { throw Self.err(400, "bad_value", asked.label + ": fill it in") }
    Self.connected(&items[i])
    return Self.json(view(items[i], missing))
  }

  private mutating func remove(_ i: Int, _ label: String, _ missing: (String) -> Bool) throws -> [String: Any] {
    guard let at = items[i].accounts.firstIndex(where: { $0.label == label }) else { throw Self.err(404, "unknown", "No such account") }
    items[i].accounts.remove(at: at)
    if items[i].accounts.isEmpty { items[i].on = false; items[i].state = .off; items[i].detail = "" }
    return Self.json(view(items[i], missing))
  }

  private mutating func run(_ i: Int, _ id: String, _ t: TimeInterval) throws -> [String: Any] {
    guard let r = items[i].base.runs.first(where: { $0.id == id }) else { throw Self.err(404, "unknown", "No such run") }
    if r.role == .signin { throw Self.err(400, "bad_request", "A sign-in run starts with the sign-in.") }
    guard items[i].on else { throw Self.err(409, "wrong_state", "\(items[i].base.title) is off: turn it on first.") }
    items[i].lastRuns[id] = .init(at: t.rounded(.down), ok: true)
    return ["ok": true, "job": items[i].base.id + "-" + id]
  }

  private func signinOf(_ i: Int, _ missing: (String) -> Bool) -> [String: Any] {
    Self.json(view(items[i], missing).signin)
  }

  /// What the approval sheet shows of it, built from what it declares.
  static func summary(_ s: Item) -> [String: Any] {
    ["fetches": [String](), "domains": [String](), "every": "", "stores": s.base.stores.map(\.what),
     "needs": s.base.ways.map { ["kind": $0.wire, "label": $0.label] }, "script": NSNull()]
  }

  static func err(_ status: Int, _ code: String, _ message: String) -> GatewayError {
    GatewayError(status: status, message: message, body: try? JSONSerialization.data(withJSONObject: ["error": message, "code": code]))
  }

  // MARK: One demo extension per kind (everyKind)

  /// The services the demo server shows before they move (docs/API.md "Extensions"): read-only rows, as a real server
  /// sends its connectors/shown ones (no way in, no action), connected, with the server's whole text. Invented id.
  static func shown() -> [Extension] {
    [Extension(id: "demo-calendar-copy", title: "Calendar copy", blurb: "Your calendar events become notes, one for each day.",
               icon: .init(sf: "calendar", material: "calendar_month"), order: 60, state: .connected, detail: shownDetail, on: true)]
  }

  /// What the server says of a row shown before it moves (scripts/connector.py SHOWN_DETAIL in jagajaga/suslik).
  static let shownDetail = "Connected means an account is linked. Off means its own schedule is turned off, but runs may still start, "
    + "for example from Memory, and other features may still use its data or a linked account. Sign-in and the shared switch are under Connections."

  /// The demo extensions: one per sign-in kind, and the oauth2 variant with the owner's own client (its guided setup).
  static func demos() -> [Extension] {
    let known = SignIn.Kind.known
    let owner = SignIn.Way(kind: .oauth2, label: "Set up your own client, then sign in",
                           steps: ["Make your own client.", "Give it to the server.", "Sign in."], ownerClient: true,
                           checks: [.init(name: "client", label: "Your client is saved"), .init(name: "redirects", label: "Its redirect addresses"),
                                    .init(name: "apis", label: "The services it may use")])
    return known.enumerated().map { demo(of: $1, order: $0) }
      + [demo(id: "demo-oauth2-owner", title: "Demo: your own client", blurb: "Guided: make your own client, then sign in.", order: known.count,
              needs: [], ways: [owner], actions: [Extension.Action.signin])]
  }

  /// The demo's extension of sign-in kind [k]: what that kind's block needs, invented.
  static func demo(of k: SignIn.Kind, order: Int) -> Extension {
    let steps = ["This is the demo: nothing leaves this device."]
    var needs: [Connection.NeededKey] = []
    var ways: [SignIn.Way] = []
    var actions: [String] = []
    let title, blurb: String
    switch k {
    case .needsNothing:
      title = "Demo: no sign-in"; blurb = "Needs nothing: switch it on."
      actions = [Extension.Action.on]
    case .keys:
      title = "Demo: a key"; blurb = "On once its key is set in Settings ▸ Secrets."
      needs = [.init(key: demoKey, label: "Demo key")]
      ways = [SignIn.Way(kind: k, label: "Set its key in Settings ▸ Secrets", steps: steps, keys: [demoKey])]
    case .token:
      title = "Demo: a token"; blurb = "Paste a token the service gave you."
      ways = [SignIn.Way(kind: k, label: "Paste a token", steps: steps, fields: [
        .init(name: "token", label: "Token", secret: true, pattern: "^[A-Za-z0-9_-]{20,200}$", hint: "20 or more letters, digits, - and _"),
      ])]
    case .form:
      title = "Demo: a sign-in form"; blurb = "Sign in with an email and a password."
      ways = [SignIn.Way(kind: k, label: "Sign in", steps: steps, fields: [
        .init(name: "email", label: "Email", placeholder: "you@example.com", pattern: #"^[^@\s]+@[^@\s]+\.[^@\s]+$"#, hint: "the email you sign in with"),
        .init(name: "password", label: "Password", secret: true),
      ])]
    case .oauth2:
      title = "Demo: sign in in the browser"; blurb = "The browser opens the service's sign-in page."
      ways = [SignIn.Way(kind: k, label: "Sign in with the demo service", steps: steps)]
    case .deviceLink:
      title = "Demo: link as a device"; blurb = "Scan a code with the app on your phone."
      ways = [SignIn.Way(kind: k, label: "Link Suslik as a device", steps: steps)]
    case .embeddedWeb, .unknown:
      title = "Demo: sign in in a web view"; blurb = "Sign in in a page that keeps nothing afterwards."
      ways = [SignIn.Way(kind: k, label: "Sign in in a web view", steps: steps, url: URL(string: "https://accounts.example.com/demo/web-sign-in"),
                         cookie: "session_token")]
    }
    if !ways.isEmpty && k != .keys { actions.append(Extension.Action.signin) }
    return demo(id: "demo-" + k.rawValue, title: title, blurb: blurb, order: order, needs: needs, ways: ways, actions: actions)
  }

  static func demo(id: String, title: String, blurb: String, order: Int, needs: [Connection.NeededKey], ways: [SignIn.Way], actions: [String]) -> Extension {
    Extension(id: id, title: title, blurb: blurb, icon: .init(sf: "puzzlepiece.extension", material: "extension"), order: 900 + order,
              facets: [.runs, .memory], needs: needs, signin: SignIn(ways: ways),
              stores: [.init(what: "The demo's sign-in", sealed: true)], runs: [.init(id: "sync", role: .sync)],
              memory: .init(source: id, on: false), actions: actions)
  }

  // MARK: The wire

  static func json(_ e: Extension) -> [String: Any] {
    var o: [String: Any] = [
      "id": e.id, "title": e.title, "blurb": e.blurb, "icon": json(e.icon), "source": e.source.rawValue, "account": e.account ?? NSNull(),
      "order": e.order ?? NSNull(), "facets": e.facets.compactMap(\.wire), "state": e.state.wire ?? ExtState.unavailable.rawValue,
      "detail": e.detail, "on": e.on, "needs": e.needs.map { ["key": $0.key, "label": $0.label] }, "signin": json(e.signin),
      "accounts": e.accounts.map { ["label": $0.label, "name": $0.name] }, "stores": e.stores.map { ["what": $0.what, "sealed": $0.sealed] as [String: Any] },
      "runs": e.runs.map { r -> [String: Any] in
        ["id": r.id, "role": r.role?.wire ?? NSNull(), "lastRun": json(r.last), "next": r.next.map { Int($0) } ?? NSNull()]
      },
      "memory": e.memory.map { ["source": $0.source, "on": $0.on, "episodes": $0.episodes, "ready": $0.ready] as [String: Any] } ?? NSNull(),
      "backup": e.backup.map { ["on": $0.on, "schedule": $0.schedule ?? NSNull(), "last": json($0.last), "destinations": $0.destinations] as [String: Any] }
        ?? NSNull(),
      "settings": e.settings.map { ["key": $0.key, "label": $0.label, "type": $0.type == .unknown ? "text" : $0.type.rawValue, "value": $0.value] },
      "actions": e.actions,
    ]
    // Only when its description has them.
    if !e.reads.isEmpty { o["reads"] = e.reads }
    if let l = e.link { o["link"] = ["title": l.title, "url": l.url.absoluteString] }
    return o
  }

  static func json(_ s: SignIn) -> [String: Any] {
    ["ways": s.ways.map(json), "login": s.login.map(json) ?? NSNull()]
  }

  static func json(_ w: SignIn.Way) -> [String: Any] {
    var o: [String: Any] = ["kind": w.wire, "label": w.label, "steps": w.steps, "fields": w.fields.map(json)]
    if w.kind == .keys { o["keys"] = w.keys }
    if w.kind == .oauth2 && w.ownerClient { o["client"] = "owner"; o["checks"] = w.checks.map { ["name": $0.name, "label": $0.label] } }
    if w.kind == .embeddedWeb {
      if let u = w.url { o["url"] = u.absoluteString }
      if let c = w.cookie { o["cookie"] = c }
    }
    return o
  }

  static func json(_ l: SignIn.Login) -> [String: Any] {
    var o: [String: Any] = ["kind": l.kind.wire ?? "", "state": l.state.rawValue, "detail": l.detail, "fields": l.fields.map(json)]
    if let u = l.url { o["url"] = u.absoluteString }
    if let q = l.qr { o["qr"] = ["size": q.size, "rows": q.rows] as [String: Any] }
    if let link = l.link { o["link"] = link }
    if let i = l.input { o["input"] = ["name": i.name, "label": i.label, "secret": i.secret] as [String: Any] }
    return o
  }

  static func json(_ f: MoreConnector.Field) -> [String: Any] {
    ["name": f.name, "label": f.label, "secret": f.secret, "placeholder": f.placeholder, "pattern": f.pattern, "hint": f.hint]
  }

  static func json(_ i: Extension.Icon?) -> Any { i.map { ["sf": $0.sf, "material": $0.material] } ?? NSNull() }
  static func json(_ a: Extension.AtOk?) -> Any { a.map { ["at": Int($0.at), "ok": $0.ok] as [String: Any] } ?? NSNull() }
}
