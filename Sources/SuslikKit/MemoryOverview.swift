import Foundation

// feature: memory.page
/// The Memory page and its sidebar badge, from the three answers it gathers: the memory import
/// (GET /api/v1/memory-import), the connections' history and missing keys (GET /api/v1/connect) and each source's
/// freshness in the graph (GET /api/v1/graphs/health). Any of them may be missing (an older server, an account that is
/// not the owner): the page shows what it has, and the badge counts only what it knows. The sources come in the server's
/// order (the import's first, then the connections', then its connectors'), never an order of this app's; connectors
/// (`cx-<id>`, spec §8) are sources like the rest.
public struct MemoryOverview: Equatable, Sendable {
  /// One source of his memory: its sign-in (Settings ▸ Connections), its share of the import and its freshness.
  public struct Source: Equatable, Sendable, Identifiable {
    /// The memory import's ids: telegram, whatsapp, gmail, meetings, cx-<connector>, and whatever the server adds.
    public var id: String
    public var connection: Connection?
    /// A connector's source (`cx-<id>`): the connector as Settings ▸ Connections has it, its memory switch included.
    public var connector: MoreConnector? = nil
    /// Its part of the import's backlog, while the import counts it.
    public var progress: MemoryImport.Source?
    /// Its sources in the graph (Telegram is its chats and its groups).
    public var health: [GraphHealth.Source]
    /// Its memory state (GET /api/v1/memory/sources `state`): what every screen says of it being on, its count and
    /// freshness. nil: the server sent no sources list (an older one, or not the owner).
    public var state: SourceState? = nil

    /// Telegram's and WhatsApp's history: off until he opts in (Import My History).
    public var history: HistorySource? { HistorySource(rawValue: id) }

    /// He has it on: signed in, its history imported or on its way, or its module switched on.
    public var on: Bool {
      if let x = connector { return x.state == .connected && !x.off }
      guard let c = connection else { return progress != nil }
      return c.state == .connected || c.module?.on == true || c.history?.on == true
    }

    /// Its chats or mail go into his memory: Telegram's and WhatsApp's history on, the rest connected or switched on
    /// (the Memory list's "1 of 4 on"; `on` also counts Telegram switched on before its history is).
    public var inMemory: Bool {
      if let x = connector { return x.memory?.on == true }
      guard let c = connection else { return progress != nil }
      if let h = c.history { return h.on }
      return c.state == .connected || c.module?.on == true
    }

    /// The keys it still needs (Settings ▸ Secrets names them).
    public var missingKeys: [Connection.NeededKey] { connection?.needsKeys ?? connector?.needsKeys ?? [] }

    /// Its history is off: offered with Import… (nothing is imported or spent until he turns it on).
    public var optIn: Bool { history != nil && connection?.history?.state == .off }

    /// He has turned it on as a memory source: Telegram's and WhatsApp's history not "off", the rest on. Without the
    /// connections' answer it counts as on (the app cannot tell, and says what data health says).
    public var turnedOn: Bool {
      if let x = connector { return x.memory?.on == true }
      guard let c = connection else { return true }
      if history != nil { return c.history.map { $0.state != .off } ?? on }
      return on
    }

    /// The import, while the cap, the monthly limit or the subscription's share has paused it and this source is part of
    /// it (a connector with its memory on, or a source the import counts).
    public var pause: MemoryImport? = nil

    /// Its graph sources that are behind.
    public var stale: [GraphHealth.Source] { health.filter(\.isStale) }

    /// A connector's memory is off: what it fetched waits until he turns it on (nothing is spent on it until then).
    public var memoryOff: Bool { state.map { $0.on == false } ?? (connector?.memory?.on == false) }
  }

  /// What the badge counts: each is one thing to look at.
  public enum Attention: Hashable, Sendable {
    /// The import is paused (by his cap, the monthly AI limit or the subscription's share).
    case paused
    /// The import is stalled: work is left, nothing pauses it, and nothing went in for a day.
    case stalled
    /// A source he has on lacks a key.
    case missingKey(source: String, key: String)
    /// A source he has on is behind or its last run failed (its state's `needsLook`; an older server: data health's
    /// `stale`, a graph source's id then). A source turned off is never one, whatever its freshness.
    case stale(source: String)
    /// A connector he has on was signed out by its service: he signs in again.
    case signIn(source: String)
  }

  /// The memory import, when the server has one to show.
  public var memoryImport: MemoryImport?
  public var sources: [Source]
  public var health: GraphHealth?
  public var attention: [Attention]

  /// The sidebar badge: how many things need him (0: none, no badge).
  public var badge: Int { attention.count }

  /// Which connection and graph sources each import source gathers (not an order: the server's is kept). A source
  /// not here (a connector's `cx-<id>`, one the server adds) is its own graph source and has no connection.
  static let parts: [String: (connection: String, graph: [String])] = [
    "telegram": ("telegram", ["telegram", "groups"]),
    "whatsapp": ("whatsapp", ["whatsapp"]),
    "gmail": ("google", ["email", "gmail"]),
    "meetings": ("meetings", ["meetings"]),
  ]

  /// A connector's source id.
  public static func sourceId(connector id: String) -> String { "cx-" + id }

  /// [setup]: each source's setup (feature: memory.sources): a source whose feeding he switched off there is "off", never
  /// behind.
  public init(memoryImport: MemoryImport?, connections: Connections?, health: GraphHealth?, setup: MemorySourceList? = nil) {
    let shown = memoryImport?.shown == true ? memoryImport : nil
    self.memoryImport = shown
    self.health = health
    // The server's order: what the import counts, then the connections that feed memory, then the connectors with a
    // memory (spec §8), then what only data health knows.
    let byConnection = Dictionary(Self.parts.map { ($0.value.connection, $0.key) }, uniquingKeysWith: { a, _ in a })
    let byGraph = Dictionary(Self.parts.flatMap { p in p.value.graph.map { ($0, p.key) } }, uniquingKeysWith: { a, _ in a })
    let connectors = (connections?.more?.connectors ?? []).filter { $0.memory != nil }
    var ids: [String] = []
    for id in (shown?.sources.map(\.id) ?? []) + (connections?.connections.compactMap { byConnection[$0.id] } ?? [])
      + connectors.map { Self.sourceId(connector: $0.id) } + (health?.sources.compactMap { byGraph[$0.id] ?? ($0.id.hasPrefix("cx-") ? $0.id : nil) } ?? [])
    where !ids.contains(id) { ids.append(id) }
    var sources: [Source] = []
    for id in ids {
      let part = Self.parts[id]
      let graph = part?.graph ?? [id]
      var s = Source(id: id, connection: part.flatMap { connections?[$0.connection] },
                     progress: shown?.sources.first { $0.id == id },
                     health: health?.sources.filter { graph.contains($0.id) } ?? [])
      s.connector = id.hasPrefix("cx-") ? connectors.first { Self.sourceId(connector: $0.id) == id } : nil
      s.state = setup?[id]?.state
      if shown?.state == .paused, s.progress != nil || s.connector?.memory?.on == true { s.pause = shown }
      if s.connection != nil || s.connector != nil || s.progress != nil || !s.health.isEmpty { sources.append(s) }
    }
    self.sources = sources

    var attention: [Attention] = []
    if shown?.state == .paused { attention.append(.paused) }
    if shown?.state == .stalled { attention.append(.stalled) }
    for s in sources where s.on {
      attention += s.missingKeys.map { .missingKey(source: s.id, key: $0.key) }
    }
    attention += sources.filter { $0.connector?.needsSignin == true && $0.connector?.off != true }.map { .signIn(source: $0.id) }
    // Behind counts only for what he has turned on: Telegram's backup 8 days old while its history is not imported is
    // not a problem (the Sources row says "Not imported"; owner, 2026-11-26).
    if let setup {
      // Each source's own state, the one every screen reads: behind or failed, and on. A failed run is each its own;
      // while the import is paused or stalled, the sources behind because of it are one thing to look at.
      let looks = setup.sources.filter(\.state.needsLook)
      attention += looks.filter { $0.state.feed == .failed }.map { .stale(source: $0.id) }
      let behind = looks.filter { $0.state.feed != .failed }
      if shown?.state == .paused || shown?.state == .stalled, let first = behind.first { attention.append(.stale(source: first.id)) }
      else { attention += behind.map { .stale(source: $0.id) } }
    } else {
      // An older server with no sources list: data health's freshness, for what he has turned on.
      let off = Set(sources.filter { !$0.turnedOn }.flatMap { $0.health.map(\.id) })
      attention += (health?.sources ?? []).filter { $0.isStale && !off.contains($0.id) }.map { .stale(source: $0.id) }
    }
    self.attention = attention
  }
}
