import Foundation
import Observation

// feature: search.universal
/// One line of the ⌘K palette.
public enum FindRow: Hashable, Sendable, Identifiable {
  case topHit(FindItem)
  case header(FindGroup)
  case item(group: String, FindItem)
  /// "Show all N" / "Show more" under a group that has more.
  case more(FindGroup)
  /// Empty query: something he searched for before, and something he opened from the results.
  case recentQuery(String)
  case recentItem(FindItem)

  public var id: String {
    switch self {
    case .topHit(let i): "top|\(i.ref)"
    case .header(let g): "header|\(g.type)"
    case .item(let g, let i): "item|\(g)|\(i.ref)"
    case .more(let g): "more|\(g.type)"
    case .recentQuery(let q): "recent|\(q)"
    case .recentItem(let i): "opened|\(i.ref)"
    }
  }

  public var selectable: Bool { if case .header = self { false } else { true } }

  public var item: FindItem? {
    switch self {
    case .topHit(let i), .item(_, let i), .recentItem(let i): i
    default: nil
    }
  }
}

/// What ⏎ on a row asks the palette to do.
public enum FindAction: Equatable, Sendable {
  case open(FindItem)
  /// Open the moment inside a meeting (its secondary line).
  case openMoment(FindItem)
  case loadMore(String)
  case search(String)
}

/// Recent searches and recently opened results, kept between launches.
public protocol FindHistoryStore: AnyObject, Sendable {
  func load() -> (queries: [String], items: [FindItem])
  func save(queries: [String], items: [FindItem])
}

public final class UserDefaultsFindHistory: FindHistoryStore, @unchecked Sendable {
  let defaults: UserDefaults
  public init(_ defaults: UserDefaults = .standard) { self.defaults = defaults }
  public func load() -> (queries: [String], items: [FindItem]) {
    let q = defaults.stringArray(forKey: "find.recentQueries") ?? []
    let items = defaults.data(forKey: "find.recentItems").flatMap { try? JSONDecoder().decode([FindItem].self, from: $0) } ?? []
    return (q, items)
  }
  public func save(queries: [String], items: [FindItem]) {
    defaults.set(queries, forKey: "find.recentQueries")
    defaults.set(try? JSONEncoder().encode(items), forKey: "find.recentItems")
  }
}

/// The ⌘K palette's state: type-ahead with a short debounce, stale answers dropped, keyboard navigation over the rows,
/// paging a group in place, recent searches and opened results when the field is empty. No AppKit: unit-tested.
@MainActor @Observable
public final class SearchPaletteModel {
  public typealias Search = @Sendable (_ q: String, _ types: [String], _ limit: Int?, _ cursor: String?) async throws -> FindResults

  public var query: String = "" { didSet { if query != oldValue { schedule() } } }
  public private(set) var results: FindResults?
  /// The query `results` answer.
  public private(set) var answered: String = ""
  public private(set) var loading = false
  public private(set) var error: String?
  public private(set) var paging: Set<String> = []
  /// The row ⏎ acts on.
  public var selected: String?
  public private(set) var recentQueries: [String]
  public private(set) var recentItems: [FindItem]

  @ObservationIgnored let search: Search
  @ObservationIgnored let notifyOpened: @Sendable (String) async -> Void
  @ObservationIgnored let sleep: @Sendable (UInt64) async throws -> Void
  @ObservationIgnored let history: FindHistoryStore?
  @ObservationIgnored public var debounce: UInt64 = 120_000_000
  @ObservationIgnored private var task: Task<Void, Never>?
  /// Every request task not yet finished, the cancelled ones too (tests wait for a late answer with settleAll).
  @ObservationIgnored private var tasks: [Task<Void, Never>] = []
  @ObservationIgnored private var generation = 0
  /// Groups grown with "Show more", per answered query.
  private var grown: [String: FindGroup] = [:]

  public init(search: @escaping Search, opened: @escaping @Sendable (String) async -> Void = { _ in },
              history: FindHistoryStore? = nil,
              sleep: @escaping @Sendable (UInt64) async throws -> Void = { try await Task.sleep(nanoseconds: $0) }) {
    self.search = search; self.notifyOpened = opened; self.history = history; self.sleep = sleep
    let h: (queries: [String], items: [FindItem]) = history?.load() ?? ([], [])
    recentQueries = h.queries; recentItems = h.items
    selected = rows.first(where: \.selectable)?.id
  }

  public convenience init(backend: SectionsBackend, history: FindHistoryStore? = UserDefaultsFindHistory()) {
    self.init(search: { q, types, limit, cursor in try await backend.find(q, types: types, limit: limit, cursor: cursor) },
              opened: { ref in try? await backend.findOpened(ref: ref) }, history: history)
  }

  public var trimmed: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

  /// The groups shown, with what "Show more" added.
  public var groups: [FindGroup] {
    guard let results, answered == trimmed else { return [] }
    return results.groups.map { grown[$0.type] ?? $0 }
  }

  public var rows: [FindRow] {
    if trimmed.isEmpty {
      return recentQueries.prefix(5).map(FindRow.recentQuery) + recentItems.prefix(8).map(FindRow.recentItem)
    }
    var out: [FindRow] = []
    let top = answered == trimmed ? results?.topHit : nil
    if let top { out.append(.topHit(top)) }
    for g in groups {
      let items = g.items.filter { $0.ref != top?.ref }
      guard !items.isEmpty || g.more else { continue }
      out.append(.header(g))
      out += items.map { .item(group: g.type, $0) }
      if g.more { out.append(.more(g)) }
    }
    return out
  }

  /// Nothing came back for what he typed (and nothing is on its way).
  public var nothingFound: Bool { !trimmed.isEmpty && !loading && answered == trimmed && rows.isEmpty }

  // MARK: typing

  private func schedule() {
    task?.cancel()
    generation += 1
    let gen = generation
    let q = trimmed
    error = nil
    guard !q.isEmpty else {
      loading = false; results = nil; answered = ""; grown = [:]
      selected = rows.first(where: \.selectable)?.id
      return
    }
    loading = true
    task = Task { [weak self, debounce, sleep, search] in
      do {
        try await sleep(debounce)
        try Task.checkCancellation()
        let r = try await search(q, [], nil, nil)
        try Task.checkCancellation()
        self?.take(r, for: q, gen: gen)
      } catch is CancellationError {
      } catch {
        guard let self, gen == self.generation else { return }
        self.loading = false
        self.error = (error as? GatewayError)?.message ?? error.localizedDescription
      }
    }
    if let task {
      tasks.append(task)
      if tasks.count > 16 { tasks.removeFirst(tasks.count - 16) }
    }
  }

  private func take(_ r: FindResults, for q: String, gen: Int) {
    // An answer to something he has typed past since: dropped (even if its request could not be cancelled in time).
    guard gen == generation, q == trimmed else { return }
    results = r; answered = q; grown = [:]; loading = false
    selected = rows.first(where: \.selectable)?.id
  }

  /// Waits for the request in flight (tests).
  public func settle() async { await task?.value }

  /// Waits for every request still running, those typed past included (tests).
  public func settleAll() async {
    let all = tasks
    tasks = []
    for t in all { await t.value }
  }

  // MARK: keyboard

  public var selectedRow: FindRow? { rows.first { $0.id == selected } }

  /// ↑ / ↓: the previous or next row that can be picked (headers are skipped); stops at the ends.
  public func move(_ d: Int) {
    let list = rows
    let picks = list.indices.filter { list[$0].selectable }
    guard !picks.isEmpty else { selected = nil; return }
    guard let cur = list.firstIndex(where: { $0.id == selected }), let at = picks.firstIndex(of: cur) else {
      selected = list[d >= 0 ? picks.first! : picks.last!].id; return
    }
    selected = list[picks[max(0, min(picks.count - 1, at + d))]].id
  }

  /// ⌘1–⌘9: the first result of that group (in the order shown).
  public func jump(toGroup n: Int) {
    let list = rows
    var k = 0
    for (i, r) in list.enumerated() {
      guard case .header = r else { continue }
      k += 1
      if k == n, let first = list[(i + 1)...].first(where: \.selectable) { selected = first.id; return }
    }
  }

  /// ⏎: what to do with the selected row.
  public func activate() -> FindAction? {
    guard let row = selectedRow else { return nil }
    switch row {
    case .topHit(let i), .item(_, let i), .recentItem(let i): return .open(i)
    case .more(let g): return .loadMore(g.type)
    case .recentQuery(let q): query = q; return .search(q)
    case .header: return nil
    }
  }

  // MARK: paging

  /// "Show all N": the next page of one group (its cursor, its one type), added under what is shown.
  public func loadMore(_ type: String) async {
    let q = answered
    guard let g = groups.first(where: { $0.type == type }), g.more, !paging.contains(type) else { return }
    paging.insert(type); defer { paging.remove(type) }
    do {
      let r = try await search(q, [type], 20, g.cursor)
      guard q == answered, q == trimmed, let page = r.groups.first(where: { $0.type == type }) else { return }
      var next = grown[type] ?? g
      let have = Set(next.items.map(\.ref))
      next.items += page.items.filter { !have.contains($0.ref) }
      next.more = page.more; next.cursor = page.cursor
      next.total = max(next.total, page.total)
      grown[type] = next
    } catch { self.error = (error as? GatewayError)?.message ?? error.localizedDescription }
  }

  // MARK: chips

  public var chips: [FindChip] { answered == trimmed ? results?.chips ?? [] : [] }

  public func remove(_ chip: FindChip) { query = FindText.removing(chip, from: query) }

  // MARK: opening

  /// He opened [item] from the results: remembered (recent search, recently opened) and told to the server.
  public func opened(_ item: FindItem) {
    let q = trimmed
    if !q.isEmpty { recentQueries = [q] + recentQueries.filter { $0.caseInsensitiveCompare(q) != .orderedSame }.prefix(9) }
    var kept = item
    kept.highlights = []; kept.titleHighlights = []; kept.why = []; kept.moment = nil
    recentItems = [kept] + recentItems.filter { $0.ref != item.ref }.prefix(19)
    history?.save(queries: recentQueries, items: recentItems)
    let ref = item.ref, notify = notifyOpened
    Task { await notify(ref) }
  }

  public func clearHistory() {
    recentQueries = []; recentItems = []
    history?.save(queries: [], items: [])
    selected = nil
  }
}
