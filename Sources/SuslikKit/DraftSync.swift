import Foundation

// feature: chats.sync.drafts
// What is typed but not sent is the server's, the same on every device (owner, 2026-11-18: "make unsent message also
// shared between devices"; gateway docs/API.md "Drafts"). A chat's draft is the composer's text with its @-mentions, the
// message it replies to (with the quoted part) and the pending comments on selected text. Files picked here stay here:
// the server gets no files, and the composer keeps its own when another device's draft comes in.
//
// Every edit here is stamped with when it was made (ms) and goes to the gateway about half a second after the last key,
// at once when the composer loses the keyboard, the chat changes, a comment changes or a message is sent. Per chat the
// newest change wins on the server; one made while it cannot be reached waits on disk (DraftClock) and goes on the next
// connect. Another device's draft replaces the one here only while he is not typing in that chat's composer (it has the
// keyboard and a key went in during the last [Store.busyFor] seconds); else this Mac keeps his words and sends them again
// as of now, so they win everywhere.

/// A chat's draft as the gateway has it (the `draft` event, GET /api/v1/drafts).
public struct RemoteDraft: Decodable, Sendable, Equatable {
  public var chatId: Int64
  public var text: String
  public var mentions: [Mention]
  public var replyTo: ReplyTo?
  public var comments: [RemoteComment]
  /// Names of files picked on [device] and not sent (they are on that device only).
  public var attachments: [DraftFile]
  public var empty: Bool
  /// When the change that holds was made on its device (ms).
  public var updatedAt: Int64
  public var device: String?

  public init(chatId: Int64, text: String = "", mentions: [Mention] = [], replyTo: ReplyTo? = nil, comments: [RemoteComment] = [],
              attachments: [DraftFile] = [], empty: Bool? = nil, updatedAt: Int64, device: String? = nil) {
    self.chatId = chatId; self.text = text; self.mentions = mentions; self.replyTo = replyTo; self.comments = comments
    self.attachments = attachments; self.updatedAt = updatedAt; self.device = device
    self.empty = empty ?? (text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && replyTo == nil && comments.isEmpty && attachments.isEmpty)
  }

  enum CodingKeys: String, CodingKey { case chatId, text, mentions, replyTo, comments, attachments, empty, updatedAt, device }

  public init(from d: Decoder) throws {
    let c = try d.container(keyedBy: CodingKeys.self)
    chatId = try c.decode(Int64.self, forKey: .chatId)
    text = (try? c.decode(String.self, forKey: .text)) ?? ""
    mentions = (try? c.decode([Mention].self, forKey: .mentions)) ?? []
    replyTo = try? c.decodeIfPresent(ReplyTo.self, forKey: .replyTo)
    comments = (try? c.decode([RemoteComment].self, forKey: .comments)) ?? []
    attachments = (try? c.decode([DraftFile].self, forKey: .attachments)) ?? []
    empty = (try? c.decode(Bool.self, forKey: .empty)) ?? text.isEmpty
    updatedAt = (try? c.decode(Int64.self, forKey: .updatedAt)) ?? 0
    device = try? c.decodeIfPresent(String.self, forKey: .device)
  }
}

/// A pending comment as the gateway keeps it (the phone's fields included).
public struct RemoteComment: Codable, Sendable, Equatable {
  public var id: String
  public var messageId: Int64
  public var quote: String
  public var text: String
  public var start: Int?
  public var end: Int?
  public var messageDate: TimeInterval?
  public var fromBot: Bool?
  public var savedAt: Int64?

  public init(_ c: TextComment) {
    id = c.id; messageId = c.messageId; quote = c.quote; text = c.text; start = c.start; end = c.end
    messageDate = c.messageDate > 0 ? c.messageDate : nil; fromBot = c.fromBot; savedAt = c.savedAt
  }

  public func comment(chatId: Int64) -> TextComment {
    TextComment(id: id, chatId: chatId, messageId: messageId, quote: quote, text: text, messageDate: messageDate ?? 0,
                fromBot: fromBot ?? false, start: start, end: end, savedAt: savedAt)
  }
}

public struct DraftFile: Codable, Sendable, Equatable {
  public var name: String
  public var size: Int64?
}

/// What a device sends for a chat's draft (PUT /api/v1/drafts/:chatId).
public struct DraftBody: Sendable, Equatable {
  public var text: String
  public var mentions: [Mention]
  public var replyTo: ReplyTo?
  public var comments: [RemoteComment]

  public var isEmpty: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && replyTo == nil && comments.isEmpty }

  public var json: [String: Any] {
    var j: [String: Any] = ["text": text, "mentions": MentionText.valid(mentions, in: text).map(\.sendJSON)]
    if let r = replyTo {
      var o: [String: Any] = ["messageId": r.messageId]
      if let q = r.quote, !q.isEmpty { o["quote"] = q }
      j["replyTo"] = o
    }
    j["comments"] = comments.map { c -> [String: Any] in
      var o: [String: Any] = ["id": c.id, "messageId": c.messageId, "quote": c.quote, "text": c.text]
      if let v = c.start { o["start"] = v }
      if let v = c.end { o["end"] = v }
      if let v = c.messageDate { o["messageDate"] = v }
      if let v = c.fromBot { o["fromBot"] = v }
      if let v = c.savedAt { o["savedAt"] = v }
      return o
    }
    return j
  }
}

/// Per chat: when its draft last changed (here, or the server's draft taken here) and whether the server has that
/// change yet. Kept on disk with a file, so a change made offline survives a restart.
public final class DraftClock: @unchecked Sendable {
  public struct Entry: Codable, Hashable, Sendable {
    public var at: Int64
    /// Not on the server yet.
    public var pending: Bool
  }

  struct File: Codable { var chats: [String: Entry] = [:]; var migrated = false }

  private let url: URL?
  private let lock = NSLock()
  private var file = File()

  public init(url: URL?) {
    self.url = url
    if let url, let d = try? Data(contentsOf: url), let saved = try? JSONDecoder().decode(File.self, from: d) { file = saved }
  }

  public subscript(chatId: Int64) -> Entry? { lock.withLock { file.chats[String(chatId)] } }
  /// The chats with a change the server does not have yet, oldest first.
  public var pending: [(chatId: Int64, at: Int64)] {
    let chats = lock.withLock { file.chats }
    let out: [(chatId: Int64, at: Int64)] = chats.compactMap { k, v in
      guard v.pending, let id = Int64(k) else { return nil }
      return (chatId: id, at: v.at)
    }
    return out.sorted { $0.at < $1.at }
  }
  /// Whether the drafts kept from before sync have been offered to the server.
  public var migrated: Bool { lock.withLock { file.migrated } }

  /// A change made here at [at] (the newest one per chat is kept).
  public func edited(_ chatId: Int64, at: Int64) {
    lock.withLock {
      // Strictly after the change held (two edits in one millisecond are still two changes).
      let held = file.chats[String(chatId)]?.at
      file.chats[String(chatId)] = Entry(at: held.map { at > $0 ? at : $0 + 1 } ?? at, pending: true)
    }
    save()
  }

  /// The server's draft of [at] is the one here now.
  public func took(_ chatId: Int64, at: Int64) {
    lock.withLock { file.chats[String(chatId)] = Entry(at: at, pending: false) }
    save()
  }

  /// The server has the change made at [at]; a newer one made meanwhile stays pending.
  public func sent(_ chatId: Int64, at: Int64) {
    lock.withLock { if file.chats[String(chatId)]?.at == at { file.chats[String(chatId)]?.pending = false } }
    save()
  }

  public func forget(_ chatId: Int64) { lock.withLock { file.chats[String(chatId)] = nil }; save() }

  public func markMigrated() { lock.withLock { file.migrated = true }; save() }

  private func save() {
    guard let url else { return }
    let snapshot = lock.withLock { file }
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    if let data = try? JSONEncoder().encode(snapshot) { try? data.write(to: url, options: .atomic) }
  }
}

public extension Backend {
  /// GET /api/v1/drafts (a backend without drafts has none).
  func drafts() async throws -> [RemoteDraft] { [] }
  /// PUT /api/v1/drafts/:chatId as of [at] (ms): the draft that holds on the server after it.
  func putDraft(chatId: Int64, _ draft: DraftBody, at: Int64) async throws -> RemoteDraft {
    RemoteDraft(chatId: chatId, text: draft.text, mentions: draft.mentions, replyTo: draft.replyTo, comments: draft.comments, updatedAt: at)
  }
  /// DELETE /api/v1/drafts/:chatId?at=.
  func clearDraft(chatId: Int64, at: Int64) async throws -> RemoteDraft { RemoteDraft(chatId: chatId, updatedAt: at) }
}

extension Store {
  /// How long after his last key a composer that has the keyboard counts as being typed in (another device's draft
  /// then waits; his words win).
  public static let busyFor: TimeInterval = 5
  /// How long after the last key an edit goes to the server.
  public static let draftDelay: TimeInterval = 0.5

  func hookDrafts() {
    drafts.onEdit = { [weak self] chatId in self?.draftEdited(chatId) }
  }

  /// The composer of [chatId] got (true) or lost the keyboard; losing it sends the draft at once.
  public func composerFocused(_ chatId: Int64, _ focused: Bool) {
    if focused { composerFocus = chatId } else {
      if composerFocus == chatId { composerFocus = nil }
      flushDraft(chatId)
    }
  }

  /// Whether he is typing in that chat's composer right now.
  public func composerBusy(_ chatId: Int64, now: Date = Date()) -> Bool {
    guard composerFocus == chatId, let last = lastLocalEdit[chatId] else { return false }
    return now.timeIntervalSince(last) < Store.busyFor
  }

  /// An edit of the chat's draft here (text, mentions, reply, files, comments, a send): stamped now, sent after
  /// [draftDelay] (at once with [now]).
  public func draftEdited(_ chatId: Int64, now: Bool = false) {
    lastLocalEdit[chatId] = Date()
    draftClock.edited(chatId, at: Store.nowMs)
    draftTimers[chatId]?.cancel()
    if now { draftTimers[chatId] = nil; Task { await pushDraft(chatId) }; return }
    draftTimers[chatId] = Task { [weak self] in
      try? await Task.sleep(nanoseconds: UInt64(Store.draftDelay * 1_000_000_000))
      guard !Task.isCancelled else { return }
      await self?.pushDraft(chatId)
    }
  }

  /// Sends the chat's waiting draft now (the composer lost the keyboard, the chat changed).
  public func flushDraft(_ chatId: Int64) {
    guard draftClock[chatId]?.pending == true else { return }
    draftTimers[chatId]?.cancel(); draftTimers[chatId] = nil
    Task { await pushDraft(chatId) }
  }

  /// The chat's draft as this Mac has it, in the server's form (files stay here).
  func draftBody(_ chatId: Int64) -> DraftBody {
    let d = drafts[chatId] ?? ChatDraft()
    return DraftBody(text: d.text, mentions: d.mentions ?? [], replyTo: d.replyTo.map { ReplyTo(messageId: $0, quote: d.replyQuote) },
                     comments: (comments[chatId] ?? []).map(RemoteComment.init))
  }

  /// Sends the chat's draft if the server does not have it yet. A newer draft from another device in the answer is
  /// taken (as an event would be); a network failure keeps it waiting; a refusal (the chat is gone) drops it.
  func pushDraft(_ chatId: Int64) async {
    guard let entry = draftClock[chatId], entry.pending else { return }
    let body = draftBody(chatId)
    do {
      let held = body.isEmpty ? try await backend.clearDraft(chatId: chatId, at: entry.at)
                              : try await backend.putDraft(chatId: chatId, body, at: entry.at)
      draftClock.sent(chatId, at: entry.at)
      if held.updatedAt > entry.at { applyRemoteDraft(held) }
    } catch let e as GatewayError where e.isNetwork {
      return
    } catch {
      draftClock.sent(chatId, at: entry.at)
    }
  }

  /// Every draft changed here while the server could not be reached, oldest first (on every connect).
  func sendPendingDrafts() async {
    for (chatId, _) in draftClock.pending {
      await pushDraft(chatId)
      if draftClock[chatId]?.pending == true { return }  // still offline
    }
  }

  /// A chat's draft from the server (the `draft` event, a push's answer): taken when it is newer than this Mac's and he
  /// is not typing in that chat; while he is, his words stay and go out again as of now.
  public func applyRemoteDraft(_ d: RemoteDraft) {
    let mine = draftClock[d.chatId]
    // As new as ours: ours when it says the same (the echo of our own edit); a different draft made in the same
    // millisecond on another device is news like a newer one.
    if let mine, mine.at > d.updatedAt || (mine.at == d.updatedAt && saysTheSame(d)) {
      // Ours is as new or newer (the echo of our own edit, an older draft): the server gets ours if it lacks it.
      if mine.pending { flushDraft(d.chatId) }
      return
    }
    if composerBusy(d.chatId) {
      draftEdited(d.chatId, now: true)
      return
    }
    let local = drafts[d.chatId] ?? ChatDraft()
    let next = ChatDraft(text: d.empty ? "" : d.text, files: local.files, replyTo: d.empty ? nil : d.replyTo?.messageId,
                         replyQuote: d.empty ? nil : d.replyTo?.quote, mentions: d.empty ? nil : d.mentions)
    let changedText = !next.sameContent(as: local)
    drafts.setFromServer(next, for: d.chatId)
    let theirs = d.empty ? [] : d.comments.map { $0.comment(chatId: d.chatId) }
    let changedComments = theirs != (comments[d.chatId] ?? [])
    if changedComments { comments[d.chatId] = theirs.isEmpty ? nil : theirs; saveComments() }
    draftClock.took(d.chatId, at: d.updatedAt)
    if changedText || changedComments { draftArrivals[d.chatId, default: 0] += 1 }
  }

  /// Whether [d] is the draft this Mac holds for its chat (mentions compared without the server's links).
  func saysTheSame(_ d: RemoteDraft) -> Bool {
    let mine = draftBody(d.chatId)
    func key(_ m: [Mention]) -> [String] { m.map { "\($0.ref)|\($0.label)|\($0.offset)|\($0.length)|\($0.t ?? -1)" } }
    func notes(_ c: [RemoteComment]) -> [String] { c.map { "\($0.id)|\($0.messageId)|\($0.quote)|\($0.text)" } }
    if d.empty { return mine.isEmpty }
    return mine.text == d.text && key(mine.mentions) == key(d.mentions) && mine.replyTo?.messageId == d.replyTo?.messageId
      && (mine.replyTo?.quote ?? "") == (d.replyTo?.quote ?? "") && notes(mine.comments) == notes(d.comments)
  }

  /// The server's drafts on (re)connect: each taken or answered as above; drafts kept here from before sync are
  /// offered once (the server keeps whichever is newer), and every draft still waiting here goes out.
  public func applyDraftSnapshot(_ list: [RemoteDraft]) {
    if !draftClock.migrated {
      // Drafts and comments from before sync carry the time their file was last written.
      let listed = Dictionary(list.map { ($0.chatId, $0) }, uniquingKeysWith: { a, _ in a })
      let local = Set(drafts.all.keys).union(comments.keys)
      for chatId in local where draftClock[chatId] == nil {
        let at = max(drafts.all[chatId] == nil ? 0 : drafts.savedAt ?? 0, comments[chatId] == nil ? 0 : commentsSavedAt ?? 0)
        let when = at > 0 ? at : Store.nowMs
        if let server = listed[chatId], server.updatedAt >= when { continue }  // the server's is newer: taken below
        draftClock.edited(chatId, at: when)
      }
      draftClock.markMigrated()
    }
    for d in list { applyRemoteDraft(d) }
    Task { await sendPendingDrafts() }
  }

  /// What the chat list shows after "Draft:": the typed draft, else the first pending comment (as the phone).
  public func listDraft(_ chatId: Int64) -> ChatDraft? {
    if let d = drafts[chatId] { return d }
    guard let list = comments[chatId], let first = list.first else { return nil }
    // His own words first (the fragments are the bot's): "move the dentist", "2 comments: move the dentist · due Friday?".
    let said = list.map { TextComment.oneLine($0.text) }.filter { !$0.isEmpty }
    if said.isEmpty { return ChatDraft(text: "«\(TextComment.shortQuote(first.quote, max: 60))»") }
    return ChatDraft(text: list.count == 1 ? said[0] : EnglishCount.of(list.count, "comment") + ": " + said.joined(separator: " · "))
  }

  /// A deleted chat's draft goes with it.
  func forgetDraft(_ chatId: Int64) {
    draftTimers[chatId]?.cancel(); draftTimers[chatId] = nil
    drafts.setFromServer(ChatDraft(), for: chatId)
    if comments[chatId] != nil { comments[chatId] = nil; saveComments() }
    draftClock.forget(chatId)
  }
}
