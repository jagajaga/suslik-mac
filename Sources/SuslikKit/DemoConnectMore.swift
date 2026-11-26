import Foundation

// feature: connect.list
/// The demo's More connectors (`more` of `/api/v1/connect` and its routes): the bundled catalog in the contract's demo
/// states: Slack connected with one workspace, Garmin off (its Connect asks for the code Garmin "emails"), Fireflies
/// needing its key, flight prices connected, and his own MCP server Linear. Checks what it is sent as the server does
/// and never keeps a value.
struct DemoMore: Sendable {
  /// false: answers as a server older than More connectors (no `more`).
  var on = true
  var connectors: [MoreConnector]
  /// kind keys: the keys each one needs (the missing ones are read from the demo's Secrets).
  var keys: [String: [Connection.NeededKey]] = ["fireflies": [.init(key: "FIREFLIES_API_KEY", label: "Fireflies API key")]]
  var custom: [CustomServer]
  var customAvailable = true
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
      default: c.detail = "Not connected"
      }
      return c
    }
    custom = [CustomServer(id: "linear", name: "Linear", url: "https://mcp.linear.app/mcp", host: "mcp.linear.app", header: "Authorization",
                           state: .connected, detail: "Connected: " + EnglishCount.of(23, "tool"), tools: 23, at: now)]
  }

  func index(_ id: String) -> Int? { connectors.firstIndex { $0.id == id } }

  func list(_ missing: (String) -> Bool) -> [String: Any] {
    [
      "connectors": connectors.map { json($0, missing) },
      "custom": custom.map(json),
      "customAvailable": customAvailable,
      "customWhy": customAvailable ? "" : Self.customWhy,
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
    ]
  }

  func json(_ c: CustomServer) -> [String: Any] {
    ["id": c.id, "name": c.name, "url": c.url, "host": c.host, "header": c.header, "state": c.state.rawValue, "detail": c.detail,
     "tools": c.tools, "at": c.at ?? 0]
  }

  // MARK: The routes

  mutating func handle(_ method: String, _ rest: [String], query: [URLQueryItem], body b: [String: Any], missing: (String) -> Bool,
                       now t: TimeInterval) throws -> [String: Any] {
    guard on else { throw err(404, "unknown", "Not found") }
    switch (method, rest.first, rest.count) {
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
    for f in c.fields {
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

  /// For the captures: [id] in [state] (garmin "waiting" or "failed", any "off"), or as the demo starts ("reset").
  mutating func show(_ id: String, _ state: String) {
    if state == "reset" { self = DemoMore(); return }
    guard let i = index(id) else { return }
    switch (id, state) {
    case ("garmin", "waiting"):
      connectors[i].accounts = [.init(label: "garmin", name: "alex@example.com")]
      connectors[i].state = .waiting; connectors[i].fields = Self.garminCode
      connectors[i].detail = "Garmin emailed you a code. Enter it here to finish."
    case ("garmin", "failed"):
      connectors[i].state = .failed; connectors[i].detail = "Garmin did not accept that email and password."
    case (_, "off"):
      connectors[i].accounts = []; connectors[i].state = .off; connectors[i].detail = "Not connected"
    default: break
    }
  }

  func err(_ status: Int, _ code: String, _ message: String) -> GatewayError {
    GatewayError(status: status, message: message, body: try? JSONSerialization.data(withJSONObject: ["error": message, "code": code]))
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
