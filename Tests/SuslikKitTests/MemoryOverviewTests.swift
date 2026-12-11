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
    // the badge counts the page's rows: the missing key; the pause and what is behind because of it are the status's
    #expect(o.needsYou == [.missingKey(source: "meetings", key: "ELEVENLABS_API_KEY")] && o.badge == 1)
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

  /// A connector whose source is not `cx-<id>` (Garmin: the connector "garmin" feeds the source "garmin", whose sign-in
  /// the sources list gives as `more:garmin`) is one row: the import's count, the sources list's state and the
  /// connector's switch, never a second "cx-garmin" row saying something else. And all in memory, it is not paused.
  @Test func aConnectorWithItsOwnSourceIdIsOneRow() {
    let garmin = MoreConnector(id: "garmin", title: "Garmin", state: .connected, source: .catalog, on: true, memory: .init(on: true, episodes: 945, ready: 1))
    let oura = MoreConnector(id: "oura", title: "Oura", state: .connected, source: .catalog, on: true, memory: .init(on: true, episodes: 10, ready: 5))
    let list = Connections(connections: [], more: MoreConnections(connectors: [garmin, oura]))
    let setup = MemorySourceList(sources: [
      MemorySource(id: "whatsapp", label: "WhatsApp", episodes: 900, connection: .init(id: "whatsapp", title: "WhatsApp")),
      MemorySource(id: "garmin", label: "Garmin", episodes: 948, connection: .init(id: "more:garmin", title: "Garmin")),
      MemorySource(id: "cx-oura", label: "Oura", episodes: 10, connection: .init(id: "more:oura", title: "Oura")),
    ])
    let paused = MemoryImport(state: .paused, sources: [.init(id: "whatsapp", total: 1_000, done: 900), .init(id: "garmin", total: 945, done: 945)],
                              total: 1_945, done: 1_845, pausedReason: .subscription)
    let o = MemoryOverview(memoryImport: paused, connections: list, health: Self.health([("garmin", "ok"), ("cx-oura", "ok")]), setup: setup)
    #expect(o.sources.map(\.id) == ["whatsapp", "garmin", "cx-oura"])
    let g = o.sources[1]
    #expect(g.connector?.id == "garmin" && g.progress?.done == 945 && g.state?.count == 948 && g.health.map(\.id) == ["garmin"])
    #expect(g.pause == nil, "all of it is in memory: nothing of it waits on the pause")
    #expect(o.sources[0].pause != nil, "WhatsApp still has 100 to go: paused")
    #expect(o.sources[2].pause != nil, "Oura's connector has 5 waiting and the import does not count it: paused")
    // Without the sources list (an older server) the connector is still its `cx-<id>`, as before.
    #expect(MemoryOverview(memoryImport: nil, connections: list, health: nil).sources.map(\.id) == ["cx-garmin", "cx-oura"])
  }

  /// UI truth: each source is one row, and each connector is behind at most one, whichever of the four answers
  /// (import, connections, connectors, data health, sources list) name it and however they name it.
  @Test func everySourceIsOneRow() {
    let garmin = MoreConnector(id: "garmin", title: "Garmin", state: .connected, source: .catalog, on: true, memory: .init(on: true, episodes: 3))
    let oura = MoreConnector(id: "oura", title: "Oura", state: .connected, source: .catalog, on: true, memory: .init(on: false))
    let list = Connections(connections: ["telegram", "whatsapp", "google", "meetings"].map { Self.connection($0, state: .connected, module: true) },
                           more: MoreConnections(connectors: [garmin, oura]))
    let setup = MemorySourceList(sources: [
      MemorySource(id: "gmail", label: "Gmail", connection: .init(id: "google", title: "Gmail")),
      MemorySource(id: "garmin", label: "Garmin", connection: .init(id: "more:garmin", title: "Garmin")),
      MemorySource(id: "cx-oura", label: "Oura", connection: .init(id: "more:oura", title: "Oura")),
    ])
    let m = MemoryImport(state: .paused, sources: ["telegram", "whatsapp", "gmail", "garmin", "cx-oura"].map { .init(id: $0, total: 4, done: 2) },
                         total: 20, done: 10)
    let health = Self.health(["telegram", "groups", "whatsapp", "email", "gmail", "meetings", "garmin", "cx-garmin", "cx-oura"].map { ($0, "ok") })
    for s in [setup, nil] {
      let o = MemoryOverview(memoryImport: m, connections: list, health: health, setup: s)
      let ids = o.sources.map(\.id)
      #expect(Set(ids).count == ids.count, "a source twice: \(ids)")
      let connectors = o.sources.compactMap(\.connector?.id)
      #expect(Set(connectors).count == connectors.count, "a connector behind two rows: \(ids)")
      if s != nil { #expect(ids.filter { $0.contains("garmin") } == ["garmin"]) }
    }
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
