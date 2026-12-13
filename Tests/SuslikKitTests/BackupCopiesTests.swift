import Foundation
import Testing
@testable import SuslikKit

/// The copies of his backup (feature: settings.backups): a `Copy` read as the server shapes it (and as its strict shape
/// says), what the add-on's sheet shows in each state, the Backups page's rows and "Add a copy"'s description, the
/// catch of the sign-in's answer (only this sign-in's `state`, on 53682 of both loopback addresses, nothing opened when
/// the port is taken), and the setup as the demo server takes it: Turn on and Pause signed, Resume and Copy now not.
@MainActor @Suite(.serialized) struct BackupCopiesTests {
  nonisolated static func copy(_ state: String, _ extra: [String: Any] = [:]) -> [String: Any] {
    var o: [String: Any] = [
      "id": "my-copy-dropbox", "kind": "dropbox", "title": "Dropbox", "label": "Second copy: Dropbox", "place": "Dropbox ▸ Suslik backup copy",
      "account": "jane.doe@example.org", "madeBy": "app", "state": state, "detail": "A sentence.", "lastRun": NSNull(), "lastOk": NSNull(),
      "running": NSNull(), "copyNowAfter": NSNull(), "signin": ["login": NSNull()], "head": NSNull(),
      "grant": "Dropbox will ask you to allow rclone.", "actions": ["signin", "remove"], "signed": [String](),
    ]
    o.merge(extra) { _, b in b }
    return o
  }

  static func parse(_ o: [String: Any]) throws -> BackupCopy {
    try BackupCopy.parse(try JSONSerialization.data(withJSONObject: o))
  }

  nonisolated(unsafe) static let login: [String: Any] = ["login": ["kind": "oauth2", "state": "open_url", "detail": "Allow it.", "url": "https://www.dropbox.com/oauth2/authorize?state=s1",
                                               "catch": ["http://localhost:53682/", "http://127.0.0.1:53682/"],
                                               "input": ["name": "redirect", "label": "The address your browser shows", "secret": true] as [String: Any]] as [String: Any]]

  @Test func readsACopyAsTheServerShapesIt() throws {
    let o = Self.copy("signing_in", ["signin": Self.login, "lastRun": ["at": 1_795_000_000, "ok": false], "running": ["since": 1_795_000_100],
                                     "copyNowAfter": 1_795_003_600, "actions": ["signin", "remove"]])
    #expect(ExtensionShape.problems(o, ExtensionShape.def("copy"), "$").isEmpty, "the test's copy is one the server may send")
    let c = try Self.parse(o)
    #expect(c.id == "my-copy-dropbox" && c.title == "Dropbox" && c.label == "Second copy: Dropbox" && c.place == "Dropbox ▸ Suslik backup copy")
    #expect(c.account == "jane.doe@example.org" && c.state == .signingIn && c.lastRun == .init(at: 1_795_000_000, ok: false))
    #expect(c.running == 1_795_000_100 && c.copyNowAfter == 1_795_003_600 && c.grant == "Dropbox will ask you to allow rclone.")
    #expect(c.login?.url.absoluteString == "https://www.dropbox.com/oauth2/authorize?state=s1" && c.login?.inputLabel == "The address your browser shows")
    // A page that is not https is never opened; an id that is not a copy's is not one.
    var http = Self.login
    http["login"] = (Self.login["login"] as! [String: Any]).merging(["url": "http://evil.example/?state=s1"]) { _, b in b }
    #expect(try Self.parse(Self.copy("signing_in", ["signin": http])).login == nil)
    #expect(throws: (any Error).self) { try Self.parse(Self.copy("on", ["id": "../secrets"])) }
    #expect(try Self.parse(Self.copy("someday")).state == nil, "a state this app does not know")
  }

  /// The demo's whole answer has the server's strict shape, copies included, and its copies are joined to add-on rows.
  @Test func theDemosCopiesHaveTheServersShape() async throws {
    let demo = DemoBackend(wordDelay: 0)
    let d = try await demo.connectionsData()
    let o = try #require(try JSONSerialization.jsonObject(with: d) as? [String: Any])
    #expect(ExtensionShape.overviewProblems(o).isEmpty, "\(ExtensionShape.overviewProblems(o))")
    let l = try Connections.parse(d)
    let copies = try #require(l.extensions?.backup?.copies)
    #expect(copies.map(\.id) == ["my-copy-dropbox", "my-copy-drive"] && copies.map(\.state) == [.on, .needsSignin])
    #expect(copies[0].account == "jane.doe@example.org" && copies[0].lastRun?.ok == true && copies[1].madeBy == "assistant")
    #expect(l.extensions?.backup?.canAddCopy == true && l.extensions?.backup?.copyKinds.map(\.kind) == ["dropbox", "drive"])
    let rows = try #require(l.more?.addons.filter(\.isBackupCopy))
    #expect(rows.map(\.id) == ["my-copy-dropbox", "my-copy-drive"] && rows.map(\.state) == [.connected, .waiting])
    #expect(rows[1].addon?.setup == "Finish setting up: sign in to Google Drive." && l.backupCopy("my-copy-drive")?.title == "Google Drive")
  }

  // MARK: What the sheet shows, state by state

  @Test func eachStateSaysWhatToDo() throws {
    let now = Date(timeIntervalSince1970: 1_795_010_000)
    func part(_ s: String, _ extra: [String: Any] = [:], paste: Bool = true) throws -> CopyPart {
      CopyPart(try Self.parse(Self.copy(s, extra)), canPaste: paste, now: now)
    }
    let needs = try part("needs_signin")
    #expect(needs.actions == [.signIn(String(localized: "Sign in to Dropbox"))] && needs.grant == "Dropbox will ask you to allow rclone." && needs.tone == .warn)
    #expect(needs.lastCopy == nil && !needs.progress)
    #expect(try part("needs_signin", ["actions": ["remove"]]).actions.isEmpty, "no sign-in the server does not offer")
    let signing = try part("signing_in", ["signin": Self.login])
    #expect(signing.progress && signing.actions == [.cancelSignIn] && signing.paste == "The address your browser shows" && signing.grant == nil)
    // The iPhone's sign-in window has no address to paste: no field there.
    #expect(try part("signing_in", ["signin": Self.login], paste: false).paste == nil)
    let checking = try part("checking", ["actions": ["remove"]])
    #expect(checking.progress && checking.actions.isEmpty)
    #expect(try part("ready", ["head": "abc", "actions": ["on", "signin", "remove"]]).actions == [.turnOn])
    #expect(try part("ready", ["head": NSNull(), "actions": ["on", "remove"]]).actions.isEmpty, "nothing to sign without a head")
    let refused = try part("refused", ["actions": ["signin", "remove"]])
    #expect(refused.tone == .bad && refused.actions == [.signIn(String(localized: "Sign in again"))])
    #expect(try part("refused", ["actions": ["remove"]]).actions.isEmpty)
    let on = try part("on", ["lastRun": ["at": 1_795_000_000, "ok": true], "actions": ["now", "pause", "remove"]])
    #expect(on.actions == [.copyNow] && on.copyNowWhy == nil && on.lastCopy?.hasPrefix(String(localized: "Copied · ")) == true && on.tone == .plain)
    let failed = try part("failed", ["lastRun": ["at": 1_795_000_000, "ok": false], "actions": ["now", "pause", "remove"]])
    #expect(failed.tone == .bad && failed.lastCopy?.hasPrefix(String(localized: "Failed · ")) == true)
    #expect(try part("on", ["actions": ["now"]]).lastCopy == String(localized: "No copy yet"))
    let soon = try part("on", ["copyNowAfter": 1_795_013_600, "actions": ["now"]])
    #expect(soon.copyNowWhy?.hasPrefix("Try again after ") == true && soon.actions == [.copyNow])
    #expect(try part("on", ["running": ["since": 1_795_009_000], "actions": ["now"]]).copyNowWhy == String(localized: "A copy is running now."))
    let paused = try part("paused", ["actions": ["resume", "remove"]])
    #expect(paused.actions.isEmpty && paused.tone == .quiet)
    #expect(CopyPart.removeNote("Dropbox") == "The copy already in Dropbox stays there; delete it there if you want it gone.")
  }

  @Test func theBackupsPageListsTheCopies() throws {
    let now = Date(timeIntervalSince1970: 1_795_010_000)
    func line(_ s: String, _ extra: [String: Any] = [:]) throws -> BackupPage.Line { BackupPage.copyLine(try Self.parse(Self.copy(s, extra)), now: now) }
    #expect(try line("on", ["lastRun": ["at": 1_795_000_000, "ok": true]]).tone == .good)
    #expect(try line("on").value == String(localized: "On · no copy yet"))
    let failed = try line("failed", ["lastRun": ["at": 1_795_000_000, "ok": false]])
    #expect(failed.tone == .bad && failed.detail == "A sentence." && failed.title == "Second copy: Dropbox")
    #expect(try line("needs_signin").value == "Not on yet: sign in to Dropbox")
    #expect(try line("on", ["running": ["since": 1]]).value == String(localized: "Copying now"))
    var s = Extensions.BackupSummary(offServer: true, last: nil, problem: nil, hasPage: true)
    #expect(BackupPage(s, now: now).copies == nil && BackupPage(s, now: now).addCopy == nil, "an older server: no Copies section")
    s.copies = [try Self.parse(Self.copy("paused"))]
    s.canAddCopy = true
    s.copyKinds = [CopyKind(kind: "dropbox", title: "Dropbox")]
    #expect(BackupPage(s, now: now).copies?.map(\.line.value) == [String(localized: "Paused")] && BackupPage(s, now: now).addCopy?.count == 1)
    s.canAddCopy = false
    #expect(BackupPage(s, now: now).addCopy == nil)
  }

  /// "Add a copy" proposes the recipe's description, with the first id that is free.
  @Test func addACopyProposesTheRecipe() throws {
    let k = CopyKind(kind: "drive", title: "Google Drive")
    let p = try #require(CopyRecipe.proposal(k, taken: ["my-copy-dropbox"]))
    #expect(p.id == "my-copy-drive")
    let d = p.definition
    #expect(d["id"] as? String == "my-copy-drive" && d["version"] as? Int == 1 && d["title"] as? String == "Copy of my backups in Google Drive")
    #expect(d["blurb"] as? String == "Copies the encrypted backup to Google Drive after every nightly backup.")
    let a = try #require(d["addon"] as? [String: Any])
    #expect(a["recipe"] as? String == "backup-copy" && (a["with"] as? [String: String]) == ["kind": "drive", "folder": "Suslik backup copy"])
    #expect((a["schedule"] as? [String: String]) == ["after": "backup"] && (a["outputs"] as? [[String: Any]])?.first?.keys.first == "backupCopy")
    #expect(CopyRecipe.proposal(k, taken: ["my-copy-drive"])?.id == "my-copy-drive-2")
    #expect(CopyRecipe.proposal(k, taken: ["my-copy-drive", "my-copy-drive-2", "my-copy-drive-3"])?.id == "my-copy-drive-4")
    #expect(CopyRecipe.proposal(k, taken: ["my-copy-drive", "my-copy-drive-2", "my-copy-drive-3", "my-copy-drive-4"]) == nil)
    #expect(CopyRecipe.proposal(CopyKind(kind: "../x", title: "X"), taken: []) == nil)
  }

  /// Proposed from the Backups page, approved (signed) on its sheet: an add-on row and a copy waiting for its sign-in.
  @Test func anAddedCopyIsApprovedAsAnAddOn() async throws {
    let demo = DemoBackend(wordDelay: 0)
    let backups = BackupsModel(backend: demo)
    await backups.load()
    let conn = ConnectionsModel(backend: demo, fast: 60, slow: 60)
    await conn.load()
    let pid = try #require(await backups.addCopy(CopyKind(kind: "dropbox", title: "Dropbox"), taken: Set(conn.list?.more?.connectors.map(\.id) ?? [])))
    let flow = ConnectorApproval(id: pid, connections: conn,
                                 changes: ConnectorChanges(secrets: SecretsModel(backend: demo, signer: DemoSigner()), demoSetUpCode: DemoSecrets.code))
    await flow.load()
    #expect(flow.proposal?.addon?.recipe == "backup-copy" && flow.proposal?.addon?.approvable == true)
    #expect(await flow.approve(token: ""))
    await backups.load()
    #expect(backups.summary?.copies?.map(\.id) == ["my-copy-dropbox", "my-copy-drive", "my-copy-dropbox-2"])
    #expect(backups.summary?.copies?.last?.state == .needsSignin && conn.list?.more?["my-copy-dropbox-2"]?.isBackupCopy == true)
  }

  // MARK: The catch

  @Test func theCatchTakesOnlyThisSignInsAnswer() {
    let head = "GET /?state=s1&code=4%2Fabc&scope=x HTTP/1.1\r\nHost: localhost:53682\r\nUser-Agent: t\r\n\r\n"
    #expect(CopyCatch.redirect(head, expectedState: "s1") == "http://localhost:53682/?state=s1&code=4%2Fabc&scope=x")
    #expect(CopyCatch.redirect(head.replacingOccurrences(of: "Host: localhost", with: "Host: 127.0.0.1"), expectedState: "s1")
      == "http://127.0.0.1:53682/?state=s1&code=4%2Fabc&scope=x", "the host the request came to")
    #expect(CopyCatch.redirect(head, expectedState: "s2") == nil, "another sign-in's")
    #expect(CopyCatch.redirect(head, expectedState: nil) == nil)
    #expect(CopyCatch.redirect("GET /?code=abc HTTP/1.1\r\n\r\n", expectedState: "s1") == nil, "no state")
    #expect(CopyCatch.redirect("GET /?state=s1&state=s2&code=a HTTP/1.1\r\n\r\n", expectedState: "s1") == nil, "two states")
    #expect(CopyCatch.redirect("GET /favicon.ico?state=s1 HTTP/1.1\r\n\r\n", expectedState: "s1") == nil)
    #expect(CopyCatch.redirect("POST /?state=s1&code=a HTTP/1.1\r\n\r\n", expectedState: "s1") == nil)
    // A refusal comes back with this sign-in's state too: the server says it was not allowed.
    #expect(CopyCatch.redirect("GET /?error=access_denied&state=s1 HTTP/1.1\r\n\r\n", expectedState: "s1") == "http://localhost:53682/?error=access_denied&state=s1")
    #expect(CopyCatch.port == 53682)
  }

  /// A test port near the real one (the real one may be in use on this machine).
  static func testPort() -> UInt16 { UInt16.random(in: 53_700...53_999) }

  static func get(_ url: String) async -> (Int, String) {
    var r = URLRequest(url: URL(string: url)!)
    r.timeoutInterval = 5
    guard let (d, resp) = try? await URLSession(configuration: .ephemeral).data(for: r) else { return (0, "") }
    return ((resp as? HTTPURLResponse)?.statusCode ?? 0, String(decoding: d, as: UTF8.self))
  }

  @Test func theCatcherListensOnBothLoopbackAddresses() async throws {
    for (address, expect) in [("127.0.0.1", "127.0.0.1"), ("[::1]", "localhost")] {
      let port = Self.testPort()
      let c = CopyCatcher(port: port) { "s1" }
      try await c.start()
      let other = await Self.get("http://\(address):\(port)/?state=old&code=a")
      #expect(other.0 == 404, "another sign-in's answer is not taken")
      let ok = await Self.get("http://\(address):\(port)/?state=s1&code=c1")
      #expect(ok.0 == 200 && ok.1.contains("Done. Go back to Suslik."))
      #expect(await c.redirect() == "http://\(expect):53682/?state=s1&code=c1")
      // Closed once it has its answer.
      #expect(await Self.get("http://\(address):\(port)/?state=s1&code=c2").0 == 0)
    }
  }

  @Test func aTakenPortOpensNothing() async throws {
    for v6 in [false, true] {
      let port = Self.testPort()
      // Another program listening on one of the two addresses.
      let squatter = try #require(CopyCatcher.listen(v6: v6, port: port))
      defer { close(squatter) }
      await #expect(throws: CopyCatcher.Failure.self) { try await CopyCatcher(port: port) { "s1" }.start() }
      // The setup says so, and neither starts the sign-in nor opens a page.
      let backend = FakeCopyServer()
      let s = CopySetup(id: "my-copy-dropbox", copy: nil, backend: backend, connections: nil, changes: Self.changes(backend), demo: false, port: port)
      var opened: [URL] = []
      await s.signIn(open: { opened.append($0) })
      #expect(opened.isEmpty && backend.calls.isEmpty && s.problem == CopyPart.portBusy)
    }
    // A free port is had on both.
    let c = CopyCatcher(port: Self.testPort()) { "s1" }
    try await c.start()
    c.stop()
  }

  static func changes(_ b: SectionsBackend) -> ConnectorChanges {
    ConnectorChanges(secrets: SecretsModel(backend: b, signer: DemoSigner()), demoSetUpCode: DemoSecrets.code)
  }

  /// The real sign-in: the catch listens, the page opens, the browser's request comes back and its address goes to the
  /// server as it came (the code never anywhere else); the iPhone's window is closed then.
  @Test func theSignInSendsWhatTheBrowserBrought() async throws {
    let port = Self.testPort()
    let backend = FakeCopyServer()
    let s = CopySetup(id: "my-copy-dropbox", copy: nil, backend: backend, connections: nil, changes: Self.changes(backend), demo: false, port: port,
                      every: 0.05, limit: 1)
    var closed = false
    await s.signIn(open: { url in
      #expect(url.absoluteString == "https://www.dropbox.com/oauth2/authorize?state=s1")
      Task {
        _ = await Self.get("http://127.0.0.1:\(port)/?state=s0&code=old")
        _ = await Self.get("http://localhost:\(port)/?state=s1&code=c1")
      }
    }, caught: { closed = true })
    #expect(s.catching)
    await until("the redirect") { !backend.redirects.isEmpty }
    #expect(backend.redirects == ["http://localhost:53682/?state=s1&code=c1"] && closed && !s.catching)
    #expect(backend.calls.prefix(2) == ["POST signin", "POST signin/input"])
    s.close()
  }

  // MARK: The setup against the demo server

  @Test func theDemoSetsUpACopy() async throws {
    let demo = DemoBackend(wordDelay: 0)
    let list = try await demo.connections()
    // The real sign-in listens where the copying tool sends the browser: 53682.
    #expect(CopySetup(id: "my-copy-drive", copy: nil, backend: demo, connections: nil, changes: Self.changes(demo), demo: false).port == 53682)
    let s = CopySetup(id: "my-copy-drive", copy: list.backupCopy("my-copy-drive"), backend: demo, connections: nil,
                      changes: Self.changes(demo), demo: true, every: 0.05)
    #expect(s.copy?.state == .needsSignin)
    var opened = 0
    await s.signIn(open: { _ in opened += 1 })
    #expect(opened == 0, "the demo opens nothing")
    // Read every 0.05 s until it is ready, for the app's own 2 minutes: 5 s of the clock were over on a busy Mac before
    // the demo's check had been read (the watch gave up, and the copy stayed "checking").
    await until("the copy signed in") { s.copy?.state == .ready }
    #expect(s.copy?.state == .ready && s.copy?.account == "jane.doe@example.org" && s.copy?.head != nil)
    #expect(await s.turnOn())
    #expect(s.copy?.state == .on && s.copy?.running != nil)
    // Paused with the signed change (the add-on's unsigned off is refused for a copy), resumed without one.
    #expect(await s.pause())
    #expect(s.copy?.state == .paused && s.copy?.actions == ["resume", "remove"])
    await #expect(throws: GatewayError.self) { try await demo.sectionsData("PUT", "api/v1/connect/more/my-copy-drive", query: [], body: JSONBody.data(["on": false])) }
    await s.resume()
    #expect(s.copy?.state == .on)
  }

  @Test func copyNowSaysWhen() async throws {
    let demo = DemoBackend(wordDelay: 0)
    let s = CopySetup(id: "my-copy-dropbox", copy: nil, backend: demo, connections: nil, changes: Self.changes(demo), demo: true)
    await s.load()
    await s.copyNow()
    #expect(s.note == CopyNowAnswer.started && s.problem == nil && s.copy?.running != nil)
    await s.copyNow()
    #expect(s.problem == CopyNowAnswer.running)
    try await Task.sleep(for: .seconds(DemoCopies.runs + 0.2))
    await s.load()
    await s.copyNow()
    #expect(s.problem?.hasPrefix("Try again after ") == true, "one an hour: \(s.problem ?? "")")
  }

  @Test func theSignedChanges() throws {
    let ready = try Self.parse(Self.copy("ready", ["head": "h1", "actions": ["on", "remove"], "signed": ["on"]]))
    let on = try #require(ConnectorChanges.copyOn(ready))
    #expect(on.op == "backup.copy.on" && on.args.count == 2 && on.args["id"] as? String == "my-copy-dropbox" && on.args["head"] as? String == "h1")
    #expect(ConnectorChanges.copyOn(try Self.parse(Self.copy("checking"))) == nil)
    let pause = ConnectorChanges.copyPause("my-copy-dropbox", title: "Dropbox")
    #expect(pause.op == "backup.copy.pause" && pause.args.count == 1 && SecretsOps.needsSignature(pause.op) && SecretsOps.all.contains(pause.op))
  }
}

/// A server that answers a copy's sign-in with a page whose state is `s1`, and keeps what it was sent.
final class FakeCopyServer: SectionsBackend, @unchecked Sendable {
  private let lock = NSLock()
  private var _calls: [String] = []
  private var _redirects: [String] = []
  var calls: [String] { lock.withLock { _calls } }
  var redirects: [String] { lock.withLock { _redirects } }

  func sectionsData(_ method: String, _ path: String, query: [URLQueryItem], body: Data?) async throws -> Data {
    let rest = path.components(separatedBy: "/copies/my-copy-dropbox").last ?? ""
    lock.withLock { _calls.append("\(method) \(rest.hasPrefix("/") ? String(rest.dropFirst()) : rest)".trimmingCharacters(in: .whitespaces)) }
    var state = "checking"
    var extra: [String: Any] = [:]
    if method == "POST", rest == "/signin" {
      state = "signing_in"
      extra["signin"] = BackupCopiesTests.login
    }
    if method == "POST", rest == "/signin/input", let b = body.flatMap({ try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }) {
      lock.withLock { _redirects.append(((b["values"] as? [String: Any])?["redirect"] as? String) ?? "") }
    }
    return try JSONSerialization.data(withJSONObject: BackupCopiesTests.copy(state, extra))
  }
}
