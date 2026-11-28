import Foundation
import Testing
@testable import SuslikKit

/// The Memory page's model and its sidebar badge (feature: memory.page): which sources it lists and what each gathers,
/// and the badge's rule: a paused import, a missing key for a source that is on, a stale source in data health.
@Suite struct MemoryOverviewTests {
  static func connection(_ id: String, state: Connection.State = .off, needs: [String] = [], module: Bool? = nil,
                         history: Connection.History.State? = nil) -> Connection {
    Connection(id: id, title: id, kind: .signin, state: state, needs: needs, module: module.map { .init(name: id, on: $0) },
               history: history.map { Connection.History(state: $0) })
  }

  static func health(_ sources: [(String, String)]) -> GraphHealth {
    GraphHealth(totals: [:], sources: sources.map { GraphHealth.Source(id: $0.0, label: $0.0, status: $0.1) })
  }

  static let importing = MemoryImport(state: .importing, sources: [.init(id: "gmail", total: 10, done: 2)], total: 10, done: 2)

  // MARK: the badge

  @Test func nothingToLookAtIsNoBadge() {
    #expect(MemoryOverview(memoryImport: nil, connections: nil, health: nil).badge == 0)
    let calm = MemoryOverview(memoryImport: Self.importing,
                              connections: Connections(connections: [Self.connection("google", state: .connected, module: true)]),
                              health: Self.health([("email", "ok"), ("notes", "manual")]))
    #expect(calm.badge == 0 && calm.attention.isEmpty)
  }

  @Test func aPausedImportNeedsHim() {
    var paused = Self.importing
    paused.state = .paused
    #expect(MemoryOverview(memoryImport: paused, connections: nil, health: nil).attention == [.paused])
    for state in [MemoryImport.State.importing, .waiting, .done, .off] {
      var m = Self.importing
      m.state = state
      #expect(MemoryOverview(memoryImport: m, connections: nil, health: nil).badge == 0, "\(state)")
    }
  }

  /// A key counts only for a source he has on: WhatsApp's backup key before he opts in is a step, not a problem.
  @Test func aMissingKeyCountsForASourceThatIsOn() {
    func badge(_ c: Connection) -> [MemoryOverview.Attention] {
      MemoryOverview(memoryImport: nil, connections: Connections(connections: [c]), health: nil).attention
    }
    let key = "WHATSAPP_DECRYPTION_KEY"
    #expect(badge(Self.connection("whatsapp", state: .needsKeys, needs: [key], module: false, history: .off)).isEmpty)
    #expect(badge(Self.connection("whatsapp", state: .needsKeys, needs: [key], module: true, history: .off)) == [.missingKey(source: "whatsapp", key: key)])
    #expect(badge(Self.connection("whatsapp", state: .needsKeys, needs: [key], module: false, history: .importing)) == [.missingKey(source: "whatsapp", key: key)])
    #expect(badge(Self.connection("google", state: .needsKeys, needs: ["GOOGLE_OAUTH_CLIENT_ID", "GOOGLE_OAUTH_CLIENT_SECRET"], module: true)).count == 2)
    #expect(badge(Self.connection("google", state: .connected, module: true)).isEmpty)
    // Not a memory source: the Telegram bot and Tailscale have their own page (Settings ▸ Connections).
    #expect(badge(Self.connection("bot", state: .needsKeys, needs: ["TELEGRAM_BOT_TOKEN"], module: true)).isEmpty)
  }

  @Test func eachStaleSourceCounts() {
    let o = MemoryOverview(memoryImport: nil, connections: nil,
                           health: Self.health([("telegram", "stale"), ("groups", "stale"), ("email", "ok"), ("other", "manual")]))
    #expect(o.attention == [.stale(source: "telegram"), .stale(source: "groups")])
    #expect(o.badge == 2)
  }

  @Test func everythingAddsUp() {
    var paused = Self.importing
    paused.state = .paused
    let o = MemoryOverview(memoryImport: paused,
                           connections: Connections(connections: [Self.connection("meetings", state: .needsKeys, needs: ["ELEVENLABS_API_KEY"], module: true)]),
                           health: Self.health([("telegram", "stale")]))
    #expect(o.attention == [.paused, .missingKey(source: "meetings", key: "ELEVENLABS_API_KEY"), .stale(source: "telegram")])
    #expect(o.badge == 3)
  }

  // MARK: the page

  /// Each source gathers its sign-in, its share of the import and its graph sources, under the import's ids.
  @Test func sourcesGatherTheirParts() {
    let list = Connections(connections: [
      Self.connection("google", state: .connected, module: true), Self.connection("whatsapp", state: .needsKeys, needs: ["WHATSAPP_DECRYPTION_KEY"], history: .off),
      Self.connection("telegram", state: .ready, module: true, history: .off), Self.connection("bot"), Self.connection("tailnet"),
    ])
    let o = MemoryOverview(memoryImport: Self.importing, connections: list,
                           health: Self.health([("telegram", "stale"), ("groups", "ok"), ("email", "ok"), ("notes", "manual")]))
    // The server's order: what the import counts first, then the connections' own order.
    #expect(o.sources.map(\.id) == ["gmail", "whatsapp", "telegram"])
    let telegram = o.sources[2], whatsapp = o.sources[1], gmail = o.sources[0]
    #expect(telegram.health.map(\.id) == ["telegram", "groups"] && telegram.stale.map(\.id) == ["telegram"])
    #expect(telegram.on && !telegram.inMemory && telegram.optIn && telegram.history == .telegram && telegram.progress == nil)
    #expect(!whatsapp.on && whatsapp.optIn && whatsapp.missingKeys.map(\.key) == ["WHATSAPP_DECRYPTION_KEY"])
    #expect(gmail.connection?.id == "google" && gmail.progress?.total == 10 && gmail.health.map(\.id) == ["email"])
    #expect(gmail.on && gmail.inMemory && !gmail.optIn && gmail.history == nil)
  }

  /// Signed in, Telegram and WhatsApp are no longer opt-ins; an import source this app does not know is listed where
  /// the server lists it.
  @Test func optInsAndUnknownSources() {
    let list = Connections(connections: [Self.connection("telegram", state: .connected, module: true, history: .importing)])
    let m = MemoryImport(state: .importing, sources: [.init(id: "slack", total: 4, done: 1), .init(id: "telegram", total: 6, done: 1)], total: 10, done: 2)
    let o = MemoryOverview(memoryImport: m, connections: list, health: nil)
    #expect(o.sources.map(\.id) == ["slack", "telegram"])
    #expect(!o.sources[1].optIn && o.sources[1].inMemory && o.sources[1].progress?.total == 6)
    #expect(o.sources[0].on && o.sources[0].connection == nil)
  }

  /// Connectors are sources like the rest (`cx-<id>`): in the server's order, with their memory switch, their part of
  /// the import and their graph source; off, nothing of theirs needs a look; signed out while on, it does.
  @Test func connectorsAreSources() {
    var oura = MoreConnector(id: "oura", title: "Oura", state: .connected, source: .catalog, on: true, memory: .init(on: true, episodes: 412))
    let weather = MoreConnector(id: "my-weather", title: "Weather", state: .connected, source: .custom, on: true, memory: .init(on: false, ready: 30))
    let slack = MoreConnector(id: "slack", title: "Slack", state: .connected)
    var list = Connections(connections: [Self.connection("google", state: .connected, module: true)],
                           more: MoreConnections(connectors: [slack, weather, oura]))
    let m = MemoryImport(state: .importing, sources: [.init(id: "cx-oura", total: 40, done: 10), .init(id: "gmail", total: 10, done: 2)], total: 50, done: 12)
    let o = MemoryOverview(memoryImport: m, connections: list, health: Self.health([("cx-oura", "stale"), ("email", "ok")]))
    #expect(o.sources.map(\.id) == ["cx-oura", "gmail", "cx-my-weather"], "the server's order; Slack has no memory of its own here")
    let (o1, w) = (o.sources[0], o.sources[2])
    #expect(o1.connector?.title == "Oura" && o1.progress?.total == 40 && o1.health.map(\.id) == ["cx-oura"] && o1.inMemory && o1.on)
    #expect(w.connector?.id == "my-weather" && !w.inMemory && w.memoryOff && !w.turnedOn && w.connection == nil)
    #expect(o.attention == [.stale(source: "cx-oura")])
    oura.needsSignin = true
    list.more?.connectors[2] = oura
    #expect(MemoryOverview(memoryImport: nil, connections: list, health: nil).attention == [.signIn(source: "cx-oura")])
    // Memory off: behind is not a problem.
    oura.needsSignin = false
    oura.memory?.on = false
    list.more?.connectors[2] = oura
    #expect(MemoryOverview(memoryImport: nil, connections: list, health: Self.health([("cx-oura", "stale")])).attention.isEmpty)
  }

  /// An import still waiting for its first source is not shown (nor counted), as everywhere else.
  @Test func anImportNotShownIsLeftOut() {
    let o = MemoryOverview(memoryImport: MemoryImport(state: .waiting), connections: nil, health: nil)
    #expect(o.memoryImport == nil && o.sources.isEmpty && o.badge == 0)
  }

  /// A source turned off is not a problem, however old its backup: its freshness is neither an attention item nor in
  /// the badge. Turned on (its history importing, or a source without history switched on), the same staleness is.
  @Test func aSourceTurnedOffIsNeverBehind() {
    let stale = Self.health([("telegram", "stale"), ("groups", "stale"), ("email", "stale")])
    func attention(_ c: [Connection]) -> [MemoryOverview.Attention] {
      MemoryOverview(memoryImport: nil, connections: Connections(connections: c), health: stale).attention
    }
    let telegramOff = Self.connection("telegram", state: .ready, module: true, history: .off)
    let gmailOff = Self.connection("google", state: .off, module: false)
    #expect(attention([telegramOff, gmailOff]).isEmpty)
    #expect(MemoryOverview(memoryImport: nil, connections: Connections(connections: [telegramOff, gmailOff]), health: stale).badge == 0)
    let telegramOn = Self.connection("telegram", state: .connected, module: true, history: .importing)
    let gmailOn = Self.connection("google", state: .connected, module: true)
    #expect(attention([telegramOn, gmailOn]) == [.stale(source: "telegram"), .stale(source: "groups"), .stale(source: "email")])
    #expect(attention([telegramOff, gmailOn]) == [.stale(source: "email")])
    // The server's own "off" (jagajaga/suslik #29) is not stale either.
    let serverOff = MemoryOverview(memoryImport: nil, connections: nil, health: Self.health([("telegram", "off"), ("groups", "off")]))
    #expect(serverOff.badge == 0 && serverOff.health?.sources.allSatisfy(\.isOff) == true)
  }

  /// The demo is consistent: Telegram not imported, so its backup is "off", not behind, and nothing needs a look;
  /// Telegram and WhatsApp importing with the import paused by the cap: the pause and Telegram's two backups, 3.
  @Test func theDemoNeedsALookOnlyWhenItShould() async throws {
    let demo = DemoBackend(wordDelay: 0)
    let o = MemoryOverview(memoryImport: try await demo.memoryImport(), connections: try await demo.connections(), health: try await demo.graphHealth())
    #expect(o.memoryImport?.state == .importing)
    #expect(o.sources.map(\.id) == ["gmail", "whatsapp", "telegram", "meetings", "cx-oura", "cx-my-weather"])
    #expect(o.sources.filter(\.optIn).map(\.id) == ["whatsapp", "telegram"])
    #expect(o.sources.first { $0.id == "cx-oura" }?.connector?.memory?.on == true && o.sources.last?.memoryOff == true)
    #expect(o.health?.sources.filter(\.isOff).map(\.id) == ["telegram", "groups"])
    #expect(o.attention.isEmpty && o.badge == 0)
    await demo.showMemoryImport(.pausedByCap)
    for id in ["telegram", "whatsapp"] { await demo.showConnectHistory(id, "importing") }
    let paused = MemoryOverview(memoryImport: try await demo.memoryImport(), connections: try await demo.connections(), health: try await demo.graphHealth())
    #expect(paused.attention == [.paused, .stale(source: "telegram"), .stale(source: "groups")])
  }
}
