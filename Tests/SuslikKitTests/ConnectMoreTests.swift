import Foundation
import Testing
@testable import SuslikKit

/// More connectors and the first run's step (feature: connect.list): `more` read as the contract has it (and its
/// absence as no catalog), the demo server's routes refusing what the real one refuses, the form's values handed over
/// once, the step's memory per server, and the list drawn at once from what is kept or shipped, offline included.
@MainActor @Suite struct ConnectMoreTests {
  static let answer = #"""
  {"connections":[],"busy":null,"more":{
    "connectors":[
      {"id":"slack","title":"Slack","blurb":"Search","reads":"Reads","kind":"form","state":"connected","detail":"Connected: Acme (ann)",
       "accounts":[{"label":"work","name":"Acme (ann)"}],"multiple":true,
       "fields":[{"name":"label","label":"Workspace nickname","secret":false,"placeholder":"work","pattern":"^[a-z][a-z0-9_]{0,15}$","hint":"a-z"},
                 {"name":"token","label":"User OAuth Token","secret":true,"placeholder":"xoxp-…","pattern":"^xoxp-[A-Za-z0-9-]{20,250}$","hint":"xoxp-"}],
       "steps":["One","Two"],"link":{"title":"Create the Slack app","url":"https://api.slack.com/apps?new_app=1"},"needsKeys":[]},
      {"id":"fireflies","title":"Fireflies","kind":"keys","state":"off","detail":"Needs FIREFLIES_API_KEY","accounts":[],"fields":[],"steps":[],
       "link":{"title":"Insecure","url":"http://example.com"},"needsKeys":[{"key":"FIREFLIES_API_KEY","label":"Fireflies API key"}]},
      {"id":"future","title":"Something new","kind":"carrier-pigeon","state":"dancing","fields":[{"name":"x","label":"X"}]}
    ],
    "custom":[{"id":"linear","name":"Linear","url":"https://mcp.linear.app/mcp","host":"mcp.linear.app","header":"Authorization",
               "state":"connected","detail":"Connected: 23 tools","tools":23,"at":1795000000}],
    "customAvailable":true,"customWhy":""}}
  """#

  @Test func readsMoreAsTheContractHasIt() throws {
    let more = try #require(try Connections.parse(Data(Self.answer.utf8)).more)
    let slack = try #require(more["slack"])
    #expect(slack.kind == .form && slack.state == .connected && slack.multiple && slack.connectable)
    #expect(slack.accounts == [.init(label: "work", name: "Acme (ann)")])
    #expect(slack.fields.map(\.name) == ["label", "token"] && slack.fields[1].secret && !slack.fields[0].secret)
    #expect(slack.steps == ["One", "Two"] && slack.link?.url.host() == "api.slack.com")
    let ff = try #require(more["fireflies"])
    #expect(ff.kind == .keys && !ff.connectable && ff.needsKeys.map(\.label) == ["Fireflies API key"])
    #expect(ff.link == nil, "only https leaves the app")
    #expect(ff.detail == "Needs Fireflies API key", "a key in words, never its variable")
    // A kind and a state this app does not know: a form (it asks for something), off.
    #expect(more["future"]?.kind == .form && more["future"]?.state == .off)
    #expect(more.custom == [CustomServer(id: "linear", name: "Linear", url: "https://mcp.linear.app/mcp", host: "mcp.linear.app",
                                         header: "Authorization", state: .connected, detail: "Connected: 23 tools", tools: 23, at: 1_795_000_000)])
    #expect(more.customAvailable && more.touched.map(\.id) == ["slack"])
    // An older server: no `more`, so no catalog beyond the six and no MCP server of his own.
    #expect(try Connections.parse(Data(#"{"connections":[],"busy":null}"#.utf8)).more == nil)
  }

  @Test func theFormChecksAndHandsOverOnce() {
    let fields = MoreConnector.bundled[0].fields
    let e = ConnectorEntry()
    #expect(!e.ready(fields))
    e["label"] = "work"
    e["token"] = "xoxp-short"
    #expect(fields[1].check(e["token"]) == .mismatch && !e.ready(fields))
    e["token"] = "  xoxp-" + String(repeating: "a1", count: 12) + "\n"
    #expect(e.ready(fields), "a paste's spaces and line break do not count")
    let sent = e.take(fields)
    #expect(sent["token"] == "xoxp-" + String(repeating: "a1", count: 12))
    #expect(e.values.isEmpty, "nothing he typed is kept once it is sent")
    #expect(CustomServer.validURL("https://mcp.linear.app/mcp") && !CustomServer.validURL("http://mcp.linear.app/mcp") && !CustomServer.validURL("mcp"))
    #expect(CustomServer.validHeader("") && CustomServer.validHeader("X-Api-Key") && !CustomServer.validHeader("Bad Header:"))
  }

  /// The demo server: Slack takes another workspace and refuses a bad token; Garmin asks for its emailed code; his own
  /// MCP server is checked first; Disconnect and Remove; and an older server has no `more`.
  @Test func theDemoServerConnectsAndRefuses() async throws {
    let demo = DemoBackend(wordDelay: 0)
    let m = ConnectionsModel(backend: demo, fast: 60, slow: 60)
    await m.load()
    let more = try #require(m.list?.more)
    #expect(more.connectors.map(\.id) == ["slack", "garmin", "fireflies", "flights", "oura", "my-weather", "reading-list", "example", "my-slack-backup", "my-bank-mail", "my-copy-dropbox", "my-copy-drive"], "the shipped catalogue's order, then his add-ons (the two backup copies last)")
    #expect(more["fireflies"]?.needsKeys.map(\.key) == ["FIREFLIES_API_KEY"] && more["flights"]?.state == .connected)
    #expect(await m.connectMore("slack", values: ["label": "home", "token": "nope"]) == nil)
    #expect(m.errors[ConnectionsModel.moreKey("slack")]?.contains("xoxp-") == true)
    let s = try #require(await m.connectMore("slack", values: ["label": "home", "token": "xoxp-" + String(repeating: "b2", count: 12)]))
    #expect(s.state == .connected && s.accounts.map(\.label) == ["work", "home"] && m.connector("slack")?.accounts.count == 2)
    // Garmin: the code it emails, then connected.
    let g = try #require(await m.connectMore("garmin", values: ["email": "alex@example.com", "password": "secret"]))
    #expect(g.state == .waiting && g.fields.map(\.name) == ["code"] && m.connector("garmin")?.state == .waiting)
    #expect(await m.connectMore("garmin", values: ["code": "123456"])?.state == .connected)
    #expect(m.moreAnswers["garmin"] == nil)
    await m.disconnectMore("slack", account: "home")
    #expect(m.connector("slack")?.accounts.map(\.label) == ["work"])
    // His own server: refused when it does not answer as MCP, added when it does, removed.
    #expect(await m.addCustom(name: "Broken", url: "https://\(DemoMore.unreachableHost)/mcp", header: "", value: "") == nil)
    #expect(m.errors[ConnectionsModel.customKey]?.contains("did not answer as an MCP server") == true)
    let c = try #require(await m.addCustom(name: "Notion", url: "https://mcp.notion.com/mcp", header: "Authorization", value: "Bearer x"))
    #expect(m.list?.more?.custom.map(\.id) == ["linear", c.id] && c.tools > 0)
    await m.removeCustom(c.id)
    #expect(m.list?.more?.custom.map(\.id) == ["linear"])
    await demo.demoMoreConnectors(false)
    await m.load()
    #expect(m.list?.more == nil)
  }

  @Test func theStepRemembersPerServer() throws {
    let d = try #require(UserDefaults(suiteName: "sources-step-\(UUID().uuidString)"))
    let mem = SourcesStepMemory(defaults: d)
    #expect(!mem.offered("https://a.example"))
    mem.markOffered("a.example/")
    #expect(mem.offered("https://a.example"), "however the address was typed")
    #expect(!mem.offered("https://b.example"))
    mem.skip("telegram", on: "https://a.example")
    mem.skip("whatsapp", on: "https://a.example")
    #expect(mem.skipped("a.example") == ["telegram", "whatsapp"] && mem.skipped("b.example").isEmpty)
  }

  // MARK: fast, and offline

  /// The last answer is kept per server and drawn at once; without one, the shipped catalog (states unknown) is; the
  /// server's answer replaces either.
  @Test func drawsAtOnceFromWhatIsKeptOrShipped() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("connect-cache-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: dir) }
    var cache = ConnectCache(server: "https://a.example", dir: dir)
    cache.persist = writeProtectedFixture
    let demo = DemoBackend(wordDelay: 0)
    let first = ConnectionsModel(backend: demo, fast: 60, slow: 60, cache: cache, bundled: true)
    #expect(first.source == .bundled && !first.known, "nothing kept: the shipped catalog, saying nothing of states")
    #expect(first.list?.connections.count == 6 && first.list?.more?.connectors.map(\.id) == ["slack", "garmin", "fireflies", "flights", "oura"])
    #expect(first.list?.connections.allSatisfy { $0.state == .off } == true && first.list?.more?.connectors.allSatisfy { $0.state == .off } == true)
    await first.load()
    #expect(first.source == .server && first.known && cache.read() != nil)
    // Next time: the kept answer at once, before any call.
    let next = ConnectionsModel(backend: DemoUnreachable(), cache: cache, bundled: true)
    #expect(next.source == .cached && next.known && next.list?.more?["slack"]?.state == .connected)
    #expect(ConnectionsModel(backend: demo, cache: ConnectCache(server: "https://b.example", dir: dir)).list == nil, "another server's is not used")
    cache.forget()
    #expect(cache.read() == nil)
  }

  /// Offline: the list on screen stays, the page knows it is offline, polling gives up after three tries with a
  /// message, and Try Again starts it over. A Connect without an answer says so plainly.
  @Test func offlineKeepsTheListAndStopsPolling() async throws {
    let demo = DemoBackend(wordDelay: 0)
    let online = ConnectionsModel(backend: demo, fast: 60, slow: 60)
    await online.load()
    let m = ConnectionsModel(backend: DemoUnreachable(), fast: 0.01, slow: 0.01, seed: online.list)
    await m.poll()
    #expect(m.offline && m.stalled && m.list == online.list, "the last list known stays on screen")
    let round = m.round
    m.retry()
    #expect(!m.stalled && m.loadProblem == nil && m.round == round + 1)
    #expect(await m.connectMore("slack", values: ["label": "x", "token": "y"]) == nil)
    #expect(m.errors[ConnectionsModel.moreKey("slack")]?.hasPrefix("No answer from your server") == true)
    #expect(await m.addCustom(name: "A", url: "https://a.example/mcp", header: "", value: "") == nil)
    #expect(m.errors[ConnectionsModel.customKey]?.hasPrefix("No answer from your server") == true)
  }

  // MARK: the connector framework (spec §10, §5, §8)

  static let framework = #"""
  {"connections":[],"busy":null,"more":{
    "connectors":[
      {"id":"oura","title":"Oura","blurb":"Sleep","reads":"Reads","kind":"form","state":"connected","detail":"Connected","accounts":[],"fields":[],
       "steps":["Register"],"link":null,"needsKeys":[],"source":"catalog",
       "auth":[{"kind":"oauth2","label":"Sign in with Oura"},{"kind":"token","label":"Use a personal token","field":{"label":"Personal access token","pattern":"^[A-Za-z0-9_-]{20,200}$"}},
               {"kind":"carrier-pigeon","label":"?"}],
       "on":true,"memory":{"on":true,"episodes":412,"ready":0},"lastRun":{"at":1795000000,"ok":true,"message":"3 requests to api.ouraring.com"},
       "needsSignin":false,"summary":{"fetches":["Sleep from api.ouraring.com"],"domains":["api.ouraring.com"],"every":"Every 6 hours","stores":["Each day"],"needs":[{"label":"Your Oura token"}],"script":null}},
      {"id":"my-weather","title":"Weather","kind":"form","state":"connected","source":"custom","auth":[{"kind":"none","label":"No sign-in"}],
       "on":false,"memory":{"on":false,"episodes":0,"ready":30},"lastRun":"1 request","needsSignin":false,"summary":["Daily weather"],"digest":"abc"}
    ],
    "custom":[],"customAvailable":true,"customWhy":"",
    "proposals":[{"id":"my-tides","title":"Tides","state":"update","at":1795000000},{"title":"no id"}]}}
  """#

  /// The framework's fields read as the contract has them, a kind this app does not know left out, and a server
  /// without them read as before.
  @Test func readsTheFrameworksFields() throws {
    let more = try #require(try Connections.parse(Data(Self.framework.utf8)).more)
    let oura = try #require(more["oura"])
    #expect(oura.source == .catalog && oura.on == true && !oura.off && !oura.needsSignin)
    #expect(oura.auth.map(\.kind) == [.oauth2, .token], "an unknown way to sign in is left out")
    #expect(oura.auth[1].field?.name == "token" && oura.auth[1].field?.secret == true && oura.auth[1].field?.pattern == "^[A-Za-z0-9_-]{20,200}$")
    #expect(oura.memory == .init(on: true, episodes: 412, ready: 0) && oura.lastRun?.message == "3 requests to api.ouraring.com")
    #expect(oura.summary?.needs == ["Your Oura token"] && oura.summary?.every == "Every 6 hours" && oura.summary?.scriptLines == nil)
    #expect(oura.ways.map(\.kind) == [.oauth2, .token] && oura.fields(for: oura.auth[1]).map(\.name) == ["token"] && !oura.connectable)
    let weather = try #require(more["my-weather"])
    #expect(weather.source == .custom && weather.off && weather.lastRun?.message == "1 request" && weather.summary?.lines == ["Daily weather"])
    #expect(weather.digest == "abc" && more.own.map(\.id) == ["my-weather"] && more.catalog.map(\.id) == ["oura"])
    #expect(more.touched.map(\.id) == ["oura", "my-weather"], "his own is listed even when off")
    #expect(more.proposals == [.init(id: "my-tides", title: "Tides", state: .update, at: 1_795_000_000)])
    // An older server: none of it, and the form is the one way in.
    let old = try #require(try Connections.parse(Data(Self.answer.utf8)).more)
    #expect(old.proposals.isEmpty && old["slack"]?.source == nil && old["slack"]?.auth.isEmpty == true && old["slack"]?.memory == nil)
    #expect(old["slack"]?.ways.map(\.kind) == [.form] && old["fireflies"]?.ways.isEmpty == true)
  }

  /// The demo: Oura signs in through its page (the demo's "callback" a moment later) or a pasted token; its memory
  /// switch; a proposal read, approved with this Mac's key (an old digest refused), and the connector it became turned
  /// off, on again (signed) and deleted; another rejected.
  @Test func theDemoRunsTheFramework() async throws {
    let demo = DemoBackend(wordDelay: 0)
    let m = ConnectionsModel(backend: demo, fast: 60, slow: 60)
    await m.load()
    #expect(m.connector("oura")?.state == .connected && m.connector("oura")?.memory?.on == true)
    // Weather is approved and connected (memory off, its days ready), so it waits for nothing; two others do.
    #expect(m.list?.more?.proposals.map(\.id) == ["air-quality", "my-withings", "p00000000000000a1"])
    #expect(m.connector("my-weather")?.state == .connected && m.connector("my-weather")?.memory == .init(on: false, episodes: 0, ready: 1240))
    // Signed out: the token way.
    await demo.showMoreConnector("oura", "off")
    await m.load()
    #expect(await m.connectMore("oura", values: ["token": "short"]) == nil)
    #expect(await m.connectMore("oura", values: ["token": String(repeating: "a", count: 24)])?.state == .connected)
    // The browser way: the page's address, opened once; connected after the callback, and no longer read fast.
    await demo.showMoreConnector("oura", "off")
    await m.load()
    var opened: [URL] = []
    #expect(await m.signInPage("oura") { opened.append($0) }?.host() == "cloud.ouraring.com" && opened.count == 1)
    #expect(m.browsing["oura"] != nil && m.moving)
    try await Task.sleep(for: .seconds(DemoMore.signInAfter + 0.2))
    await m.load()
    #expect(m.connector("oura")?.state == .connected && m.browsing.isEmpty)
    // Without his Oura application's keys: they are named, and the page is refused.
    await demo.showMoreConnector("oura", "nokeys")
    await m.load()
    #expect(m.connector("oura")?.needsKeys.map(\.key) == ["OURA_CLIENT_ID", "OURA_CLIENT_SECRET"])
    #expect(await m.signInPage("oura") { _ in } == nil && m.browsing.isEmpty)
    await demo.showMoreConnector("oura", "reset")
    await m.load()
    // Memory off and on again.
    await m.setMemory("oura", on: false)
    #expect(m.connector("oura")?.memory?.on == false)
    await m.setMemory("oura", on: true)
    #expect(m.connector("oura")?.memory?.on == true)
    // The proposal: read, an old digest refused, approved.
    let changes = ConnectorChanges(secrets: SecretsModel(backend: demo, signer: TestSigner(), pollEvery: 0.02, pollFor: 0.2), demoSetUpCode: DemoSecrets.code)
    let a = ConnectorApproval(id: "air-quality", connections: m, changes: changes)
    await a.load()
    let p = try #require(a.proposal)
    #expect(p.title == "Air quality" && p.summary.domains == ["air-quality-api.open-meteo.com"] && p.tokenField == nil)
    #expect(p.summary.fetches == ["Reads from air-quality-api.open-meteo.com"] && p.definition.contains("cx_air_quality"))
    #expect(a.canApprove(token: ""))
    // A digest that is not the one he read: the server's 409 stale, and the sheet reads it again.
    var stale = p
    stale.digest = "0000"
    #expect(await !changes.send(ConnectorChanges.approve(stale, secret: nil)))
    #expect(changes.problem == .stale("This proposal changed after you read it: open it again."))
    #expect(await a.approve(token: ""))
    let w = try #require(m.connector("air-quality"))
    #expect(w.source == .custom && w.state == .connected && w.memory?.on == false && m.list?.more?.proposals.map(\.id) == ["my-withings", "p00000000000000a1"])
    #expect(MoreConnections(connectors: [w]).touched.map(\.id) == ["air-quality"])
    // Off (unsigned), on (signed), deleted keeping its memory.
    await m.switchOff("air-quality")
    #expect(m.connector("air-quality")?.off == true)
    #expect(await changes.send(ConnectorChanges.turnOn(try #require(m.connector("air-quality")))))
    await m.load()
    #expect(m.connector("air-quality")?.off == false)
    let del = ConnectorChanges.delete(try #require(m.connector("air-quality")), forget: false)
    #expect(del.op == "connector.delete" && del.args["data"] as? String == "keep" && !del.applies)
    #expect(await changes.send(del))
    await m.load()
    #expect(m.connector("air-quality") == nil)
    // A token connector: the token goes beside the signed payload, named inside it by its hash; a wrong hash is refused.
    await demo.showMoreConnector("", "reset")
    await m.load()
    let t = ConnectorApproval(id: "my-withings", connections: m, changes: changes)
    await t.load()
    let wp = try #require(t.proposal)
    #expect(wp.tokenField != nil && wp.summary.needs == ["Your Withings token"] && wp.summary.domains == ["wbsapi.withings.net"])
    #expect(!t.canApprove(token: "short") && t.canApprove(token: String(repeating: "w", count: 24)))
    var wrong = ConnectorChanges.approve(wp, secret: "abcdefgh")
    wrong.args["secretHash"] = String(repeating: "0", count: 64)
    #expect(await !changes.send(wrong))
    #expect(await !changes.send(SecretChange("connector.approve", ["id": wp.id, "digest": wp.digest], reason: "x", secret: "abcdefgh")), "a token without its hash")
    #expect(await t.approve(token: String(repeating: "w", count: 24)))
    #expect(m.connector("my-withings")?.state == .connected && m.list?.more?.proposals.map(\.id) == ["air-quality", "p00000000000000a1"])
    // Rejected: gone, nothing ran.
    await demo.showMoreConnector("", "reset")
    await m.load()
    let r = ConnectorApproval(id: "air-quality", connections: m, changes: changes)
    await r.load()
    #expect(await r.reject() && m.list?.more?.proposals.map(\.id) == ["my-withings", "p00000000000000a1"] && m.connector("air-quality") == nil)
  }

  /// A lost or mismatched change says "sign again"; a stale one says read it again.
  @Test func aRefusedChangeSaysWhatToDo() {
    func problem(_ code: String) -> ConnectorChanges.Problem {
      ConnectorChanges.problem(.init(op: "connector.approve", ok: false, message: SecretsModel.refusal(ChangeState(id: "a", waiting: false, message: "x", code: code)),
                                     working: false, code: code))
    }
    #expect(problem("stale") == .stale(String(localized: "Not changed: it changed after you read it. Read it again, then sign again.")))
    #expect(problem("lost") == .signAgain(String(localized: "Not changed: your server restarted before it could finish. Sign again.")))
    #expect(problem("mismatch") == .signAgain(String(localized: "Not changed: what was signed is not what the server saw. Sign again.")))
    #expect(problem("bad_value") == .refused("x"))
    let state = try? ChangeState.parse(Data(#"{"id":"a","state":"done","ok":false,"code":"lost","message":"gone"}"#.utf8))
    #expect(state?.code == "lost" && state?.ok == false)
    #expect(SecretsProblem(GatewayError(status: 409, message: "m", body: Data(#"{"code":"stale"}"#.utf8))) == .stale("m"))
  }

  /// A token the approval needs goes beside the signed change (never inside it: the payload names its SHA-256); neither is
  /// sent for a keyless one.
  @Test func theApprovalCarriesItsToken() {
    let p = ConnectorProposal(id: "my-scale", digest: "d1", title: "Scale",
                              tokenField: MoreConnector.Auth.tokenField(label: "Scale token", pattern: "^[a-z]{8}$"))
    let c = ConnectorChanges.approve(p, secret: "abcdefgh")
    #expect(c.op == "connector.approve" && c.args["id"] as? String == "my-scale" && c.args["digest"] as? String == "d1")
    #expect(c.secret == "abcdefgh" && c.args["secret"] == nil && !c.reason.contains("abcdefgh"), "the prompt never shows the token")
    #expect(c.args["secretHash"] as? String == "9c56cc51b374c3ba189210d5b6d4bf57790d351c96c47c02190ecf1e430635ab")
    let none = ConnectorChanges.approve(p, secret: nil)
    #expect(none.secret == nil && none.args["secretHash"] == nil && none.args["secret"] == nil)
    #expect(ConnectorChanges.approve(p, secret: "").secret == nil)
    #expect(SecretsOps.all.contains("connector.approve") && !SecretsOps.unsigned.contains("connector.approve"))
    let parsed = try? ConnectorProposal.parse(Data(#"{"id":"my-scale","digest":"d1","title":"Scale","summary":{"needs":["Your scale token"]},"definition":"{\"auth\":[{\"kind\":\"token\",\"label\":\"Token\",\"field\":{\"label\":\"Scale token\",\"pattern\":\"^[a-z]{8}$\"}}]}"}"#.utf8))
    #expect(parsed?.tokenField?.label == "Scale token" && parsed?.tokenField?.secret == true && parsed?.summary.needs == ["Your scale token"])
  }

  /// One of his own modules (`restartable`): decoded (absent from an older server: false), Restart goes to
  /// `POST api/v1/connect/<id>/restart` once, "Restarting…" while it runs, then the note and the row read again; a
  /// refusal or no answer is said instead. feature: connect.extensions
  @Test func restartsOneOfHisOwnModules() async throws {
    let j = #"{"connections":[],"more":{"connectors":[{"id":"notes","title":"Notes","kind":"form","state":"failed","detail":"Tap Restart","restartable":true},{"id":"old","title":"Old","kind":"form","state":"failed"}],"custom":[]}}"#
    let more = try #require(try Connections.parse(Data(j.utf8)).more)
    #expect(more["notes"]?.restartable == true && more["old"]?.restartable == false)

    let rec = RecordingBackend(DemoBackend(wordDelay: 0))
    let m = ConnectionsModel(backend: rec, fast: 60, slow: 60)
    await m.load()
    let before = try #require(m.connector("reading-list"))
    #expect(before.restartable && before.state == .failed && before.detail.contains("Tap Restart"))
    let key = ConnectionsModel.restartKey("reading-list")
    let going = Task { await m.restart("reading-list") }
    #expect(await going.value)
    #expect(rec.calls.filter { $0.contains("/restart") } == ["POST api/v1/connect/reading-list/restart {}"])
    #expect(!m.working.contains(key) && m.errors[key] == nil && m.notes[key] == "Restarted: it answers again")
    #expect(m.connector("reading-list")?.state == .connected, "the row is read again")
    // Nothing of that name: the server's words.
    #expect(await m.restart("slack") == false)
    #expect(m.errors[ConnectionsModel.restartKey("slack")] == "Nothing of that name runs on this server")
    // No answer: said plainly, no note.
    let off = ConnectionsModel(backend: DemoUnreachable(), fast: 60, slow: 60)
    #expect(await off.restart("reading-list") == false)
    #expect(off.errors[key]?.hasPrefix("No answer from your server") == true && off.notes[key] == nil)
  }

  /// One of his own modules' `care` (module doctor): absent, nothing new; in full, as the contract has it; garbage
  /// (wrong types, missing names, negative or switch-valued numbers), what can be read is kept and the rest left out,
  /// never a failure; leaking processes and memory near its limit are told. feature: connect.extensions
  @Test func readsAModulesCare() throws {
    func row(_ care: String) throws -> MoreConnector? {
      let j = #"{"connections":[],"more":{"connectors":[{"id":"example","title":"Example","kind":"form","state":"connected","restartable":true"# + care + "}]}}"
      return try Connections.parse(Data(j.utf8)).more?["example"]
    }
    // Absent, empty or not an object: no care.
    #expect(try row("")?.care == nil)
    #expect(try row(#","care":{}"#)?.care == nil)
    #expect(try row(#","care":"lots""#)?.care == nil)
    #expect(try row(#","care":null"#)?.care == nil)

    let full = try #require(try row(#"""
    ,"care":{"usage":[{"container":"example-mcp","pids":498,"pidsLimit":512,"pidsAtStart":12,"memMb":900.5,"memLimitMb":1024,"memMbAtStart":140,
                       "cpuPct":3.4,"startedAt":1795000000,"at":1795021600}],
             "history":[{"at":1795021600,"container":"example-mcp","event":"restarted","why":"it stopped answering","by":"liveness"},
                        {"at":1794850000,"container":"example-mcp","event":"settings changed","why":"memory 512 → 1024 MB","by":"owner approved"}],
             "pending":[{"id":"5e7f00a1","sentence":"rebuild example-mcp from its source","tier":"high","expires":1795025000}]}
    """#)?.care)
    #expect(full.usage == [.init(container: "example-mcp", pids: 498, pidsLimit: 512, pidsAtStart: 12, memMb: 900.5, memLimitMb: 1024, memMbAtStart: 140,
                                 cpuPct: 3.4, startedAt: 1_795_000_000, at: 1_795_021_600)])
    #expect(full.history.map(\.event) == ["restarted", "settings changed"] && full.history[1].by == "owner approved")
    #expect(full.pending == [.init(id: "5e7f00a1", sentence: "rebuild example-mcp from its source", tier: "high", expires: 1_795_025_000)])
    #expect(full.pending[0].high)
    let u = full.usage[0]
    #expect(u.pidsHigh && u.memHigh, "498 of 512 processes and 900 of 1024 MB are both over 80%")

    let garbage = try #require(try row(#"""
    ,"care":{"usage":[{"pids":5},{"container":"a","pids":"many","pidsLimit":true,"pidsAtStart":-3,"memMb":{"x":1},"cpuPct":"2.5"},
                      {"container":"b","pids":40,"pidsAtStart":10,"memMb":100,"memLimitMb":0}],
             "history":[{"why":"no event"},{"event":"rolled back","at":"yesterday","by":7},"text"],
             "pending":[{"id":"x"},{"sentence":"no id"},{"id":"y","sentence":"restart it","expires":false}]}
    """#)?.care)
    #expect(garbage.usage.map(\.container) == ["a", "b"], "a container without a name is left out")
    let a = garbage.usage[0]
    #expect(a.pids == nil && a.pidsLimit == nil && a.pidsAtStart == nil && a.memMb == nil && a.cpuPct == 2.5)
    #expect(!a.pidsHigh && !a.memHigh)
    let b = garbage.usage[1]
    #expect(b.pidsHigh, "four times as many processes as at the start, without a limit")
    #expect(!b.memHigh, "a zero limit is no limit")
    #expect(garbage.history == [.init(at: nil, container: "", event: "rolled back", why: "", by: "7")])
    #expect(garbage.pending == [.init(id: "y", sentence: "restart it", tier: "low", expires: nil)])

    // Twenty at most, the server's order kept (newest first).
    let many = (0..<30).map { #"{"event":"restarted","at":\#(1_795_000_000 - $0)}"# }.joined(separator: ",")
    let long = try #require(try row(#","care":{"history":["# + many + "]}")?.care)
    #expect(long.history.count == 20 && long.history.first?.at == 1_795_000_000)
  }

  /// The demo has one of his own modules that leaks (the captures' module page). feature: connect.extensions
  @Test func theDemoHasALeakingModule() async throws {
    let m = ConnectionsModel(backend: DemoBackend(wordDelay: 0), fast: 60, slow: 60)
    await m.load()
    let care = try #require(m.connector("example")?.care)
    #expect(care.usage.first?.pids == 498 && care.usage.first?.pidsHigh == true && care.usage.first?.memHigh == true)
    #expect(care.history.map(\.by) == ["", "owner approved"])
    #expect(care.pending.map(\.sentence) == ["rebuild example-mcp from its source"])
  }
}

/// How a run ended (docs/API.md "Action outcomes", RunEnd), for a connector's `lastRun` and a module's `runs[].lastRun`:
/// a newer server's `state`, `reason` and `result`; an older server's `ok` read as done or failed, in one place.
@Suite struct RunEndTests {
  static func j(_ s: String) -> J { J(try? JSONSerialization.jsonObject(with: Data(s.utf8))) }
  static func connector(_ s: String) -> MoreConnector.Run? { MoreConnector.Run(j(s)) }
  static func module(_ s: String) -> Extension.AtOk? { Extension.AtOk(j(s)) }

  @Test func aNewerServersStateWithItsReasonAndResult() throws {
    let partial = try #require(Self.connector(#"{"at":1796000000,"ok":false,"message":"Timeout","state":"partial","reason":"Timeout.","result":{"count":3,"unit":"item"}}"#))
    #expect(partial.end == RunEnd(state: .partial, reason: "Timeout.", result: .init(count: 3, unit: "item")))
    let skipped = try #require(Self.module(#"{"at":1796000000,"ok":true,"state":"skipped","reason":"The backup is paused: resume it first.","result":null}"#))
    #expect(skipped.ok && skipped.end == RunEnd(state: .skipped, reason: "The backup is paused: resume it first."))
    let done = try #require(Self.module(#"{"at":1796000000,"ok":true,"state":"done","reason":null,"result":{"count":12,"unit":"message"}}"#))
    #expect(done.end == RunEnd(state: .done, result: .init(count: 12, unit: "message")))
    let failed = try #require(Self.module(#"{"at":1796000000,"ok":false,"state":"failed","reason":"It took too long\nand was stopped.","result":null}"#))
    #expect(failed.end == RunEnd(state: .failed, reason: "It took too long and was stopped."))
    // Asked for now, did not say how many.
    #expect(Self.module(#"{"at":1796000000,"ok":true,"state":"done","reason":null,"result":{"count":null,"unit":"day"}}"#)?.end.result == .init(count: nil, unit: "day"))
  }

  @Test func anOlderServersOkIsDoneOrFailed() {
    #expect(Self.connector(#"{"at":1796000000,"ok":true,"message":"3 requests to api.ouraring.com"}"#)?.end == RunEnd(state: .done))
    #expect(Self.connector(#"{"at":1796000000,"ok":false,"message":"The token expired"}"#)?.end == RunEnd(state: .failed, reason: "The token expired"))
    #expect(Self.module(#"{"at":1796000000,"ok":false,"reason":"It did not finish"}"#)?.end == RunEnd(state: .failed, reason: "It did not finish"))
    #expect(Self.module(#"{"at":1796000000,"ok":true}"#)?.end == RunEnd(state: .done))
    // A state word this app does not know: read by ok, never shown.
    #expect(Self.module(#"{"at":1796000000,"ok":true,"state":"half-way","reason":"x"}"#)?.end == RunEnd(state: .done))
  }

  /// The demo sends its connectors' runs as a newer server does, and reads them back the same.
  @Test func theDemosConnectorRunsGoOverTheWire() async throws {
    let demo = DemoBackend(wordDelay: 0)
    await demo.showMoreConnector("oura", "partial")
    var more = try #require(try await demo.connections().more)
    #expect(more["oura"]?.lastRun?.end.state == .partial && more["oura"]?.lastRun?.end.result?.count == 3)
    await demo.showMoreConnector("oura", "skipped")
    more = try #require(try await demo.connections().more)
    #expect(more["oura"]?.lastRun?.end.state == .skipped && more["oura"]?.lastRun?.end.reason?.isEmpty == false)
  }
}
