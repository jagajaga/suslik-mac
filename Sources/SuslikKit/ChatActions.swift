import Foundation
import Observation

// feature: chats.actions
/// What PATCH /api/v1/chats/:id changes; nil fields are left as they are.
public struct ChatPatch: Hashable, Sendable {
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

  public init(text: String = "", files: [URL] = [], replyTo: Int64? = nil, replyQuote: String? = nil) {
    self.text = text; self.files = files; self.replyTo = replyTo; self.replyQuote = replyQuote
  }

  public var isEmpty: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && files.isEmpty && replyTo == nil }

  /// What the chat row shows after "Draft:".
  public var preview: String {
    let t = Markdown.preview(text, limit: 120)
    if !t.isEmpty { return t }
    if let f = files.first { return files.count == 1 ? f.lastPathComponent : "\(files.count) files" }
    return "Reply"
  }
}

// feature: chat.drafts
/// Drafts per chat, on this Mac only (Application Support/Suslik/drafts.json); nil url keeps them in memory.
@MainActor @Observable
public final class Drafts {
  public private(set) var all: [Int64: ChatDraft] = [:]
  @ObservationIgnored private let url: URL?

  public init(url: URL?) {
    self.url = url
    if let url, let d = try? Data(contentsOf: url), let saved = try? JSONDecoder().decode([String: ChatDraft].self, from: d) {
      for (k, v) in saved { if let id = Int64(k), !v.isEmpty { all[id] = v } }
    }
  }

  public subscript(chatId: Int64) -> ChatDraft? { all[chatId] }

  /// Keeps [draft] for the chat; an empty one removes it.
  public func set(_ draft: ChatDraft, for chatId: Int64) {
    let next: ChatDraft? = draft.isEmpty ? nil : draft
    guard all[chatId] != next else { return }
    all[chatId] = next
    save()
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

/// The sidebar's message results: the server's search over every chat, newest first. A later query wins.
@MainActor @Observable
public final class SearchModel {
  public private(set) var query = ""
  public private(set) var results: [Message] = []
  public private(set) var loading = false
  @ObservationIgnored private var generation = 0
  @ObservationIgnored private let backend: Backend

  public init(backend: Backend) { self.backend = backend }

  public func run(_ q: String) async {
    let trimmed = q.trimmingCharacters(in: .whitespaces)
    generation += 1
    let g = generation
    query = trimmed
    guard trimmed.count >= 2 else { results = []; loading = false; return }
    loading = true
    defer { if g == generation { loading = false } }
    let found = (try? await backend.search(query: trimmed, chatId: nil, limit: 50)) ?? []
    if g == generation { results = found }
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
    guard let index else { return "No results" }
    return "\(hits.count - index) of \(hits.count)"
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
  func recheck(_ chatId: Int64) async {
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
    messages[chatId] = Merge.recheck(got, held: messages[chatId] ?? [], after: cursor, upTo: upTo, complete: complete)
  }

  /// Rename, pin, mute, archive, mark unread: shown at once, put back if the server says no.
  func update(_ chatId: Int64, _ patch: ChatPatch) async {
    guard let before = chat(chatId) else { return }
    replace(patch.applied(to: before))
    do {
      let after = try await backend.updateChat(chatId: chatId, patch: patch)
      apply(.chat(after))
    } catch {
      if let now = chat(chatId), now == patch.applied(to: before) { replace(before) }
      lastError = (error as? GatewayError)?.message ?? error.localizedDescription
    }
  }

  func rename(_ chatId: Int64, to title: String) async { await update(chatId, ChatPatch(title: title)) }
  func setPinned(_ chatId: Int64, _ on: Bool) async { await update(chatId, ChatPatch(pinned: on)) }
  func setMuted(_ chatId: Int64, _ on: Bool) async { await update(chatId, ChatPatch(muted: on)) }
  // feature: chats.archive
  func setArchived(_ chatId: Int64, _ on: Bool) async { await update(chatId, ChatPatch(archived: on)) }

  /// Mark as Unread (the unread dot until he opens it) or as Read (everything in it read).
  func setUnread(_ chatId: Int64, _ on: Bool) async {
    if on { await update(chatId, ChatPatch(markedUnread: true)); return }
    guard var c = chat(chatId) else { return }
    c.unreadCount = 0; c.markedUnread = false
    replace(c)
    if let last = c.lastMessage?.id, last > 0 { try? await backend.markRead(chatId: chatId, messageId: last) }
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

  private func replace(_ c: Chat) { place((chats + archived).filter { $0.id != c.id } + [c]) }

  private func refreshLastMessage(_ chatId: Int64) {
    guard var c = chat(chatId), let held = messages[chatId] else { return }
    c.lastMessage = held.last(where: { $0.id > 0 })
    replace(c)
  }
}
