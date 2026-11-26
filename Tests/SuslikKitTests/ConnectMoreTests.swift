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
    #expect(more.connectors.map(\.id) == ["slack", "garmin", "fireflies", "flights"])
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
    let cache = ConnectCache(server: "https://a.example", dir: dir)
    let demo = DemoBackend(wordDelay: 0)
    let first = ConnectionsModel(backend: demo, fast: 60, slow: 60, cache: cache, bundled: true)
    #expect(first.source == .bundled && !first.known, "nothing kept: the shipped catalog, saying nothing of states")
    #expect(first.list?.connections.count == 6 && first.list?.more?.connectors.map(\.id) == ["slack", "garmin", "fireflies", "flights"])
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
}
