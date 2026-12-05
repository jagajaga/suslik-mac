import SwiftUI

// feature: chats.folders.suggestions.review
// feature: chats.folders.similar
import SuslikKit
import SuslikUI

/// The middle column for "Suggestions": a row per chat (Mail's message list), Find Similar's finds on top.
/// ↑/↓ move, Return adds the chat to the suggested folder, ⌫ dismisses; the next row is selected after each decision.
/// ⌘-click, ⇧-click and ⌘A select several, decided together (SuggestionSelectionUI). A row drags onto a folder.
struct SuggestionsList: View {
  let store: Store

  var body: some View {
    let items = store.reviewItems
    List(selection: Binding(get: { Set(store.reviewPicked.map(\.id)) }, set: { store.pick($0) })) {
      ForEach(items) { item in row(item).tag(item.id) }
    }
    .listStyle(.inset)
    // Finder's rule: a right-click on a selected row acts on the whole selection, on another row on that row alone.
    .contextMenu(forSelectionType: String.self) { ids in
      let picked = items.filter { ids.contains($0.id) }
      if picked.count > 1 {
        SuggestionsActionButtons(store: store, batch: SuggestionBatch(picked))
      } else if let item = picked.first {
        Button(acceptTitle(item)) { Task { await store.decide(item, accept: true) } }
        Button("Dismiss") { Task { await store.decide(item, accept: false) } }
      }
    }
    .onKeyPress(.return) {
      let picked = store.reviewPicked
      if picked.count > 1 { SuggestionsAction(items: picked, kind: .accept).post(); return .handled }
      guard let item = picked.first else { return .ignored }
      Task { await store.decide(item, accept: true) }
      return .handled
    }
    .onDeleteCommand {
      let picked = store.reviewPicked
      if picked.count > 1 { SuggestionsAction(items: picked, kind: .dismiss).post() }
      else if let item = picked.first { Task { await store.decide(item, accept: false) } }
    }
    .safeAreaInset(edge: .top, spacing: 0) {
      if let search = store.similarSearch { SimilarSearchNote(store: store, search: search) }
    }
    .overlay {
      if items.isEmpty {
        ContentUnavailableView("No Suggestions", systemImage: "sparkles",
                               description: Text("Суслик has nothing to ask about your folders right now."))
      }
    }
    .onAppear { store.settleReviewSelection() }
    // A selection that is gone (decided on another device, or the first visit) moves to the top row.
    .onChange(of: items.map(\.id)) { _, _ in store.settleReviewSelection() }
  }

  /// A row about a chat drags onto a folder in the first column, as a chat does from the chat list (a merge has no
  /// chat to drag).
  @ViewBuilder private func row(_ item: SuggestionItem) -> some View {
    let row = SuggestionListRow(store: store, item: item)
    if let url = item.dragURL {
      row.draggable(url) { SuggestionDragPreview(store: store, item: item) }
    } else {
      row
    }
  }
}

func acceptTitle(_ item: SuggestionItem) -> String {
  switch item.kind {
  case .create: String(localized: "Create Folder")
  case .merge: String(localized: "Merge")
  case .add, .other: String(localized: "Add")
  }
}

/// "📁 Folder 1", or "?" while a folder is not known yet.
@MainActor func folderName(_ store: Store, _ id: Int64?) -> String {
  store.folders.first { $0.id == id }.map { "\($0.emoji) \($0.title)" } ?? "?"
}

/// A row: the chat's title, and the folder it would go to underneath (as Mail shows the sender over the subject).
struct SuggestionListRow: View {
  let store: Store
  let item: SuggestionItem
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

  var body: some View {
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
struct SimilarSearchNote: View {
  let store: Store
  let search: SimilarSearch

  var body: some View {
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

/// The detail column for "Suggestions": the selected row's chat as it is, with the decision bar pinned above it.
struct SuggestionReview: View {
  let store: Store
  @Binding var inspector: InspectorTarget?
  @State private var sheet: FolderSheetMode?

  var body: some View {
    let picked = store.reviewPicked
    Group {
      if picked.count > 1 {
        SuggestionsSelectedView(store: store, batch: SuggestionBatch(picked))
      } else if let item = picked.first {
        VStack(spacing: 0) {
          DecisionBar(store: store, item: item, newFolder: { sheet = newFolderMode(item) })
          Divider()
          if let id = item.chatId, let chat = store.chat(id) {
            ChatView(store: store, chat: chat, inspector: $inspector, previewOnly: true).id("review-\(id)")
              .onAppear { TextDiagnostics.shared.noteAndCheck("suggestion review shows chat \(id)") }
          } else {
            MergePreview(store: store, suggestion: item.suggestion)
          }
        }
      } else {
        SuggestionsExplainer()
      }
    }
    .sheet(item: $sheet) { mode in FolderSheet(store: store, mode: mode) }
    .modifier(SuggestionSelectionHandler(store: store, sheet: $sheet))
  }

  /// The sheet starts with a name and an emoji: a new-folder suggestion's own, else the chat's emoji.
  private func newFolderMode(_ item: SuggestionItem) -> FolderSheetMode {
    if item.kind == .create { return .review(item, name: item.suggestion.title, emoji: item.suggestion.emoji.isEmpty ? "📁" : item.suggestion.emoji) }
    let e = item.chatId.flatMap { store.chat($0)?.avatar.emoji } ?? ""
    return .review(item, name: "", emoji: e.isEmpty ? "📁" : e)
  }
}

/// "Suggested: 📁 Folder 1"  [Add] [Choose Another Folder ▾] [Dismiss] [New Folder…]
struct DecisionBar: View {
  let store: Store
  let item: SuggestionItem
  let newFolder: () -> Void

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

  var body: some View {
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
struct MergePreview: View {
  let store: Store
  let suggestion: FolderSuggestion

  var body: some View {
    let from = store.folders.first { $0.id == suggestion.fromId }
    let into = store.folders.first { $0.id == suggestion.intoId }
    ContentUnavailableView {
      Label("Merge Folders", systemImage: "arrow.triangle.merge")
    } description: {
      Text("\(folderName(store, suggestion.fromId)) (\(from?.chatIds.count ?? 0) chats) goes into \(folderName(store, suggestion.intoId)) (\(into?.chatIds.count ?? 0) chats). Its chats stay in their other folders.")
    }
  }
}

/// The detail column for "Suggestions" with nothing selected: how folders come about.
struct SuggestionsExplainer: View {
  var body: some View {
    ContentUnavailableView {
      Label("Folders Sort Themselves", systemImage: "sparkles")
    } description: {
      Text("""
        Суслик puts your chats into folders as they change, and a chat can be in several. \
        When it is not sure, it asks here first.

        Your own changes always win: folders you make, rename or reorder, and chats you add \
        or take out stay as you left them.
        """)
    } actions: {
      Button("New Folder…") { NotificationCenter.default.post(name: .suslikNewFolder, object: nil) }
    }
  }
}
