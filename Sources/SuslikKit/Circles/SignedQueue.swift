import CirclesCore
import Foundation
import Observation

/// Circles' signed changes made offline (spec §15.4): each is signed at once, at his tap, with the `base_version` it
/// saw, kept in the account's folder, and sent under an `Idempotency-Key` that stays the same on every try. A decision
/// is valid for 24 hours; a change the server finds stale comes back to be decided or signed again. What needs the
/// server first (a preview, an invite, "Send at this precision once", a draft check) never comes here.
public struct SignedWrite: Codable, Equatable, Sendable, Identifiable {
  public enum Kind: String, Codable, Sendable { case decide, change, narrow }

  public var id: String
  public var kind: Kind
  public var method: String
  public var path: String
  public var body: Data
  /// What it changes: an ask id, a circle, a person, an asker.
  public var target: String
  public var at: Date
  public var tries = 0
  /// How many of them the server itself failed on (a 500). No connection, or a server that is down, says nothing about
  /// this change and counts as none.
  public var failed: Int?
  /// It may have reached the server: set before each try, taken back when that try proves it never arrived.
  public var sent = false
  /// The narrowing that took its place after it may have arrived: never sent again, shown until either is answered.
  public var takenBackBy: String?

  public init(kind: Kind, method: String, path: String, body: Value, target: String, id: String = UUID().uuidString.lowercased(), at: Date = Date()) {
    self.id = id
    self.kind = kind
    self.method = method
    self.path = path
    self.body = body.jsonData
    self.target = target
    self.at = at
  }
}

public enum SignedOutcome: Equatable, Sendable {
  case done(Data)
  case later
  /// Stale, replayed, a changed card: sign again from what the server holds now (its words, its code).
  case again(String, code: String?)
  case refused(String, code: String?)
  /// Signed too far from desk-core's clock (422 `clock`): its words, and its time (ms), to sign once more from.
  case clock(String, serverTime: Int64)
  /// Signed against heads that are not the chains' current ones (409 `heads`): its words, and the heads it holds.
  case heads(String, heads: [String: String])

  /// The chains or the devices' keys moved on: an approvers change is made again from what they hold now.
  var staleWraps: Bool {
    switch self {
    case .heads: true
    case .refused(_, let code): code == "bad_wraps"
    default: false
    }
  }
}

@MainActor @Observable
public final class SignedQueue {
  public private(set) var pending: [SignedWrite] = []
  /// Changes he took back when they may have reached the server already (`takenBackBy`).
  public private(set) var takenBack: [SignedWrite] = []
  @ObservationIgnored private let url: URL?
  @ObservationIgnored private(set) var closed = false
  @ObservationIgnored private var flushing: Task<Void, Never>?
  /// A flush is under way (how many, as each waits for the one before).
  @ObservationIgnored private var flushCount = 0
  public var flushes: Bool { flushCount > 0 }
  /// The writes sent and not answered yet, and since when: never sent a second time meanwhile.
  @ObservationIgnored private var out: [String: ContinuousClock.Instant] = [:]
  /// How long a narrowing waits behind a write the server does not answer before it is sent beside it.
  @ObservationIgnored var passAfter: Duration = .seconds(8)
  @ObservationIgnored public var onOutcome: ((SignedWrite, SignedOutcome) -> Void)?

  /// Approver changes an older build left signed in the outbox, found when it loaded: dropped, never sent (an approver
  /// change goes out at once or not at all: CirclesModel.sentAtOnce).
  public private(set) var droppedApprover: [SignedWrite] = []
  /// Decisions past their 24 hours, found when the queue loaded; later ones are told to `onExpired` as they lapse.
  public private(set) var expiredAtLoad: [SignedWrite] = []
  @ObservationIgnored public var onExpired: (([SignedWrite]) -> Void)?
  nonisolated static let decisionFor: TimeInterval = 86_400

  public init(url: URL?) {
    self.url = url
    if let url, let d = try? Data(contentsOf: url), let saved = try? JSONDecoder().decode([SignedWrite].self, from: d) {
      // a decision older than a day is no longer valid anywhere: it is dropped, and its card is decided again
      expiredAtLoad = saved.filter { Self.expired($0) }
      takenBack = saved.filter { $0.takenBackBy != nil }
      let kept = saved.filter { !Self.expired($0) && $0.takenBackBy == nil }
      droppedApprover = kept.filter(Self.isApproverChange)
      pending = kept.filter { !Self.isApproverChange($0) }
      if !droppedApprover.isEmpty || !expiredAtLoad.isEmpty { save() }
    }
  }

  /// [w] signs an approver change (its envelope's op, or a leaf on the approvers chain).
  nonisolated static func isApproverChange(_ w: SignedWrite) -> Bool {
    guard let v = try? Value.parse(json: w.body) else { return false }
    return CirclesModel.sentAtOnce(op: v["env"]?["op"]?.string ?? "", leaves: (v["leaves"]?.array ?? []).compactMap { $0["leaf"] })
  }

  public var isEmpty: Bool { pending.isEmpty }
  public func isPending(_ target: String) -> Bool { pending.contains { $0.target == target } }

  /// [w] waits its turn. A narrowing takes the place of the waiting changes to the same objects and nothing else (a
  /// switch turned on offline, then off): sent after it, they would open again what it closed.
  @discardableResult
  public func add(_ w: SignedWrite) -> SignedWrite {
    if w.kind == .narrow {
      let objects = Self.objects(w)
      func closed(_ c: SignedWrite) -> Bool { c.kind == .change && !Self.objects(c).isEmpty && Self.objects(c).isSubset(of: objects) }
      takenBack += pending.filter { closed($0) && $0.sent }.map { c in var c = c; c.takenBackBy = w.id; return c }
      pending.removeAll(where: closed)
    }
    pending.append(w)
    save()
    return w
  }

  public func close() { closed = true }

  nonisolated static func expired(_ w: SignedWrite, _ now: Date = Date()) -> Bool { w.kind == .decide && now.timeIntervalSince(w.at) >= decisionFor }

  /// Decisions whose 24 hours are over end here, so that none a failing server never took holds back what follows it.
  func expire(now: Date = Date()) {
    let over = pending.filter { Self.expired($0, now) }
    guard !over.isEmpty else { return }
    pending.removeAll { w in over.contains { $0.id == w.id } }
    save()
    onExpired?(over)
  }

  /// He gave up on a write that waits: it is never sent, and the next one goes.
  public func discard(_ id: String) { remove(id); answered(id) }

  /// The narrowing [id] got its answer, or a write he took back got its own: what it took back is shown no more.
  func answered(_ id: String) {
    guard takenBack.contains(where: { $0.takenBackBy == id || $0.id == id }) else { return }
    takenBack.removeAll { $0.takenBackBy == id || $0.id == id }
    save()
  }

  /// The narrowing [old] was signed again as [new].
  func resigned(_ old: String, as new: String) {
    for i in takenBack.indices where takenBack[i].takenBackBy == old { takenBack[i].takenBackBy = new }
    save()
  }

  /// Whether [e] proves the request never reached the server's routes: no address, no connection, or turned away at the
  /// door. A timeout, a lost answer or a 5xx proves nothing.
  nonisolated static func neverArrived(_ e: Error) -> Bool {
    guard let g = e as? GatewayError else { return false }
    return [401, 429].contains(g.status) || g.urlCode.map { MemorySourceCache.neverReached.contains($0) } == true
  }

  /// The objects ("<chain>:<obj>") a write's change leaves touch.
  nonisolated static func objects(_ w: SignedWrite) -> Set<String> {
    guard let v = try? Value.parse(json: w.body) else { return [] }
    return Set((v["leaves"]?.array ?? []).compactMap { $0["leaf"] }.filter { $0["t"]?.string == "change" }
      .map { "\($0["chain"]?.string ?? ""):\($0["obj"]?.string ?? "")" })
  }

  /// Sends what waits: the narrowings first (Stop all never stands behind a decision), then oldest first; stops at the
  /// first that has to wait for the server. One flush at a time: a second one waits for the first, then sends the rest;
  /// only its narrowings do not wait longer than `passAfter` for a write that hangs.
  public func flush(_ backend: SectionsBackend) async {
    let before = flushing
    let mine = Task {
      if let before {
        if await self.hangs(before) { await self.flushOnce(backend, narrowings: true) }
        await before.value
      }
      await self.flushOnce(backend)
    }
    flushing = mine
    flushCount += 1
    await mine.value
    flushCount -= 1
  }

  /// Waits for [before] to end (false), or for a write it sent to go unanswered for `passAfter` while a narrowing
  /// waits behind it (true).
  private func hangs(_ before: Task<Void, Never>) async -> Bool {
    final class Ended { var yes = false }
    let ended = Ended()
    let watch = Task { await before.value; ended.yes = true }
    defer { watch.cancel() }
    while !ended.yes {
      if pending.contains(where: { $0.kind == .narrow && out[$0.id] == nil }), let since = out.values.min(), ContinuousClock.now - since >= passAfter { return true }
      try? await Task.sleep(for: .milliseconds(50))
    }
    return false
  }

  private func flushOnce(_ backend: SectionsBackend, narrowings: Bool = false) async {
    expire()
    var tried = Set<String>()
    func next() -> SignedWrite? {
      let left = pending.filter { !tried.contains($0.id) && out[$0.id] == nil }
      return left.first { $0.kind == .narrow } ?? (narrowings ? nil : left.first)
    }
    while !closed, let w = next() {
      tried.insert(w.id)
      mark(w.id) { $0.sent = true }
      out[w.id] = .now
      let o: SignedOutcome
      var failed = false
      do { o = .done(try await Self.post(w, backend)) } catch {
        o = Self.outcome(error)
        failed = (error as? GatewayError)?.status == 500
        if Self.neverArrived(error), !w.sent {
          mark(w.id) { $0.sent = false }
          // taken back while it was out, and it never arrived: nothing to tell. What [w] itself took back still may have
          takenBack.removeAll { $0.id == w.id }
          save()
        }
      }
      out[w.id] = nil
      // he took it back while it was out: taken all the same, the log says so; refused, there is nothing to tell
      if let back = takenBack.first(where: { $0.id == w.id }) {
        if o == .later { return }
        answered(back.id)
        if case .done = o {} else { continue }
      }
      switch o {
      case .later:
        mark(w.id) { $0.tries += 1; if failed { $0.failed = ($0.failed ?? 0) + 1 } }
        onOutcome?(w, o)
        return
      default:
        remove(w.id)
        onOutcome?(w, o)
      }
    }
  }

  static func send(_ w: SignedWrite, _ backend: SectionsBackend) async -> SignedOutcome {
    do { return .done(try await post(w, backend)) } catch { return outcome(error) }
  }

  private static func post(_ w: SignedWrite, _ backend: SectionsBackend) async throws -> Data {
    try await Idempotency.$key.withValue(w.id) { try await backend.sectionsData(w.method, w.path, query: [], body: w.body) }
  }

  public nonisolated static func outcome(_ e: Error) -> SignedOutcome {
    guard let g = e as? GatewayError else { return .later }
    // only an answer that refuses ends a signed write: any 5xx (a proxy's own 52x too) says nothing about the change itself
    if g.isNetwork || g.status >= 500 || [401, 408, 429].contains(g.status) { return .later }
    let body = g.body.flatMap { try? Value.parse(json: $0) }
    let code = body?["code"]?.string
    // signed too far from the server's clock: the refusal carries the server's time (ms), to sign once more from
    if code == "clock", let t = body?["server_time"]?.int { return .clock(PlainReason.of(g), serverTime: t) }
    if code == "desk_down" || code == "idempotency_in_progress" { return .later }
    if g.status == 409 && code == "heads" { return .heads(PlainReason.of(g), heads: body?["heads"]?.object?.compactMapValues(\.string) ?? [:]) }
    if g.status == 409 && ["stale", "replay"].contains(code ?? "") { return .again(PlainReason.of(g), code: code) }
    return .refused(PlainReason.of(g), code: code)
  }

  private func mark(_ id: String, _ change: (inout SignedWrite) -> Void) {
    guard let i = pending.firstIndex(where: { $0.id == id }) else { return }
    change(&pending[i])
    save()
  }

  private func remove(_ id: String) {
    pending.removeAll { $0.id == id }
    save()
  }

  private func save() {
    guard let url, !closed else { return }
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    if let d = try? JSONEncoder().encode(pending + takenBack) { try? d.write(to: url, options: [.atomic, .completeFileProtection]) }
  }
}
