import Foundation
import Observation
import Synchronization

// feature: offline.cache
// Changes made while the server cannot be reached (mark read, mute, archive, rename, Inbox read and dismiss): shown
// done at once with a quiet pending mark, kept on disk, sent when the server answers again with an Idempotency-Key
// that stays the same on every retry (the gateway answers a retry with the first answer and does nothing twice), and
// put back with a message only when the server refuses one. Sends keep the Outbox (its clientId), pins and stars
// PendingChanges, drafts DraftSync.

/// A change waiting for the server.
public struct QueuedAction: Codable, Hashable, Sendable, Identifiable {
  public enum Kind: Codable, Hashable, Sendable {
    /// Rename, mute, archive, mark unread (PATCH /api/v1/chats/:id).
    case chatPatch(chatId: Int64, patch: ChatPatch)
    /// Read up to a message (POST /api/v1/chats/:id/read).
    case markRead(chatId: Int64, messageId: Int64)
    case inboxRead(id: String)
    case inboxDismiss(id: String)
  }

  /// The Idempotency-Key: a UUID v4, the same on every retry of this change.
  public var id: String
  public var kind: Kind
  public var madeAt: Date
  /// Tries the server did not answer, or answered "try later".
  public var tries = 0

  public init(_ kind: Kind, id: String = UUID().uuidString.lowercased(), madeAt: Date = Date()) {
    self.id = id; self.kind = kind; self.madeAt = madeAt
  }

  /// What it changes: a newer change of the same thing replaces a waiting one (muted, then unmuted: only "unmuted" is
  /// sent), so nothing is sent twice.
  public var target: String {
    switch kind {
    case .chatPatch(let c, let p): "chat:\(c):" + p.fields.joined(separator: ",")
    case .markRead(let c, _): "read:\(c)"
    case .inboxRead(let id): "inbox-read:\(id)"
    case .inboxDismiss(let id): "inbox-dismiss:\(id)"
    }
  }

  /// The chat it changes, if any.
  public var chatId: Int64? {
    switch kind {
    case .chatPatch(let c, _), .markRead(let c, _): c
    case .inboxRead, .inboxDismiss: nil
    }
  }

  /// The Inbox item it changes, if any.
  public var inboxId: String? {
    switch kind {
    case .inboxRead(let id), .inboxDismiss(let id): id
    case .chatPatch, .markRead: nil
    }
  }

  /// Makes the change on [backend] (the key goes with it: Idempotency.key).
  func perform(on backend: Backend) async throws -> Chat? {
    try await Idempotency.$key.withValue(id) {
      switch kind {
      case .chatPatch(let c, let p): return try await backend.updateChat(chatId: c, patch: p)
      case .markRead(let c, let m): try await backend.markRead(chatId: c, messageId: m); return nil
      case .inboxRead(let id): try await backend.inboxRead(id); return nil
      case .inboxDismiss(let id): try await backend.inboxDismiss(id); return nil
      }
    }
  }
}

/// The Idempotency-Key of the change being sent (GatewayClient puts it on the request).
public enum Idempotency {
  @TaskLocal public static var key: String?
  /// Where GatewayClient says how the keyed change was answered: set by whoever sends it, read after.
  @TaskLocal public static var answer: Answer?

  /// How a keyed change was answered.
  public final class Answer: Sendable {
    private let replay = Mutex(false)
    public init() {}
    /// The answer was the gateway's kept one (`Idempotent-Replayed: true`): it ran before, maybe long ago, and the
    /// source in it may be old.
    public var replayed: Bool { replay.withLock { $0 } }
    public func markReplayed() { replay.withLock { $0 = true } }
  }
}

/// The changes waiting for the server, oldest first, kept on disk when given a file.
@MainActor @Observable
public final class ActionQueue {
  public private(set) var pending: [QueuedAction] = []
  @ObservationIgnored private let url: URL?

  public init(url: URL?) {
    self.url = url
    if let url, let d = try? Data(contentsOf: url), let saved = try? JSONDecoder().decode([QueuedAction].self, from: d) { pending = saved }
  }

  public var isEmpty: Bool { pending.isEmpty }
  /// Chats and Inbox items with a change waiting (their pending mark).
  public var pendingChats: Set<Int64> { Set(pending.compactMap(\.chatId)) }
  public var pendingInbox: Set<String> { Set(pending.compactMap(\.inboxId)) }

  /// Queues [kind]: a waiting change of the same thing is replaced (its key goes with it: the new change is another).
  @discardableResult
  public func add(_ kind: QueuedAction.Kind) -> QueuedAction {
    let a = QueuedAction(kind)
    pending.removeAll { $0.target == a.target }
    // Dismissed: a waiting "read" of it no longer matters.
    if case .inboxDismiss(let id) = kind { pending.removeAll { $0.target == "inbox-read:\(id)" } }
    pending.append(a)
    save()
    return a
  }

  public func remove(_ id: String) {
    pending.removeAll { $0.id == id }
    save()
  }

  func tried(_ id: String) {
    guard let i = pending.firstIndex(where: { $0.id == id }) else { return }
    pending[i].tries += 1
    save()
  }

  /// [chat] as it is once the waiting changes are made (the server's list arriving meanwhile keeps them shown).
  public func applied(to chat: Chat) -> Chat {
    var c = chat
    for a in pending where a.chatId == chat.id {
      switch a.kind {
      case .chatPatch(_, let p): c = p.applied(to: c)
      case .markRead(_, let m): if m >= (c.lastMessage?.id ?? 0) { c.unreadCount = 0 }; c.lastReadId = max(c.lastReadId, m); c.markedUnread = false
      default: break
      }
    }
    return c
  }

  private func save() {
    guard let url else { return }
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    if let data = try? JSONEncoder().encode(pending) { try? data.write(to: url, options: .atomic) }
  }

  /// What became of one change sent.
  public enum Outcome: Sendable, Equatable {
    case done
    /// No answer, or "try again later": it waits for the next try.
    case later
    /// The server said no: it is dropped, and what it showed is put back.
    case refused(GatewayError)
  }

  /// How the server's answer to a change is taken.
  nonisolated static func outcome(_ e: Error) -> Outcome {
    guard let g = e as? GatewayError else { return .later }
    if g.isNetwork { return .later }
    // Still running from an earlier try (the gateway's 409), too many requests, the proxy down: later.
    if [408, 409, 429, 502, 503, 504].contains(g.status) { return .later }
    return .refused(g)
  }
}

extension ChatPatch {
  /// The fields it changes, by name.
  var fields: [String] {
    [title.map { _ in "title" }, archived.map { _ in "archived" }, pinned.map { _ in "pinned" }, muted.map { _ in "muted" },
     markedUnread.map { _ in "markedUnread" }].compactMap { $0 }
  }
}

// MARK: - the Store's changes

extension Store {
  /// Makes [kind] on the server now; with the server away, queues it (shown done meanwhile, pending mark) and sends it
  /// when it is back. The server's refusal puts it back with a message (`lastError`). True unless refused.
  @discardableResult
  public func perform(_ kind: QueuedAction.Kind) async -> Bool {
    let a = actions.add(kind)
    return await send(a)
  }

  /// Every waiting change, oldest first (on reconnect, and every few seconds while any wait).
  public func flushActions() async {
    guard !flushingActions else { return }
    flushingActions = true
    defer { flushingActions = false }
    for a in actions.pending {
      guard actions.pending.contains(where: { $0.id == a.id }) else { continue }
      if await sendOne(a) == .later { return }
    }
  }

  private func send(_ a: QueuedAction) async -> Bool {
    if case .refused = await sendOne(a) { return false }
    return true
  }

  private func sendOne(_ a: QueuedAction) async -> ActionQueue.Outcome {
    let outcome: ActionQueue.Outcome
    var answered: Chat?
    do { answered = try await a.perform(on: backend); outcome = .done } catch { outcome = ActionQueue.outcome(error) }
    switch outcome {
    case .done:
      actions.remove(a.id)
      if let c = answered { apply(.chat(c)) }
    case .later:
      actions.tried(a.id)
    case .refused(let e):
      actions.remove(a.id)
      // A change that waited: what it showed goes back to the server's state (one refused at once is put back by its
      // caller, which knows what it was). Then the message (a refresh clears the last one).
      if a.tries > 0, a.chatId != nil { await refresh() }
      lastError = e.message
      onActionRefused?(a, e)
    }
    return outcome
  }
}
