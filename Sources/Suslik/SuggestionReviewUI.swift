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
          DecisionBar(store: store, item: item, newFolder: { sheet = .reviewing(item, store: store) })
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
