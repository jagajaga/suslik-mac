import Foundation

// feature: chats.folders.suggestions.multiselect
// Several rows of the Suggestions page selected together (⌘-click, ⇧-click, ⌘A) and decided at once, as Mail acts on
// several messages: Accept All, Move to Folder, New Folder with These, Dismiss, and a drag onto a folder.

/// What is done to several suggestion rows at once.
public enum SuggestionBatchAction: Hashable, Sendable {
  /// Each to the folder it suggests (a new folder is made, a merge is done).
  case accept
  case dismiss
  /// The rows' chats go to this folder instead (the owner's choice); rows without chats are left alone.
  case move(Int64)
}

/// The rows selected together, and what the actions on them will do.
public struct SuggestionBatch: Sendable {
  public let items: [SuggestionItem]
  public init(_ items: [SuggestionItem]) { self.items = items }

  public var count: Int { items.count }
  /// The rows about chats ("add this chat", "a new folder with these"): Move to Folder and New Folder take their chats.
  public var movable: [SuggestionItem] { items.filter(\.isAboutChats) }
  /// The rows about folders alone (a merge): Accept and Dismiss apply, the folder-moving actions leave them.
  public var folderLevel: Int { items.count - movable.count }
  /// The chats Move to Folder and New Folder put in the folder, in the list's order, each once.
  public var chatIds: [Int64] {
    var seen = Set<Int64>()
    return movable.flatMap(\.chats).filter { seen.insert($0).inserted }
  }

  /// One line of what Accept All does: "5 → Folder 3", "2 → Travel (new folder)", a merge.
  public enum Line: Hashable, Sendable {
    case add(count: Int, folderId: Int64)
    case create(count: Int, title: String, emoji: String)
    case merge(fromId: Int64, intoId: Int64)
    case other(String)
  }

  /// What Accept All does, a line per folder in the order the folders first come up in the list.
  public var breakdown: [Line] {
    var lines: [Line] = []
    for item in items {
      let s = item.suggestion
      switch item.kind {
      case .add:
        let f = s.folderId ?? 0
        if let i = lines.firstIndex(where: { if case .add(_, let g) = $0 { g == f } else { false } }), case .add(let n, _) = lines[i] {
          lines[i] = .add(count: n + 1, folderId: f)
        } else { lines.append(.add(count: 1, folderId: f)) }
      case .create: lines.append(.create(count: s.chatIds.count, title: s.title, emoji: s.emoji))
      case .merge: lines.append(.merge(fromId: s.fromId ?? 0, intoId: s.intoId ?? 0))
      case .other: lines.append(.other(s.text))
      }
    }
    return lines
  }

  /// The row to select once [removed] leave [list]: the first one after the last of them, else the one before the first.
  public static func next(after removed: Set<String>, in list: [String]) -> String? {
    guard let last = list.lastIndex(where: { removed.contains($0) }) else { return nil }
    if let after = list[(last + 1)...].first(where: { !removed.contains($0) }) { return after }
    return list.prefix(upTo: last).last { !removed.contains($0) }
  }
}

extension SuggestionItem {
  /// A row about chats (the others are about folders alone: a merge).
  public var isAboutChats: Bool { kind == .add || kind == .create }
  /// The chats a folder choice for this row moves: its chat, or every chat of a new-folder suggestion.
  public var chats: [Int64] {
    switch kind {
    case .add: chatId.map { [$0] } ?? []
    case .create: suggestion.chatIds
    case .merge, .other: []
    }
  }

  /// What a dragged row carries: its chat's suslik:// link (a folder in the sidebar takes it; other apps get a link to
  /// the chat) naming the suggestion it answers. Rows about folders alone are not dragged.
  public var dragURL: URL? {
    guard isAboutChats, let chatId else { return nil }
    return URL(string: "suslik://chat/\(chatId)?suggestion=\(suggestion.id)")
  }

  /// The row a dragged link is about ("<suggestion>:<chat>"), nil for a plain chat link.
  public static func rowId(dragged url: URL) -> String? {
    guard case .chat(let chatId, _)? = SuslikLink(url),
          let s = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "suggestion" })?.value,
          let sid = Int64(s) else { return nil }
    return "\(sid):\(chatId)"
  }
}

extension Store {
  // MARK: the selection

  /// How many rows the Suggestions page lists: the number in the sidebar and in the header ("7 to decide").
  public var reviewCount: Int { suggestions.reduce(0) { $0 + ($1.kind == .add ? $1.chatIds.count : 1) } }

  /// The selected rows in the list's order: several (⌘-click, ⇧-click, ⌘A), or the one whose chat is on screen.
  public var reviewPicked: [SuggestionItem] {
    let list = reviewItems
    if reviewChosen.count > 1 {
      let several = list.filter { reviewChosen.contains($0.id) }
      if several.count > 1 { return several }
    }
    return list.first { $0.id == reviewSelection }.map { [$0] } ?? []
  }

  /// The list's selection changed (a click, ⌘-click, ⇧-click, ⌘A). With several rows, the one clicked last stays the
  /// current one, so a plain click on it later shows its chat.
  public func pick(_ ids: Set<String>) {
    guard ids.count > 1 else { reviewChosen = []; reviewSelection = ids.first; return }
    let added = ids.subtracting(Set(reviewPicked.map(\.id)))
    reviewChosen = ids
    if added.count == 1 { reviewSelection = added.first }
    else if reviewSelection.map({ !ids.contains($0) }) ?? true { reviewSelection = reviewItems.first { ids.contains($0.id) }?.id }
  }

  /// After the list changed (decided on another device, the first visit): rows that are gone leave the selection, and
  /// with none left the top row is selected.
  public func settleReviewSelection() {
    let list = reviewItems
    let left = list.filter { reviewChosen.contains($0.id) }
    if left.count < 2 {
      reviewChosen = []
      if let one = left.first { reviewSelection = one.id }
    }
    if !list.contains(where: { $0.id == reviewSelection }) { reviewSelection = (left.first ?? list.first)?.id }
  }

  // MARK: deciding several

  /// What [action] means for one row: a move to the folder the row suggests is Add.
  private func resolved(_ action: SuggestionBatchAction, for item: SuggestionItem) -> SuggestionBatchAction {
    if case .move(let f) = action, item.kind == .add, item.folderId == f { return .accept }
    return action
  }

  /// The local half of a decision on one row: what the lists look like once the server agrees. Doing it twice changes
  /// nothing more (it is done again over folders that arrive while the server is still answering).
  func applyLocally(_ item: SuggestionItem, _ action: SuggestionBatchAction) {
    func drop() {
      if item.kind == .add, let c = item.chatId { dropLocally(c, from: item.suggestion.id) }
      else { suggestions.removeAll { $0.id == item.suggestion.id } }
    }
    switch action {
    case .dismiss: drop()
    case .accept:
      guard item.kind == .add, let c = item.chatId else { decideLocally(item.suggestion, accept: true); return }
      drop()
      if let i = folders.firstIndex(where: { $0.id == item.folderId }), !folders[i].chatIds.contains(c) { folders[i].chatIds.append(c) }
    case .move(let f):
      guard item.isAboutChats, let i = folders.firstIndex(where: { $0.id == f }) else { return }
      folders[i].chatIds += item.chats.filter { !folders[i].chatIds.contains($0) }
      drop()
      // Other suggestions to put these chats in that folder are answered now.
      for s in suggestions where s.kind == .add && s.folderId == f { for c in item.chats { dropLocally(c, from: s.id) } }
    }
  }

  /// The server's half of a decision on one row. A chosen folder is the owner's own doing, as in the one-row review:
  /// the chat is put there by hand (PUT, which the AI never undoes) and the suggestion is dismissed for the folder it
  /// named, so it is not offered there again.
  private nonisolated static func send(_ item: SuggestionItem, _ action: SuggestionBatchAction, adding: [Int64], backend: Backend) async throws {
    // One chat of an "add" suggestion; the whole suggestion when it has only that chat, which older servers understand too.
    let chat = item.kind == .add && item.suggestion.chatIds.count > 1 ? item.chatId : nil
    switch action {
    case .accept: _ = try await backend.decideSuggestion(id: item.suggestion.id, accept: true, chatId: chat)
    case .dismiss: _ = try await backend.decideSuggestion(id: item.suggestion.id, accept: false, chatId: chat)
    case .move(let f):
      for c in adding { _ = try await backend.addChat(c, toFolder: f) }
      _ = try await backend.decideSuggestion(id: item.suggestion.id, accept: false, chatId: chat)
    }
  }

  /// Sends the decisions together; returns the rows the server refused, with what it said.
  private func sendTogether(_ ops: [(item: SuggestionItem, action: SuggestionBatchAction, adding: [Int64])]) async -> [(id: String, error: Error)] {
    let backend = backend
    return await withTaskGroup(of: (String, Error)?.self) { g in
      for op in ops {
        g.addTask { do { try await Self.send(op.item, op.action, adding: op.adding, backend: backend); return nil } catch { return (op.item.id, error) } }
      }
      var out: [(id: String, error: Error)] = []
      for await r in g { if let r { out.append((id: r.0, error: r.1)) } }
      return out
    }
  }

  /// Once the server has answered: its folders and suggestions are the truth (a refused row is back in the list, its
  /// chat out of the folder; the others keep the change). Out of reach, the same is worked out here: the state before,
  /// with the decisions that went through.
  private func settle(_ ops: [(item: SuggestionItem, action: SuggestionBatchAction)], refused: [(id: String, error: Error)],
                      before: (folders: [Folder], suggestions: [FolderSuggestion])) async {
    let mine = Set(ops.map(\.item.id))
    pendingReview.removeAll { mine.contains($0.item.id) }
    if let v = try? await backend.folders() { apply(.folders(v)) } else {
      (folders, suggestions) = before
      let back = Set(refused.map(\.id))
      for op in ops where !back.contains(op.item.id) { applyLocally(op.item, op.action) }
      for p in pendingReview { applyLocally(p.item, p.action) }
    }
    settleReviewSelection()
    if let first = refused.first { folderError = Self.batchError(first.error, failed: refused.count, of: ops.count) }
  }

  /// "Could not change 2 of 5 suggestions: <the server's words>", or just its words when there was one.
  private static func batchError(_ e: Error, failed: Int, of total: Int) -> String {
    let words = (e as? GatewayError)?.message ?? e.localizedDescription
    return total <= 1 ? words : String(localized: "Could not change \(failed) of \(total) suggestions: \(words)")
  }

  /// The selection after [gone] rows leave the list: selected rows that stay (a merge among chats moved to a folder)
  /// stay selected; else the next remaining row, as Mail moves on after several messages are archived.
  private func moveOn(from gone: Set<String>, order: [String], picked: [String]) {
    let list = reviewItems.map(\.id)
    let staying = picked.filter { !gone.contains($0) && list.contains($0) }
    if staying.count > 1 {
      reviewChosen = Set(staying)
      if reviewSelection.map({ !staying.contains($0) }) ?? true { reviewSelection = staying.first }
      return
    }
    reviewChosen = []
    if let one = staying.first { reviewSelection = one; return }
    if let next = SuggestionBatch.next(after: gone, in: order), list.contains(next) { reviewSelection = next; return }
    let at = order.firstIndex(where: { gone.contains($0) }) ?? 0
    reviewSelection = list.isEmpty ? nil : list[min(at, list.count - 1)]
  }

  /// Accept All, Dismiss, or Move to Folder for several rows: all shown at once (the rows leave the list, the sidebar's
  /// count drops, the selection moves on), the server asked for each together, and each one it refuses put back while
  /// the others keep the change. Move leaves rows that have no chats (a merge) as they are.
  public func decide(_ items: [SuggestionItem], _ action: SuggestionBatchAction) async {
    if case .move(let f) = action, !folders.contains(where: { $0.id == f }) { return }
    let order = reviewItems.map(\.id)
    var seen = Set<String>()
    let acting = items.filter { item in
      if case .move = action, !item.isAboutChats { return false }
      return order.contains(item.id) && seen.insert(item.id).inserted
    }
    guard !acting.isEmpty else { return }
    let picked = reviewPicked.map(\.id)
    let before = (folders: folders, suggestions: suggestions)
    var sent = Set<Int64>()
    let ops = acting.map { item -> (item: SuggestionItem, action: SuggestionBatchAction, adding: [Int64]) in
      let a = resolved(action, for: item)
      guard case .move(let f) = a else { return (item, a, []) }
      // A chat is put in the folder once, however many rows are about it.
      let inside = folders.first { $0.id == f }?.chatIds ?? []
      return (item, a, item.chats.filter { !inside.contains($0) && sent.insert($0).inserted })
    }
    let plain = ops.map { (item: $0.item, action: $0.action) }
    pendingReview += plain
    for op in plain { applyLocally(op.item, op.action) }
    moveOn(from: Set(acting.map(\.id)), order: order, picked: picked)
    let refused = await sendTogether(ops)
    await settle(plain, refused: refused, before: before)
  }

  /// New Folder with These…: a folder with the selected rows' chats, their suggestions answered (dismissed for the
  /// folders they named, as the one-row New Folder… does), then Find Similar for it; what it finds goes to the top of
  /// the list and is selected if the owner has not moved on. Rows without chats (a merge) are left as they are.
  @discardableResult
  public func newFolder(title: String, emoji: String, for items: [SuggestionItem]) async -> Folder? {
    let order = reviewItems.map(\.id)
    var seen = Set<String>()
    let acting = SuggestionBatch(items).movable.filter { order.contains($0.id) && seen.insert($0.id).inserted }
    guard !acting.isEmpty, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
    let picked = reviewPicked.map(\.id)
    let before = (folders: folders, suggestions: suggestions)
    let plain = acting.map { (item: $0, action: SuggestionBatchAction.dismiss) }
    pendingReview += plain
    for op in plain { applyLocally(op.item, op.action) }
    moveOn(from: Set(acting.map(\.id)), order: order, picked: picked)
    let movedTo = reviewSelection
    guard let f = await createFolder(title: title, emoji: emoji, chatIds: SuggestionBatch(acting).chatIds) else {
      // No folder: nothing was decided, the rows are back.
      let mine = Set(acting.map(\.id))
      pendingReview.removeAll { mine.contains($0.item.id) }
      if let v = try? await backend.folders() { apply(.folders(v)) } else { (folders, suggestions) = before }
      settleReviewSelection()
      return nil
    }
    let refused = await sendTogether(plain.map { (item: $0.item, action: $0.action, adding: []) })
    await settle(plain, refused: refused, before: (folders: folders, suggestions: before.suggestions))
    let found = await findSimilar(folderId: f.id)
    if reviewSelection == movedTo, reviewChosen.isEmpty, let first = reviewItems.first(where: { found.contains($0.suggestion.id) }) {
      reviewSelection = first.id
    }
    return f
  }

  // MARK: drag and drop

  /// Links dropped on a folder in the sidebar. A suggestion's row puts its chat there as the owner's choice and
  /// answers the suggestion (Choose Another Folder; the folder it suggests is Add); when the dragged row is one of
  /// several selected, they all go. Plain chat links (the chat list's rows) are added to the folder.
  @discardableResult
  public func drop(_ urls: [URL], onFolder folderId: Int64) async -> Bool {
    guard folders.contains(where: { $0.id == folderId }) else { return false }
    let list = reviewItems
    let dragged = Set(urls.compactMap { SuggestionItem.rowId(dragged: $0) })
    var rows = list.filter { dragged.contains($0.id) && $0.isAboutChats }
    let picked = reviewPicked
    if picked.count > 1, rows.contains(where: { reviewChosen.contains($0.id) }) {
      let ids = Set(rows.map(\.id)).union(picked.map(\.id))
      rows = list.filter { ids.contains($0.id) && $0.isAboutChats }
    }
    // A chat without a row (the chat list's drag, or a row decided meanwhile) is simply added.
    let covered = Set(rows.flatMap(\.chats))
    var seen = Set<Int64>()
    let plain = urls.compactMap { url -> Int64? in if case .chat(let id, _)? = SuslikLink(url) { id } else { nil } }
      .filter { !covered.contains($0) && seen.insert($0).inserted }
    guard !rows.isEmpty || !plain.isEmpty else { return false }
    if !rows.isEmpty { await decide(rows, .move(folderId)) }
    if !plain.isEmpty { await add(plain, to: folderId) }
    return true
  }
}
