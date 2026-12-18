import Foundation
import Observation

// The contours' changes made offline (docs/API.md "Contours": every write takes an Idempotency-Key and is queued offline
// like any other: the review answers, quotable marks, statements, flag and name changes, floors). Each is kept in the
// account's folder at his click, drawn as made at once, and sent with a key that stays the same on every try until the
// server says what became of it; the gateway answers a retry with the first answer and does nothing twice. The changes
// that need the server first (a preview and what it confirms, a fresh proposal) never come here: offline they are
// refused with the server's own `needsServer` words (ContoursModel).

/// A change waiting for the server.
public struct ContourWrite: Codable, Equatable, Sendable, Identifiable {
  public enum Kind: String, Codable, Sendable { case label, patch, floors, statementAdd, statementEdit, statementDelete }

  /// The Idempotency-Key: a UUID v4, the same on every try of this change.
  public var id: String
  public var kind: Kind
  public var method: String
  /// Without a leading slash ("api/v1/contours/labels").
  public var path: String
  public var body: Data?
  /// What it changes: an item's ref, a contour's id, a statement's id ("new:<key>" for one written here), a source's id.
  public var target: String
  /// A newer change of the same slot replaces this one while no try of it has gone out.
  public var slot: String
  public var at: Date
  /// Tries that got no answer, or "try again later".
  public var tries = 0
  /// A try went out: it may have reached the server, so it is never replaced, only sent again under its key.
  public var sent = false

  public init(kind: Kind, method: String, path: String, body: [String: Any]?, target: String, slot: String,
              id: String = UUID().uuidString.lowercased(), at: Date = Date()) {
    self.id = id; self.kind = kind; self.method = method; self.path = path
    self.body = body.map(JSONBody.data); self.target = target; self.slot = slot; self.at = at
  }

  /// Its body as sent.
  var json: J { body.flatMap { try? J.parse($0) } ?? J(nil) }
}

/// What became of a change sent.
public enum ContourOutcome: Equatable, Sendable {
  /// Done: the server's answer.
  case done(Data)
  /// No answer, or "try again later": it waits for the next try, under the same key.
  case later
  /// 409: the contour changed meanwhile; it as it is now (to draw again), and the server's words.
  case conflict(Contour?, String)
  /// The server said no (its words, and its `code` when it gave one: `names_someone`): dropped, what it drew goes back.
  case refused(String, code: String?)
}

/// The changes waiting for the server, oldest first, kept on disk when given a file (AccountFiles.contours); sent one at
/// a time, to the account's own server only.
@MainActor @Observable
public final class ContourQueue {
  public private(set) var pending: [ContourWrite] = []
  @ObservationIgnored private let url: URL?
  @ObservationIgnored private var tail: Task<Void, Never>?
  @ObservationIgnored private var closed = false
  /// Told what became of each change sent (ContoursModel draws it).
  @ObservationIgnored public var onOutcome: ((ContourWrite, ContourOutcome) -> Void)?

  public init(url: URL?) {
    self.url = url
    if let url, let d = try? Data(contentsOf: url), let saved = try? JSONDecoder().decode([ContourWrite].self, from: d) { pending = saved }
  }

  public var isEmpty: Bool { pending.isEmpty }
  public func waiting(_ target: String) -> [ContourWrite] { pending.filter { $0.target == target } }
  public func isPending(_ target: String) -> Bool { pending.contains { $0.target == target } }

  /// Keeps [w] (saved before anything is sent): a waiting change of the same slot that has not gone out is replaced.
  @discardableResult
  public func add(_ w: ContourWrite) -> ContourWrite {
    pending.removeAll { $0.slot == w.slot && !$0.sent }
    pending.append(w)
    save()
    return w
  }

  /// Drops a change that never went out (a statement written here and deleted before it was sent): true when it did.
  @discardableResult
  public func cancel(_ id: String) -> Bool {
    guard let w = pending.first(where: { $0.id == id }), !w.sent else { return false }
    remove(id)
    return true
  }

  /// Signed out: nothing is saved or sent from now on.
  public func close() { closed = true; tail?.cancel() }

  /// Sends what waits, oldest first, one at a time; stops at the first that has to wait for the server. Flushes run one
  /// after another, never two at once.
  public func flush(_ backend: SectionsBackend) async {
    guard !closed else { return }
    let before = tail
    let mine = Task { @MainActor [weak self] in
      await before?.value
      await self?.sendAll(backend)
    }
    tail = mine
    await mine.value
  }

  private func sendAll(_ backend: SectionsBackend) async {
    var tried = Set<String>()
    while !closed, let w = pending.first(where: { !tried.contains($0.id) }) {
      tried.insert(w.id)
      mark(w.id) { $0.sent = true }
      let outcome = await Self.send(w, backend)
      guard !closed else { return }
      switch outcome {
      case .later:
        mark(w.id) { $0.tries += 1 }
        onOutcome?(w, outcome)
        return
      case .done, .conflict, .refused:
        remove(w.id)
        onOutcome?(w, outcome)
      }
    }
  }

  /// One try of [w] under its own key.
  static func send(_ w: ContourWrite, _ backend: SectionsBackend) async -> ContourOutcome {
    do {
      let data = try await Idempotency.$key.withValue(w.id) {
        try await backend.sectionsData(w.method, w.path, query: [], body: w.body)
      }
      return .done(data)
    } catch {
      return outcome(error)
    }
  }

  /// How a failure is taken: no answer and "later" wait; a 409 with the contour is a conflict; the rest is refused.
  public nonisolated static func outcome(_ e: Error) -> ContourOutcome {
    guard let g = e as? GatewayError else { return .later }
    // a proxy's own 52x is no answer of the server's: the edit waits. The server's 500 is one: it is said, as an edit
    // that waited behind it would hold the others back with nothing to show for it.
    if g.isNetwork || g.status >= 502 || [401, 408, 429].contains(g.status) { return .later }
    let j = g.body.flatMap { try? J.parse($0) } ?? J(nil)
    if g.status == 409 {
      if j["error"].str == "idempotency_in_progress" { return .later }
      let c = j["contour"]["id"].str != nil ? Contour(j["contour"]) : nil
      return .conflict(c, PlainReason.of(g))
    }
    return .refused(PlainReason.of(g), code: j["code"].str)
  }

  private func mark(_ id: String, _ change: (inout ContourWrite) -> Void) {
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
    if let d = try? JSONEncoder().encode(pending) { try? d.write(to: url, options: .atomic) }
  }
}
