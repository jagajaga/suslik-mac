import SwiftUI
import SuslikKit
import SuslikUI

// feature: chats.folders.manage
// iOS only: the iPhone's folder list to manage them, a sheet from the chat list's folder menu, as iOS lists are edited
// (drag to reorder, swipe to delete, Edit). The Mac does the same in its sidebar's folder section (FoldersView), which
// is a column of its window, not a page. Both make and rename a folder with SuslikUI's FolderSheet and change the
// folders through the Store.
struct FoldersScreen: View {
  let store: Store
  /// Shows a folder in the chat list (a new one once the server has it, or one tapped here).
  let show: (Int64?) -> Void
  /// Find Similar Chats for a folder (feature: chats.folders.similar): the Suggestions page shows what it finds.
  var findSimilar: (Int64) -> Void = { _ in }
  @Environment(\.dismiss) private var dismiss
  @State private var sheet: FolderSheetMode?
  @State private var deleting: Folder?

  var body: some View {
    NavigationStack {
      List {
        Section {
          ForEach(store.folders) { f in
            Button { show(f.id); dismiss() } label: { row(f) }
              .tint(.primary)
              .swipeActions(edge: .trailing) {
                Button(role: .destructive) { deleting = f } label: { Label("Delete", systemImage: "trash") }
                Button { sheet = .edit(f, emojiFirst: false) } label: { Label("Rename", systemImage: "pencil") }.tint(.blue)
              }
              .contextMenu {
                Button("Rename…", systemImage: "pencil") { sheet = .edit(f, emojiFirst: false) }
                Button("Change Emoji…", systemImage: "face.smiling") { sheet = .edit(f, emojiFirst: true) }
                Divider()
                // feature: chats.folders.similar
                Button("Find Similar Chats", systemImage: "sparkles") { dismiss(); findSimilar(f.id) }.disabled(f.id <= 0)
                Divider()
                Button("Delete Folder…", systemImage: "trash", role: .destructive) { deleting = f }
              }
          }
          .onMove { from, to in Task { await store.moveFolders(from: from, to: to) } }
        } footer: {
          Text("Drag to change the order. A chat can be in several folders; deleting a folder keeps its chats.")
        }
      }
      .overlay {
        if store.folders.isEmpty {
          ContentUnavailableView("No Folders", systemImage: "folder", description: Text("Make one to keep chats together."))
        }
      }
      .navigationTitle("Folders")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { EditButton() }
        ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
        ToolbarItem(placement: .bottomBar) {
          Button { sheet = .new(chatIds: []) } label: { Label("New Folder", systemImage: "folder.badge.plus").labelStyle(.titleAndIcon) }
        }
      }
      .sheet(item: $sheet) { mode in FolderSheet(store: store, mode: mode) { f in show(f.id); dismiss() } }
      .confirmationDialog(deleting.map { String(localized: "Delete \u{201C}\($0.title)\u{201D}?") } ?? "",
                          isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                          titleVisibility: .visible, presenting: deleting) { f in
        Button("Delete Folder", role: .destructive) { Task { await store.deleteFolder(f.id) } }
        Button("Cancel", role: .cancel) {}
      } message: { _ in
        Text("Its chats stay in All Chats and in their other folders.")
      }
      .alert("Could not change the folders", isPresented: Binding(get: { store.folderError != nil }, set: { if !$0 { store.folderError = nil } })) {
        Button("OK") { store.folderError = nil }
      } message: { Text(store.folderError ?? "") }
    }
  }

  private func row(_ f: Folder) -> some View {
    HStack(spacing: 12) {
      Text(f.emoji.isEmpty ? "📁" : f.emoji).font(.title3).frame(width: 30)
      Text(f.title).lineLimit(1)
      Spacer(minLength: 8)
      Text("\(f.chatIds.count)").font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
    }
  }
}
