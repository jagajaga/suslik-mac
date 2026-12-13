import SwiftUI
import SuslikKit

// feature: chats.folders.suggestions.review, chats.folders.similar, chats.folders.suggestions.multiselect
// Going through Суслик's folder suggestions, on the Mac's Suggestions place and the iPhone's Suggestions page: a row per
// chat, Find Similar's note on top, the decision bar over the chat, and the actions on several selected together.

public func acceptTitle(_ item: SuggestionItem) -> String {
  switch item.kind {
  case .create: String(localized: "Create Folder")
  case .merge: String(localized: "Merge")
  case .add, .other: String(localized: "Add")
  }
}

/// "📁 Folder 1", or "?" while a folder is not known yet.
@MainActor public func folderName(_ store: Store, _ id: Int64?) -> String {
  store.folders.first { $0.id == id }.map { "\($0.emoji) \($0.title)" } ?? "?"
}

/// A row: the chat's title, and the folder it would go to underneath (as Mail shows the sender over the subject).
public struct SuggestionListRow: View {
  let store: Store
  let item: SuggestionItem

  public init(store: Store, item: SuggestionItem) { self.store = store; self.item = item }
  /// Lines a reason may take: the server's are at most ~45 characters, 3 lines in the narrowest list column.
  static let reasonLines = 3

  private var title: String {
    switch item.kind {
    case .merge: String(localized: "Merge two folders")
    default: item.chatTitle.isEmpty ? String(localized: "Chat") : item.chatTitle
    }
  }

  private var detail: String {
    let s = item.suggestion
    switch item.kind {
    case .add: return String(localized: "Add to \(folderName(store, s.folderId))")
    case .create:
      let more = s.chatIds.count - 1
      let base = String(localized: "New folder \(s.emoji) \(s.title)")
      return more > 0 ? String(localized: "\(base), with \(more) more") : base
    case .merge: return String(localized: "\(folderName(store, s.fromId)) into \(folderName(store, s.intoId))")
    case .other: return s.text
    }
  }

  private var icon: String {
    switch item.kind {
    case .create: "folder.badge.plus"
    case .merge: "arrow.triangle.merge"
    default: "plus.rectangle.on.folder"
    }
  }

  public var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 8) {
      Image(systemName: icon).foregroundStyle(.secondary).frame(width: 18)
      VStack(alignment: .leading, spacing: 2) {
        HStack(alignment: .firstTextBaseline) {
          Text(title).font(.headline).lineLimit(1)
          Spacer(minLength: 4)
          if item.suggestion.source == "similar" {
            Text("Similar").font(.caption2.weight(.medium)).foregroundStyle(.tint)
              .help("Found by Find Similar for this folder")
          }
        }
        Text(detail).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
        // The organiser would file this one by itself once he trusts it.
        if item.suggestion.wouldFile {
          Label("Suslik would file this", systemImage: "sparkles").font(.caption).foregroundStyle(.tint).labelStyle(.titleAndIcon)
        }
        // Why, in the server's words, so he can judge it at a glance: it wraps (up to reasonLines lines), never cut.
        if !item.reason.isEmpty {
          Text(item.reason).font(.caption).foregroundStyle(.secondary).lineLimit(Self.reasonLines)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
    }
    .padding(.vertical, 3)
  }
}

/// Above the list while Find Similar runs, and what it found.
public struct SimilarSearchNote: View {
  let store: Store
  let search: SimilarSearch

  public init(store: Store, search: SimilarSearch) { self.store = store; self.search = search }

  public var body: some View {
    HStack(spacing: 8) {
      switch search.state {
      case .searching:
        ProgressView().controlSize(.small)
        Text("Finding chats like \(search.folderName)…")
      case .found(let n):
        Image(systemName: n > 0 ? "sparkles" : "checkmark.circle").foregroundStyle(.tint)
        Text(n > 0 ? String(localized: "\(n) similar for \(search.folderName), on top") : String(localized: "No other chats for \(search.folderName)"))
      case .failed(let message):
        Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
        Text(message)
      }
      Spacer(minLength: 0)
      if search.state != .searching {
        Button { store.dismissSimilarSearch() } label: { Image(systemName: "xmark") }
          .buttonStyle(.borderless).help("Hide")
      }
    }
    .font(.callout)
    .lineLimit(1)
    .padding(.horizontal, 12).padding(.vertical, 7)
    .background(.bar)
    .overlay(alignment: .bottom) { Divider() }
  }
}

/// "Suggested: 📁 Folder 1"  [Add] [Choose Another Folder ▾] [Dismiss] [New Folder…]
public struct DecisionBar: View {
  let store: Store
  let item: SuggestionItem
  let newFolder: () -> Void

  public init(store: Store, item: SuggestionItem, newFolder: @escaping () -> Void) { self.store = store; self.item = item; self.newFolder = newFolder }

  private var suggested: String {
    let s = item.suggestion
    switch item.kind {
    case .add: return folderName(store, s.folderId)
    case .create:
      let n = s.chatIds.count
      return n > 1 ? String(localized: "New folder \(s.emoji) \(s.title) (\(n) chats)") : String(localized: "New folder \(s.emoji) \(s.title)")
    case .merge: return String(localized: "Merge \(folderName(store, s.fromId)) into \(folderName(store, s.intoId))")
    case .other: return s.text
    }
  }

  private var canRedirect: Bool { item.kind == .add || item.kind == .create }

  public var body: some View {
    // On one line where it fits; else what is suggested on a line of its own and the buttons under it (at 900 the one
    // line cut both to "S…d: N…el" and "Create…": Looks run 43967703110, 15-suggestions), the buttons as icons only
    // where even that is too wide.
    ViewThatFits(in: .horizontal) {
      HStack(spacing: 10) {
        label
        Spacer(minLength: 8)
        buttons(compact: false)
      }
      VStack(alignment: .leading, spacing: 8) {
        label
        HStack(spacing: 10) { Spacer(minLength: 0); buttons(compact: false) }
      }
      VStack(alignment: .leading, spacing: 8) {
        label
        HStack(spacing: 10) { Spacer(minLength: 0); buttons(compact: true) }
      }
    }
    .controlSize(.regular)
    .padding(.horizontal, 14).padding(.vertical, 9)
    .background(.bar)
  }

  private var label: some View {
    HStack(spacing: 10) {
      Image(systemName: "sparkles").foregroundStyle(.tint)
      HStack(spacing: 4) {
        Text("Suggested:").foregroundStyle(.secondary)
        Text(suggested).fontWeight(.semibold)
      }
      .lineLimit(1)
      .truncationMode(.middle)
    }
  }

  @ViewBuilder private func buttons(compact: Bool) -> some View {
    Button(acceptTitle(item)) { Task { await store.decide(item, accept: true) } }
      .buttonStyle(.borderedProminent)
      .help("\(acceptTitle(item)) (Return in the list)")
    if canRedirect {
      Menu {
        ForEach(store.folders) { f in
          let shown = item.kind == .add ? item.chatId.map { [$0] } ?? [] : item.suggestion.chatIds
          Toggle(isOn: Binding(get: { !shown.isEmpty && shown.allSatisfy { f.chatIds.contains($0) } },
                               set: { _ in Task { await store.choose(f.id, for: item) } })) {
            Text("\(f.emoji) \(f.title)")
          }
        }
        Divider()
        Button("New Folder…", action: newFolder)
      } label: {
        if compact { Image(systemName: "folder") } else { Text("Choose Another Folder") }
      }
      .fixedSize()
      .help("Put this chat in another folder instead")
    }
    Button { Task { await store.decide(item, accept: false) } } label: {
      if compact { Image(systemName: "xmark") } else { Text("Dismiss") }
    }
    .help("Dismiss (⌫ in the list)")
    if canRedirect {
      Button(action: newFolder) {
        if compact { Image(systemName: "folder.badge.plus") } else { Text("New Folder…") }
      }
      .help("A new folder with this chat, then find chats like it")
    }
  }
}

/// A merge has no one chat to show: what the two folders hold.
public struct MergePreview: View {
  let store: Store
  let suggestion: FolderSuggestion

  public init(store: Store, suggestion: FolderSuggestion) { self.store = store; self.suggestion = suggestion }

  public var body: some View {
    let from = store.folders.first { $0.id == suggestion.fromId }
    let into = store.folders.first { $0.id == suggestion.intoId }
    ContentUnavailableView {
      Label("Merge Folders", systemImage: "arrow.triangle.merge")
    } description: {
      Text("\(folderName(store, suggestion.fromId)) (\(from?.chatIds.count ?? 0) chats) goes into \(folderName(store, suggestion.intoId)) (\(into?.chatIds.count ?? 0) chats). Its chats stay in their other folders.")
    }
  }
}

/// An action on the suggestions selected together. Dismiss asks first, New Folder asks for a name
/// (SuggestionSelectionHandler).
public struct SuggestionsAction {
  public enum Kind: Equatable { case accept, dismiss, move(Int64), newFolder }
  public let items: [SuggestionItem]
  public let kind: Kind

  public init(items: [SuggestionItem], kind: Kind) { self.items = items; self.kind = kind }

  @MainActor public func post() { NotificationCenter.default.post(name: .suslikSuggestionsAction, object: self) }
}

extension Notification.Name {
  /// A SuggestionsAction.
  public static let suslikSuggestionsAction = Notification.Name("suslik.suggestionsAction")
}

/// The words of the actions on a selection, the same in the context menu and on the detail column's buttons.
@MainActor
public struct SuggestionsActionText {
  let store: Store
  let batch: SuggestionBatch

  public init(store: Store, batch: SuggestionBatch) { self.store = store; self.batch = batch }

  public var dismiss: String { String(localized: "Dismiss \(batch.count)…") }
  public var canMove: Bool { !batch.movable.isEmpty }
  /// Why the folder actions are off, or what they leave alone in a mixed selection.
  public var moveHelp: String {
    if !canMove { return String(localized: "The selected suggestions are about folders, not chats") }
    return batch.folderLevel > 0 ? String(localized: "Puts the selected chats there instead. Suggestions about folders stay in the list.")
                                 : String(localized: "Puts the selected chats there instead")
  }
  public var newFolderHelp: String {
    canMove ? String(localized: "A new folder with the selected chats, then find chats like them") : moveHelp
  }

  /// What Accept All does, a line per folder: "5 → 📁 Folder 1", "2 → ✈️ Travel (new folder)".
  public var lines: [String] {
    batch.breakdown.map { line in
      switch line {
      case .add(let n, let f): String(localized: "\(n) → \(folderName(store, f))")
      case .create(let n, let title, let emoji): String(localized: "\(n) → \(emoji) \(title) (new folder)")
      case .merge(let from, let into): String(localized: "Merge \(folderName(store, from)) into \(folderName(store, into))")
      case .other(let text): text
      }
    }
  }
}

/// Move to Folder ▸ for several suggestions: every folder; their chats go there instead of where each was suggested.
public struct SuggestionsFolderMenu: View {
  let store: Store
  let batch: SuggestionBatch

  public init(store: Store, batch: SuggestionBatch) { self.store = store; self.batch = batch }

  public var body: some View {
    let text = SuggestionsActionText(store: store, batch: batch)
    Menu {
      ForEach(store.folders.filter { $0.id > 0 }) { f in
        Button { SuggestionsAction(items: batch.items, kind: .move(f.id)).post() } label: { Text("\(f.emoji) \(f.title)") }
      }
    } label: {
      Label("Move to Folder", systemImage: "folder")
    }
    .disabled(!text.canMove)
    .help(text.moveHelp)
  }
}

/// The context menu on several selected suggestions.
public struct SuggestionsActionButtons: View {
  let store: Store
  let batch: SuggestionBatch

  public init(store: Store, batch: SuggestionBatch) { self.store = store; self.batch = batch }

  public var body: some View {
    let text = SuggestionsActionText(store: store, batch: batch)
    Button("Accept All", systemImage: "checkmark") { post(.accept) }
    SuggestionsFolderMenu(store: store, batch: batch)
    Button("New Folder with These…", systemImage: "folder.badge.plus") { post(.newFolder) }.disabled(!text.canMove)
    Divider()
    Button(text.dismiss, systemImage: "xmark", role: .destructive) { post(.dismiss) }
  }

  private func post(_ kind: SuggestionsAction.Kind) { SuggestionsAction(items: batch.items, kind: kind).post() }
}

