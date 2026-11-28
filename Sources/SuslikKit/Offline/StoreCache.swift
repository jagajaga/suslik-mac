import Foundation
import Observation

// feature: offline.cache
// The chats as this device last saw them, kept on disk per account: a cold start shows the chat list, the folders, the
// favourites and each recently opened chat's newest messages at once, then refreshes and catches up (Store.refresh,
// the live stream's catch-up, ChatActions.recheck) as before. Offline, they are what the app shows.

/// What the Store keeps between launches.
struct StoreSnapshot: Codable, Sendable {
  var version = 2
  var savedAt: Date
  var chats: [Chat]
  var folders: [Folder]
  var suggestions: [FolderSuggestion]
  var favourites: [Favourite]
  /// Recently opened chats' newest messages (chat id → oldest first): each in a file of its own beside the snapshot
  /// (`messages/<id>.json`), read only when its chat opens, so a cold start decodes the list alone. `hasOlder` names
  /// every chat kept that way, and whether older messages exist on the server.
  var messages: [String: [Message]]
  var hasOlder: [String: Bool]

  /// The file of a chat's kept messages, beside the snapshot at [url].
  static func messagesFile(_ chatId: Int64, beside url: URL) -> URL {
    url.deletingLastPathComponent().appendingPathComponent("messages", isDirectory: true).appendingPathComponent("\(chatId).json")
  }

  /// Chats whose messages are kept, the ones updated last first, and how many of each chat's newest messages.
  static let keptChats = 40
  static let keptMessages = 60
}

extension Store {
  /// Shows what this device kept at [url] (nothing on a first launch) and keeps it there from now on. Called once,
  /// before `start()`: the chat list is drawn from it in the first frame.
  public func useKept(url: URL?) {
    keptURL = url
    guard let url, let data = try? Data(contentsOf: url), let s = try? JSONDecoder().decode(StoreSnapshot.self, from: data), s.version == 2
    else { watchForKeeping(); return }
    if chats.isEmpty && archived.isEmpty { place(s.chats.map(withPendingPin)) }
    if folders.isEmpty { folders = s.folders.sorted { $0.position < $1.position }; suggestions = s.suggestions }
    if favourites.isEmpty { favourites = withPendingStars(s.favourites) }
    // Messages stay on disk until their chat opens (takeKept).
    for (k, more) in s.hasOlder { if let id = Int64(k) { keptOlder[id] = more; keptOnDisk.insert(id) } }
    keptAt = s.savedAt
    chatsFreshness.showKept(at: s.savedAt)
    watchForKeeping()
  }

  /// A chat's kept messages become its messages when it opens (then `recheck` catches it up).
  func takeKept(_ chatId: Int64) -> Bool {
    if messages[chatId] == nil, keptMessages[chatId] == nil, keptOnDisk.contains(chatId), let url = keptURL,
       let d = try? Data(contentsOf: StoreSnapshot.messagesFile(chatId, beside: url)), let list = try? JSONDecoder().decode([Message].self, from: d) {
      keptMessages[chatId] = list
    }
    guard messages[chatId] == nil, let list = keptMessages.removeValue(forKey: chatId) else { return false }
    messages[chatId] = list
    hasOlder[chatId] = keptOlder.removeValue(forKey: chatId) ?? true
    return true
  }

  /// What is kept now: every chat, and the newest messages of the chats opened (this run's and the kept ones).
  func snapshot(now: Date = Date()) -> StoreSnapshot {
    var held = keptMessages
    for (id, list) in messages { held[id] = list }
    let updated = Dictionary((chats + archived).map { ($0.id, $0.updatedAt) }, uniquingKeysWith: max)
    // The chats opened (now or kept on disk, not read yet), the ones updated last first.
    let candidates = Set(held.keys).union(keptOnDisk)
    let chosen = candidates.filter { updated[$0] != nil }.sorted { (updated[$0] ?? 0) > (updated[$1] ?? 0) }.prefix(StoreSnapshot.keptChats)
    var msgs: [String: [Message]] = [:], older: [String: Bool] = [:]
    for id in chosen {
      // Still on disk as it was: its file stays, only named.
      guard let list = held[id] else { older[String(id)] = keptOlder[id] ?? true; continue }
      let all = list.filter { $0.id > 0 && !$0.streaming }
      let tail = Array(all.suffix(StoreSnapshot.keptMessages))
      msgs[String(id)] = tail
      older[String(id)] = (hasOlder[id] ?? keptOlder[id] ?? true) || all.count > tail.count
    }
    return StoreSnapshot(savedAt: lastConfirmed ?? keptAt ?? now, chats: chats + archived, folders: folders,
                         suggestions: suggestions, favourites: favourites, messages: msgs, hasOlder: older)
  }

  /// Writes the snapshot now (quitting, signing out of nothing: tests).
  public func keepNow() {
    guard let url = keptURL else { return }
    Self.write(snapshot(), to: url)
  }

  /// The list in [url]; each chat's messages in its own file beside it (the files of chats no longer kept go).
  nonisolated static func write(_ s: StoreSnapshot, to url: URL) {
    let dir = url.deletingLastPathComponent().appendingPathComponent("messages", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let enc = JSONEncoder()
    for (k, list) in s.messages {
      guard let id = Int64(k), let data = try? enc.encode(list) else { continue }
      try? data.write(to: StoreSnapshot.messagesFile(id, beside: url), options: .atomic)
    }
    let keep = Set(s.hasOlder.keys.map { "\($0).json" })
    for f in (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [] where !keep.contains(f) {
      try? FileManager.default.removeItem(at: dir.appendingPathComponent(f))
    }
    var list = s
    list.messages = [:]
    if let data = try? enc.encode(list) { try? data.write(to: url, options: .atomic) }
  }

  /// Any change to what is kept writes it again, at most every [keepDelay] (off the main thread).
  private func watchForKeeping() {
    guard keptURL != nil else { return }
    withObservationTracking {
      _ = chats; _ = archived; _ = folders; _ = suggestions; _ = favourites; _ = messages
    } onChange: { [weak self] in
      Task { @MainActor [weak self] in
        guard let self else { return }
        self.scheduleKeeping()
        self.watchForKeeping()
      }
    }
  }

  private func scheduleKeeping() {
    guard keepTask == nil, let url = keptURL else { return }
    let delay = keepDelay
    keepTask = Task { [weak self] in
      try? await Task.sleep(for: delay)
      guard let self else { return }
      self.keepTask = nil
      let s = self.snapshot()
      await Task.detached(priority: .utility) { Store.write(s, to: url) }.value
    }
  }
}
