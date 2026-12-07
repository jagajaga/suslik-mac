import Foundation

// feature: connect.list
/// The demo's More connectors (`more` of `/api/v1/connect` and its routes): the bundled catalog in the contract's demo
/// states: Slack connected with one workspace, Garmin off (its Connect asks for the code Garmin "emails"), Oura
/// connected with its memory on (spec §11), Fireflies needing its key, flight prices connected, his own MCP server
/// Linear, Weather (Open-Meteo, his own, approved and connected) and two connectors the assistant proposed, Air quality
/// (keyless) and Withings (a token), waiting for his approval. Checks what it is
/// sent as the server does and never keeps a value.
struct DemoMore: Sendable {
  /// false: answers as a server older than More connectors (no `more`).
  var on = true
  var connectors: [MoreConnector]
  /// kind keys: the keys each one needs (the missing ones are read from the demo's Secrets).
  var keys: [String: [Connection.NeededKey]] = ["fireflies": [.init(key: "FIREFLIES_API_KEY", label: "Fireflies API key")]]
  var custom: [CustomServer]
  var customAvailable = true
  /// Proposals waiting for his approval, in full (`GET /api/v1/connect/proposals/:id`).
  var proposals: [DemoProposal]
  /// A sign-in page opened in the browser, by connector: when; the demo's "callback" connects it a moment later.
  var browsing: [String: TimeInterval] = [:]
  /// A browser sign-in finishes this long after its page opened (the demo has no browser).
  static let signInAfter: TimeInterval = 2
  static let customWhy = "Your server's assistant cannot reach MCP servers of your own yet: update the server to add one."

  /// The address the demo pretends does not answer as an MCP server.
  static let unreachableHost = "mcp.unreachable.example"

  static let garminCode = [MoreConnector.Field(name: "code", label: "Code from Garmin", placeholder: "123456", pattern: "^[0-9]{6}$",
                                               hint: "6 digits")]
  static var garminFields: [MoreConnector.Field] { MoreConnector.bundled.first { $0.id == "garmin" }?.fields ?? [] }

  init(now: TimeInterval = Date().timeIntervalSince1970) {
    connectors = MoreConnector.bundled.map { c in
      var c = c
      switch c.id {
      case "slack": c.state = .connected; c.accounts = [.init(label: "work", name: "Acme (ann)")]; c.detail = "Connected: Acme (ann)"
      case "flights": c.state = .connected; c.detail = "Connected"
      case "oura": Self.ouraConnected(&c, now)
      default: c.detail = "Not connected"
      }
      return c
    }
    proposals = [DemoProposal.airQuality(now - 20 * 60), DemoProposal.withings(now - 5 * 60), DemoProposal.garminWeek(now - 2 * 60)]
    // Weather: approved earlier; its memory is off and its fetched days wait.
    let weather = DemoProposal.weather(now - 3 * 86_400)
    connectors.append(MoreConnector(id: weather.id, title: weather.title, blurb: weather.blurb, reads: weather.reads, kind: .form, state: .connected,
                                    detail: "Connected", source: .custom, auth: [.init(kind: .none, label: "No sign-in")], on: true,
                                    memory: .init(on: false, episodes: 0, ready: 1240),
                                    lastRun: .init(at: now - 3600, ok: true, message: "1 request to api.open-meteo.com"), summary: weather.summary,
                                    digest: weather.digest))
    connectors.append(Self.readingList(broken: true))
    connectors.append(Self.example(now))
    // His add-ons (ConnectAddons.swift): one that ran last night, one whose last run failed.
    connectors.append(Self.slackBackup(now))
    connectors.append(Self.bankMail(now))
    custom = [CustomServer(id: "linear", name: "Linear", url: "https://mcp.linear.app/mcp", host: "mcp.linear.app", header: "Authorization",
                           state: .connected, detail: "Connected: " + EnglishCount.of(23, "tool"), tools: 23, at: now)]
  }

  /// A module he installed on his server himself (invented): the server's liveness job gave up restarting it, so its row
  /// says so and offers Restart (`restartable`); restarted, it runs again.
  static func readingList(broken: Bool) -> MoreConnector {
    MoreConnector(id: "reading-list", title: "Reading list", blurb: "The assistant saves and finds the articles you keep for later.",
                  reads: "You installed this module yourself; Suslik doesn't ship it. You can restart it here, or ask the assistant to check it, update it or turn it off.",
                  kind: .form, state: broken ? .failed : .connected,
                  detail: broken ? "It stopped answering, and restarting it by itself did not help. Tap Restart, or ask the assistant to restart it."
                                 : "Running · installed by you",
                  restartable: true)
  }

  /// A module of his own that leaks processes (invented): running and answering, but its processes climb towards their
  /// limit and its memory is near its own; the liveness job restarted it once, he changed a setting, and the assistant
  /// asks to rebuild it from its source (module doctor's `care`).
  static func example(_ now: TimeInterval) -> MoreConnector {
    MoreConnector(id: "example", title: "Example", blurb: "An example module: the assistant looks things up in it.",
                  reads: "You installed this module yourself; Suslik doesn't ship it. You can restart it here, or ask the assistant to check it, update it or turn it off.",
                  kind: .form, state: .connected, detail: "Running · installed by you", restartable: true,
                  care: ModuleCare(
                    usage: [.init(container: "example-mcp", pids: 498, pidsLimit: 512, pidsAtStart: 12, memMb: 900, memLimitMb: 1024, memMbAtStart: 140,
                                  cpuPct: 3.4, startedAt: now - 6 * 3600, at: now - 40)],
                    history: [.init(at: now - 6 * 3600, container: "example-mcp", event: "Restarted automatically: it stopped answering"),
                              .init(at: now - 2 * 86_400, container: "example-mcp", event: "Settings changed", why: "memory limit 512 → 1024 MB",
                                    by: "owner approved")],
                    pending: [.init(id: "5e7f00a1c2d3e4f5", sentence: "rebuild example-mcp from its source", tier: "low", expires: now + 47 * 60)]))
  }

  /// An add-on the assistant wrote in a chat (invented): it saves his Slack texts as notes every night; it ran at 03:00
  /// today, and was updated once (so it can be rolled back).
  static func slackBackup(_ now: TimeInterval) -> MoreConnector {
    let today3 = Self.today(at: 3, now)
    let last = today3 <= now ? today3 : today3 - 86_400
    return MoreConnector(
      id: "my-slack-backup", title: "Slack text backup", kind: .form, state: .connected, detail: "Saved 1,240 Slack messages from 14 channels.",
      source: .custom, auth: [.init(kind: .none, label: "No sign-in")], on: true, digest: String(repeating: "b", count: 64),
      addon: Addon(schedule: Addon.words(J(["kind": "daily", "at": last + 86_400])) ?? "Every day at 03:00",
                   reads: ["Your Slack messages in demo (workspace): every channel and conversation you're in, read only. The add-on never gets your Slack sign-in."],
                   writes: ["Notes in your vault folder Add-ons/Slack/. Nothing you edited is replaced and nothing is deleted."],
                   reach: ["Nothing on the internet."], gets: ["No keys or passwords."],
                   lastRun: .init(at: last, ok: true, did: "Saved 1,240 Slack messages from 14 channels."), lastOk: last, nextRun: last + 86_400,
                   previous: String(repeating: "a", count: 64), folder: "Add-ons/Slack", tests: 5))
  }

  /// An add-on whose last run failed (invented): the folder it reads is over what an add-on may read.
  static func bankMail(_ now: TimeInterval) -> MoreConnector {
    let why = "Your vault's Gmail folder is larger than an add-on may read (2000 notes, 50 MB)."
    return MoreConnector(
      id: "my-bank-mail", title: "Bank mail", kind: .form, state: .failed, detail: why,
      source: .custom, auth: [.init(kind: .none, label: "No sign-in")], on: true, digest: String(repeating: "c", count: 64),
      addon: Addon(schedule: "Every 6 hours", reads: ["A copy of your vault folder Gmail/, read only."],
                   writes: ["Notes in your vault folder Add-ons/Bank/. Nothing you edited is replaced and nothing is deleted."],
                   reach: ["Nothing on the internet."], gets: ["No keys or passwords."],
                   lastRun: .init(at: now - 2 * 3600, ok: false, why: why), lastOk: now - 3 * 86_400, nextRun: now + 4 * 3600,
                   folder: "Add-ons/Bank", tests: 3))
  }

  /// Today at [hour]:00, local time.
  static func today(at hour: Int, _ now: TimeInterval) -> TimeInterval {
    let cal = Calendar.current
    let d = cal.date(bySettingHour: hour, minute: 0, second: 0, of: Date(timeIntervalSince1970: now)) ?? Date(timeIntervalSince1970: now)
    return d.timeIntervalSince1970
  }

  /// Restart, as the server: only one of his own modules that is on.
  mutating func restart(_ id: String) throws -> [String: Any] {
    guard let i = index(id), connectors[i].restartable else { throw err(404, "unknown", "Nothing of that name runs on this server") }
    if id == "reading-list" { connectors[i] = Self.readingList(broken: false) }
    return ["ok": true, "restarted": [id + "-mcp"]]
  }

  /// Gmail and Calendar for the assistant, as the server draws it: three switches (instance settings).
  static let googleAssistant = MoreConnector(
    id: "google-assistant", title: "Gmail and Calendar for the assistant",
    blurb: "What the assistant may do in your Gmail and Calendar. It always creates events and drafts; these switches allow more.",
    kind: .form, state: .connected, detail: "Besides events and drafts: reading and sorting mail.", source: .catalog, on: true,
    settings: [.init(key: "GOOGLE_MAIL_TOOL", label: "Read and sort my mail (search, archive, mark read)", value: "true"),
               .init(key: "GOOGLE_ACTIONS_SEND", label: "Send a draft when I ask it to send that message", value: "false"),
               .init(key: "GOOGLE_ACTIONS_INVITES", label: "Invite guests to events (Google mails them an invitation)", value: "false")])

  /// Oura as the demo has it: signed in, its memory on, fetched two hours ago (invented counts).
  static func ouraConnected(_ c: inout MoreConnector, _ now: TimeInterval) {
    c.state = .connected; c.detail = "Connected"; c.on = true; c.needsSignin = false
    c.memory = .init(on: true, episodes: 412, ready: 828)
    c.lastRun = .init(at: now - 2 * 3600, ok: true, message: "3 requests to api.ouraring.com")
  }

  static func ouraOff(_ c: inout MoreConnector) {
    c.state = .off; c.detail = "Not connected"; c.on = true; c.needsSignin = false
    c.memory = .init(on: false, episodes: 0, ready: 0); c.lastRun = nil
  }

  func index(_ id: String) -> Int? { connectors.firstIndex { $0.id == id } }

  /// The demo's "callback": a sign-in page opened a moment ago has been signed in to.
  mutating func settle(_ t: TimeInterval) {
    for (id, at) in browsing where t - at >= Self.signInAfter {
      browsing[id] = nil
      if let i = index(id) { Self.ouraConnected(&connectors[i], t); connectors[i].memory?.on = false; connectors[i].memory?.ready = 1240 }
    }
  }

  func list(_ missing: (String) -> Bool) -> [String: Any] {
    [
      "connectors": connectors.map { json($0, missing) },
      "custom": custom.map(json),
      "customAvailable": customAvailable,
      "customWhy": customAvailable ? "" : Self.customWhy,
      "proposals": proposals.map { p in
        (["id": p.id, "title": p.title, "state": p.state, "at": p.at] as [String: Any]).merging(p.addon == nil ? [:] : ["kind": "addon"]) { a, _ in a }
      },
    ]
  }

  func json(_ c: MoreConnector, _ missing: (String) -> Bool) -> [String: Any] {
    // kind keys: connected once every key it needs is set.
    let needs = (keys[c.id] ?? []).filter { missing($0.key) }
    var state = c.state.rawValue, detail = c.detail
    if c.kind == .keys, keys[c.id] != nil {
      state = needs.isEmpty ? "connected" : "off"
      detail = needs.isEmpty ? "Connected" : "Needs the " + needs.map(\.label).joined(separator: " and the ")
    }
    return [
      "id": c.id, "title": c.title, "blurb": c.blurb, "reads": c.reads, "kind": c.kind.rawValue, "state": state, "detail": detail,
      "accounts": c.accounts.map { ["label": $0.label, "name": $0.name] }, "multiple": c.multiple,
      "fields": c.kind == .form ? c.fields.map { f in
        ["name": f.name, "label": f.label, "secret": f.secret, "placeholder": f.placeholder, "pattern": f.pattern, "hint": f.hint] as [String: Any]
      } : [],
      "steps": c.steps,
      "link": c.link.map { ["title": $0.title, "url": $0.url.absoluteString] as [String: Any] } as Any? ?? NSNull(),
      "needsKeys": needs.map { ["key": $0.key, "label": $0.label] },
    ].merging(framework(c, missing)) { _, b in b }.merging(c.restartable ? ["restartable": true] : [:]) { _, b in b }
      .merging(c.care.map { ["care": $0.json] } ?? [:]) { _, b in b }
  }

  /// The connector framework's fields (spec §10), for the connectors that have them: as a newer server sends them.
  func framework(_ c: MoreConnector, _ missing: (String) -> Bool) -> [String: Any] {
    guard let source = c.source else { return [:] }
    var out: [String: Any] = [
      "source": source.rawValue,
      "auth": c.auth.map { a -> [String: Any] in
        var o: [String: Any] = ["kind": a.kind.rawValue, "label": a.label]
        if let f = a.field { o["field"] = ["label": f.label, "pattern": f.pattern, "placeholder": f.placeholder, "hint": f.hint] }
        return o
      },
      "needsSignin": c.needsSignin, "digest": c.digest,
      "lastRun": c.lastRun.map { (["at": $0.at ?? 0, "ok": $0.ok, "message": $0.message] as [String: Any]).merging($0.end.json) { a, _ in a } } as Any? ?? NSNull(),
      "memory": c.memory.map { ["on": $0.on, "episodes": $0.episodes, "ready": $0.ready] as [String: Any] } as Any? ?? NSNull(),
    ]
    if let on = c.on { out["on"] = on }
    if !c.settings.isEmpty { out["settings"] = c.settings.map { ["key": $0.key, "label": $0.label, "type": $0.type, "value": $0.value] } }
    // Sign in with Oura needs his own Oura application's client (spec §15): until it is set, the keys say so.
    if c.auth.contains(where: { $0.kind == .oauth2 }), c.state != .connected, !clientSet {
      out["needsKeys"] = (oauthKeys[c.id] ?? []).map { ["key": $0.key, "label": $0.label] }
    }
    if let a = c.addon { out["addon"] = a.demoJSON }
    if let s = c.summary {
      out["summary"] = ["fetches": s.fetches, "domains": s.domains, "every": s.every, "stores": s.stores,
                        "needs": s.needs.map { ["kind": "token", "label": $0] },
                        "script": s.scriptLines.map { ["lines": $0] } as Any? ?? NSNull()]
    }
    return out
  }

  /// The demo's own Oura application's client is set (`show("oura", "nokeys")`: not yet).
  var clientSet = true
  /// oauth2: the client keys his own application gives (Settings ▸ Secrets).
  var oauthKeys: [String: [Connection.NeededKey]] = ["oura": [.init(key: "OURA_CLIENT_ID", label: "Oura client ID"),
                                                               .init(key: "OURA_CLIENT_SECRET", label: "Oura client secret")]]

  func json(_ c: CustomServer) -> [String: Any] {
    ["id": c.id, "name": c.name, "url": c.url, "host": c.host, "header": c.header, "state": c.state.rawValue, "detail": c.detail,
     "tools": c.tools, "at": c.at ?? 0]
  }

  // MARK: The routes

  mutating func handle(_ method: String, _ rest: [String], query: [URLQueryItem], body b: [String: Any], missing: (String) -> Bool,
                       now t: TimeInterval) throws -> [String: Any] {
    guard on else { throw err(404, "unknown", "Not found") }
    switch (method, rest.first, rest.count) {
    case ("POST", "more", 3) where rest[2] == "oauth":
      guard let i = index(rest[1]), connectors[i].auth.contains(where: { $0.kind == .oauth2 }) else { throw err(404, "unknown", "No such connector") }
      guard clientSet else { throw err(400, "needs_keys", "Set your Oura application's client ID and secret in Settings ▸ Secrets first") }
      browsing[connectors[i].id] = t
      return ["url": "https://cloud.ouraring.com/oauth/authorize?response_type=code&state=demo"]
    case ("PUT", "more", 2):
      guard let i = index(rest[1]) else { throw err(404, "unknown", "No such connector") }
      if let on = b["memory"] as? Bool {
        try setMemory(rest[1], on: on)
        return json(connectors[i], missing)
      }
      guard let on = b["on"] as? Bool else { throw err(400, "bad_request", "Send {on: false} or {memory: true|false}") }
      guard !on else { throw err(400, "signed_required", "Turning a connector on is a signed change: connector.on") }
      // A copy of the backup: pausing it lowers protection, so it is the signed backup.copy.pause.
      if connectors[i].isBackupCopy { throw err(400, "signed_required", "Pausing a copy of your backup is confirmed on your device: use Pause on the copy's page.") }
      connectors[i].on = false; connectors[i].detail = "Off"
      // An add-on: paused, nothing runs until he resumes it.
      if connectors[i].addon != nil { connectors[i].state = .off; connectors[i].detail = "Paused."; connectors[i].addon?.nextRun = nil }
      return json(connectors[i], missing)
    case ("PUT", "ext", 2):
      guard let i = index(rest[1]) else { throw err(404, "unknown", "No such extension") }
      guard let set = b["settings"] as? [String: Any], !set.isEmpty else { throw err(400, "bad_request", "Send {settings: {KEY: value}}") }
      for (k, v) in set {
        guard let s = connectors[i].settings.firstIndex(where: { $0.key == k }) else { throw err(400, "not_its_setting", "\(k) is not its setting") }
        guard let v = v as? String, v == "true" || v == "false" else { throw err(400, "bad_value", "\(k) is true or false") }
        connectors[i].settings[s].value = v
      }
      return json(connectors[i], missing)
    case ("POST", "more", 3) where rest[2] == "token":
      guard let i = index(rest[1]), connectors[i].auth.contains(where: { $0.kind == .token }) else { throw err(404, "unknown", "No such connector") }
      try connect(i, ["token": b["token"] as? String ?? ""])
      return json(connectors[i], missing)
    case ("POST", "proposals", 1):
      return try propose(b, now: t)
    case ("GET", "proposals", 2):
      guard let i = proposals.firstIndex(where: { $0.id == rest[1] }) else { throw err(404, "unknown", "This proposal was answered or has expired") }
      // An add-on being checked: its tests pass after a few reads (`show(id, "checking")`).
      if proposals[i].addon?.proof?.state == .checking {
        if checkingReads > 0 { checkingReads -= 1 } else { proposals[i].addon?.proof?.state = .passed }
      }
      return proposals[i].full
    case ("DELETE", "proposals", 2):
      guard proposals.contains(where: { $0.id == rest[1] }) else { throw err(404, "unknown", "This proposal was answered or has expired") }
      proposals.removeAll { $0.id == rest[1] }
      return ["ok": true]
    case ("POST", "more", 2):
      guard let i = index(rest[1]) else { throw err(404, "unknown", "No such connector") }
      guard connectors[i].kind == .form else { throw err(400, "bad_request", "\(connectors[i].title) is connected with its keys in Settings ▸ Secrets") }
      let values = (b["values"] as? [String: Any] ?? [:]).compactMapValues { $0 as? String }
      try connect(i, values)
      return json(connectors[i], missing)
    case ("DELETE", "more", 2):
      guard let i = index(rest[1]) else { throw err(404, "unknown", "No such connector") }
      let label = query.first { $0.name == "account" }?.value
      connectors[i].accounts.removeAll { label == nil || $0.label == label }
      if connectors[i].accounts.isEmpty {
        connectors[i].state = .off; connectors[i].detail = "Not connected"
        if connectors[i].id == "garmin" { connectors[i].fields = Self.garminFields }
      } else {
        connectors[i].detail = "Connected: " + connectors[i].accounts.map(\.name).joined(separator: ", ")
      }
      return json(connectors[i], missing)
    case ("POST", "custom", 1):
      guard customAvailable else { throw err(501, "not_enabled", Self.customWhy) }
      let name = (b["name"] as? String ?? "").trimmingCharacters(in: .whitespaces)
      let url = b["url"] as? String ?? "", header = b["header"] as? String ?? ""
      guard CustomServer.validName(name) else { throw err(400, "bad_value", "name: give the server a name, up to 40 characters") }
      guard CustomServer.validURL(url), let host = URL(string: url)?.host else { throw err(400, "bad_value", "url: an https:// address of an MCP server") }
      guard CustomServer.validHeader(header) else { throw err(400, "bad_value", "header: a header name, like Authorization") }
      if host == Self.unreachableHost {
        throw err(422, "unreachable", "\(host) did not answer as an MCP server: the connection was refused.")
      }
      var id = String(name.lowercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) })
      if id.isEmpty { id = "server" }
      let base = id
      var n = 2
      while custom.contains(where: { $0.id == id }) { id = "\(base)\(n)"; n += 1 }
      let c = CustomServer(id: id, name: name, url: url, host: host, header: header, state: .connected,
                           detail: "Connected: " + EnglishCount.of(7, "tool"), tools: 7, at: t)
      custom.append(c)
      return json(c)
    case ("DELETE", "custom", 2):
      guard custom.contains(where: { $0.id == rest[1] }) else { throw err(404, "unknown", "No such server") }
      custom.removeAll { $0.id == rest[1] }
      return ["ok": true]
    default:
      throw err(404, "unknown", "Not found")
    }
  }

  /// As the server: every field checked against its pattern; Slack adds a workspace, Garmin asks for the code it
  /// "emails" (and takes any 6 digits), a password "wrong" fails.
  mutating func connect(_ i: Int, _ values: [String: String]) throws {
    let c = connectors[i]
    // A pasted token (the `token` way in): its one field; otherwise the form's.
    let token = values["token"] != nil ? c.auth.first { $0.kind == .token }?.field : nil
    for f in token.map({ [$0] }) ?? c.fields {
      let v = values[f.name] ?? ""
      if v.isEmpty || (!f.pattern.isEmpty && v.range(of: f.pattern, options: .regularExpression) == nil) {
        throw err(400, "bad_value", "\(f.label): \(f.hint.isEmpty ? "fill it in" : f.hint)")
      }
    }
    switch c.id {
    case "slack":
      let label = values["label"] ?? ""
      if c.accounts.contains(where: { $0.label == label }) { throw err(400, "bad_value", "Workspace nickname: «\(label)» is connected already") }
      connectors[i].accounts.append(.init(label: label, name: "Acme \(label.capitalized) (ann)"))
      connectors[i].state = .connected
      connectors[i].detail = "Connected: " + connectors[i].accounts.map(\.name).joined(separator: ", ")
    case "garmin" where values["code"] != nil:
      connectors[i].state = .connected; connectors[i].fields = Self.garminFields
      connectors[i].detail = "Connected: \(connectors[i].accounts.first?.name ?? "Garmin")"
    case "oura":
      Self.ouraConnected(&connectors[i], Date().timeIntervalSince1970)
      connectors[i].memory?.on = false; connectors[i].memory?.ready = 1240
    case "garmin":
      if values["password"] == "wrong" {
        connectors[i].state = .failed; connectors[i].detail = "Garmin did not accept that email and password."
        return
      }
      connectors[i].accounts = [.init(label: "garmin", name: values["email"] ?? "")]
      connectors[i].state = .waiting; connectors[i].fields = Self.garminCode
      connectors[i].detail = "Garmin emailed you a code. Enter it here to finish."
    default:
      connectors[i].state = .connected; connectors[i].detail = "Connected"
    }
  }

  /// Reads of a proposal still being checked before its check passes.
  var checkingReads = 0

  /// For the captures: [id] in [state] (garmin "waiting" or "failed", any "off"; an add-on's proposal "checking" or
  /// "failed"), or as the demo starts ("reset").
  mutating func show(_ id: String, _ state: String) {
    if state == "reset" { self = DemoMore(); return }
    if let p = proposals.firstIndex(where: { $0.id == id && $0.addon != nil }) {
      switch state {
      case "checking": proposals[p].addon?.proof?.state = .checking; checkingReads = 2
      case "failed":
        proposals[p].addon?.proof = .init(state: .failed, passed: 3, failed: 1,
                                           failure: "test_week: expected 3 runs, got 2 (the note of Dec 5 has no distance).")
      default: break
      }
      return
    }
    guard let i = index(id) else { return }
    switch (id, state) {
    case ("garmin", "waiting"):
      connectors[i].accounts = [.init(label: "garmin", name: "alex@example.com")]
      connectors[i].state = .waiting; connectors[i].fields = Self.garminCode
      connectors[i].detail = "Garmin emailed you a code. Enter it here to finish."
    case ("garmin", "failed"):
      connectors[i].state = .failed; connectors[i].detail = "Garmin did not accept that email and password."
    case ("oura", "off"):
      Self.ouraOff(&connectors[i])
    // How its last fetch ended (invented): only part of it, and why; skipped this time, and why.
    case ("oura", "partial"):
      connectors[i].lastRun = .init(at: Date().timeIntervalSince1970 - 2 * 3600, ok: false, message: "Oura did not send the sleep data.",
                                    end: RunEnd(state: .partial, reason: "Oura did not send the sleep data, so only your activity came in.",
                                               result: RunEnd.Result(count: 3, unit: "item")))
    case ("oura", "skipped"):
      connectors[i].lastRun = .init(at: Date().timeIntervalSince1970 - 2 * 3600, ok: true, message: "",
                                    end: RunEnd(state: .skipped, reason: "Your ring has not synced with Oura since the last fetch, so there was nothing to fetch."))
    case ("oura", "nokeys"):
      Self.ouraOff(&connectors[i]); clientSet = false
    case ("reading-list", "running"):
      connectors[i] = Self.readingList(broken: false)
    case ("oura", "signin"):
      connectors[i].needsSignin = true; connectors[i].detail = "Oura signed you out: sign in again."
    case (_, "off"):
      connectors[i].accounts = []; connectors[i].state = .off; connectors[i].detail = "Not connected"
    default: break
    }
  }

  // MARK: Signed changes (connector.*), after the demo's Secrets checked the signature

  /// Applies a signed `connector.*` change as the server does: approve only what has the digest he read (else `stale`),
  /// and a token only with the hash the payload names (the demo's Secrets checked that).
  mutating func apply(_ op: String, _ args: [String: Any], secret: String? = nil, now t: TimeInterval) -> (ok: Bool, message: String, code: String) {
    let id = args["id"] as? String ?? ""
    switch op {
    case "connector.approve":
      guard let p = proposals.first(where: { $0.id == id }) else { return (false, "This proposal was answered or has expired.", "unknown") }
      guard args["digest"] as? String == p.digest else { return (false, "This proposal changed after you read it: open it again.", "stale") }
      if p.needs.isEmpty == false, secret == nil { return (false, "\(p.title) needs its token to be approved.", "bad_value") }
      if let a = p.addon {
        // An add-on with code of its own: only once its check passed.
        guard a.approvable else { return (false, "Suslik has not finished checking \(p.title) yet.", "not_proven") }
        proposals.removeAll { $0.id == id }
        let cid = p.connectorId ?? p.id
        connectors.removeAll { $0.id == cid }
        connectors.append(MoreConnector(id: cid, title: p.title, kind: .form, state: .connected, detail: "Waiting for its first run.", source: .custom,
                                        auth: [.init(kind: .none, label: "No sign-in")], on: true, digest: p.digest,
                                        addon: Addon(schedule: a.when, reads: a.reads, writes: a.writes, reach: a.reach, gets: a.gets, recipe: a.recipe,
                                                     nextRun: t + 86_400, tests: a.proof?.passed)))
        return (true, "\(p.title) is approved.", "")
      }
      proposals.removeAll { $0.id == id }
      let host = p.summary.domains.first ?? "its server"
      var c = MoreConnector(id: p.id, title: p.title, blurb: p.blurb, reads: p.reads, kind: .form, state: .connected, detail: "Connected",
                            source: .custom, auth: [.init(kind: .none, label: "No sign-in")], on: true, memory: .init(on: false, episodes: 0, ready: 1240),
                            lastRun: .init(at: t, ok: true, message: "1 request to \(host)"), summary: p.summary, digest: p.digest)
      c.steps = []
      connectors.removeAll { $0.id == id }
      connectors.append(c)
      return (true, "\(p.title) is approved and running its first fetch.", "")
    case "connector.on":
      guard let i = index(id), connectors[i].source == .custom else { return (false, "No such connector.", "unknown") }
      guard args["digest"] as? String == connectors[i].digest else { return (false, "This connector changed: open it again.", "stale") }
      connectors[i].on = true; connectors[i].detail = "Connected"
      if connectors[i].addon != nil {
        // Resumed: it runs at its next time again.
        connectors[i].state = .connected
        connectors[i].detail = connectors[i].addon?.lastRun.map { $0.ok ? $0.did : $0.why } ?? "Waiting for its first run."
        connectors[i].addon?.nextRun = t + 6 * 3600
        return (true, "\(connectors[i].title) is running again.", "")
      }
      return (true, "\(connectors[i].title) is on.", "")
    case "addon.rollback":
      guard let i = index(id), let prev = connectors[i].addon?.previous else { return (false, "There is no earlier version to go back to.", "no_previous") }
      guard args["digest"] as? String == prev else { return (false, "This add-on changed: open it again.", "stale") }
      connectors[i].digest = prev
      connectors[i].addon?.previous = nil
      return (true, "\(connectors[i].title) is back to the version before its last change.", "")
    case "connector.delete":
      guard let i = index(id), connectors[i].source == .custom else { return (false, "No such connector.", "unknown") }
      let title = connectors[i].title
      connectors.remove(at: i)
      return (true, args["data"] as? String == "forget" ? "\(title) is deleted, and what it put into memory is being removed." : "\(title) is deleted.", "")
    default:
      return (false, "Unknown change.", "unknown_op")
    }
  }

  /// `PUT /api/v1/connect/more/:id {memory}`.
  mutating func setMemory(_ id: String, on: Bool) throws {
    guard let i = index(id), connectors[i].memory != nil else { throw err(404, "unknown", "No such source") }
    connectors[i].memory?.on = on
    if on, let r = connectors[i].memory?.ready, r > 0 { connectors[i].memory?.episodes += r; connectors[i].memory?.ready = 0 }
  }

  func err(_ status: Int, _ code: String, _ message: String) -> GatewayError {
    GatewayError(status: status, message: message, body: try? JSONSerialization.data(withJSONObject: ["error": message, "code": code]))
  }
}

/// A connector proposed for his approval, as the demo's server keeps it: its definition and the summary the server
/// builds from it. Invented, like all the demo's data.
struct DemoProposal: Sendable {
  var id: String
  var title: String
  var state = "new"
  var at: TimeInterval
  var digest: String
  var blurb: String
  var reads: String
  var summary: ConnectorSummary
  /// The definition's JSON text.
  var definition: String
  /// An add-on's part of the approval sheet; nil for a connector.
  var addon: AddonReview?
  /// The add-on's own id (its description's), when it is not the proposal's: his own proposal of a copy.
  var connectorId: String? = nil
  /// A copy of the backup: its kind (approving it makes the copy's record).
  var copyKind: String? = nil

  /// What it asks him for (token labels): the summary's `needs`.
  var needs: [String] { summary.needs }

  var full: [String: Any] {
    [
      "id": id, "digest": digest, "title": title,
      "summary": ["fetches": summary.fetches, "domains": summary.domains, "every": summary.every, "stores": summary.stores,
                  "needs": summary.needs.map { ["kind": "token", "label": $0] },
                  "script": NSNull()] as [String: Any],
      "definition": (try? JSONSerialization.jsonObject(with: Data(definition.utf8))) ?? definition,
      "transform": NSNull(),
    ].merging(addon.map { ["addon": $0.demoJSON] } ?? [:]) { a, _ in a }
  }

  /// An add-on the assistant wrote in a chat (invented): on Mondays it sends him a line on last week's runs, from his
  /// vault's Garmin notes. Its check passed.
  static func garminWeek(_ at: TimeInterval) -> DemoProposal {
    DemoProposal(
      id: "p00000000000000a1", title: "Garmin week", at: at, digest: "4e1a7c3b9d2f6e0a8c5b1d7f3a9e2c6b0d4f8a1e5c9b3d7f2a6e0c4b8d1f5a9e",
      blurb: "A line on Mondays about your last week of runs.", reads: "Reads a copy of your vault folder Garmin/.",
      summary: ConnectorSummary(lines: ["Every Monday at 08:00, a short message about your last week of runs."]),
      definition: #"{"id":"p00000000000000a1","version":1,"title":"Garmin week","addon":{"entry":"addon.py"}}"#,
      addon: AddonReview(
        when: Addon.words(J(["kind": "weekly", "days": ["mon"], "at": demoNextMonday8()])) ?? "Mondays at 08:00", reads: ["A copy of your vault folder Garmin/, read only."],
        writes: ["Short messages to you, in your Inbox (at most 3 a run)."], reach: ["Nothing on the internet."], gets: ["No keys or passwords."],
        cant: "It runs sealed off: it can't see your other data, your other add-ons, the server's keys, or anyone else's data.",
        proof: .init(state: .passed, passed: 4, trial: .init(ok: true, did: "Would send: You ran 21.4 km in 3 runs this week.", messages: 1,
                                                              message: "You ran 21.4 km in 3 runs this week; your longest was 10.2 km on Saturday.")),
        code: Self.garminCode, tests: Self.garminTests,
        samples: [.init(name: "vault.json", text: #"{"Garmin/2026-11-30 Run.md": "Distance: 5.1 km", "Garmin/2026-12-02 Run.md": "Distance: 6.1 km", "Garmin/2026-12-05 Run.md": "Distance: 10.2 km"}"#)]))
  }

  static let garminCode = #"""
  """Garmin week: a short message on Mondays about last week's runs."""
  import re
  from datetime import date, timedelta

  KM = re.compile(r"Distance:\s*([0-9.]+)\s*km")


  def run(ctx):
      since = date.today() - timedelta(days=7)
      runs = []
      for note in ctx.vault.list("Garmin/"):
          day = date.fromisoformat(note.name[:10])
          m = KM.search(note.text)
          if day >= since and m:
              runs.append((day, float(m.group(1))))
      if not runs:
          return ctx.done("No runs last week.")
      total = sum(km for _, km in runs)
      longest = max(runs, key=lambda r: r[1])
      ctx.message(f"You ran {total:.1f} km in {len(runs)} runs this week; "
                  f"your longest was {longest[1]:.1f} km on {longest[0]:%A}.")
      return ctx.done(f"Sent: {len(runs)} runs")
  """#

  static let garminTests = #"""
  from addon import run


  def test_week(sample_ctx):
      run(sample_ctx)
      assert sample_ctx.messages == ["You ran 21.4 km in 3 runs this week; your longest was 10.2 km on Saturday."]
  """#

  /// Air quality from Open-Meteo's air-quality API (keyless).
  static func airQuality(_ at: TimeInterval) -> DemoProposal {
    DemoProposal(
      id: "air-quality", title: "Air quality", at: at, digest: "5f0c9e2a7b1d4c3e8a6f2b9d0e1c7a4b5f3e2d1c0b9a8f7e6d5c4b3a2f1e0d9c",
      blurb: "The air where you live, day by day.", reads: "Reads the public air-quality forecast from Open-Meteo; needs no account.",
      summary: ConnectorSummary(fetches: ["Reads from air-quality-api.open-meteo.com"], domains: ["air-quality-api.open-meteo.com"],
                                every: "Every 6 hours", stores: ["Each day becomes a memory episode", "A weekly summary of the air, and how it trends"]),
      definition: #"""
      {"id":"air-quality","version":1,"title":"Air quality","blurb":"The air where you live, day by day.",
       "domains":["air-quality-api.open-meteo.com"],"auth":[{"kind":"none","label":"No sign-in"}],
       "fetch":[{"id":"daily","url":"https://air-quality-api.open-meteo.com/v1/air-quality",
                 "query":{"latitude":"52.52","longitude":"13.41","hourly":"pm10,pm2_5,european_aqi","past_days":"7"},
                 "items":"hourly","key":"{time}","every":"6h","backfillDays":7}],
       "episodes":[{"from":"daily","name":"Air quality · {time}","when":"{time}",
                    "body":"Air index {european_aqi|round}, fine dust {pm2_5|round1} µg/m³."}],
       "memory":{"group":"cx_air_quality","kind":"air"}}
      """#)
  }

  /// Withings' body scale and sleep mat: a connector that needs a token, so the approval sheet shows its secure field.
  static func withings(_ at: TimeInterval) -> DemoProposal {
    DemoProposal(
      id: "my-withings", title: "Withings", at: at, digest: "9a1e4c7b2d5f8a0c3e6b9d2f5a8c1e4b7d0a3f6c9e2b5d8a1c4f7e0b3d6a9c2f",
      blurb: "Your weight and sleep from Withings, and how they trend.", reads: "Reads your Withings measures and sleep summaries; changes nothing there.",
      summary: ConnectorSummary(fetches: ["Reads from wbsapi.withings.net"], domains: ["wbsapi.withings.net"],
                                every: "Every day", stores: ["Each night becomes a memory episode", "A monthly summary of weight and sleep"],
                                needs: ["Your Withings token"]),
      definition: #"""
      {"id":"my-withings","version":1,"title":"Withings","blurb":"Your weight and sleep from Withings, and how they trend.",
       "domains":["wbsapi.withings.net"],
       "auth":[{"kind":"token","label":"Personal token","field":{"label":"Withings token","pattern":"^[A-Za-z0-9_-]{20,}$",
                "placeholder":"Paste the token from your Withings developer account","hint":"20 or more letters, digits, - and _"}}],
       "fetch":[{"id":"sleep","url":"https://wbsapi.withings.net/v2/sleep","items":"series","key":"{id}","every":"1d","backfillDays":30}],
       "episodes":[{"from":"sleep","name":"Sleep · {startdate}","when":"{startdate}","body":"Slept {duration|hours} hours."}],
       "memory":{"group":"cx_my_withings","kind":"health"}}
      """#)
  }

  /// Weather from Open-Meteo (keyless, spec §14's e2e example): in the demo already approved, as his own connector.
  static func weather(_ at: TimeInterval) -> DemoProposal {
    DemoProposal(
      id: "my-weather", title: "Weather", at: at, digest: "7c2e9b4d1a6f3e8c5b0d7a2f9e4c1b6d3a8f5e0c7b2d9a4f1e6c3b8d5a0f7e2c",
      blurb: "Daily weather where you live, and how each week compares.", reads: "Reads the public forecast from Open-Meteo; needs no account.",
      summary: ConnectorSummary(fetches: ["Reads from api.open-meteo.com"], domains: ["api.open-meteo.com"],
                                every: "Every 6 hours", stores: ["Each day becomes a memory episode", "A weekly summary of the highs, and how they trend"]),
      definition: #"""
      {"id":"my-weather","version":1,"title":"Weather","blurb":"Daily weather where you live, and how each week compares.",
       "domains":["api.open-meteo.com"],"auth":[{"kind":"none","label":"No sign-in"}],
       "fetch":[{"id":"daily","url":"https://api.open-meteo.com/v1/forecast",
                 "query":{"latitude":"52.52","longitude":"13.41","daily":"temperature_2m_max,temperature_2m_min,precipitation_sum","past_days":"7"},
                 "items":"daily","key":"{time}","every":"6h","backfillDays":7}],
       "episodes":[{"from":"daily","name":"Weather · {time}","when":"{time}",
                    "body":"High {temperature_2m_max|round1} °C, low {temperature_2m_min|round1} °C, rain {precipitation_sum|round1} mm."}],
       "memory":{"group":"cx_my_weather","kind":"weather"}}
      """#)
  }
}

/// The demo's server, away (offline, or down): every call fails as an unreachable server's does, so the captures and
/// tests show what Connections and the first run's step say then.
public struct DemoUnreachable: SectionsBackend {
  public init() {}
  public func sectionsData(_ method: String, _ path: String, query: [URLQueryItem], body: Data?) async throws -> Data {
    throw GatewayError(status: 0, message: "The Internet connection appears to be offline.")
  }
}

// MARK: - Add-ons as the server sends them

extension Addon {
  /// `addon` of a connector, as the server shapes it.
  var demoJSON: [String: Any] {
    var o: [String: Any] = [
      "schedule": schedule, "reads": reads, "writes": writes, "reach": reach, "gets": gets, "recipe": recipe as Any? ?? NSNull(),
      "lastRun": lastRun.map { ["at": $0.at ?? 0, "ok": $0.ok, "did": $0.did, "why": $0.why] as [String: Any] } as Any? ?? NSNull(),
      "lastOk": lastOk as Any? ?? NSNull(), "nextRun": nextRun as Any? ?? NSNull(),
      "previous": previous.map { ["digest": $0] } as Any? ?? NSNull(), "folder": folder as Any? ?? NSNull(), "tests": tests as Any? ?? NSNull(),
    ]
    if let setup { o["setup"] = setup }
    return o
  }
}

extension AddonReview {
  /// `addon` of a proposal's approval sheet, as the server shapes it.
  var demoJSON: [String: Any] {
    [
      "when": when, "reads": reads, "writes": writes, "reach": reach, "gets": gets, "cant": cant, "params": params, "changes": changes,
      "recipe": recipe as Any? ?? NSNull(),
      "proof": proof.map { p -> [String: Any] in
        ["state": p.state.rawValue, "tests": ["passed": p.passed, "failed": p.failed, "failure": p.failure],
         "dryRun": ["ok": p.trial.ok, "did": p.trial.did, "files": p.trial.files, "count": p.trial.count, "messages": p.trial.messages,
                    "why": p.trial.why, "sample": "", "message": p.trial.message] as [String: Any]]
      } as Any? ?? NSNull(),
      "code": code as Any? ?? NSNull(), "tests": tests as Any? ?? NSNull(), "previousCode": previousCode as Any? ?? NSNull(),
      "samples": Dictionary(samples.map { ($0.name, $0.text) }, uniquingKeysWith: { a, _ in a }),
    ]
  }
}

/// The next Monday 08:00 in this device's zone: the demo proposal's next scheduled moment.
private func demoNextMonday8(_ now: Date = Date(), calendar: Calendar = .autoupdatingCurrent) -> Double {
  calendar.nextDate(after: now, matching: DateComponents(hour: 8, minute: 0, weekday: 2), matchingPolicy: .nextTime)?
    .timeIntervalSince1970 ?? now.timeIntervalSince1970
}
