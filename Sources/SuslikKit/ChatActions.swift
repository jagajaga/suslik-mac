import Foundation
import Observation

// feature: chats.actions
/// What PATCH /api/v1/chats/:id changes; nil fields are left as they are.
public struct ChatPatch: Hashable, Sendable, Codable {
  public var title: String?
  public var archived: Bool?
  public var pinned: Bool?
  public var muted: Bool?
  public var markedUnread: Bool?

  public init(title: String? = nil, archived: Bool? = nil, pinned: Bool? = nil, muted: Bool? = nil, markedUnread: Bool? = nil) {
    self.title = title; self.archived = archived; self.pinned = pinned; self.muted = muted; self.markedUnread = markedUnread
  }

  public var json: [String: Any] {
    var j: [String: Any] = [:]
    if let title { j["title"] = title }
    if let archived { j["archived"] = archived }
    if let pinned { j["pinned"] = pinned }
    if let muted { j["muted"] = muted }
    if let markedUnread { j["markedUnread"] = markedUnread }
    return j
  }

  /// [chat] as the server will return it (the optimistic copy shown until it answers).
  public func applied(to chat: Chat) -> Chat {
    var c = chat
    if let title { c.title = String(title.trimmingCharacters(in: .whitespacesAndNewlines).prefix(128)) }
    if let archived { c.archived = archived }
    if let pinned { c.pinned = pinned }
    if let muted { c.muted = muted }
    if let markedUnread { c.markedUnread = markedUnread }
    return c
  }
}

// MARK: drafts

/// A chat's unsent composer: text, attached files and the message it replies to (the Android app's Drafts).
public struct ChatDraft: Codable, Hashable, Sendable {
  public var text: String = ""
  public var files: [URL] = []
  public var replyTo: Int64?
  public var replyQuote: String?
  /// The @-mentions in [text] (nil in drafts saved before mentions).
  public var mentions: [Mention]?

  public init(text: String = "", files: [URL] = [], replyTo: Int64? = nil, replyQuote: String? = nil, mentions: [Mention]? = nil) {
    self.text = text; self.files = files; self.replyTo = replyTo; self.replyQuote = replyQuote
    self.mentions = mentions?.isEmpty == true ? nil : mentions
  }

  public var isEmpty: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && files.isEmpty && replyTo == nil }

  /// What the draft says, without what the server adds to a mention (its type and link): two drafts that say the same
  /// are the same draft (the composer gives its mentions back without the server's links).
  public func sameContent(as other: ChatDraft?) -> Bool {
    guard let other else { return isEmpty }
    func key(_ m: [Mention]?) -> [String] { (m ?? []).map { "\($0.ref)|\($0.label)|\($0.offset)|\($0.length)|\($0.t ?? -1)" } }
    return text == other.text && files == other.files && replyTo == other.replyTo && (replyTo == nil || replyQuote == other.replyQuote)
      && key(mentions) == key(other.mentions)
  }

  /// What the chat row shows after "Draft:".
  public var preview: String {
    let t = Markdown.preview(text, limit: 120)
    if !t.isEmpty { return t }
    if let f = files.first { return files.count == 1 ? f.lastPathComponent : String(localized: "\(files.count) files") }
    return "Reply"
  }
}

// feature: chat.drafts
/// Drafts per chat, kept on this Mac (Application Support/Suslik/drafts.json; nil url keeps them in memory) and the same
/// on every device through the gateway (DraftSync.swift: the Store hears each edit through [onEdit]).
@MainActor @Observable
public final class Drafts {
  public private(set) var all: [Int64: ChatDraft] = [:]
  @ObservationIgnored private let url: URL?
  /// When the file was last written before this launch (ms): the time of drafts kept from before they were synced.
  @ObservationIgnored public let savedAt: Int64?
  /// Called with the chat of every edit made here (not for drafts that came from the server).
  @ObservationIgnored public var onEdit: (@MainActor (Int64) -> Void)?

  public init(url: URL?) {
    self.url = url
    let date = url.flatMap { try? FileManager.default.attributesOfItem(atPath: $0.path)[.modificationDate] as? Date }
    savedAt = date.map { Int64($0.timeIntervalSince1970 * 1000) }
    if let url, let d = try? Data(contentsOf: url), let saved = try? JSONDecoder().decode([String: ChatDraft].self, from: d) {
      for (k, v) in saved { if let id = Int64(k), !v.isEmpty { all[id] = v } }
    }
  }

  public subscript(chatId: Int64) -> ChatDraft? { all[chatId] }

  /// Keeps [draft] for the chat (an edit made here); an empty one removes it.
  public func set(_ draft: ChatDraft, for chatId: Int64) {
    guard keep(draft, for: chatId) else { return }
    onEdit?(chatId)
  }

  /// The draft another device made (DraftSync.swift): kept, but not an edit of this Mac.
  public func setFromServer(_ draft: ChatDraft, for chatId: Int64) { _ = keep(draft, for: chatId) }

  private func keep(_ draft: ChatDraft, for chatId: Int64) -> Bool {
    let next: ChatDraft? = draft.isEmpty ? nil : draft
    guard !(next ?? ChatDraft()).sameContent(as: all[chatId]) else { return false }
    all[chatId] = next
    save()
    return true
  }

  public func remove(_ chatId: Int64) { set(ChatDraft(), for: chatId) }

  private func save() {
    guard let url else { return }
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let out = Dictionary(uniqueKeysWithValues: all.map { (String($0.key), $0.value) })
    try? JSONEncoder().encode(out).write(to: url, options: .atomic)
  }
}

// MARK: search

// feature: chats.search
public enum Search {
  /// GET /api/v1/search → {"messages": [message…]}, newest first.
  public static func parse(_ data: Data) throws -> [Message] {
    struct Page: Decodable {
      var messages: [Message]
      init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        messages = (try? c.decode([Message].self, forKey: .messages)) ?? []
      }
      enum CodingKeys: String, CodingKey { case messages }
    }
    return try JSONDecoder().decode(Page.self, from: data).messages
  }

  /// One line of [text] around the first match of [query] (case-insensitive), "…" where it was cut.
  public static func snippet(_ text: String, query: String, radius: Int = 40) -> String {
    let flat = Markdown.preview(text, limit: 100_000)
    let q = query.trimmingCharacters(in: .whitespaces)
    guard !q.isEmpty, let r = flat.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) else {
      return String(flat.prefix(radius * 2))
    }
    let start = flat.index(r.lowerBound, offsetBy: -radius, limitedBy: flat.startIndex) ?? flat.startIndex
    let end = flat.index(r.upperBound, offsetBy: radius, limitedBy: flat.endIndex) ?? flat.endIndex
    var s = String(flat[start..<end]).trimmingCharacters(in: .whitespaces)
    if start > flat.startIndex { s = "…" + s }
    if end < flat.endIndex { s += "…" }
    return s
  }

  public static func matches(_ text: String, _ query: String) -> Bool {
    let q = query.trimmingCharacters(in: .whitespaces)
    return !q.isEmpty && text.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) != nil
  }
}

// feature: chat.find
/// ⌘F in a chat: every message that matches, oldest first, and which one is shown (it starts at the newest).
@MainActor @Observable
public final class FindModel {
  public var query = ""
  public private(set) var hits: [Int64] = []
  public private(set) var index: Int?
  @ObservationIgnored private var generation = 0

  public init() {}

  public var current: Int64? { index.map { hits[$0] } }
  /// "3 of 12" (counted from the newest, as Messages counts), "No results", or "" before a query.
  public var label: String {
    guard !query.trimmingCharacters(in: .whitespaces).isEmpty else { return "" }
    guard let index else { return String(localized: "No results") }
    return String(localized: "\(hits.count - index) of \(hits.count)")
  }

  /// The hits for [query]: the server's (the whole chat) and the ones held here (not sent yet, or newer than the index).
  public func run(chatId: Int64, held: [Message], backend: Backend) async {
    let q = query.trimmingCharacters(in: .whitespaces)
    generation += 1
    let g = generation
    guard !q.isEmpty else { hits = []; index = nil; return }
    let local = held.filter { Search.matches($0.text, q) }.map(\.id)
    let remote = (try? await backend.search(query: q, chatId: chatId, limit: 200))?.map(\.id) ?? []
    guard g == generation else { return }
    set(hits: Array(Set(local + remote)).sorted())
  }

  public func set(hits: [Int64]) {
    self.hits = hits
    index = hits.isEmpty ? nil : hits.count - 1
  }

  /// +1 newer, -1 older, wrapping around.
  public func step(_ delta: Int) {
    guard let i = index, !hits.isEmpty else { return }
    index = ((i + delta) % hits.count + hits.count) % hits.count
  }

  public func clear() { query = ""; hits = []; index = nil; generation += 1 }
}

// MARK: recheck

public extension Merge {
  /// How many of the newest held messages a recheck fetches again (the Android engine's CatchUp.RECHECK).
  static let recheckCount = 20

  /// Where a recheck fetches from: before the newest 20 held messages, or the normal cursor if that is earlier. A
  /// message can change after a newer one exists (the gateway adds a reply's files once its transcript row is read),
  /// and the chat row's last message then says nothing changed (Android spike 02f61906, CatchUp.recheckCursor).
  static func recheckCursor(_ held: [Message]) -> Int64 {
    let c = cursor(held)
    let ids = held.map(\.id).filter { $0 > 0 }
    guard let from = ids.suffix(recheckCount).first else { return c }
    return min(c, from - 1)
  }

  /// [held] with a recheck's [page] applied: changed copies replace, new ones are added, and when the page is
  /// [complete] the held messages in (after, upTo] it no longer has are gone (deleted elsewhere).
  static func recheck(_ page: [Message], held: [Message], after: Int64, upTo: Int64, complete: Bool) -> [Message] {
    var out = apply(page, to: held)
    if complete {
      let present = Set(page.map(\.id))
      out.removeAll { $0.id > after && $0.id <= upTo && !present.contains($0.id) && !$0.streaming }
    }
    return out
  }
}

// MARK: actions

public extension Store {
  // feature: chat.stream
  /// The chat's newest held messages fetched again, what differs applied.
  /// [catchingUp]: a reply it finds finished is still announced by its event (Store.unannounced).
  func recheck(_ chatId: Int64, catchingUp: Bool = false) async {
    guard let held = messages[chatId], let upTo = held.last(where: { $0.id > 0 })?.id else { return }
    let cursor = Merge.recheckCursor(held)
    var after = cursor
    var got: [Message] = []
    var complete = false
    for _ in 0..<5 {
      guard let page = try? await backend.messages(chatId: chatId, after: after, limit: 100) else { return }
      got += page.messages
      guard page.hasMore, let last = page.messages.last else { complete = true; break }
      after = last.id
    }
    if catchingUp { noteFinished(got, held: messages[chatId] ?? []) }
    messages[chatId] = Merge.recheck(got, held: messages[chatId] ?? [], after: cursor, upTo: upTo, complete: complete)
  }

  /// Rename, pin, mute, archive, mark unread: shown at once, put back if the server says no.
  func update(_ chatId: Int64, _ patch: ChatPatch) async {
    guard let before = chat(chatId) else { return }
    replace(patch.applied(to: before))
    // feature: offline.cache
    // Offline it waits (shown done, pending mark) and goes out when the server is back; refused, it is put back.
    if !(await perform(.chatPatch(chatId: chatId, patch: patch))), let now = chat(chatId), now == patch.applied(to: before) { replace(before) }
  }

  func rename(_ chatId: Int64, to title: String) async { await update(chatId, ChatPatch(title: title)) }

  // feature: chats.auto_rename
  /// Space in the chat list (owner, 2026-11-17): a name of only spaces, or several chats at once, means "name it
  /// yourself from the conversation". His own name is dropped (so the server's namer may name it again) and the namer
  /// runs now; the chat event brings the new title. Several chats go together; a refusal is reported once.
  public func autoRename(_ ids: [Int64]) async {
    var failed = 0
    for id in ids {
      do {
        _ = try await backend.updateChat(chatId: id, patch: ChatPatch(title: ""))
        try await backend.retitleChat(chatId: id)
      } catch { failed += 1 }
    }
    if failed > 0 { lastError = String(localized: "Could not rename \(failed) of \(ids.count) chats") }
  }

  /// What the Rename field's text means: a name of his own, or (only spaces, or nothing) "name it yourself".
  public nonisolated static func renameIntent(_ text: String) -> RenameIntent {
    let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
    return t.isEmpty ? .automatic : .title(t)
  }
  func setMuted(_ chatId: Int64, _ on: Bool) async { await update(chatId, ChatPatch(muted: on)) }
  // feature: chats.archive
  func setArchived(_ chatId: Int64, _ on: Bool) async { await update(chatId, ChatPatch(archived: on)) }

  /// Mark as Unread (the unread dot until he opens it) or as Read (everything in it read).
  func setUnread(_ chatId: Int64, _ on: Bool) async {
    if on { await update(chatId, ChatPatch(markedUnread: true)); return }
    guard var c = chat(chatId) else { return }
    c.unreadCount = 0; c.markedUnread = false
    replace(c)
    if let last = c.lastMessage?.id, last > 0 { await perform(.markRead(chatId: chatId, messageId: last)) }
    else { await update(chatId, ChatPatch(markedUnread: false)) }
  }

  /// Deletes the chat (gone at once; back in the list if the server refuses).
  func deleteChat(_ chatId: Int64) async {
    guard let before = chat(chatId) else { return }
    let held = messages[chatId]
    chats.removeAll { $0.id == chatId }; archived.removeAll { $0.id == chatId }
    messages[chatId] = nil
    drafts.remove(chatId)
    localNew.remove(chatId)
    do { try await backend.deleteChat(chatId: chatId) }
    catch {
      place(chats + archived + [before]); messages[chatId] = held
      lastError = (error as? GatewayError)?.message ?? error.localizedDescription
    }
  }

  /// Deletes messages: the ones still in this Mac's outbox are taken out of it, the rest are deleted on the server
  /// (gone at once, back if the server refuses).
  func deleteMessages(chatId: Int64, ids: [Int64]) async {
    for p in outbox.pending(chatId: chatId) where ids.contains(PendingSend.localId(p.clientId)) { outbox.remove(clientId: p.clientId) }
    let server = ids.filter { $0 > 0 }
    guard !server.isEmpty else { messages[chatId] = messages[chatId] ?? []; return }
    let removed = messages[chatId]?.filter { server.contains($0.id) } ?? []
    messages[chatId]?.removeAll { server.contains($0.id) }
    refreshLastMessage(chatId)
    do { _ = try await backend.deleteMessages(chatId: chatId, ids: server) }
    catch {
      messages[chatId] = Merge.apply(removed, to: messages[chatId] ?? [])
      refreshLastMessage(chatId)
      lastError = (error as? GatewayError)?.message ?? error.localizedDescription
    }
  }

  /// Earlier pages until [messageId] is held (a reply's original, a search hit); false if it is not in the chat.
  func loadUntil(_ chatId: Int64, messageId: Int64) async -> Bool {
    if messages[chatId] == nil { await open(chatId) }
    for _ in 0..<40 {
      if messages[chatId]?.contains(where: { $0.id == messageId }) == true { return true }
      guard hasOlder[chatId] == true, let first = messages[chatId]?.first(where: { $0.id > 0 }), first.id > messageId else { return false }
      await loadOlder(chatId)
    }
    return messages[chatId]?.contains(where: { $0.id == messageId }) == true
  }

  // feature: chat.forward
  /// Several messages forwarded in their order (each a copy of its text and files).
  func forward(_ list: [Message], to chatIds: [Int64]) {
    let now = Date().timeIntervalSince1970
    for id in chatIds {
      for (i, m) in list.sorted(by: { $0.id < $1.id }).enumerated() {
        outbox.add(PendingSend(chatId: id, text: m.text, fileIds: m.attachments.filter { !$0.missing }.map(\.fileId), replyTo: nil,
                               createdAt: now + Double(i) / 1000))
      }
      messages[id] = messages[id] ?? []
    }
    // The outbox sends one message per chat at a time: go round until these are all out.
    Task { for _ in list.indices { await flushOutbox() } }
  }

  /// Copied text of several messages, oldest first, separated by a blank line.
  static func copyText(_ list: [Message]) -> String {
    list.sorted { $0.id < $1.id }.map(\.text).filter { !$0.isEmpty }.joined(separator: "\n\n")
  }

  // MARK: several chats at once
  // feature: chats.multiselect

  /// A change to several selected chats: all shown at once, the server asked for each together, and each one it
  /// refuses put back (the others keep the change).
  func update(_ ids: [Int64], _ patch: ChatPatch) async {
    let before = ids.compactMap { chat($0) }
    guard !before.isEmpty else { return }
    replace(before.map { patch.applied(to: $0) })
    let backend = backend
    let results = await withTaskGroup(of: (Int64, Result<Chat, Error>).self) { g in
      for c in before {
        g.addTask {
          do { return (c.id, .success(try await backend.updateChat(chatId: c.id, patch: patch))) } catch { return (c.id, .failure(error)) }
        }
      }
      var out: [(Int64, Result<Chat, Error>)] = []
      for await r in g { out.append(r) }
      return out
    }
    var refused: [Chat] = []
    var lastFailure: Error?
    for (id, r) in results {
      switch r {
      case .success(let after): apply(.chat(after))
      case .failure(let e) where ActionQueue.outcome(e) == .later:
        // feature: offline.cache
        // No answer: it waits, shown done, and goes out when the server is back.
        actions.add(.chatPatch(chatId: id, patch: patch))
      case .failure(let e):
        lastFailure = e
        if let was = before.first(where: { $0.id == id }), let now = chat(id), now == patch.applied(to: was) { refused.append(was) }
      }
    }
    if !refused.isEmpty { replace(refused) }
    if let lastFailure { lastError = Self.batchError(lastFailure, failed: results.count(where: { if case .failure = $0.1 { true } else { false } }), of: before.count) }
  }

  /// Mark as Read or as Unread for several chats (Mail's ⇧⌘U on a selection).
  func setUnread(_ ids: [Int64], _ on: Bool) async {
    if on { await update(ids, ChatPatch(markedUnread: true)); return }
    let before = ids.compactMap { chat($0) }.filter { $0.unreadCount > 0 || $0.markedUnread }
    guard !before.isEmpty else { return }
    replace(before.map { var c = $0; c.unreadCount = 0; c.markedUnread = false; return c })
    // Read up to its last message; a chat without one only loses its unread mark.
    let byMessage = before.filter { ($0.lastMessage?.id ?? 0) > 0 }
    let byPatch = before.filter { ($0.lastMessage?.id ?? 0) <= 0 }.map(\.id)
    let backend = backend
    let results = await withTaskGroup(of: (Int64, Error?).self) { g in
      for c in byMessage {
        let last = c.lastMessage?.id ?? 0
        g.addTask { do { try await backend.markRead(chatId: c.id, messageId: last); return (c.id, nil) } catch { return (c.id, error) } }
      }
      var out: [(Int64, Error?)] = []
      for await r in g { out.append(r) }
      return out
    }
    // feature: offline.cache
    // No answer: read here now, sent when the server is back; only a refusal is put back.
    for (id, e) in results where e.map({ ActionQueue.outcome($0) == .later }) == true {
      if let last = byMessage.first(where: { $0.id == id })?.lastMessage?.id { actions.add(.markRead(chatId: id, messageId: last)) }
    }
    let failed = results.filter { $0.1.map { ActionQueue.outcome($0) != .later } ?? false }.map(\.0)
    if !failed.isEmpty {
      // Put back only what nothing else has changed since (a new message, read elsewhere).
      let back = before.filter { b in failed.contains(b.id) && chat(b.id).map { $0.unreadCount == 0 && !$0.markedUnread && $0.lastMessage == b.lastMessage } == true }
      if !back.isEmpty { replace(back) }
      lastError = before.count == 1 ? String(localized: "Could not mark the chat as read") : String(localized: "Could not mark \(failed.count) of \(before.count) chats as read")
    }
    if !byPatch.isEmpty { await update(byPatch, ChatPatch(markedUnread: false)) }
  }

  func setMuted(_ ids: [Int64], _ on: Bool) async { await update(ids, ChatPatch(muted: on)) }
  func setArchived(_ ids: [Int64], _ on: Bool) async { await update(ids, ChatPatch(archived: on)) }

  /// Deletes several chats: gone at once, and each the server refuses comes back with its messages.
  func deleteChats(_ ids: [Int64]) async {
    let before = ids.compactMap { chat($0) }
    guard !before.isEmpty else { return }
    let gone = Set(before.map(\.id))
    let held = messages.filter { gone.contains($0.key) }
    chats.removeAll { gone.contains($0.id) }; archived.removeAll { gone.contains($0.id) }
    for id in gone { messages[id] = nil; drafts.remove(id); localNew.remove(id) }
    let backend = backend
    let failed = await withTaskGroup(of: (Int64, Error)?.self) { g in
      for id in gone { g.addTask { do { try await backend.deleteChat(chatId: id); return nil } catch { return (id, error) } } }
      var out: [(Int64, Error)] = []
      for await r in g { if let r { out.append(r) } }
      return out
    }
    guard let first = failed.first else { return }
    let back = Set(failed.map(\.0))
    place(chats + archived + before.filter { back.contains($0.id) })
    for id in back { messages[id] = held[id] }
    lastError = Self.batchError(first.1, failed: failed.count, of: before.count)
  }

  /// "Could not change 2 of 5 chats: <the server's words>", or just its words when there was one chat.
  private static func batchError(_ e: Error, failed: Int, of total: Int) -> String {
    let words = (e as? GatewayError)?.message ?? e.localizedDescription
    return total <= 1 ? words : String(localized: "Could not change \(failed) of \(total) chats: \(words)")
  }

  private func replace(_ list: [Chat]) {
    let ids = Set(list.map(\.id))
    place((chats + archived).filter { !ids.contains($0.id) } + list)
  }

  private func replace(_ c: Chat) { place((chats + archived).filter { $0.id != c.id } + [c]) }

  private func refreshLastMessage(_ chatId: Int64) {
    guard var c = chat(chatId), let held = messages[chatId] else { return }
    c.lastMessage = held.last(where: { $0.id > 0 })
    replace(c)
  }
}

// feature: chats.multiselect
/// What several selected chats have in common, for the labels of the actions on them (Mail's rule: Pin pins them all
/// unless every one is pinned already, and so on).
public struct ChatSelection: Sendable {
  public let chats: [Chat]
  public init(_ chats: [Chat]) { self.chats = chats }

  public var ids: [Int64] { chats.map(\.id) }
  public var count: Int { chats.count }
  public var anyUnread: Bool { chats.contains { $0.unreadCount > 0 || $0.markedUnread } }
  public var allPinned: Bool { !chats.isEmpty && chats.allSatisfy(\.pinned) }
  public var allMuted: Bool { !chats.isEmpty && chats.allSatisfy(\.muted) }
  public var allArchived: Bool { !chats.isEmpty && chats.allSatisfy(\.archived) }
  /// "Chat about these" takes 2 to 10 chats (POST /api/v1/chats/merge).
  public var canMerge: Bool { (2...10).contains(chats.count) }

  /// The chat to show once [removed] leave [list]: the first one after the last of them, else the one before the first.
  public static func next(after removed: Set<Int64>, in list: [Int64]) -> Int64? {
    guard let last = list.lastIndex(where: { removed.contains($0) }) else { return nil }
    if let after = list[(last + 1)...].first(where: { !removed.contains($0) }) { return after }
    return list.prefix(upTo: last).last { !removed.contains($0) }
  }
}

public enum RenameIntent: Equatable, Sendable { case title(String), automatic }
