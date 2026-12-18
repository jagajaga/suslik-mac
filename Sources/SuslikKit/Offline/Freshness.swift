import Foundation
import Observation

/// How fresh what a place shows is: the one model behind the one indicator every place uses (FreshnessIndicator in the
/// app). A place loads through `load`: what this device kept is shown at once (no spinner, no blank page), the server
/// is asked meanwhile, and the indicator says what came of it, quietly:
/// - hidden: fresh, or a refresh that has not taken a second yet;
/// - "Updating…": a refresh taking longer;
/// - "Offline · updated 5 min ago": the server cannot be reached; the age is that of what is shown;
/// - "Couldn't update · Retry": the server answered with an error.
/// With nothing kept, a failed load is a `Problem` the page shows instead of its content (the contract's wording).
@MainActor @Observable
public final class Freshness {
  public enum State: Equatable, Sendable { case fresh, updating, offline, failed }

  /// Why a place with nothing to show could not load.
  public enum Problem: Equatable, Sendable {
    /// No answer within the time limit: "The server didn't answer in 15 s." + Try Again.
    case timedOut(String)
    /// No network (or the server unreachable): "You're offline. This page hasn't been saved on this device yet."
    case offline
    /// The server's own refusal (not the owner, not set up…), in its words or the place's.
    case server(String)
  }

  /// What the indicator shows (nil: nothing).
  public enum Indicator: Equatable, Sendable {
    case updating
    case offline(since: Date)
    case failed
  }

  public private(set) var state: State = .fresh
  /// When what is shown was last confirmed by the server (nil: nothing shown yet).
  public private(set) var savedAt: Date?
  /// Whether the place has something to show (kept or fetched).
  public private(set) var hasData = false
  /// Why there is nothing to show (nil while loading or when there is).
  public private(set) var problem: Problem?
  /// A load is running (a page without data may show its own progress; one with data never does).
  public private(set) var loading = false
  /// The running load has taken longer than `slowAfter`: "Updating…".
  public private(set) var slow = false

  /// Whether the place's backend keeps answers (SectionsBackend.keepsAnswers): only then is what it kept read before
  /// the server is asked (another backend would just be asked twice).
  @ObservationIgnored public var keeps = true
  /// A refusal in the place's own words (nil: the server's).
  @ObservationIgnored public var words: ((Error) -> String)?
  /// How long a refresh runs before "Updating…" shows (tests shorten it).
  @ObservationIgnored public var slowAfter: Duration = .seconds(1)
  /// Whether the server answered this app just now (GatewayClient.answeredLately, or the live stream up): then a read
  /// that got no answer is a failed update, not "Offline". nil: no such knowledge (a page of its own).
  @ObservationIgnored public var serverAnswers: (() -> Bool)?
  /// The last load, for Retry and Try Again.
  @ObservationIgnored private var again: (() async -> Void)?
  @ObservationIgnored private var generation = 0

  public init(keeps: Bool = true) { self.keeps = keeps }

  /// What the indicator says now; nil when it is hidden (fresh, a short refresh, or nothing shown yet: then the page
  /// shows `problem` or its own first-load state).
  public var indicator: Indicator? {
    guard hasData else { return nil }
    switch state {
    case .fresh: return nil
    case .updating: return slow ? .updating : nil
    case .offline: return .offline(since: savedAt ?? Date())
    case .failed: return .failed
    }
  }

  /// Loads a place: [fetch] reads it through the backend (the same call as always). What this device kept for those
  /// reads is given to [show] first, at once, when nothing is shown yet; then the server's answer, or, with the server
  /// away, the kept one again and the offline state.
  public func load<T>(_ fetch: @escaping () async throws -> T, show: @escaping (T) -> Void) async {
    again = { [weak self] in await self?.load(fetch, show: show) }
    generation += 1
    let run = generation
    if keeps, !hasData, let kept = await CacheRead.only(fetch) {
      show(kept.value)
      hasData = true
      savedAt = kept.savedAt
    }
    begin(run)
    let log = CacheRead.Log()
    do {
      let v = try await CacheRead.$mode.withValue(.fallBack) { try await CacheRead.$log.withValue(log) { try await fetch() } }
      guard run == generation else { return }
      show(v)
      hasData = true
      problem = nil
      if let e = log.failure, let since = log.keptSince {
        savedAt = since
        state = e.deskDown ? .failed : .offline   // the server is there, a part of it is not
      } else {
        savedAt = log.keptSince ?? Date()
        state = .fresh
      }
    } catch {
      guard run == generation else { return }
      fail(error)
    }
    end()
  }

  /// A refresh of data the place holds itself (the Store's chats, kept in its own file): [work] asks the server.
  /// [kept]: when what is shown was saved, if it came from this device.
  public func refresh(kept: Date? = nil, _ work: () async throws -> Void) async {
    generation += 1
    let run = generation
    let before = state
    if let kept, !hasData { hasData = true; savedAt = kept }
    begin(run)
    do {
      try await work()
      guard run == generation else { return }
      hasData = true; problem = nil; savedAt = Date(); state = .fresh
    } catch {
      guard run == generation else { return }
      // A refresh that was stopped (the app quit or slept, a newer one) learnt nothing about the server.
      if Self.cancelled(error) { state = before; end(); return }
      fail(error)
    }
    end()
  }

  /// Whether [error] is a request this app stopped itself, not a failure of the network or the server.
  public nonisolated static func cancelled(_ error: Error) -> Bool {
    if error is CancellationError { return true }
    if (error as? URLError)?.code == .cancelled { return true }
    return (error as? GatewayError)?.urlCode == .cancelled
  }

  // MARK: loads run elsewhere (a task of their own: Graphs lays its answers out off the main thread)

  /// A load of this place has started.
  public func began() {
    generation += 1
    begin(generation)
  }

  /// It answered: [log] says whether from the server or, with the server away, from what was kept.
  public func answered(_ log: CacheRead.Log) {
    hasData = true
    problem = nil
    if log.failure != nil, let since = log.keptSince { savedAt = since; state = .offline } else { savedAt = log.keptSince ?? Date(); state = .fresh }
    end()
  }

  /// It failed with nothing kept to show for it.
  public func failed(_ error: Error) {
    fail(error)
    end()
  }

  // MARK: several on one screen

  /// What the one indicator says for everything on screen: offline first (the oldest copy's age), then a failed
  /// refresh, then one taking long; nothing when all is fresh.
  public static func indicator(of list: [Freshness]) -> Indicator? {
    let shown = list.compactMap(\.indicator)
    let since = shown.compactMap { i -> Date? in if case .offline(let d) = i { d } else { nil } }.min()
    if let since { return .offline(since: since) }
    if shown.contains(.failed) { return .failed }
    if shown.contains(.updating) { return .updating }
    return nil
  }

  /// Retry: each one that could not update.
  public static func retry(_ list: [Freshness]) async {
    for f in list where f.state == .failed || f.state == .offline { await f.retry() }
  }

  /// The server went away after the place loaded (the live stream dropped and did not come back): what is shown is as
  /// of [since].
  public func unreachable(since: Date) {
    guard hasData, state != .offline, !(serverAnswers?() ?? false) else { return }
    generation += 1
    savedAt = since
    state = .offline
    end()
  }

  /// Shown from this device's copy without asking (nothing to refresh yet: the live stream is not up).
  public func showKept(at date: Date) {
    guard !hasData else { return }
    hasData = true
    savedAt = date
  }

  /// The place's retry: the last load again (the indicator's Retry, the problem's Try Again), asking the server even if
  /// it was found away a moment ago.
  public func retry() async { await CacheRead.$asked.withValue(true) { await again?() } }

  /// The place's own retry (a page that loads several things in one action).
  public func onRetry(_ action: @escaping () async -> Void) { again = action }

  /// Forgets the problem and what was shown (another account, a page that no longer exists).
  public func reset() {
    generation += 1
    state = .fresh; savedAt = nil; hasData = false; problem = nil; loading = false; slow = false
  }

  private func begin(_ run: Int) {
    loading = true
    state = .updating
    slow = false
    let wait = slowAfter
    Task { [weak self] in
      try? await Task.sleep(for: wait)
      guard let self, self.generation == run, self.loading else { return }
      self.slow = true
    }
  }

  private func end() {
    loading = false
    slow = false
  }

  private func fail(_ error: Error) {
    // Not offline while the server answers other requests (the live stream, the page's other reads): this one read
    // failed, so "Couldn't update · Retry", never "Offline" (owner, 2026-12-07: "Offline · updated 54 min ago" while the
    // Mac was talking to the server).
    state = Self.unreachable(error) && !(serverAnswers?() ?? false) ? .offline : .failed
    if hasData { problem = nil; return }
    problem = Self.problem(error, words: words)
  }

  /// Whether [error] says the server could not be reached (no network, no answer in time), not that it refused.
  public nonisolated static func unreachable(_ error: Error) -> Bool {
    (error as? GatewayError)?.isNetwork ?? ((error as? URLError) != nil)
  }

  /// Why a load with nothing kept failed, in the contract's words for no network and no answer; a refusal in
  /// [words] (the place's) or the server's. For pages that do not keep their data (Settings) too.
  public nonisolated static func problem(_ error: Error, words: ((Error) -> String)? = nil) -> Problem {
    let g = error as? GatewayError
    if let g, g.timedOut { return .timedOut(g.message) }
    if unreachable(error) { return .offline }
    return .server(words?(error) ?? PlainReason.of(error))
  }
}

// MARK: - the words

public extension Freshness {
  /// "Updating…", "Offline · updated 5 min ago", "Couldn't update" (the indicator adds Retry).
  static func text(_ i: Indicator, now: Date = Date()) -> String {
    switch i {
    case .updating: return String(localized: "Updating…")
    case .failed: return String(localized: "Couldn't update")
    case .offline(let since): return offlineText(age: now.timeIntervalSince(since))
    }
  }

  /// "Offline · updated just now / 5 min ago / 3 h ago / 2 days ago".
  static func offlineText(age seconds: TimeInterval) -> String {
    let s = max(0, Int(seconds))
    if s < 60 { return String(localized: "Offline · updated just now") }
    let min = s / 60
    if min < 60 { return String(localized: "Offline · updated \(min) min ago") }
    let h = min / 60
    if h < 24 { return String(localized: "Offline · updated \(h) h ago") }
    return String(localized: "Offline · updated \(h / 24) days ago")
  }

  /// The retry's label beside "Couldn't update".
  static var retryLabel: String { String(localized: "Retry") }

  /// What a page with nothing kept says instead of its content.
  nonisolated static func text(_ p: Problem) -> String {
    switch p {
    case .timedOut(let words): return words
    case .offline: return String(localized: "You're offline. This page hasn't been saved on this device yet.")
    case .server(let words): return words
    }
  }

  /// The button under a problem.
  nonisolated static var tryAgainLabel: String { String(localized: "Try Again") }
}
