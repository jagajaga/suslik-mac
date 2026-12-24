import AppKit
import SwiftUI
import SuslikKit
import SuslikUI

// feature: graphs
/// The Graphs section's views, in the list column (the most useful first: who can introduce him, who is new or gone,
/// his worlds, his meetings). The database's own health is on the Memory page (feature: memory.page).
enum GraphTab: String, CaseIterable, Identifiable, Hashable {
  case intro, pulse, circles, person, meetings
  var id: String { rawValue }

  var title: String {
    switch self {
    case .circles: String(localized: "Circles")
    case .person: String(localized: "Person")
    case .intro: String(localized: "How You Know")
    case .pulse: String(localized: "Pulse")
    case .meetings: String(localized: "Meetings")
    }
  }

  var icon: String {
    switch self {
    case .circles: "circle.hexagongrid"
    case .person: "person.crop.circle"
    case .intro: "point.topleft.down.to.point.bottomright.curvepath"
    case .pulse: "waveform.path.ecg"
    case .meetings: "person.2.wave.2"
    }
  }

  /// A drawn graph (the others are lists).
  var isGraph: Bool { self == .circles || self == .person || self == .intro || self == .meetings }
}

/// One view's answer as it loads: what is shown, what went wrong, whether a fetch is on its way.
struct GraphLoad<T: Sendable>: Sendable {
  var value: T?
  var problem: GraphProblem?
  var loading = false
  /// What it was asked for (a person, a number of days): another ask drops the old answer.
  var key = ""
}

/// A graph answer with its layout, worked out off the main thread before it is shown.
struct LaidOut: Sendable, Equatable {
  var answer: GraphAnswer
  var layout: GraphLayout
}

/// What the Graphs section holds: each view's answer, the person and the "to" being looked at, what is picked on each
/// canvas, and whether the section is there at all (owner only; hidden for another account or a server without it).
@MainActor @Observable
final class GraphsModel {
  let store: Store
  var backend: Backend { store.backend }
  /// How fresh the graph on screen is (the one indicator), and data health's (Memory's). feature: offline.cache
  let freshness = Sections.freshness()
  let healthFreshness = Sections.freshness()

  /// nil until the server said: the sidebar shows Graphs only when it is on. Kept across launches, so it does not
  /// appear a moment after the others.
  var available: Bool?
  var tab: GraphTab = .intro

  var circles = GraphLoad<LaidOut>()
  var person = GraphLoad<LaidOut>()
  var intro = GraphLoad<LaidOut>()
  var meetings = GraphLoad<LaidOut>()
  var pulse = GraphLoad<PulseAnswer>()
  var health = GraphLoad<GraphHealth>()
  var issues = GraphLoad<GraphIssues>()
  /// What Suslik knows, card by card, on the Memory page. feature: memory.cards
  var cards = GraphLoad<MemoryCards>()

  /// The person whose network is shown (an id, or a name the server resolves).
  var personKey: String?
  /// "How you know …": to whom, and from whom (nil: him).
  var introTo: String?
  var introFrom: String?
  var meetingsDays = 60
  /// What is picked on each canvas.
  var picked: [GraphTab: GraphPick] = [:]
  /// People looked at here lately (the list's Recent).
  var recent: [GraphRef] = []
  /// Issues being fixed (their buttons wait).
  var fixing: Set<String> = []
  /// Issues fixed here (gone from the list, whatever an older answer says).
  var fixed: Set<String> = []
  var fixError: String?
  /// Fixes taken here that wait for the network or the server (GraphFixQueue): "waiting to sync" on the page.
  var waiting: Set<String> = []
  /// Fixes taken here the server has not confirmed yet: problem → the fix's kind. Their rows say so instead of offering
  /// the fixes again.
  var pending: [String: String] = [:]
  @ObservationIgnored let fixQueue: GraphFixQueue
  @ObservationIgnored private var retry: Task<Void, Never>?
  /// A circle being renamed (its sheet waits), and what went wrong with the last rename.
  var renaming: String?
  var renameError: String?
  /// The newest request of each canvas (circles, person, intro, meetings): only its answer is shown. Two loads of the
  /// same canvas can be in flight at once (a rename refetches the circles; renaming again refetches again) and the
  /// older one can land last: its layout started first but had more to lay out, or waited for a busy core. It then
  /// put back the name the second rename had just changed (renamingACircle, red when two test runs shared the Mac builder).
  @ObservationIgnored private var newestLoad: [AnyKeyPath: Int] = [:]
  /// The refetches renames started (a test waits for them to land).
  @ObservationIgnored var refetches: [Task<Void, Never>] = []

  @ObservationIgnored private let defaults: UserDefaults?

  init(store: Store, defaults: UserDefaults? = .standard) {
    self.store = store
    self.defaults = defaults
    fixQueue = GraphFixQueue(defaults: defaults)
    pending = Dictionary(fixQueue.all.map { ($0.issueId, $0.kind) }, uniquingKeysWith: { $1 })
    if let defaults {
      available = defaults.object(forKey: "graphs.available") as? Bool
      recent = ((defaults.array(forKey: "graphs.recent") as? [[String: String]]) ?? []).compactMap { r in
        r["id"].map { GraphRef(id: $0, name: r["name"] ?? $0) }
      }
    }
  }

  // MARK: there at all

  /// GET /api/v1/graphs: on for the owner of a server that has it. No answer at all keeps what was known.
  func checkAvailable() async {
    do {
      let info = try await backend.graphsInfo()
      setAvailable(info.enabled)
    } catch {
      switch GraphProblem(error) {
      case .notOwner, .notSetUp: setAvailable(false)
      case .unknownPerson: setAvailable(false)  // an older gateway without the route
      default: break
      }
    }
  }

  private func setAvailable(_ on: Bool) {
    available = on
    defaults?.set(on, forKey: "graphs.available")
  }

  // MARK: loading

  func load(_ tab: GraphTab, force: Bool = false) async {
    switch tab {
    // Everyone the server ranks: the canvas reveals them as he zooms in.
    // feature: graphs.circles.zoom
    case .circles: await loadGraph(\.circles, key: "network", force: force) { try await $0.graph(.network(limit: GraphQuery.networkLimit)) }
    case .person:
      guard let key = personKey else { return }
      await loadGraph(\.person, key: key, force: force) { try await $0.graph(.person(key)) }
    case .intro:
      guard let to = introTo else { return }
      let from = introFrom
      await loadGraph(\.intro, key: "\(from ?? "")>\(to)", force: force) { try await $0.graph(.path(to: to, from: from)) }
    case .meetings:
      let days = meetingsDays
      await loadGraph(\.meetings, key: "\(days)", force: force) { try await $0.graph(.meetings(days: days)) }
    case .pulse:
      guard force || (pulse.value == nil && !pulse.loading) else { return }
      pulse.loading = true
      let backend = backend
      await load(\.pulse, freshness: freshness) { try await backend.graphPulse() }
    }
  }

  // feature: graphs.debug, memory.page
  /// Data health (on the Memory page): each source's freshness and the counts, and with [issues] what is off. The
  /// sidebar's Memory badge reads the freshness alone.
  func loadHealth(force: Bool = false, issues withIssues: Bool = true) async {
    let wantHealth = force || (health.value == nil && !health.loading)
    let wantIssues = withIssues && (force || (issues.value == nil && !issues.loading))
    guard wantHealth || wantIssues else { return }
    let backend = backend
    if wantHealth { health.loading = true }
    if wantIssues { issues.loading = true }
    // Both at once: the issues do not wait for the totals (with the server hanging they waited out its time limit).
    let issuesLoad = wantIssues ? Task { await loadIssues() } : nil
    if wantHealth { await load(\.health, freshness: healthFreshness) { try await backend.graphHealth() } }
    await issuesLoad?.value
    // The gateway keeps its answer for five minutes: what was fixed here stays gone meanwhile.
    for id in fixed { issues.value?.drop(id) }
    if wantIssues { Task { await flushFixes() } }
  }

  /// The issues as this Mac kept them, at once; then the server's, or offline the kept ones (health's indicator says
  /// so), never a spinner over nothing. feature: offline.cache
  private func loadIssues() async {
    let backend = backend
    if backend.keepsAnswers, issues.value == nil, let kept = await CacheRead.only({ try await backend.graphIssues() }) { issues.value = kept.value }
    let r = await CacheRead.$mode.withValue(.fallBack) { await Self.fetch { try await backend.graphIssues() } }
    if case .failure = r, issues.value != nil { issues.loading = false } else { Self.apply(r, to: &issues) }
  }

  // feature: memory.cards, offline.cache
  /// The cards as this Mac kept them, at once; then the server's, or offline the kept ones (health's indicator says so).
  func loadCards(force: Bool = false) async {
    guard force || (cards.value == nil && !cards.loading) else { return }
    cards.loading = true
    let backend = backend
    if backend.keepsAnswers, cards.value == nil, let kept = await CacheRead.only({ try await backend.graphCards() }) { cards.value = kept.value }
    Self.apply(await CacheRead.$mode.withValue(.fallBack) { await Self.fetch { try await backend.graphCards() } }, to: &cards)
  }

  /// [f] in a task of its own: the view that asked (a SwiftUI `.task`) is often replaced while the answer is on its
  /// way (a slow pulse, the circles' first load), and its cancellation must not cancel the request (that showed
  /// "Can't reach the server — cancelled").
  nonisolated static func fetch<T: Sendable>(_ f: @escaping @Sendable () async throws -> T) async -> Result<T, Error> {
    // How the reads use what this Mac kept goes with them into their task (task-locals stay behind otherwise).
    let mode = CacheRead.mode, log = CacheRead.log, asked = CacheRead.asked
    let work = Task.detached(priority: .userInitiated) {
      try await CacheRead.$mode.withValue(mode) { try await CacheRead.$log.withValue(log) { try await CacheRead.$asked.withValue(asked) { try await f() } } }
    }
    do { return .success(try await work.value) } catch { return .failure(error) }
  }

  // feature: offline.cache
  /// [load] from what this Mac kept at once, then from the server (offline: the kept one stays, the indicator says so).
  func load<T: Sendable>(_ path: ReferenceWritableKeyPath<GraphsModel, GraphLoad<T>>, freshness: Freshness,
                         _ f: @escaping @Sendable () async throws -> T) async {
    freshness.onRetry { [weak self] in await self?.load(path, freshness: freshness, f) }
    if backend.keepsAnswers, self[keyPath: path].value == nil, let kept = await CacheRead.only({ try await f() }) {
      self[keyPath: path].value = kept.value
      freshness.showKept(at: kept.savedAt)
    }
    freshness.began()
    let log = CacheRead.Log()
    let r = await CacheRead.$mode.withValue(.fallBack) { await CacheRead.$log.withValue(log) { await Self.fetch(f) } }
    switch r {
    case .success: freshness.answered(log)
    case .failure(let e) where !GraphProblem.isCancellation(e): freshness.failed(e)
    case .failure: break
    }
    if case .failure = r, self[keyPath: path].value != nil { self[keyPath: path].loading = false; return }
    Self.apply(r, to: &self[keyPath: path])
  }

  static func apply<T>(_ r: Result<T, Error>, to load: inout GraphLoad<T>) {
    switch r {
    case .success(let v): load.value = v; load.problem = nil
    case .failure(let e) where GraphProblem.isCancellation(e): break
    case .failure(let e): load.problem = GraphProblem(e)
    }
    load.loading = false
  }

  private func loadGraph(_ path: ReferenceWritableKeyPath<GraphsModel, GraphLoad<LaidOut>>, key: String, force: Bool,
                         fetch: @escaping @Sendable (Backend) async throws -> GraphAnswer) async {
    let same = self[keyPath: path].key == key
    if same, !force, self[keyPath: path].value != nil || self[keyPath: path].loading { return }
    if !same { self[keyPath: path] = GraphLoad(key: key) }
    self[keyPath: path].loading = true
    let ticket = (newestLoad[path] ?? 0) + 1
    newestLoad[path] = ticket
    // A newer load of this canvas started meanwhile: its answer (or its problem) is the one to show, and it ends
    // the loading.
    func superseded() -> Bool { self[keyPath: path].key != key || newestLoad[path] != ticket }
    let backend = backend
    // Retry (the indicator's): this canvas again, from the server.
    freshness.onRetry { [weak self] in await self?.loadGraph(path, key: key, force: true, fetch: fetch) }
    // feature: offline.cache
    // What this Mac kept of it, drawn at once; then the server's (offline: the kept one and the indicator).
    if backend.keepsAnswers, self[keyPath: path].value == nil, let kept = await CacheRead.only({ try await fetch(backend) }) {
      let laid = await Task.detached(priority: .userInitiated) { LaidOut(answer: kept.value, layout: GraphLayout.make(kept.value)) }.value
      if !superseded() { self[keyPath: path].value = laid; freshness.showKept(at: kept.savedAt) }
    }
    freshness.began()
    let log = CacheRead.Log()
    do {
      let asked = CacheRead.asked
      let work = Task.detached(priority: .userInitiated) {
        try await CacheRead.$asked.withValue(asked) { try await CacheRead.reading(into: log) { try await fetch(backend) } }
      }
      let answer = try await work.value
      // 80 dots and 600 rounds of forces: off the main thread, then shown at once, already still.
      let laid = await Task.detached(priority: .userInitiated) { LaidOut(answer: answer, layout: GraphLayout.make(answer)) }.value
      guard !superseded() else { return }
      freshness.answered(log)
      self[keyPath: path].value = laid
      self[keyPath: path].problem = nil
      if let s = answer.subject, path != \GraphsModel.circles { remember(GraphRef(id: s.id, name: s.name)) }
      if answer.stale { refetchSoon(path, key: key, fetch: fetch) }
    } catch {
      guard !superseded() else { return }
      // A request stopped on purpose is not a problem to show: the next ask loads it again.
      if !GraphProblem.isCancellation(error) {
        freshness.failed(error)
        // A kept graph stays on screen with the indicator; with none, the canvas says why.
        if self[keyPath: path].value == nil { self[keyPath: path].problem = GraphProblem(error) }
      }
    }
    self[keyPath: path].loading = false
  }

  /// A stale answer is drawn at once; the fresh one the gateway is fetching meanwhile replaces it a moment later.
  private func refetchSoon(_ path: ReferenceWritableKeyPath<GraphsModel, GraphLoad<LaidOut>>, key: String,
                           fetch: @escaping @Sendable (Backend) async throws -> GraphAnswer) {
    Task {
      try? await Task.sleep(nanoseconds: 4_000_000_000)
      guard self[keyPath: path].key == key, self[keyPath: path].value?.answer.stale == true else { return }
      await loadGraph(path, key: key, force: true, fetch: fetch)
    }
  }

  func graph(_ tab: GraphTab) -> GraphLoad<LaidOut> {
    switch tab {
    case .circles: circles
    case .person: person
    case .intro: intro
    case .meetings: meetings
    default: GraphLoad()
    }
  }

  // MARK: going places

  /// A person's own network.
  func showPerson(_ id: String, name: String? = nil) {
    if let name { remember(GraphRef(id: id, name: name)) }
    personKey = id
    picked[.person] = nil
    tab = .person
  }

  /// How he knows them (or how [from] knows them).
  func showIntro(to id: String, name: String? = nil, from: String? = nil) {
    if let name { remember(GraphRef(id: id, name: name)) }
    introTo = id
    introFrom = from
    picked[.intro] = nil
    tab = .intro
  }

  func remember(_ r: GraphRef) {
    guard r.id.hasPrefix("p_") else { return }
    recent.removeAll { $0.id == r.id }
    recent.insert(r, at: 0)
    recent = Array(recent.prefix(8))
    defaults?.set(recent.map { ["id": $0.id, "name": $0.name] }, forKey: "graphs.recent")
  }

  /// One of several people with that name was picked: look again with their id.
  func choose(_ c: GraphProblem.Candidate, for tab: GraphTab) {
    switch tab {
    case .person: showPerson(c.id, name: c.name)
    case .intro: showIntro(to: c.id, name: c.name, from: introFrom)
    default: break
    }
  }

  // MARK: fixing the data (feature: graphs.debug)

  /// Carries out an issue's action: opens it, asks Суслик (a new chat with the question typed, for him to send), or
  /// posts the fix; a fixed issue leaves the list at once and the list is asked again.
  func perform(_ action: GraphIssue.Action, on issue: GraphIssue, input: String? = nil) async {
    guard action.available else { return }
    switch action.kind {
    case "open":
      if let l = action.link { Sections.follow(l) }
    case "ask":
      guard let prompt = action.prompt else { return }
      await ask(prompt)
    default:
      // Taken at once, online or not: the problem leaves the list and the fix is queued before it is sent.
      let fix: PendingGraphFix
      do { fix = try PendingGraphFix(action, issue: issue.id, input: input) } catch {
        fixError = Sections.message(error)
        NSSound.beep()
        return
      }
      fixQueue.add(fix)
      pending[issue.id] = fix.kind
      await send(fix)
    }
  }

  /// One queued fix to the server: done, waiting (no network, no server: tried again in 20 s), or refused (its problem
  /// comes back with the reason).
  private func send(_ fix: PendingGraphFix) async {
    guard !fixing.contains(fix.issueId) else { return }
    fixing.insert(fix.issueId)
    defer { fixing.remove(fix.issueId) }
    do {
      try await backend.graphFix(fix)
      fixQueue.remove(fix.issueId)
      waiting.remove(fix.issueId)
      pending[fix.issueId] = nil
      fixed.insert(fix.issueId)
      issues.value?.drop(fix.issueId)
      fixError = nil
      // The people's names and pairs changed: the graphs drawn before are out of date.
      circles.key = ""; person.key = ""; intro.key = ""
      await loadHealth(force: true)
    } catch let e where GraphFixQueue.retryable(e) {
      waiting.insert(fix.issueId)
      retryLater()
    } catch {
      fixQueue.remove(fix.issueId)
      waiting.remove(fix.issueId)
      pending[fix.issueId] = nil
      fixError = Sections.message(error)
      NSSound.beep()
      await loadHealth(force: true)
    }
  }

  /// Every fix waiting to be sent (made offline, or before a restart).
  func flushFixes() async {
    for f in fixQueue.all where !fixing.contains(f.issueId) { await send(f) }
  }

  private func retryLater() {
    guard retry == nil else { return }
    retry = Task { [weak self] in
      try? await Task.sleep(nanoseconds: 20_000_000_000)
      guard let self else { return }
      self.retry = nil
      if !self.waiting.isEmpty { await self.flushFixes() }
    }
  }

  // MARK: naming circles (feature: graphs.circles.names)

  /// His own name for a circle (nil or blank: its generated name again). Shown at once; the gateway keeps it, and the
  /// next answer has it. Returns whether it worked (the sheet closes then).
  @discardableResult
  func renameCircle(key: String, name: String?) async -> Bool {
    renaming = key
    defer { renaming = nil }
    do {
      let n = try await backend.renameCircle(key: key, name: name)
      renameError = nil
      if let laid = circles.value { circles.value = LaidOut(answer: laid.answer.renamed(n), layout: laid.layout) }
      // Every circles load in flight was asked before this name: none of them may show its answer now. The refetch
      // below takes its ticket only when its task runs, so under load the previous rename's refetch could land first
      // and put the old name back (renamingACircle, red on a busy Mac builder).
      newestLoad[\GraphsModel.circles, default: 0] += 1
      // The gateway names every answer as it serves it: a fresh one says the same, and anything else that changed.
      refetches = Array(refetches.suffix(7)) + [Task { await load(.circles, force: true) }]
      return true
    } catch {
      renameError = Sections.message(error)
      return false
    }
  }

  /// A new chat with [prompt] in its composer: he reads it, changes it if he likes, and sends it himself.
  func ask(_ prompt: String) async {
    guard let c = await store.newChat() else { NSSound.beep(); return }
    store.drafts.set(ChatDraft(text: prompt), for: c.id)
    NotificationCenter.default.post(name: .suslikShow, object: "chat:\(c.id)")
  }
}
