// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation
import Testing
@testable import SuslikKit

/// What one extension's row and sheet show (ExtensionLayout), decided from the model alone, per kind and never per
/// service: the sections in spec §7's order, each only when the model has it; one sign-in block per way, a 501
/// not_enabled being that block's "not available yet"; a backup block that never says more than is true. Then the
/// sheet's calls (ExtensionSheetModel) against the demo server, every kind through `everyKind`. feature: connect.extensions
@MainActor @Suite struct ExtensionLayoutTests {
  static func way(_ k: SignIn.Kind, owner: Bool = false) -> SignIn.Way {
    SignIn.Way(kind: k, label: "", steps: [], fields: k == .token ? [.init(name: "token", label: "Token", secret: true)] : [],
               keys: k == .keys ? ["EXAMPLE_KEY"] : [], ownerClient: owner, checks: owner ? [.init(name: "client", label: "Client")] : [])
  }

  /// An extension with every part the sheet can show.
  static var full: Extension {
    Extension(id: "example-full", title: "Example", blurb: "Invented.", facets: [.runs, .memory, .backup], state: .connected, detail: "Connected",
              on: true, signin: SignIn(ways: [way(.oauth2), way(.token)]), accounts: [.init(label: "home", name: "Ann Example")],
              stores: [.init(what: "Its sign-in", sealed: true)], runs: [.init(id: "copy", role: .copy), .init(id: "login", role: .signin)],
              memory: .init(source: "example", on: false, ready: 12), backup: .init(on: true, schedule: "daily", last: nil, destinations: ["disk"]),
              settings: [.init(key: "EXAMPLE_SETTING", label: "A setting", type: .text, value: "x")],
              actions: [Extension.Action.signin, "copy" + Extension.Action.nowSuffix])
  }

  @Test func theSectionsComeInTheirOrderEachOnlyWhenItIsThere() {
    #expect(ExtensionLayout.sections(Self.full, notBuilt: []) == ExtensionLayout.Section.allCases)
    let least = Extension(id: "example-least", title: "Least")
    #expect(ExtensionLayout.sections(least, notBuilt: []) == [.header])
    // A sign-in run is the sign-in block's, not a run of the Runs section.
    var signinOnly = least
    signinOnly.runs = [.init(id: "login", role: .signin)]
    #expect(ExtensionLayout.sections(signinOnly, notBuilt: []) == [.header])
    // needs nothing, offered on: no sign-in section, an end section (Turn on).
    let plain = Extension(id: "example-plain", title: "Plain", actions: [Extension.Action.on])
    #expect(ExtensionLayout.sections(plain, notBuilt: []) == [.header, .end])
  }

  /// Your Connectors keeps today's list: every touched connector stays (as its extension's row when the server lists
  /// it as a catalogue one, else the old row: his own, one the server does not list, all on an older server); an
  /// extension that is off but still feeds memory is listed too; one not in use is not; a legacy connection keeps
  /// its own row.
  @Test func yourConnectorsDropsNoConnectorInUse() {
    let more = MoreConnections(connectors: [
      MoreConnector(id: "example-listed", title: "Listed", state: .connected),
      MoreConnector(id: "example-unlisted", title: "Unlisted", state: .connected),
      MoreConnector(id: "example-idle", title: "Idle"),
      MoreConnector(id: "my-example", title: "Mine", state: .connected, source: .custom),
    ])
    let x = Extensions(extensions: [
      Extension(id: "example-listed", title: "Listed", state: .connected, on: true),
      Extension(id: "example-memory", title: "Memory", memory: .init(source: "example-memory", on: true, episodes: 3)),
      Extension(id: "example-memory-off", title: "Memory off", memory: .init(source: "example-memory-off", on: false)),
      Extension(id: "example-legacy", title: "Legacy", state: .connected, on: true),
      Extension(id: "my-example", title: "Mine", source: .custom, state: .connected, on: true),
    ])
    let legacy = Connection(id: "example-legacy", title: "Legacy", kind: .signin, state: .connected)
    let rows = Connections(connections: [legacy], more: more, extensions: x).yourConnectors(more)
    #expect(rows.map(\.id) == ["example-listed", "example-unlisted", "my-example", "example-memory"])
    #expect(rows.map { if case .ext = $0 { "ext" } else { "old" } } == ["ext", "old", "old", "ext"])
    // An older server (no extensions): every touched one, as the old row.
    let older = Connections(connections: [], more: more).yourConnectors(more)
    #expect(older.map(\.id) == ["example-listed", "example-unlisted", "my-example"] && older.allSatisfy { if case .old = $0 { true } else { false } })
    // In use: off but feeding memory is; off with memory off is not.
    #expect(ExtensionLayout.inUse(x["example-memory"]!) && !ExtensionLayout.inUse(x["example-memory-off"]!))
  }

  @Test func oneBlockPerWayByItsState() {
    var e = Self.full
    #expect(ExtensionLayout.blocks(e, notBuilt: []).map(\.state) == [.ready, .ready])
    // 501 for one way: that block says "not available yet"; the other stays.
    #expect(ExtensionLayout.blocks(e, notBuilt: [ExtensionLayout.key(Self.way(.oauth2))]).map(\.state) == [.notBuilt, .ready])
    // A sign-in running: only its own block.
    e.signin.login = SignIn.Login(kind: .token, state: .input)
    #expect(ExtensionLayout.blocks(e, notBuilt: []).map { $0.way.kind } == [.token] && ExtensionLayout.blocks(e, notBuilt: []).first?.state == .waiting)
    // No sign-in offered (signed in, one account): no ready blocks.
    e.signin.login = nil
    e.actions = []
    #expect(ExtensionLayout.blocks(e, notBuilt: []).isEmpty)
    // keys: a block only while a key is missing; never a sign-in.
    var k = Extension(id: "example-keys", title: "Keys", needs: [.init(key: "EXAMPLE_KEY", label: "Example key")], signin: SignIn(ways: [Self.way(.keys)]))
    #expect(ExtensionLayout.blocks(k, notBuilt: []).map(\.state) == [.ready])
    k.needs = []
    #expect(ExtensionLayout.blocks(k, notBuilt: []).isEmpty)
    // A kind this app does not know says so; the owner's own client is a block of its own.
    let u = Extension(id: "example-new", title: "New", signin: SignIn(ways: [SignIn.Way(kind: .unknown, wire: "carrier-pigeon")]), actions: [Extension.Action.signin])
    #expect(ExtensionLayout.blocks(u, notBuilt: []).map(\.state) == [.unknownKind])
    #expect(ExtensionLayout.key(Self.way(.oauth2, owner: true)) != ExtensionLayout.key(Self.way(.oauth2)))
    #expect(ExtensionLayout.blockTitle(Self.way(.token), first: false).hasPrefix("Or "))
    #expect(ExtensionLayout.blockTitle(Self.way(.keys), first: false) == ExtensionLayout.blockTitle(Self.way(.keys), first: true))
  }

  /// Destinations are all off in step 1 while the server's backup may already leave the server: the block lists no
  /// place that is off, and an extension not backed up says only that.
  @Test func theBackupBlockNeverSaysMoreThanIsTrue() throws {
    let b = try #require(Self.full.backup)
    let off = Extensions.Destination(id: "disk", title: "This server's disk", blurb: "", icon: nil, state: .off)
    let summary = Extensions.BackupSummary(keyExported: false, offServer: true, last: .init(at: 1_800_000_000, ok: true))
    let v = ExtensionLayout.backup(b, summary: summary, destinations: [off])
    #expect(v.places.isEmpty && v.schedule == "Daily" && v.last?.at == 1_800_000_000)
    var on = off
    on.state = .connected
    #expect(ExtensionLayout.backup(b, summary: summary, destinations: [on]).places == ["This server's disk"])
    var no = b
    no.on = false
    let n = ExtensionLayout.backup(no, summary: summary, destinations: [on])
    #expect(n.places.isEmpty && n.schedule == nil && n.last == nil && n.state != v.state)
  }

  @Test func theRowSaysOnlyWhatTheServerSaid() {
    var e = Extension(id: "example-row", title: "Row", needs: [.init(key: "EXAMPLE_KEY", label: "Example key")], signin: SignIn(ways: [Self.way(.keys)]))
    #expect(ExtensionLayout.line(e, known: false) == "")
    #expect(ExtensionLayout.line(e, known: true) == "Needs: Example key")
    e.detail = "The server's words"
    #expect(ExtensionLayout.line(e, known: true) == "The server's words")
    e.signin.login = SignIn.Login(kind: .oauth2, state: .openURL, detail: "Waiting for the browser")
    #expect(ExtensionLayout.line(e, known: true) == "Waiting for the browser")
  }

  @Test func aWebSignInTakesOnlyItsCookieFromItsHost() throws {
    func cookie(_ name: String, _ domain: String, _ value: String = "v") throws -> HTTPCookie {
      try #require(HTTPCookie(properties: [.name: name, .domain: domain, .path: "/", .value: value]))
    }
    let url = try #require(URL(string: "https://accounts.example.com/sign-in"))
    #expect(WebSignIn.cookie("session_token", in: [try cookie("session_token", ".accounts.example.com")], for: url) == "v")
    #expect(WebSignIn.cookie("session_token", in: [try cookie("session_token", "tracker.example.net")], for: url) == nil)
    #expect(WebSignIn.cookie("session_token", in: [try cookie("other", "accounts.example.com")], for: url) == nil)
    #expect(WebSignIn.cookie("", in: [try cookie("session_token", "accounts.example.com")], for: url) == nil)
    // WhatsApp's own sign-in is the same rule with its cookie and page.
    #expect(WhatsAppSignIn.token(in: [try cookie("oauth_token", "accounts.google.com", "t")]) == "t")
  }

  /// A check is {name, label}; a bare name from an older server (or an empty label) is drawn as "Setup check", never its
  /// raw or capitalised name; an embedded-web way carries its
  /// page (https only) and its cookie; the view's link is https only.
  @Test func checksPagesAndLinksAreReadSafely() throws {
    let w = SignIn.Way(J(["kind": "oauth2", "client": "owner", "checks": [["name": "client", "label": "Your client is saved"], "apis"]] as [String: Any]))
    #expect(w.checks.map(\.name) == ["client", "apis"] && w.checks.map(\.shown) == ["Your client is saved", "Setup check"])
    let unlabelled = SignIn.Way(J(["kind": "oauth2", "client": "owner", "checks": [["name": "redirects", "label": ""]]] as [String: Any]))
    #expect(unlabelled.checks.map(\.shown) == ["Setup check"])
    for c in w.checks + unlabelled.checks where c.label.isEmpty {
      #expect(!c.shown.localizedCaseInsensitiveContains(c.name), "no raw or capitalised check name: \(c.name)")
    }
    let web = SignIn.Way(J(["kind": "embedded-web", "url": "https://accounts.example.com/in", "cookie": "session_token"] as [String: Any]))
    #expect(web.url?.host() == "accounts.example.com" && web.cookie == "session_token")
    let bad = SignIn.Way(J(["kind": "embedded-web", "url": "http://accounts.example.com/in", "cookie": "a b"] as [String: Any]))
    #expect(bad.url == nil && bad.cookie == nil)
    #expect(Extension.Link(title: "x", url: URL(string: "http://example.com")) == nil && Extension.Link(title: "x", url: URL(string: "https://example.com")) != nil)
  }

  // MARK: The sheet's calls, against the demo server

  static func demo(allBuilt: Bool) async -> (DemoBackend, ConnectionsModel) {
    let demo = DemoBackend(wordDelay: 0)
    await demo.demoEveryKind(true)
    await demo.demoAllBuilt(allBuilt)
    let m = ConnectionsModel(backend: demo, fast: 60, slow: 60)
    await m.load()
    return (demo, m)
  }

  static func id(_ k: SignIn.Kind) -> String { "demo-" + k.rawValue }

  @Test func aKindNotBuiltIsThatBlocksStateAndTheSheetStays() async throws {
    let (_, m) = await Self.demo(allBuilt: false)
    for k in [SignIn.Kind.deviceLink, .embeddedWeb] {
      let s = ExtensionSheetModel(id: Self.id(k), connections: m, demo: true)
      let way = try #require(s.current?.ways.first)
      await s.signIn(way) { _ in }
      #expect(s.notBuilt == [ExtensionLayout.key(way)] && s.failure == nil && s.current != nil, "\(k)")
      #expect(ExtensionLayout.blocks(try #require(s.current), notBuilt: s.notBuilt).map(\.state) == [.notBuilt])
    }
    let owner = ExtensionSheetModel(id: "demo-oauth2-owner", connections: m, demo: true)
    await owner.setupCheck("client")
    #expect(owner.notBuilt.count == 1 && owner.failure == nil)
  }

  @Test func everyKindSignsInThroughItsBlock() async throws {
    let (demo, m) = await Self.demo(allBuilt: true)
    // token: the values once, then signed in; Disconnect removes the account.
    let token = ExtensionSheetModel(id: Self.id(.token), connections: m, demo: true)
    await token.signIn(try #require(token.current?.ways.first), values: ["token": String(repeating: "a", count: 24)]) { _ in }
    #expect(token.current?.state == .connected && token.current?.accounts.count == 1)
    await token.removeAccount(try #require(token.current?.accounts.first?.label))
    #expect(token.current?.accounts.isEmpty == true && token.current?.state == .off)
    // device-link: the code and its link; the page's later look asks for the password; sent, connected.
    let link = ExtensionSheetModel(id: Self.id(.deviceLink), connections: m, demo: true)
    await link.signIn(try #require(link.current?.ways.first)) { _ in }
    #expect(link.current?.login?.state == .qr && link.current?.login?.qr != nil && link.current?.login?.link != nil)
    // embedded-web: the page and the cookie it waits for; the demo sends its stand-in at once.
    let web = ExtensionSheetModel(id: Self.id(.embeddedWeb), connections: m, demo: true)
    #expect(web.current?.ways.first?.url != nil && web.current?.ways.first?.cookie != nil, "the way names its page and cookie")
    await web.signIn(try #require(web.current?.ways.first)) { _ in }
    #expect(web.current?.state == .connected, "the demo's cookie went once")
    // oauth2: the page is handed to [open] (never in the demo), the server connects it.
    let browser = ExtensionSheetModel(id: Self.id(.oauth2), connections: m, demo: true)
    var opened: URL?
    await browser.signIn(try #require(browser.current?.ways.first)) { opened = $0 }
    #expect(browser.current?.login?.url != nil && opened == nil, "the demo opens nothing")
    await browser.cancel()
    #expect(browser.current?.login == nil)
    // the owner's own client: its checks, then the guided sign-in.
    let owner = ExtensionSheetModel(id: "demo-oauth2-owner", connections: m, demo: true)
    await owner.setupCheck("client")
    #expect(owner.checked["client"] == true)
    await owner.guidedSignIn(try #require(owner.current?.ways.first)) { _ in }
    #expect(owner.current?.login?.state == .openURL)
    owner.close()
    // none: on, then off; memory; a run.
    let plain = ExtensionSheetModel(id: Self.id(.needsNothing), connections: m, demo: true)
    await plain.setOn(true)
    #expect(plain.current?.state == .connecting)
    await plain.setMemory(true)
    #expect(plain.current?.memory?.on == true)
    await plain.setOn(false)
    #expect(plain.current?.state == .off)
    _ = demo
  }

  /// The demo's catalogue extensions start where the old demo's connectors stand (the same service by its id there),
  /// so Your Connectors' row and the sheet it opens agree.
  @Test func theDemoCatalogueStartsWhereTheOldDemoStands() async throws {
    let c = try await DemoBackend(wordDelay: 0).connections()
    let more = try #require(c.more), ext = try #require(c.extensions)
    let both = more.connectors.filter { $0.state == .connected && $0.source != .custom }.compactMap { m in ext[m.id].map { (m, $0) } }
    let signed = both.filter { $0.1.kind != .keys }
    #expect(!signed.isEmpty)
    for (m, e) in signed { #expect(e.state == .connected && e.on && e.accounts.count == max(1, m.accounts.count), "\(e.id)") }
  }
}
