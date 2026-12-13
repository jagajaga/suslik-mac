import Foundation
import Observation

/// The Inbox as both Apple apps hold it: the list, how fresh it is, and reading and dismissing items, each of which
/// waits offline and goes out when the server is back (offline first). Opening, replying and pressing a
/// button go to the server here too; where the answer leads (a chat, a page) is each app's.
@MainActor @Observable
public final class InboxModel {
  public let store: Store
  public var items: [InboxItem] = []
  /// How fresh the list is (the one indicator; what this device kept shows first).
  public let fresh: Freshness
  /// A read the server refused (the Mac beeps).
  @ObservationIgnored public var refused: () -> Void = {}

  public init(store: Store, fresh: Freshness = Freshness()) {
    self.store = store
    self.fresh = fresh
    fresh.keeps = store.backend.keepsAnswers
  }

  public var unread: Int { items.filter { !$0.read }.count }
  /// Read or dismissed offline, waiting for the server.
  public var pending: Set<String> { store.actions.pendingInbox }

  public func load() async {
    let backend = store.backend
    await fresh.load({ try await backend.inbox() }) { [weak self] in self?.items = self?.withWaiting($0) ?? $0 }
  }

  /// [list] with the reads and dismissals still waiting for the server made (they show done).
  public func withWaiting(_ list: [InboxItem]) -> [InboxItem] {
    let waiting = store.actions.pending
    let gone = Set(waiting.compactMap { if case .inboxDismiss(let id) = $0.kind { id } else { nil } })
    let read = Set(waiting.compactMap { if case .inboxRead(let id) = $0.kind { id } else { nil } })
    return list.filter { !gone.contains($0.id) }.map { var i = $0; if read.contains(i.id) { i.read = true }; return i }
  }

  /// A new item the server announced: at the top.
  public func arrived(_ id: String) async {
    guard let item = try? await store.backend.inboxItem(id) else { return }
    items.removeAll { $0.id == id }
    items.insert(item, at: 0)
  }

  public func markRead(_ id: String) {
    guard let i = items.firstIndex(where: { $0.id == id }), !items[i].read else { return }
    items[i].read = true
    // Refused: unread again.
    Task {
      if !(await store.perform(.inboxRead(id: id))), let j = items.firstIndex(where: { $0.id == id }) { items[j].read = false; refused() }
    }
  }

  // Selection and Mark All as Read.
  /// Several items read at once (a selection, or Mark All as Read): shown read now, and each one the server refuses is
  /// unread again.
  public func markRead(_ ids: Set<String>) async {
    let unread = items.filter { ids.contains($0.id) && !$0.read }.map(\.id)
    guard !unread.isEmpty else { return }
    for i in items.indices where unread.contains(items[i].id) { items[i].read = true }
    var failed: Set<String> = []
    for id in unread where !(await store.perform(.inboxRead(id: id))) { failed.insert(id) }
    guard !failed.isEmpty else { return }
    for i in items.indices where failed.contains(items[i].id) { items[i].read = false }
    refused()
  }

  public func markAllRead() async { await markRead(Set(items.map(\.id))) }

  /// Gone from the list now; a refusal brings the Inbox back as the server has it.
  public func dismiss(_ ids: Set<String>) {
    items.removeAll { ids.contains($0.id) }
    for id in ids { Task { if !(await store.perform(.inboxDismiss(id: id))) { await load() } } }
  }

  // Open.
  /// What the item leads to (its link, or the chat it starts); read.
  public func open(_ item: InboxItem) async throws -> InboxOpen {
    markRead(item.id)
    return try await store.backend.inboxOpen(item.id)
  }

  // Reply and buttons.
  /// His reply: the chat it went to.
  public func reply(_ item: InboxItem, text: String) async throws -> Int64 {
    let m = try await store.backend.inboxReply(item.id, text: text)
    markRead(item.id)
    return m.chatId
  }

  /// One of the bot's buttons pressed: the chat it went to.
  public func act(_ item: InboxItem, _ action: InboxItem.Action) async throws -> Int64 {
    let m = try await store.backend.inboxAction(item.id, action: action.id)
    markRead(item.id)
    return m.chatId
  }
}
