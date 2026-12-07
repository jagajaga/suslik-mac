import Foundation

// feature: settings.backups
/// The demo's copies of the backup (`backup.copies` of GET /api/v1/connect, the routes under
/// /api/v1/connect/backup/copies and the signed `backup.copy.on` / `backup.copy.pause`), as the server answers them
/// (scripts/copies_page.py): Dropbox on, its last copy at 04:52 today; Google Drive made by the assistant and waiting for
/// its sign-in. Each is also one of the add-on rows of `more` (DemoMore.copyRow). The sign-in finishes from the demo's
/// own state: its page is never opened, and the address the app sends back is checked as the server checks it.
/// Invented data only: the account is jane.doe@example.org.
struct DemoCopies: Sendable {
  struct Copy: Sendable {
    var id: String
    var kind: String
    var title: String
    var folder = CopyRecipe.folder
    var account: String?
    var madeBy: String
    /// The record's: new (until turned on), on, paused.
    var record: String
    /// The sign-in: nil, "open_url" (its page handed out), or "checking" (reads until it is ready).
    var signin: String?
    var checkingReads = 0
    var signedIn = false
    var lastRun: (at: TimeInterval, ok: Bool)?
    var why = ""
    var running: TimeInterval?
    var nowAfter: TimeInterval?
  }

  static let account = "jane.doe@example.org"
  /// How long a demo copy runs.
  static let runs: TimeInterval = 4
  static let grants = [
    "dropbox": "Dropbox will ask you to allow rclone, the copying tool Suslik uses. It gets access to your whole Dropbox; Suslik only writes its copy into the folder below.",
    "drive": "Google will ask you to allow rclone, the copying tool Suslik uses. It gets access only to the files it makes in your Drive.",
  ]
  static let titles = ["dropbox": "Dropbox", "drive": "Google Drive"]
  static let ordinals = ["Second", "Third", "Fourth", "Fifth"]

  var copies: [Copy]

  init(now: TimeInterval = Date().timeIntervalSince1970) {
    var at = DemoMore.today(at: 4, now) + 52 * 60
    if at > now { at -= 86_400 }
    copies = [
      Copy(id: "my-copy-dropbox", kind: "dropbox", title: "Dropbox", account: Self.account, madeBy: "app", record: "on", signedIn: true,
           lastRun: (at, true)),
      Copy(id: "my-copy-drive", kind: "drive", title: "Google Drive", madeBy: "assistant", record: "new"),
    ]
  }

  func index(_ id: String) -> Int? { copies.firstIndex { $0.id == id } }
  var canAdd: Bool { copies.count < 4 }

  /// The copies' runs and checks move on with the clock.
  mutating func settle(_ t: TimeInterval) {
    for i in copies.indices {
      if let s = copies[i].running, t - s >= Self.runs { copies[i].running = nil; copies[i].lastRun = (s + Self.runs, true) }
    }
  }

  /// `copies`, `canAddCopy`, `copyKinds` of the summary.
  func summary(_ t: TimeInterval) -> [String: Any] {
    ["copies": copies.indices.map { view($0, t) }, "canAddCopy": canAdd,
     "copyKinds": [["kind": "dropbox", "title": "Dropbox"], ["kind": "drive", "title": "Google Drive"]]]
  }

  /// One `Copy`, as the server shapes it.
  func view(_ i: Int, _ t: TimeInterval) -> [String: Any] {
    let c = copies[i]
    var state: String, detail: String, actions: [String]
    var login: Any = NSNull()
    switch (c.record, c.signin) {
    case ("on", _):
      state = c.lastRun?.ok == false ? "failed" : "on"
      detail = state == "failed" ? c.why : c.lastRun != nil ? "Copied every night after the backup." : "On: the first copy starts now."
      actions = ["now", "pause", "remove"]
    case ("paused", _):
      state = "paused"; detail = "Paused: no copy is made until you resume it."; actions = ["resume", "remove"]
    case (_, "open_url"?):
      state = "signing_in"; detail = "Allow it in your browser, then come back to Suslik."; actions = ["signin", "remove"]
      login = ["kind": "oauth2", "state": "open_url", "detail": detail, "url": Self.page(c),
               "catch": ["http://localhost:53682/", "http://127.0.0.1:53682/"],
               "input": ["name": "redirect", "label": "The address your browser shows after you allow it", "secret": true] as [String: Any]] as [String: Any]
    case (_, "checking"?):
      state = "checking"; detail = "Checking \(c.title): the account and the folder."; actions = ["remove"]
    default:
      if c.signedIn {
        state = "ready"; detail = "The folder is empty: the first copy uploads the whole backup."; actions = ["on", "signin", "remove"]
      } else {
        state = "needs_signin"; detail = "Not on yet: sign in to \(c.title), then turn it on."; actions = ["signin", "remove"]
      }
    }
    return [
      "id": c.id, "kind": c.kind, "title": c.title, "label": "\(Self.ordinals[min(i, 3)]) copy: \(c.title)",
      "place": "\(c.title) ▸ \(c.folder)", "account": c.account as Any? ?? NSNull(), "madeBy": c.madeBy, "state": state, "detail": detail,
      "lastRun": c.lastRun.map { ["at": Int($0.at), "ok": $0.ok] as [String: Any] } as Any? ?? NSNull(),
      "lastOk": c.lastRun.flatMap { $0.ok ? Int($0.at) : nil } as Any? ?? NSNull(),
      "running": c.running.map { ["since": Int($0)] } as Any? ?? NSNull(),
      "copyNowAfter": c.nowAfter.flatMap { $0 > t ? Int($0) : nil } as Any? ?? NSNull(),
      "signin": ["login": login], "head": state == "ready" ? Self.head(c) as Any : NSNull(), "grant": Self.grants[c.kind] as Any? ?? NSNull(),
      "actions": actions, "signed": actions.filter { $0 == "on" || $0 == "pause" },
    ]
  }

  static func head(_ c: Copy) -> String { "demohead" + String(c.id.filter(\.isLetter).prefix(4)) }

  static func page(_ c: Copy) -> String {
    c.kind == "drive" ? "https://accounts.google.com/o/oauth2/auth?client_id=demo&state=demo-\(c.id)"
      : "https://dropbox.example.com/oauth2/authorize?client_id=demo&state=demo-\(c.id)"
  }

  /// The add-on row's part a copy decides (scripts/backup_copies.py addon_view): its state, sentence and step to do.
  func row(_ id: String) -> (state: MoreConnector.State, detail: String, setup: String?, lastRun: Addon.Run?)? {
    guard let c = index(id).map({ copies[$0] }) else { return nil }
    let run = c.lastRun.map { Addon.Run(at: $0.at, ok: $0.ok, did: $0.ok ? "Copied the backup to \(c.title)." : "", why: $0.ok ? "" : c.why) }
    switch c.record {
    case "paused": return (.off, "Paused.", nil, run)
    case "on": return run?.ok == false ? (.failed, c.why, nil, run) : (.connected, run?.did ?? "On: the first copy runs after the next backup.", nil, run)
    default:
      let setup = c.signin == "checking" ? "Checking \(c.title)." : c.signedIn ? "Finish setting up: turn the copy on." : "Finish setting up: sign in to \(c.title)."
      return (.waiting, setup, setup, run)
    }
  }

  // MARK: The routes (…/backup/copies/:id[/…])

  mutating func handle(_ method: String, _ rest: [String], body b: [String: Any], now t: TimeInterval) throws -> [String: Any] {
    guard let id = rest.first, let i = index(id) else { throw Self.err(404, "unknown", "No such copy") }
    switch (method, Array(rest.dropFirst())) {
    case ("GET", []):
      if copies[i].signin == "checking" {
        if copies[i].checkingReads > 0 { copies[i].checkingReads -= 1 } else {
          copies[i].signin = nil; copies[i].signedIn = true; copies[i].account = Self.account
        }
      }
    case ("POST", ["signin"]):
      guard copies[i].record == "new" else { throw Self.err(409, "wrong_state", "This copy is or was on: remove it and add it again to sign in to another account.") }
      copies[i].signin = "open_url"
    case ("POST", ["signin", "input"]):
      guard copies[i].signin == "open_url" else { throw Self.err(409, "wrong_state", "No sign-in is waiting. Start it again.") }
      let v = (b["values"] as? [String: Any])?["redirect"] as? String ?? ""
      guard v.hasPrefix("http://localhost:53682/?") || v.hasPrefix("http://127.0.0.1:53682/?"),
            let q = URLComponents(string: v)?.queryItems, q.contains(where: { $0.name == "code" }) else {
        throw Self.err(400, "bad_redirect", "That isn't the address your browser showed after you allowed it.")
      }
      guard q.first(where: { $0.name == "state" })?.value == "demo-\(id)" else {
        throw Self.err(400, "stale", "That address belongs to another sign-in. Start the sign-in again.")
      }
      copies[i].signin = "checking"; copies[i].checkingReads = 1
    case ("DELETE", ["signin"]):
      copies[i].signin = nil
    case ("PUT", []):
      guard b["on"] as? Bool == true else { throw Self.err(400, "bad_request", "Send {on: true} to resume") }
      guard copies[i].record == "paused" else { throw Self.err(400, "signed_required", "Turning a copy on is a signed change: backup.copy.on") }
      copies[i].record = "on"
    case ("POST", ["now"]):
      guard copies[i].record == "on" else { throw Self.err(409, "off", "This copy is not on.") }
      if copies[i].running != nil { throw Self.err(409, "running", "A copy is running now") }
      if let after = copies[i].nowAfter, after > t {
        throw Self.err(429, "too_soon", "One Copy now an hour", ["retryAfterSec": Int(after - t)])
      }
      copies[i].running = t; copies[i].nowAfter = t + 3600
      return ["started": true, "since": Int(t)]
    default:
      throw Self.err(404, "unknown", "Not found")
    }
    return view(i, t)
  }

  // MARK: Signed changes, after the demo's Secrets checked the signature

  mutating func apply(_ op: String, _ args: [String: Any], now t: TimeInterval) -> (ok: Bool, message: String, code: String) {
    guard let i = index(args["id"] as? String ?? "") else { return (false, "No such copy.", "unknown") }
    switch op {
    case "backup.copy.on":
      guard copies[i].record == "new", copies[i].signedIn, copies[i].signin == nil else { return (false, "This copy isn't checked yet.", "not_ready") }
      guard args["head"] as? String == Self.head(copies[i]) else { return (false, "This copy changed since you saw it: open it again.", "stale") }
      copies[i].record = "on"; copies[i].running = t
      return (true, "The copy to \(copies[i].title) is on; its first copy starts now.", "")
    case "backup.copy.pause":
      guard copies[i].record == "on" else { return (false, "This copy is not on.", "wrong_state") }
      copies[i].record = "paused"; copies[i].running = nil
      return (true, "The copy to \(copies[i].title) is paused.", "")
    default:
      return (false, "Unknown change.", "unknown_op")
    }
  }

  /// A `backup-copy` add-on approved: its record, new and waiting for its sign-in.
  mutating func make(_ id: String, kind: String) {
    guard index(id) == nil else { return }
    copies.append(Copy(id: id, kind: kind, title: Self.titles[kind] ?? kind, madeBy: "app", record: "new"))
  }

  mutating func remove(_ id: String) { copies.removeAll { $0.id == id } }

  static func err(_ status: Int, _ code: String, _ message: String, _ extra: [String: Any] = [:]) -> GatewayError {
    var b: [String: Any] = ["error": message, "code": code]
    b.merge(extra) { $1 }
    return GatewayError(status: status, message: message, body: try? JSONSerialization.data(withJSONObject: b), retryAfter: extra["retryAfterSec"] as? Int)
  }
}

extension DemoMore {
  /// A copy's add-on row (the `backup-copy` recipe's card), in the state its copy says.
  static func copyRow(_ id: String, title: String, kind: String) -> MoreConnector {
    MoreConnector(
      id: id, title: "Copy of my backups in \(title)", kind: .form, state: .waiting, detail: "", source: .custom,
      auth: [.init(kind: .none, label: "No sign-in")], on: true, digest: String(repeating: kind == "drive" ? "e" : "d", count: 64),
      addon: Addon(schedule: "After the nightly backup", writes: ["A copy of your encrypted backup, in the place you sign in to."],
                   reach: ["The place you sign in to, through Suslik's backup copying tool."], gets: ["No keys or passwords."], recipe: CopyRecipe.name))
  }

  /// The copies' rows follow their copies: added, removed, and in their states.
  mutating func sync(_ copies: DemoCopies) {
    connectors.removeAll { $0.isBackupCopy && copies.index($0.id) == nil }
    for c in copies.copies where index(c.id) == nil { connectors.append(Self.copyRow(c.id, title: c.title, kind: c.kind)) }
    for (i, c) in connectors.enumerated() where c.isBackupCopy {
      guard let r = copies.row(c.id) else { continue }
      connectors[i].state = r.state; connectors[i].detail = r.detail; connectors[i].on = r.state != .off
      connectors[i].addon?.setup = r.setup; connectors[i].addon?.lastRun = r.lastRun; connectors[i].addon?.lastOk = r.lastRun?.ok == true ? r.lastRun?.at : nil
    }
  }

  /// His own proposal of a backup copy (POST /api/v1/connect/proposals): checked as the server checks a `backup-copy`
  /// description, kept for his approval; its id is the proposal's, the add-on's id the description's.
  mutating func propose(_ b: [String: Any], now t: TimeInterval) throws -> [String: Any] {
    let def: [String: Any]? = (b["definition"] as? [String: Any])
      ?? (b["definition"] as? String).flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
    guard let def, let cid = def["id"] as? String, let title = def["title"] as? String,
          let a = def["addon"] as? [String: Any], a["recipe"] as? String == CopyRecipe.name,
          let kind = (a["with"] as? [String: Any])?["kind"] as? String, DemoCopies.titles[kind] != nil else {
      throw err(422, "invalid", "The demo takes only a copy of your backups here")
    }
    guard BackupCopy.validId(cid), index(cid) == nil, !proposals.contains(where: { $0.connectorId == cid }) else {
      throw err(422, "invalid", "There is already an add-on with the id \(cid)")
    }
    let n = proposals.count + 1
    let pid = String(format: "p00000000000000c%x", n)
    let place = DemoCopies.titles[kind] ?? kind
    let text = (try? JSONSerialization.data(withJSONObject: def, options: [.sortedKeys, .withoutEscapingSlashes])).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    proposals.append(DemoProposal(
      id: pid, title: title, at: t, digest: String(repeating: "c", count: 63) + String(n % 10), blurb: def["blurb"] as? String ?? "", reads: "",
      summary: ConnectorSummary(lines: ["After every nightly backup, a copy of it in \(place)."]), definition: text,
      addon: AddonReview(when: "After the nightly backup", writes: ["A copy of your encrypted backup, in the place you sign in to."],
                         reach: ["The place you sign in to, through Suslik's backup copying tool."], gets: ["No keys or passwords."],
                         cant: "It runs sealed off: it can't see your other data, your other add-ons and connections, the server's keys, or anyone else's data.",
                         recipe: CopyRecipe.name),
      connectorId: cid, copyKind: kind))
    return ["id": pid, "digest": proposals[proposals.count - 1].digest, "title": title]
  }
}
