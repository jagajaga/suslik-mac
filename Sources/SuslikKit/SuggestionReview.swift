import Foundation

/// One row of the Suggestions page. An "add" suggestion with several chats is a row per chat (the owner decides each
/// chat with it open, as Mail goes through messages); "create" and "merge" are a row each.
public struct SuggestionItem: Identifiable, Hashable, Sendable {
  public var suggestion: FolderSuggestion
  /// The chat the row is about, shown in the detail column (nil for a merge).
  public var chatId: Int64?
  public var chatTitle: String

  /// Stable while the other chats of the same suggestion are decided.
  public var id: String { "\(suggestion.id):\(chatId ?? 0)" }
  public var kind: FolderSuggestion.Kind { suggestion.kind }
  /// The folder the chat is suggested for ("add").
  public var folderId: Int64? { suggestion.folderId }
  /// The line under the row, whatever its kind: the server's reason (empty from older servers).
  public var reason: String { suggestion.why }
}

/// Find Similar for a folder: running, done with this many, or refused.
public struct SimilarSearch: Equatable, Sendable {
  public enum State: Equatable, Sendable { case searching, found(Int), failed(String) }
  public var folderId: Int64
  public var folderName: String
  public var state: State
}

extension Store {
  /// The Suggestions page: Find Similar's chats first (the latest search on top, best first), then the rest as the
  /// server lists them.
  public var reviewItems: [SuggestionItem] {
    let isSimilar = { (s: FolderSuggestion) in s.kind == .add && s.source == "similar" }
    let similar = suggestions.filter(isSimilar)
    var latest: [Int64: Int64] = [:]
    for s in similar { latest[s.folderId ?? 0] = max(latest[s.folderId ?? 0] ?? 0, s.id) }
    let ordered = similar.sorted { a, b in
      let (la, lb) = (latest[a.folderId ?? 0] ?? 0, latest[b.folderId ?? 0] ?? 0)
      return la != lb ? la > lb : a.id < b.id
    } + suggestions.filter { !isSimilar($0) }
    return ordered.flatMap { s -> [SuggestionItem] in
      let title = { (i: Int, id: Int64) in s.chatTitles.indices.contains(i) ? s.chatTitles[i] : (self.chat(id)?.displayTitle ?? "") }
      switch s.kind {
      case .add: return s.chatIds.enumerated().map { SuggestionItem(suggestion: s, chatId: $1, chatTitle: title($0, $1)) }
      case .create: return [SuggestionItem(suggestion: s, chatId: s.chatIds.first, chatTitle: s.chatIds.first.map { title(0, $0) } ?? "")]
      case .merge, .other: return [SuggestionItem(suggestion: s, chatId: nil, chatTitle: "")]
      }
    }
  }

  /// The selected row, if it is still there.
  public var reviewItem: SuggestionItem? { reviewItems.first { $0.id == reviewSelection } }

  /// Where the selection goes once [item] is decided: the row after it, or the one before at the end (Mail's way).
  /// A row outside a selection of several (its context menu) leaves that selection as it is (index -1).
  private func successor(of item: SuggestionItem) -> (id: String?, index: Int) {
    if reviewPicked.count > 1, !reviewChosen.contains(item.id) { return (nil, -1) }
    let list = reviewItems
    guard let i = list.firstIndex(where: { $0.id == item.id }) else { return (reviewSelection, 0) }
    if i + 1 < list.count { return (list[i + 1].id, i) }
    return (i > 0 ? list[i - 1].id : nil, i)
  }

  /// Selects [next] when it is still listed, else the row now at [index] (a decision can take other rows with it).
  private func select(_ next: (id: String?, index: Int)) {
    guard next.index >= 0 else { return }
    reviewChosen = []
    let list = reviewItems
    if let id = next.id, list.contains(where: { $0.id == id }) { reviewSelection = id; return }
    reviewSelection = list.isEmpty ? nil : list[min(next.index, list.count - 1)].id
  }

  /// Drops one chat from an "add" suggestion locally (the whole suggestion when it was its last chat).
  func dropLocally(_ chatId: Int64, from suggestionId: Int64) {
    guard let k = suggestions.firstIndex(where: { $0.id == suggestionId }) else { return }
    if let j = suggestions[k].chatIds.firstIndex(of: chatId) {
      suggestions[k].chatIds.remove(at: j)
      if suggestions[k].chatTitles.indices.contains(j) { suggestions[k].chatTitles.remove(at: j) }
    }
    if suggestions[k].chatIds.isEmpty { suggestions.remove(at: k) }
  }

  /// One chat of an "add" suggestion on the server (the whole suggestion when it has only that chat, which older
  /// servers understand too).
  private func decideOnServer(_ item: SuggestionItem, accept: Bool) async throws {
    let one = item.suggestion.chatIds.count <= 1
    apply(.folders(try await backend.decideSuggestion(id: item.suggestion.id, accept: accept, chatId: one ? nil : item.chatId)))
  }

  /// Add (Return) or Dismiss (⌫) for the selected row; the selection moves on at once.
  public func decide(_ item: SuggestionItem, accept: Bool) async {
    let next = successor(of: item)
    guard item.kind == .add, let chatId = item.chatId else {
      _ = await optimistically({ decideLocally(item.suggestion, accept: accept); select(next) },
                               { apply(.folders(try await backend.decideSuggestion(id: item.suggestion.id, accept: accept))) })
      return
    }
    _ = await optimistically({
      dropLocally(chatId, from: item.suggestion.id)
      if accept, let i = folders.firstIndex(where: { $0.id == item.folderId }), !folders[i].chatIds.contains(chatId) {
        folders[i].chatIds.append(chatId)
      }
      select(next)
    }, { try await decideOnServer(item, accept: accept) })
  }

  /// Choose Another Folder: the chat goes to [folderId] instead, and the suggestion is dismissed for the folder it named
  /// (for a new-folder suggestion: its chats go there and the new folder is not made). The suggested folder itself is Add.
  public func choose(_ folderId: Int64, for item: SuggestionItem) async {
    if item.kind == .add, folderId == item.folderId { await decide(item, accept: true); return }
    guard item.kind == .add || item.kind == .create, folders.contains(where: { $0.id == folderId }) else { return }
    let next = successor(of: item)
    let chats = item.kind == .add ? item.chatId.map { [$0] } ?? [] : item.suggestion.chatIds
    let target = folders.first { $0.id == folderId }
    let missing = chats.filter { !(target?.chatIds.contains($0) ?? false) }
    _ = await optimistically({
      if let i = folders.firstIndex(where: { $0.id == folderId }) { folders[i].chatIds += missing }
      if item.kind == .add, let c = item.chatId { dropLocally(c, from: item.suggestion.id) } else { suggestions.removeAll { $0.id == item.suggestion.id } }
      // Other suggestions to put these chats in that folder are answered now.
      for s in suggestions where s.kind == .add && s.folderId == folderId { for c in chats { dropLocally(c, from: s.id) } }
      select(next)
    }, {
      var last: Folder?
      for c in missing { last = try await backend.addChat(c, toFolder: folderId) }
      if let last, let i = folders.firstIndex(where: { $0.id == last.id }) { folders[i] = last }
      if item.kind == .add { try await decideOnServer(item, accept: false) }
      else { apply(.folders(try await backend.decideSuggestion(id: item.suggestion.id, accept: false))) }
    })
  }

  /// New Folder… on the decision bar: a folder with this chat (a new-folder suggestion's chats), the suggestion answered,
  /// then Find Similar for it; what it finds goes to the top of the list and is selected if the owner has not moved on.
  @discardableResult
  public func newFolder(title: String, emoji: String, for item: SuggestionItem) async -> Folder? {
    guard item.kind == .add || item.kind == .create else { return nil }
    let chats = item.kind == .add ? item.chatId.map { [$0] } ?? [] : item.suggestion.chatIds
    let next = successor(of: item)
    if item.kind == .add, let c = item.chatId { dropLocally(c, from: item.suggestion.id) } else { suggestions.removeAll { $0.id == item.suggestion.id } }
    select(next)
    let movedTo = reviewSelection
    guard let f = await createFolder(title: title, emoji: emoji, chatIds: chats) else {
      if let v = try? await backend.folders() { apply(.folders(v)) }
      return nil
    }
    _ = await optimistically({}, {
      if item.kind == .add { try await decideOnServer(item, accept: false) }
      else { apply(.folders(try await backend.decideSuggestion(id: item.suggestion.id, accept: false))) }
    })
    let found = await findSimilar(folderId: f.id)
    if reviewSelection == movedTo, let first = reviewItems.first(where: { found.contains($0.suggestion.id) }) {
      reviewSelection = first.id
    }
    return f
  }

  /// Find Similar for a folder: the server's picks join the suggestions; returns their ids.
  @discardableResult
  public func findSimilar(folderId: Int64) async -> [Int64] {
    let name = folders.first { $0.id == folderId }.map { "\($0.emoji) \($0.title)" } ?? ""
    similarSearch = SimilarSearch(folderId: folderId, folderName: name, state: .searching)
    do {
      let hits = try await backend.similarChats(folderId: folderId)
      let known = Set(suggestions.map(\.id))
      suggestions += hits.filter { !known.contains($0.id) }
      similarSearch?.state = .found(hits.reduce(0) { $0 + $1.chatIds.count })
      return hits.map(\.id)
    } catch {
      similarSearch?.state = .failed(PlainReason.of(error))
      return []
    }
  }

  /// Clears the Find Similar note above the list.
  public func dismissSimilarSearch() { similarSearch = nil }
}
