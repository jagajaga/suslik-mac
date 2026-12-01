import Foundation

// feature: connect.google_setup
/// The demo's Google setup (docs/API.md "Google setup"): the server's answer computed from the demo's state as the
/// gateway computes it, the redirect check and the live check without Google, and "Link account" answered by itself a
/// few looks after the consent page opened (the demo has no Google account to approve with).
struct DemoGoogleSetup: @unchecked Sendable {
  struct Notes: Sendable {
    var parts: [String]; var actions: Bool; var triage: Bool; var linkedAt: TimeInterval; var expiresAt: TimeInterval = 0
    /// Google Drive: "full", "read" or nil.
    var drive: String? = nil
  }

  /// The client's path and type, once the demo's client is saved ("" before).
  var path = ""
  var type = ""
  /// The client lacks the server's redirect address until Check Again (a capture's state).
  var redirectMissing = false
  /// A new link comes back as one made while the app is in Testing (a capture's state).
  var testing = false
  /// The live check finds Calendar off in the project (a capture's state).
  var calendarOff = false
  var notes: [String: Notes] = [:]
  var check: [String: Any]?
  var checkedRedirects = false

  static let callback = "https://suslik-demo.example.org/api/v1/connect/google/callback"
  static let console = "https://console.cloud.google.com"
  static let project = "123456789012"

  func links(_ clientSet: Bool) -> [String: Any] {
    let p = clientSet ? "project=\(Self.project)" : ""
    func q(_ u: String, _ sep: String = "?") -> String { p.isEmpty ? u : u + sep + p }
    return [
      "personal": "\(Self.console)/auth/overview/personal?clientType=web", "project": "\(Self.console)/projectcreate",
      "apis": q("\(Self.console)/flows/enableapi?apiid=gmail.googleapis.com,calendar-json.googleapis.com,people.googleapis.com", "&"),
      "consent": q("\(Self.console)/auth/overview"), "publish": q("\(Self.console)/auth/audience"),
      "client": q("\(Self.console)/auth/clients/create"), "clients": q("\(Self.console)/auth/clients"),
      "permissions": "https://myaccount.google.com/permissions",
    ]
  }

  /// `GoogleSetup` as the gateway answers it (suslik/src/connect.js googleSetup).
  func answer(clientSet: Bool, accounts: [[String: String]], login: [String: Any]?) -> [String: Any] {
    let redirect = !clientSet ? "unknown" : redirectMissing ? "missing" : "ok"
    let list: [[String: Any]] = accounts.map { a in
      let label = a["label"] ?? ""
      let n = notes[label]
      return ["label": label, "email": a["email"] ?? "", "parts": n.map { $0.parts as Any } ?? NSNull(), "actions": n?.actions ?? false,
              "triage": n?.triage ?? false, "drive": n?.drive ?? NSNull(), "linkedAt": n?.linkedAt ?? 0, "expiresAt": n?.expiresAt ?? 0]
    }
    let newest = notes.values.map(\.linkedAt).max() ?? 0
    let testingNow = notes.values.contains { $0.expiresAt > 0 }
    let disabled = ((check?["accounts"] as? [[String: Any]]) ?? []).contains { a in
      ((a["apis"] as? [String: [String: Any]]) ?? [:]).values.contains { $0["state"] as? String == "disabled" }
    }
    let clientDone = clientSet && redirect != "missing"
    let checked = (check?["ok"] as? Bool ?? false) && ((check?["at"] as? TimeInterval) ?? 0) >= newest && !accounts.isEmpty
    let done: [String: Bool] = [
      "personal": clientDone, "project": clientSet, "apis": clientSet && !disabled && !accounts.isEmpty, "consent": clientSet, "publish": clientSet && !testingNow,
      "client": clientDone, "link": !accounts.isEmpty, "check": checked,
    ]
    let paths = ["personal": ["personal", "apis", "link", "check"], "external": ["project", "consent", "publish", "client", "apis", "link", "check"]]
    let next = paths.mapValues { ids in ids.first { done[$0] != true } ?? ids.last! }
    return [
      "path": path, "paths": paths, "done": done, "next": next, "finished": clientDone && !accounts.isEmpty && checked,
      "via": "server", "clientType": "web",
      "redirectUris": [["uri": Self.callback, "required": true, "state": redirect],
                       ["uri": "http://localhost:8765/", "required": false, "state": clientSet ? "ok" : "unknown"]],
      "links": links(clientSet),
      "client": ["set": clientSet, "project": clientSet ? Self.project : "", "type": type, "path": path, "checkedAt": 0],
      "accounts": list, "testing": testingNow, "check": check ?? NSNull(), "login": login ?? NSNull(), "labelPattern": SecretsLabel.pattern,
    ]
  }

  /// The live check: counts per account and part; Calendar off when the capture asks for it.
  mutating func runCheck(accounts: [[String: String]], at: TimeInterval) {
    let rows: [[String: Any]] = accounts.enumerated().map { i, a in
      let n = notes[a["label"] ?? ""]
      let parts = n?.parts ?? ["gmail", "calendar", "contacts"]
      var apis: [String: Any] = [:]
      for (p, count) in [("gmail", 48_210 - i * 40_000), ("calendar", 3 - i), ("contacts", 412 - i * 300)] {
        if !parts.contains(p) { apis[p] = ["state": "skipped", "count": 0]; continue }
        if p == "calendar" && calendarOff {
          apis[p] = ["state": "disabled", "count": 0, "message": "This API is off in your Google Cloud project: turn it on, wait a minute, check again",
                     "fixUrl": "\(Self.console)/flows/enableapi?apiid=calendar-json.googleapis.com&project=\(Self.project)"]
        } else {
          apis[p] = ["state": "ok", "count": max(1, count)]
        }
      }
      return ["label": a["label"] ?? "", "email": a["email"] ?? "", "token": ["ok": true, "message": ""], "apis": apis]
    }
    let ok = !rows.isEmpty && rows.allSatisfy { r in ((r["apis"] as? [String: [String: Any]]) ?? [:]).values.allSatisfy { ["ok", "skipped"].contains($0["state"] as? String ?? "") } }
    check = ["at": at, "ok": ok, "accounts": rows]
  }
}

extension DemoConnections {
  /// Google Drive's connector (`api/v1/connect/more/google-drive`): its sign-in answers at once for the account asked
  /// (the demo has no Google), its Remove gives Drive up for one account.
  mutating func googleDriveRoute(_ method: String, _ rest: [String], query: [URLQueryItem]) throws -> [String: Any]? {
    guard rest.count >= 2, rest[0] == "more", rest[1] == "google-drive", let gi = index("google") else { return nil }
    let asked = query.first { $0.name == "account" }?.value
    let labels = items[gi].accounts.compactMap { $0["label"] }
    switch (method, rest.count) {
    case ("POST", 3) where rest[2] == "oauth":
      guard let label = asked ?? labels.first(where: { google.notes[$0]?.drive != "full" }), google.notes[label] != nil else {
        throw err(400, "bad_request", "Link a Google account first")
      }
      google.notes[label]?.drive = "full"
      return ["url": "https://accounts.google.com/o/oauth2/v2/auth?state=demo-drive"]
    case ("DELETE", 2):
      for l in labels where asked == nil || l == asked { google.notes[l]?.drive = nil }
    default: return nil
    }
    let with = labels.filter { google.notes[$0]?.drive != nil }
    return ["id": "google-drive", "title": "Google Drive (Docs, Sheets, Slides)", "kind": "oauth2", "state": with.isEmpty ? "off" : "connected",
            "detail": with.isEmpty ? "Not connected" : "Connected: " + with.joined(separator: ", "),
            "accounts": with.map { ["label": $0, "name": $0] }, "multiple": true, "auth": [["kind": "oauth2", "label": "Sign in with Google"]]]
  }

  /// The Google setup's routes (`api/v1/connect/google/setup|redirects|check`).
  mutating func googleSetupRoute(_ method: String, _ what: String, _ missing: (String) -> Bool, _ t: TimeInterval) throws -> Data? {
    guard let i = index("google") else { return nil }
    let clientSet = !missing("GOOGLE_OAUTH_CLIENT_ID") && !missing("GOOGLE_OAUTH_CLIENT_SECRET")
    switch (method, what) {
    case ("GET", "setup"): break
    case ("POST", "redirects"):
      guard clientSet else { throw err(400, "needs_keys", "Add your Google OAuth client first", ["needs": ["GOOGLE_OAUTH_CLIENT_ID", "GOOGLE_OAUTH_CLIENT_SECRET"]]) }
      if google.checkedRedirects { google.redirectMissing = false }
      google.checkedRedirects = true
    case ("POST", "check"):
      guard clientSet else { throw err(400, "needs_keys", "Add your Google OAuth client first", ["needs": ["GOOGLE_OAUTH_CLIENT_ID", "GOOGLE_OAUTH_CLIENT_SECRET"]]) }
      google.runCheck(accounts: items[i].accounts, at: t)
    default: return nil
    }
    return json(google.answer(clientSet: clientSet, accounts: items[i].accounts, login: logins["google"].map { login("google", $0) }))
  }
}

extension DemoBackend {
  /// For the captures and tests: the Google setup in a known state. `fresh`: no client and no account (a new server);
  /// else the client saved on [path], with [accounts] linked.
  public func demoGoogleSetup(fresh: Bool, path: String = "personal", accounts: [String] = [], redirectMissing: Bool = false,
                              testing: Bool = false, calendarOff: Bool = false, checked: Bool = false,
                              drive: [String: String] = [:], parts: [String: [String]] = [:], actions: [String] = [], partsUnknown: [String] = []) {
    let now = Date().timeIntervalSince1970
    var g = DemoGoogleSetup()
    g.path = fresh ? "" : path
    g.type = fresh ? "" : "web"
    g.redirectMissing = redirectMissing
    g.calendarOff = calendarOff
    g.testing = testing
    for k in ["GOOGLE_OAUTH_CLIENT_ID", "GOOGLE_OAUTH_CLIENT_SECRET"] {
      if let i = account.secrets.keys.firstIndex(where: { $0.key == k }) {
        account.secrets.keys[i].set = !fresh
        account.secrets.keys[i].last4 = fresh ? nil : (k.hasSuffix("ID") ? ".com" : "x9Qa")
      }
    }
    guard let gi = account.connect.index("google") else { return }
    let emails = ["personal": "alex@example.com", "work": "alex@northwind.example"]
    account.connect.items[gi].accounts = accounts.map { ["label": $0, "email": emails[$0] ?? "alex+\($0)@example.com"] }
    for a in accounts { g.notes[a] = .init(parts: ["gmail", "calendar", "contacts"], actions: false, triage: false, linkedAt: now - 60, expiresAt: testing ? now + 6 * 86_400 : 0) }
    for (a, d) in drive where g.notes[a] != nil { g.notes[a]?.drive = d }
    for a in actions where g.notes[a] != nil { g.notes[a]?.actions = true }
    for a in partsUnknown { g.notes[a] = nil }
    for (a, p) in parts where g.notes[a] != nil { g.notes[a]?.parts = p }
    account.connect.items[gi].state = accounts.isEmpty ? (fresh ? "needs_keys" : "ready") : "connected"
    account.connect.items[gi].detail = accounts.isEmpty ? (fresh ? "Needs your Google OAuth client (Settings ▸ Secrets)" : "On; not signed in yet")
      : "Connected: " + account.connect.items[gi].accounts.compactMap { $0["email"] }.joined(separator: ", ")
    if checked { g.runCheck(accounts: account.connect.items[gi].accounts, at: now) }
    account.connect.google = g
    account.connect.logins["google"] = nil
  }
}
