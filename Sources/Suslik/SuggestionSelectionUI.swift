import SwiftUI
import SuslikKit
import SuslikUI

// feature: chats.folders.suggestions.multiselect
// Several suggestions selected in the list (⌘-click, ⇧-click, ⌘A), decided together as Mail acts on several messages:
// the list's context menu, the detail column ("7 Suggestions Selected" and its buttons), Return and ⌫, and a drag of
// the selection onto a folder.

/// The detail column while several suggestions are selected: how many, where Accept All sends them, and what else can
/// be done with them.
struct SuggestionsSelectedView: View {
  let store: Store
  let batch: SuggestionBatch

  var body: some View {
    let text = SuggestionsActionText(store: store, batch: batch)
    SelectionSummary(title: String(localized: "\(batch.count) Suggestions Selected"), lines: text.lines) {
      ForEach(batch.items.prefix(5)) { item in SuggestionStackIcon(store: store, item: item) }
    } actions: {
      VStack(spacing: 6) {
        Button { post(.accept) } label: { Label("Accept All", systemImage: "checkmark") }
          .buttonStyle(.borderedProminent).controlSize(.large)
          .help("Accept All (Return in the list)")
        Text("Each goes where Суслик suggests").font(.caption).foregroundStyle(.secondary)
      }
      .padding(.top, 4)
      // Side by side, or one under another where the column is narrow.
      ViewThatFits(in: .horizontal) {
        HStack(spacing: 8) { others(text) }
        VStack(spacing: 8) { others(text) }
      }
      if batch.folderLevel > 0 {
        // A mixed selection: the folder actions take the chats and leave the suggestions about folders (a merge).
        Text("Move to Folder and New Folder take the chats; suggestions about folders stay in the list.")
          .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
      }
    }
    .navigationTitle(String(localized: "\(batch.count) Suggestions Selected"))
  }

  /// Move to Folder ▸, New Folder with These…, Dismiss N….
  @ViewBuilder private func others(_ text: SuggestionsActionText) -> some View {
    SuggestionsFolderMenu(store: store, batch: batch)
      .menuStyle(.button).buttonStyle(.bordered).controlSize(.large).fixedSize()
    Button { post(.newFolder) } label: { Label("New Folder with These…", systemImage: "folder.badge.plus") }
      .buttonStyle(.bordered).controlSize(.large).fixedSize()
      .disabled(!text.canMove)
      .help(text.newFolderHelp)
    Button(role: .destructive) { post(.dismiss) } label: { Label(text.dismiss, systemImage: "xmark") }
      .buttonStyle(.bordered).controlSize(.large).fixedSize()
      .help("Dismiss (⌫ in the list)")
  }

  private func post(_ kind: SuggestionsAction.Kind) { SuggestionsAction(items: batch.items, kind: kind).post() }
}

/// A selected suggestion in the panel's stack: its chat's picture, or what it does to folders.
struct SuggestionStackIcon: View {
  let store: Store
  let item: SuggestionItem

  var body: some View {
    if let chat = item.chatId.flatMap({ store.chat($0) }) {
      AvatarView(avatar: chat.avatar, title: chat.displayTitle, size: 54).selectionStackIcon()
    } else {
      Image(systemName: item.kind == .merge ? "arrow.triangle.merge" : "sparkles")
        .font(.title2.weight(.medium)).foregroundStyle(.white)
        .frame(width: 54, height: 54)
        .background(Circle().fill(Color.accentColor.gradient))
        .selectionStackIcon()
    }
  }
}

/// What follows the pointer while a suggestion's chat is dragged to a folder: the chat, and how many go with it when
/// it is one of several selected (Finder's count on a dragged selection).
struct SuggestionDragPreview: View {
  let store: Store
  let item: SuggestionItem

  var body: some View {
    let picked = store.reviewPicked
    let n = picked.count > 1 && picked.contains { $0.id == item.id } ? SuggestionBatch(picked).movable.count : 1
    Label {
      Text(item.chatTitle.isEmpty ? String(localized: "Chat") : item.chatTitle)
    } icon: {
      if let chat = item.chatId.flatMap({ store.chat($0) }) { AvatarView(avatar: chat.avatar, title: chat.displayTitle, size: 20) }
    }
    .padding(6)
    .padding([.top, .trailing], n > 1 ? 9 : 0)
    .overlay(alignment: .topTrailing) {
      if n > 1 {
        Text(verbatim: "\(n)").font(.caption.weight(.bold)).monospacedDigit().foregroundStyle(.white)
          .padding(.horizontal, 6).padding(.vertical, 2)
          .background(Capsule().fill(.red))
      }
    }
  }
}

/// Carries out SuggestionsActions: optimistic changes in the Store, Dismiss after one confirmation naming the count,
/// New Folder after its name is typed.
struct SuggestionSelectionHandler: ViewModifier {
  let store: Store
  @Binding var sheet: FolderSheetMode?
  @State private var dismissing: [SuggestionItem]?

  func body(content: Content) -> some View {
    content
      .onReceive(NotificationCenter.default.publisher(for: .suslikSuggestionsAction)) { n in
        guard let a = n.object as? SuggestionsAction, !a.items.isEmpty else { return }
        switch a.kind {
        case .accept: Task { await store.decide(a.items, .accept) }
        case .move(let f): Task { await store.decide(a.items, .move(f)) }
        case .dismiss: dismissing = a.items
        case .newFolder:
          let movable = SuggestionBatch(a.items).movable
          guard !movable.isEmpty else { return }
          let e = movable.first?.chatId.flatMap { store.chat($0)?.avatar.emoji } ?? ""
          sheet = .reviewBatch(movable, emoji: e.isEmpty ? "📁" : e)
        }
      }
      .confirmationDialog(dismissing.map { String(localized: "Dismiss \($0.count) suggestions?") } ?? "",
                          isPresented: Binding(get: { dismissing != nil }, set: { if !$0 { dismissing = nil } }), presenting: dismissing) { items in
        Button("Dismiss", role: .destructive) { Task { await store.decide(items, .dismiss) } }
        Button("Cancel", role: .cancel) {}
      } message: { _ in
        Text("Суслик will not suggest these again.")
      }
      .onReceive(NotificationCenter.default.publisher(for: .suslikShow)) { n in if n.object as? String == "dismiss" { dismissing = nil } }
  }
}
