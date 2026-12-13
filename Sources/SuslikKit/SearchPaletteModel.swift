import Foundation
import Observation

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

/// Where the search's results are shown.
public enum FindPresentation: Sendable {
  /// The ⌘K panel: a top hit, the groups best first, the first row picked as he types.
  case palette
  /// The middle column under the toolbar's field (Mail's and Notes' search): the chats on this Mac whose titles match
  /// first (at once, before the server answers), then the server's groups in a fixed order; nothing picked until he
  /// goes down into the list, and the last answer stays up while the next is on its way (no flicker as he types).
  case list
}

/// A key the list's keyboard model takes (the field's ↓ ⏎ esc, and the results' ↑ ↓ ⏎ esc).
public enum FindKey: Sendable { case up, down, enter, escape }

/// What a key did in the list.
public enum FindKeyResult: Equatable, Sendable {
  /// Not the list's: the field (or whatever has the keys) gets it.
  case ignored
  case handled
  /// ↓ (or ⏎) in the field: the keys go to the results now.
  case focusResults
  /// ↑ on the first row, or esc: back to the field.
  case focusField
  case act(FindAction)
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

  public let presentation: FindPresentation
  /// The list: the chats on this Mac that match what he typed (LocalChatFind), shown before the server answers.
  @ObservationIgnored public var localChats: (@MainActor (String) -> [FindItem])?
  /// The list, searching inside a folder: its chats, and the messages in them, come first; then everything else.
  public var scope: Set<Int64> = []
  /// The list's keys act on the results (he went down into them), not the field.
  public private(set) var inResults = false

  /// The list's groups, in this order (Mail's: what he most likely means first; the app's actions are the palette's).
  public static let listOrder = ["chat", "message", "meeting", "person", "file", "note", "inbox", "folder"]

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
  /// A list with an empty field shows the recent searches and results (the iPhone's Search tab, where the list is the
  /// whole screen); the Mac's middle column keeps its hint there instead.
  @ObservationIgnored public var recentsWhenEmpty = false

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
              history: FindHistoryStore? = nil, presentation: FindPresentation = .palette,
              sleep: @escaping @Sendable (UInt64) async throws -> Void = { try await Task.sleep(nanoseconds: $0) }) {
    self.search = search; self.notifyOpened = opened; self.history = history; self.sleep = sleep; self.presentation = presentation
    // The list waits a little longer: every answer redraws a column he is reading, not a panel he is typing into.
    if presentation == .list { debounce = 150_000_000 }
    let h: (queries: [String], items: [FindItem]) = history?.load() ?? ([], [])
    recentQueries = h.queries; recentItems = h.items
    reselect()
  }

  public convenience init(backend: SectionsBackend, history: FindHistoryStore? = UserDefaultsFindHistory(), presentation: FindPresentation = .palette) {
    self.init(search: { q, types, limit, cursor in try await backend.find(q, types: types, limit: limit, cursor: cursor) },
              opened: { ref in try? await backend.findOpened(ref: ref) }, history: history, presentation: presentation)
  }

  public var trimmed: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

  /// The groups shown, with what "Show more" added. The list keeps showing the last answer until the next one comes.
  public var groups: [FindGroup] {
    guard let results, answered == trimmed || (presentation == .list && !trimmed.isEmpty) else { return [] }
    return results.groups.map { grown[$0.type] ?? $0 }
  }

  public var rows: [FindRow] {
    if presentation == .list { return listRows }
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

  /// The list's rows: the chats here first (with the server's other chats after them), then each group in `listOrder`;
  /// in a folder its chats and their messages lead. No top hit: the first chat is already on top.
  private var listRows: [FindRow] {
    let q = trimmed
    guard !q.isEmpty else {
      return recentsWhenEmpty ? recentQueries.prefix(5).map(FindRow.recentQuery) + recentItems.prefix(8).map(FindRow.recentItem) : []
    }
    let server = groups
    var out: [FindRow] = []
    func add(_ g: FindGroup) {
      guard !g.items.isEmpty || g.more else { return }
      out.append(.header(g))
      out += g.items.map { .item(group: g.type, $0) }
      if g.more { out.append(.more(g)) }
    }
    let local = localChats?(q) ?? []
    let theirs = server.first { $0.type == "chat" }
    let here = Set(local.compactMap(\.chatId)), refs = Set(local.map(\.ref))
    let more = theirs?.items.filter { i in !refs.contains(i.ref) && !(i.chatId.map(here.contains) ?? false) } ?? []
    let chats = scoped(local + more)
    // Its count: those shown, and those the server has not sent yet.
    add(FindGroup(type: "chat", title: theirs?.title ?? "Chats", total: chats.count + max(0, (theirs?.total ?? 0) - (theirs?.items.count ?? 0)),
                  more: theirs?.more ?? false, cursor: theirs?.cursor, items: chats))
    let rank = Dictionary(uniqueKeysWithValues: Self.listOrder.enumerated().map { ($1, $0) })
    let rest = server.filter { $0.type != "chat" && $0.type != "action" }
      .enumerated().sorted { (rank[$0.element.type] ?? 99, $0.offset) < (rank[$1.element.type] ?? 99, $1.offset) }.map(\.element)
    for var g in rest {
      if g.type == "message" { g.items = scoped(g.items) }
      add(g)
    }
    return out
  }

  /// The folder's own first, each part in the order it came.
  private func scoped(_ items: [FindItem]) -> [FindItem] {
    guard !scope.isEmpty else { return items }
    let inside = items.filter { $0.chatId.map(scope.contains) ?? false }
    return inside + items.filter { !($0.chatId.map(scope.contains) ?? false) }
  }

  /// The row ⏎ acts on, after the rows changed: the palette picks the first; the list keeps his pick while it is there.
  private func reselect() {
    if presentation == .palette { selected = rows.first(where: \.selectable)?.id; return }
    if let s = selected, !rows.contains(where: { $0.id == s && $0.selectable }) { selected = nil }
    if selected == nil { inResults = false }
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
    // Typing: the keys are the field's again.
    inResults = false
    guard !q.isEmpty else {
      loading = false; results = nil; answered = ""; grown = [:]
      if presentation == .list { selected = nil }
      reselect()
      return
    }
    loading = true
    if presentation == .list { reselect() }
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
        self.error = PlainReason.of(error)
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
    reselect()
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

  /// The list's keyboard: ↓ (or ⏎) from the field goes down into the results at their first row, ↑ ↓ move there, ↑ on
  /// the first row goes back up to the field, ⏎ opens the row, esc clears the search (and the keys are the field's).
  public func key(_ k: FindKey) -> FindKeyResult {
    let picks = rows.filter(\.selectable)
    if !inResults {
      switch k {
      case .down, .enter:
        guard let first = picks.first else { return .ignored }
        if !picks.contains(where: { $0.id == selected }) { selected = first.id }
        inResults = true
        return .focusResults
      case .escape:
        guard !query.isEmpty else { return .ignored }
        query = ""
        return .handled
      case .up: return .ignored
      }
    }
    switch k {
    case .up:
      guard let s = selected, picks.first?.id != s else { inResults = false; return .focusField }
      move(-1)
      return .handled
    case .down: move(1); return .handled
    case .enter: return activate().map(FindKeyResult.act) ?? .handled
    case .escape:
      query = ""
      inResults = false
      return .focusField
    }
  }

  /// A click on a row of the list: that row, and the keys on the results.
  public func pick(_ id: String) {
    guard rows.contains(where: { $0.id == id && $0.selectable }) else { return }
    selected = id
    inResults = true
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
    } catch { self.error = PlainReason.of(error) }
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
