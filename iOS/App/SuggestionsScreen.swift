import SwiftUI
import SuslikKit
import SuslikUI

// feature: chats.folders.suggestions.review, chats.folders.similar, chats.folders.suggestions.multiselect
// iOS only: the iPhone's Suggestions page, a sheet from the chat list (the Mac's is a place in its sidebar with a list
// column and a detail column, keyboard and drag). Its parts are the Mac's (SuslikUI's SuggestionListRow,
// SimilarSearchNote, DecisionBar, MergePreview, SuggestionsActionButtons, FolderSheet) and so are its rules (the
// Store's reviewItems, decide, choose, findSimilar): a row per chat, swipe to add or dismiss, a row opens its decision
// with the chat, Select decides several.
struct SuggestionsScreen: View {
  let store: Store
  /// Opens a chat in the chat list (the sheet closes).
  let openChat: (Int64) -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var path: [String] = []
  @State private var selecting = false
  @State private var chosen: Set<String> = []
  @State private var sheet: FolderSheetMode?
  @State private var dismissing: [SuggestionItem]?

  private var chosenItems: [SuggestionItem] { store.reviewItems.filter { chosen.contains($0.id) } }

  var body: some View {
    NavigationStack(path: $path) {
      List(selection: $chosen) {
        ForEach(store.reviewItems) { item in
          NavigationLink(value: item.id) { SuggestionListRow(store: store, item: item) }
            .swipeActions(edge: .leading) {
              Button(acceptTitle(item)) { Task { await store.decide(item, accept: true) } }.tint(.green)
            }
            .swipeActions(edge: .trailing) {
              Button("Dismiss", role: .destructive) { Task { await store.decide(item, accept: false) } }
            }
        }
      }
      .listStyle(.plain)
      .environment(\.editMode, .constant(selecting ? .active : .inactive))
      .safeAreaInset(edge: .top, spacing: 0) {
        if let search = store.similarSearch { SimilarSearchNote(store: store, search: search) }
      }
      .overlay {
        if store.reviewItems.isEmpty, store.similarSearch?.state != .searching {
          ContentUnavailableView("No Suggestions", systemImage: "sparkles",
                                 description: Text("Суслик has nothing to ask about your folders right now."))
        }
      }
      .navigationTitle(selecting ? String(localized: "\(chosen.count) Selected") : String(localized: "Suggestions"))
      .navigationBarTitleDisplayMode(.inline)
      .navigationDestination(for: String.self) { id in
        SuggestionDecisionScreen(store: store, id: id, newFolder: { sheet = $0 }) { chat in dismiss(); openChat(chat) }
      }
      .toolbar {
        if selecting {
          ToolbarItem(placement: .cancellationAction) { Button("Cancel") { selecting = false } }
          ToolbarItemGroup(placement: .bottomBar) {
            let batch = SuggestionBatch(chosenItems)
            Button("Accept All") { act(SuggestionsAction(items: batch.items, kind: .accept)) }.disabled(batch.count == 0)
            Spacer()
            Menu { SuggestionsActionButtons(store: store, batch: batch) } label: { Label("Actions", systemImage: "ellipsis.circle") }
              .disabled(batch.count == 0)
          }
        } else {
          ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
          ToolbarItem(placement: .primaryAction) { Button("Select") { selecting = true }.disabled(store.reviewItems.isEmpty) }
        }
      }
      .onChange(of: selecting) { _, on in if !on { chosen = [] } }
      .onReceive(NotificationCenter.default.publisher(for: .suslikSuggestionsAction)) { n in
        guard let a = n.object as? SuggestionsAction, !a.items.isEmpty else { return }
        act(a)
      }
      .confirmationDialog(dismissing.map { String(localized: "Dismiss \($0.count) suggestions?") } ?? "",
                          isPresented: Binding(get: { dismissing != nil }, set: { if !$0 { dismissing = nil } }),
                          titleVisibility: .visible, presenting: dismissing) { items in
        Button("Dismiss", role: .destructive) { selecting = false; Task { await store.decide(items, .dismiss) } }
        Button("Cancel", role: .cancel) {}
      } message: { _ in
        Text("Суслик will not suggest these again.")
      }
      .sheet(item: $sheet) { mode in FolderSheet(store: store, mode: mode) }
      .alert("Could not change the folders", isPresented: Binding(get: { store.folderError != nil }, set: { if !$0 { store.folderError = nil } })) {
        Button("OK") { store.folderError = nil }
      } message: { Text(store.folderError ?? "") }
    }
  }

  /// Several decided together, as the Mac's SuggestionSelectionHandler: Dismiss asks first, New Folder asks for a name.
  private func act(_ a: SuggestionsAction) {
    switch a.kind {
    case .accept: selecting = false; Task { await store.decide(a.items, .accept) }
    case .move(let f): selecting = false; Task { await store.decide(a.items, .move(f)) }
    case .dismiss: dismissing = a.items
    case .newFolder:
      let movable = SuggestionBatch(a.items).movable
      guard !movable.isEmpty else { return }
      let e = movable.first?.chatId.flatMap { store.chat($0)?.avatar.emoji } ?? ""
      selecting = false
      sheet = .reviewBatch(movable, emoji: e.isEmpty ? "📁" : e)
    }
  }
}

// iOS only: one suggestion on the iPhone, its decision bar (the Mac's DecisionBar) over the chat it is about (the
// Mac shows the chat itself in its detail column; here its row, why, and Open Chat).
struct SuggestionDecisionScreen: View {
  let store: Store
  let id: String
  let newFolder: (FolderSheetMode) -> Void
  let openChat: (Int64) -> Void
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    Group {
      if let item = store.reviewItems.first(where: { $0.id == id }) {
        VStack(spacing: 0) {
          DecisionBar(store: store, item: item) { newFolder(.reviewing(item, store: store)) }
          Divider()
          if let chatId = item.chatId, let chat = store.chat(chatId) {
            List {
              Section {
                ChatRow(chat: chat, typing: false)
                Button("Open Chat", systemImage: "bubble.left.and.bubble.right") { openChat(chatId) }
              }
              if !item.reason.isEmpty { Section("Why") { Text(item.reason) } }
            }
          } else {
            MergePreview(store: store, suggestion: item.suggestion)
          }
        }
      } else {
        // Decided (here or on another device): back to the list.
        Color.clear.onAppear { dismiss() }
      }
    }
    .navigationTitle("Suggestion")
    .navigationBarTitleDisplayMode(.inline)
  }
}
