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
  public var sent = false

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
}

@MainActor @Observable
public final class SignedQueue {
  public private(set) var pending: [SignedWrite] = []
  @ObservationIgnored private let url: URL?
  @ObservationIgnored private(set) var closed = false
  @ObservationIgnored private var flushing: Task<Void, Never>?
  /// A flush is under way (how many, as each waits for the one before).
  @ObservationIgnored private var flushCount = 0
  public var flushes: Bool { flushCount > 0 }
  @ObservationIgnored public var onOutcome: ((SignedWrite, SignedOutcome) -> Void)?

  /// Approver changes an older build left signed in the outbox, found when it loaded: dropped, never sent (an approver
  /// change goes out at once or not at all: CirclesModel.sentAtOnce).
  public private(set) var droppedApprover: [SignedWrite] = []

  public init(url: URL?) {
    self.url = url
    if let url, let d = try? Data(contentsOf: url), let saved = try? JSONDecoder().decode([SignedWrite].self, from: d) {
      // a decision older than a day is no longer valid anywhere: it is dropped, and its card is decided again
      let kept = saved.filter { $0.kind != .decide || Date().timeIntervalSince($0.at) < 86_400 }
      droppedApprover = kept.filter(Self.isApproverChange)
      pending = kept.filter { !Self.isApproverChange($0) }
      if !droppedApprover.isEmpty { save() }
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
      pending.removeAll { $0.kind == .change && !Self.objects($0).isEmpty && Self.objects($0).isSubset(of: objects) }
    }
    pending.append(w)
    save()
    return w
  }

  public func close() { closed = true }

  /// The objects ("<chain>:<obj>") a write's change leaves touch.
  nonisolated static func objects(_ w: SignedWrite) -> Set<String> {
    guard let v = try? Value.parse(json: w.body) else { return [] }
    return Set((v["leaves"]?.array ?? []).compactMap { $0["leaf"] }.filter { $0["t"]?.string == "change" }
      .map { "\($0["chain"]?.string ?? ""):\($0["obj"]?.string ?? "")" })
  }

  /// Sends what waits: the narrowings first (Stop all never stands behind a decision), then oldest first; stops at the
  /// first that has to wait for the server. One flush at a time: a second one waits for the first, then sends the rest.
  public func flush(_ backend: SectionsBackend) async {
    let before = flushing
    let mine = Task { await before?.value; await self.flushOnce(backend) }
    flushing = mine
    flushCount += 1
    await mine.value
    flushCount -= 1
  }

  private func flushOnce(_ backend: SectionsBackend) async {
    var tried = Set<String>()
    func next() -> SignedWrite? {
      let left = pending.filter { !tried.contains($0.id) }
      return left.first { $0.kind == .narrow } ?? left.first
    }
    while !closed, let w = next() {
      tried.insert(w.id)
      mark(w.id) { $0.sent = true }
      let o = await Self.send(w, backend)
      switch o {
      case .later:
        mark(w.id) { $0.tries += 1 }
        onOutcome?(w, o)
        return
      default:
        remove(w.id)
        onOutcome?(w, o)
      }
    }
  }

  static func send(_ w: SignedWrite, _ backend: SectionsBackend) async -> SignedOutcome {
    do {
      let d = try await Idempotency.$key.withValue(w.id) { try await backend.sectionsData(w.method, w.path, query: [], body: w.body) }
      return .done(d)
    } catch {
      return outcome(error)
    }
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
    if let d = try? JSONEncoder().encode(pending) { try? d.write(to: url, options: [.atomic, .completeFileProtection]) }
  }
}
