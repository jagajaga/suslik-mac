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

  // MARK: As the Android app decides it (its ExtensionSheetModelTest), case for case

  /// A service with a keys way that declares [declared] (no keys way when nil: a form), and [missing] keys not set.
  static func keyed(_ state: ExtState, _ declared: [String]?, _ missing: String..., form: Bool = false, actions: [String] = []) -> Extension {
    var ways: [SignIn.Way] = []
    if let declared { ways.append(SignIn.Way(kind: .keys, keys: declared)) }
    if declared == nil || form { ways.append(way(.form)) }
    let needs = missing.map { Connection.NeededKey(key: $0, label: $0 == "SAMPLE_API_KEY" ? "Sample API key" : "Sample token") }
    return Extension(id: "x-sample", title: "Sample", state: state, on: state == .connected, needs: needs, signin: SignIn(ways: ways), actions: actions)
  }

  /// needs[] only says which keys are not set: a key is said to be needed only when the rest of the data shows it.
  @Test func aKeyIsSaidToBeNeededOnlyWhenTheDataShowsIt() {
    let a = "SAMPLE_API_KEY", b = "SAMPLE_TOKEN"
    let cases: [(String, Extension, String)] = [
      ("its state says a key is needed, but another one is declared", Self.keyed(.needsKeys, [a], b), "Needs a key"),
      ("both missing, one may be enough", Self.keyed(.off, [a, b], a, b), "Needs a key"),
      ("one of two missing: it may be optional", Self.keyed(.off, [a, b], b), "Not connected"),
      ("one of two missing, its state says a key is needed", Self.keyed(.needsKeys, [a, b], b), "Needs a key"),
      ("connected: the missing one is optional", Self.keyed(.connected, [a, b], b), "Connected"),
      ("a form is enough instead of the key", Self.keyed(.off, [a], a, form: true), "Not connected"),
      ("a form too, but its state says a key is needed", Self.keyed(.needsKeys, [a], a, form: true), "Needs: Sample API key"),
      ("more missing than declared", Self.keyed(.off, [a], a, b), "Not connected"),
      ("more missing than declared, its state says a key is needed", Self.keyed(.needsKeys, [a], a, b), "Needs a key"),
      ("as many as declared, but another key", Self.keyed(.off, [a], b), "Not connected"),
      ("none declared", Self.keyed(.off, [], a), "Not connected"),
      ("it can be turned on without the key", Self.keyed(.off, [a], a, actions: [Extension.Action.on]), "Not connected"),
      ("exactly its one key is missing", Self.keyed(.off, [a], a), "Needs: Sample API key"),
      ("no keys way: not set, not known to be needed", Self.keyed(.off, nil, a, b), "Not set: Sample API key, Sample token"),
      ("no keys way, its state says the only missing key is needed", Self.keyed(.needsKeys, nil, a), "Needs: Sample API key"),
      ("no keys way, its state does not say which", Self.keyed(.needsKeys, nil, a, b), "Not set: Sample API key, Sample token"),
    ]
    let wrong = cases.compactMap { name, e, said in ExtensionLayout.line(e, known: true) == said ? nil : "\(name): '\(ExtensionLayout.line(e, known: true))', not '\(said)'" }
    #expect(wrong == [])
    // The way alone does not say that a key is needed, or how many: one heading for one declared key or several.
    #expect(ExtensionLayout.blockTitle(SignIn.Way(kind: .keys, keys: [a]), first: true) == "Set a key")
    #expect(ExtensionLayout.blockTitle(SignIn.Way(kind: .keys, keys: [a, b]), first: true) == "Set a key")
  }

  /// Signed in but turned off: "Off", whatever the server's sentence; a sign-in it needs still says so.
  @Test func turnedOffIsOffEvenWhileSignedIn() {
    for state in [ExtState.connected, .running] {
      var e = Extension(id: "x-sample", title: "Sample", state: state, detail: "Connected: ann@example.com", signin: SignIn(ways: [Self.way(.oauth2)]))
      #expect(ExtensionLayout.line(e, known: true) == "Off" && ExtensionLayout.turnedOff(e), "\(state)")
      e.on = true
      #expect(ExtensionLayout.line(e, known: true) == "Connected: ann@example.com" && !ExtensionLayout.turnedOff(e), "\(state)")
    }
    let again = Extension(id: "x-sample", title: "Sample", state: .needsSignin, detail: "Sign in again, please", signin: SignIn(ways: [Self.way(.oauth2)]))
    #expect(ExtensionLayout.line(again, known: true) == "Sign in again, please" && !ExtensionLayout.turnedOff(again))
  }

  static let linked = DemoExtensions.shownDetail

  /// Read-only rows as the server sends them: no ways in, no actions, accounts, runs, memory, backup or settings.
  static func readOnlyRow(_ state: ExtState, detail: String, on: Bool) -> Extension {
    Extension(id: "x-calendar", title: "Calendar copy", blurb: "Copies events from the linked accounts.", state: state, detail: detail, on: on)
  }

  /// A read-only row says its state's word and the server's whole text, by the state alone (never by on); nothing
  /// before the state is known; its page is its header only, with nothing to tap, also when it needs a sign-in.
  @Test func aReadOnlyRowSaysItsStateAndItsWholeTextAndOffersNothing() {
    let words: [(ExtState, String)] = [(.off, "Off"), (.connected, "Connected"), (.needsSignin, "Needs sign-in"), (.connecting, "Changing"),
                                       (.unavailable, "Unavailable"), (.unknown, "Unavailable"), (.needsKeys, "Needs a key"), (.running, "Running"),
                                       (.late, "Late"), (.failed, "Failed")]
    var wrong: [String] = []
    for (state, word) in words {
      for text in ["", Self.linked, "Line one\nLine two, with Off and Connected in it"] {
        for on in [true, false] {
          let e = Self.readOnlyRow(state, detail: text, on: on)
          let said = text.isEmpty ? word : word + "\n" + text
          if ExtensionLayout.line(e, known: true) != said { wrong.append("\(state) on=\(on): '\(ExtensionLayout.line(e, known: true))'") }
          if ExtensionLayout.line(e, known: false) != "" { wrong.append("\(state): said before it is known") }
          if !ExtensionLayout.readOnly(e) || !ExtensionLayout.blocks(e, notBuilt: []).isEmpty || ExtensionLayout.sections(e, notBuilt: []) != [.header]
            || ExtensionLayout.hasEnd(e) || ExtensionLayout.addsAccount(e) || !e.runsNow.isEmpty || ExtensionLayout.runningWay(e) != nil {
            wrong.append("\(state) on=\(on): something to tap")
          }
        }
      }
    }
    #expect(wrong == [])
    #expect(ExtensionLayout.unconfirmed(offline: false) == "Not confirmed yet")
    #expect(ExtensionLayout.unconfirmed(offline: true) == "Not confirmed yet. Your server can't be reached.")
  }

  /// Only no ways in and no actions together make a row read-only; his own never is (off, its Turn On is signed).
  @Test func onlyARowWithNoWayInAndNoActionIsReadOnly() {
    let text = "The service's own words"
    for e in [Extension(id: "x-a", title: "A", state: .connected, detail: text, on: true, signin: SignIn(ways: [Self.way(.token)])),
              Extension(id: "x-b", title: "B", state: .connected, detail: text, on: true, actions: [Extension.Action.on]),
              Extension(id: "x-c", title: "C", state: .connected, detail: text, on: true, actions: ["sync-now"])] {
      #expect(!ExtensionLayout.readOnly(e) && ExtensionLayout.line(e, known: true) == text, "\(e.id)")
    }
    let own = Extension(id: "my-sample", title: "Mine", source: .custom, state: .connected, detail: "Its own words")
    #expect(!ExtensionLayout.readOnly(own) && ExtensionLayout.line(own, known: true) == "Off")
  }

  /// One account and no signin action (the server's answer then): signing in again is offered only when it is needed;
  /// with the action, a token or form way adds another account.
  @Test func signingInAgainIsOfferedWithoutTheAction() {
    for k in [SignIn.Kind.form, .token, .oauth2] {
      var e = Extension(id: "x-sample", title: "Sample", on: true, signin: SignIn(ways: [Self.way(k)]), accounts: [.init(label: "account", name: "Ann Example")])
      for state in [ExtState.needsSignin, .failed] {
        e.state = state
        #expect(ExtensionLayout.blocks(e, notBuilt: []).map(\.state) == [.ready], "\(k) \(state)")
        #expect(!ExtensionLayout.addsAccount(e), "the same account again, not another")
      }
      e.state = .connected
      #expect(ExtensionLayout.blocks(e, notBuilt: []).isEmpty, "\(k)")
      e.actions = [Extension.Action.signin]
      #expect(ExtensionLayout.addsAccount(e), "\(k): the server offers more")
      e.accounts = []
      #expect(!ExtensionLayout.addsAccount(e), "\(k): without one yet, it is the first")
    }
    #expect(ExtensionLayout.blockTitle(Self.way(.token), first: true, signedIn: true) == "Add another account")
    #expect(ExtensionLayout.blockTitle(Self.way(.form), first: false, signedIn: true) == "Or add another account")
    #expect(ExtensionLayout.blockTitle(Self.way(.oauth2), first: true, signedIn: true) == "Sign in in the browser")
  }

  /// A run without a role is a "Run", never its id; memory waits until the states are known; without runs of its own the
  /// sheet shows its old connector's last run.
  @Test func runsMemoryAndTheOldLastRun() throws {
    #expect(ExtensionLayout.runTitle(.init(id: "x-job", role: nil)) == "Run")
    #expect(ExtensionLayout.runTitle(.init(id: "copy", role: .copy)) == "Copy")
    #expect(ExtensionLayout.sections(Self.full, notBuilt: [], known: true).contains(.memory))
    #expect(ExtensionLayout.sections(Self.full, notBuilt: [], known: false) == ExtensionLayout.Section.allCases.filter { $0 != .memory })
    let more = MoreConnections(connectors: [MoreConnector(id: "x-sample", title: "Sample", state: .connected,
                                                          lastRun: .init(at: 1_764_303_000, ok: false, message: "It did not answer"))])
    let none = Extension(id: "x-sample", title: "Sample")
    let r = try #require(ExtensionLayout.lastRun(more, none))
    #expect(r.at == 1_764_303_000 && !r.ok && r.message == "It did not answer")
    var withRuns = none
    withRuns.runs = [.init(id: "copy", role: .copy)]
    #expect(ExtensionLayout.lastRun(more, withRuns) == nil, "it lists its own runs")
    #expect(ExtensionLayout.lastRun(more, Extension(id: "x-other", title: "Other")) == nil)
    #expect(ExtensionLayout.lastRun(nil, none) == nil)
  }

  /// A read-only row is confirmed only by this visit's answers: not before one, not after a failed look, not once the
  /// page is left (until a look asked after that answers).
  @Test func aReadOnlyRowIsConfirmedOnlyByThisVisitsAnswer() async throws {
    let demo = DemoBackend(wordDelay: 0)
    let m = ConnectionsModel(backend: demo, fast: 60, slow: 60)
    #expect(!m.confirmed)
    await m.load()
    #expect(m.confirmed)
    let shown = try #require(m.list?.extensions?["demo-calendar-copy"])
    #expect(ExtensionLayout.readOnly(shown) && shown.state == .connected && shown.detail == DemoExtensions.shownDetail)
    m.stop()
    #expect(!m.confirmed, "left: nothing is confirmed")
    await m.load()
    #expect(m.confirmed, "a look asked after coming back")
    let away = ConnectionsModel(backend: DemoUnreachable(), fast: 60, slow: 60, seed: m.list)
    #expect(away.confirmed, "an answer just read")
    await away.load()
    #expect(!away.confirmed && away.offline, "a failed look")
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

/// Dropbox: signed in with the copying tool's own client, whose answer comes to this device (feature: connect.extensions).
@MainActor @Suite struct CaughtSignInTests {
  /// The server with Dropbox alone: it gives the page, takes the answer once and connects it.
  final class Server: SectionsBackend, @unchecked Sendable {
    private let lock = NSLock()
    private var _sent: [String] = []
    private var _login = false
    var sent: [String] { lock.withLock { _sent } }

    private func row() -> [String: Any] {
      let login = lock.withLock { _login }
      var signin: [String: Any] = ["ways": [["kind": "oauth2", "client": "rclone", "label": "Sign in to Dropbox", "steps": [String](), "fields": [String]()] as [String: Any]]]
      if login {
        signin["login"] = ["kind": "oauth2", "state": "open_url", "detail": "Allow it", "fields": [String](), "url": "https://www.dropbox.com/oauth2/authorize?state=s1",
                           "catch": ["http://localhost:53682/"], "input": ["name": "redirect", "label": "The address", "secret": true] as [String: Any]] as [String: Any]
      }
      let none = [String]()
      return ["id": "dropbox-files", "title": "Dropbox", "blurb": "Reads it.", "source": "builtin", "facets": ["tools"], "state": login ? "connecting" : "off",
              "detail": "", "on": false, "needs": none, "signin": signin, "accounts": none, "stores": none, "runs": none, "settings": none, "actions": ["signin"]]
    }

    func sectionsData(_ method: String, _ path: String, query: [URLQueryItem], body: Data?) async throws -> Data {
      if path == "api/v1/connect" { return try JSONSerialization.data(withJSONObject: ["connections": [Any](), "extensions": [row()]] as [String: Any]) }
      let what = body.map { String(decoding: $0, as: UTF8.self) } ?? ""
      if path.hasSuffix("/signin") { lock.withLock { _login = method == "POST" } }
      if path.hasSuffix("/signin/input") { lock.withLock { _login = false; _sent.append(what.replacingOccurrences(of: "\\/", with: "/")) } }
      let answer: [String: Any] = method == "DELETE" ? ["ways": [Any]()] : row()
      return try JSONSerialization.data(withJSONObject: answer)
    }
  }

  static func sheet(_ server: Server, port: UInt16) async throws -> ExtensionSheetModel {
    let m = ConnectionsModel(backend: server, fast: 60, slow: 60)
    await m.load()
    return ExtensionSheetModel(id: "dropbox-files", connections: m, demo: false, catchPort: port)
  }

  @Test func theAnswerIsCaughtHereAndSentOnce() async throws {
    let server = Server(), port = BackupCopiesTests.testPort()
    let s = try await Self.sheet(server, port: port)
    let way = try #require(s.current?.ways.first)
    #expect(way.catches && !way.ownerClient)
    await s.catchSignIn(way) { url in
      #expect(url.host() == "www.dropbox.com")
      Task {
        _ = await BackupCopiesTests.get("http://127.0.0.1:\(port)/?state=other&code=old")
        _ = await BackupCopiesTests.get("http://127.0.0.1:\(port)/?state=s1&code=c1")
      }
    }
    for _ in 0..<200 where server.sent.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
    #expect(server.sent.count == 1 && server.sent[0].contains("http://127.0.0.1:53682/?state=s1&code=c1"))
    #expect(await BackupCopiesTests.get("http://127.0.0.1:\(port)/?state=s1&code=c2").0 == 0, "nothing listens after it")
  }

  @Test func aTakenPortSaysSoAndOpensNothing() async throws {
    let port = BackupCopiesTests.testPort()
    let squatter = try #require(CopyCatcher.listen(v6: false, port: port))
    defer { close(squatter) }
    let s = try await Self.sheet(Server(), port: port)
    var opened = false
    await s.catchSignIn(try #require(s.current?.ways.first)) { _ in opened = true }
    #expect(!opened && s.failure == CopyPart.portBusy && s.current?.login == nil)
  }
}
