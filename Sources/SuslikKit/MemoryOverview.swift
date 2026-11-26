import Foundation

// feature: memory.page
/// The Memory page and its sidebar badge, from the three answers it gathers: the memory import
/// (GET /api/v1/memory-import), the connections' history and missing keys (GET /api/v1/connect) and each source's
/// freshness in the graph (GET /api/v1/graphs/health). Any of them may be missing (an older server, an account that is
/// not the owner): the page shows what it has, and the badge counts only what it knows.
public struct MemoryOverview: Equatable, Sendable {
  /// One source of his memory: its sign-in (Settings ▸ Connections), its share of the import and its freshness.
  public struct Source: Equatable, Sendable, Identifiable {
    /// telegram | whatsapp | gmail | meetings: the memory import's ids.
    public var id: String
    public var connection: Connection?
    /// Its part of the import's backlog, while the import counts it.
    public var progress: MemoryImport.Source?
    /// Its sources in the graph (Telegram is its chats and its groups).
    public var health: [GraphHealth.Source]

    /// Telegram's and WhatsApp's history: off until he opts in (Import My History).
    public var history: HistorySource? { HistorySource(rawValue: id) }

    /// He has it on: signed in, its history imported or on its way, or its module switched on.
    public var on: Bool {
      guard let c = connection else { return progress != nil }
      return c.state == .connected || c.module?.on == true || c.history?.on == true
    }

    /// Its chats or mail go into his memory: Telegram's and WhatsApp's history on, the rest connected or switched on
    /// (the Memory list's "1 of 4 on"; `on` also counts Telegram switched on before its history is).
    public var inMemory: Bool {
      guard let c = connection else { return progress != nil }
      if let h = c.history { return h.on }
      return c.state == .connected || c.module?.on == true
    }

    /// The keys it still needs (Settings ▸ Secrets names them).
    public var missingKeys: [Connection.NeededKey] { connection?.needsKeys ?? [] }

    /// Its history is off: offered with Import… (nothing is imported or spent until he turns it on).
    public var optIn: Bool { history != nil && connection?.history?.state == .off }

    /// He has turned it on as a memory source: Telegram's and WhatsApp's history not "off", the rest on. Without the
    /// connections' answer it counts as on (the app cannot tell, and says what data health says).
    public var turnedOn: Bool {
      guard let c = connection else { return true }
      if history != nil { return c.history.map { $0.state != .off } ?? on }
      return on
    }

    /// Its graph sources that are behind.
    public var stale: [GraphHealth.Source] { health.filter(\.isStale) }
  }

  /// What the badge counts: each is one thing to look at.
  public enum Attention: Hashable, Sendable {
    /// The import is paused (by his cap, the monthly AI limit or the subscription's share).
    case paused
    /// A source he has on lacks a key.
    case missingKey(source: String, key: String)
    /// A source of the graph he has turned on is behind (data health's `stale`): its backup, not the import into
    /// memory. A source turned off is never one, whatever its freshness.
    case stale(source: String)
  }

  /// The memory import, when the server has one to show.
  public var memoryImport: MemoryImport?
  public var sources: [Source]
  public var health: GraphHealth?
  public var attention: [Attention]

  /// The sidebar badge: how many things need him (0: none, no badge).
  public var badge: Int { attention.count }

  /// The sources in the page's order, and the connection, import and graph ids each one gathers.
  static let order: [(id: String, connection: String, graph: [String])] = [
    ("telegram", "telegram", ["telegram", "groups"]),
    ("whatsapp", "whatsapp", ["whatsapp"]),
    ("gmail", "google", ["email", "gmail"]),
    ("meetings", "meetings", ["meetings"]),
  ]

  public init(memoryImport: MemoryImport?, connections: Connections?, health: GraphHealth?) {
    let shown = memoryImport?.shown == true ? memoryImport : nil
    self.memoryImport = shown
    self.health = health
    var sources: [Source] = []
    for o in Self.order {
      let s = Source(id: o.id, connection: connections?[o.connection],
                     progress: shown?.sources.first { $0.id == o.id },
                     health: health?.sources.filter { o.graph.contains($0.id) } ?? [])
      if s.connection != nil || s.progress != nil || !s.health.isEmpty { sources.append(s) }
    }
    // A source this app does not know yet, from the import: listed after the known ones, as it is.
    for p in shown?.sources ?? [] where !Self.order.contains(where: { $0.id == p.id }) {
      sources.append(Source(id: p.id, connection: nil, progress: p, health: []))
    }
    self.sources = sources

    var attention: [Attention] = []
    if shown?.state == .paused { attention.append(.paused) }
    for s in sources where s.on {
      attention += s.missingKeys.map { .missingKey(source: s.id, key: $0.key) }
    }
    // Behind counts only for what he has turned on: Telegram's backup 8 days old while its history is not imported is
    // not a problem (the Sources row says "Not imported"; owner, 2026-11-26).
    let off = Set(sources.filter { !$0.turnedOn }.flatMap { $0.health.map(\.id) })
    attention += (health?.sources ?? []).filter { $0.isStale && !off.contains($0.id) }.map { .stale(source: $0.id) }
    self.attention = attention
  }
}
