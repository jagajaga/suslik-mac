import SwiftUI
import SuslikKit
import SuslikUI

// feature: chats.list
// iOS only: the iPhone's chat list is a SwiftUI List of the shared ChatRow with swipe actions (the Mac's is
// TGUIKit's AppKit table, Android's Telegram X's).
struct ChatsScreen: View {
  @Bindable var store: Store
  @Binding var path: [Int64]
  @State private var query = ""
  @State private var renaming: Chat?
  @State private var newTitle = ""
  @State private var deleting: Chat?
  /// The archived chats instead (feature: chats.archive).
  var archived = false

  private var shown: [Chat] {
    let q = query.trimmingCharacters(in: .whitespaces).lowercased()
    let all = archived ? store.archived : store.chats
    guard !q.isEmpty else { return all }
    return all.filter { $0.displayTitle.lowercased().contains(q) || ($0.lastMessage?.text.lowercased().contains(q) ?? false) }
  }

  // feature: chats.actions
  /// The chat's menu (touch and hold): as the Mac's and Android's.
  @ViewBuilder private func menu(_ chat: Chat) -> some View {
    let unread = chat.unreadCount > 0 || chat.markedUnread
    Button { Task { await store.setPinned(chat.id, !chat.pinned) } } label: {
      chat.pinned ? Label("Unpin", systemImage: "pin.slash") : Label("Pin", systemImage: "pin")
    }
    Button { Task { await store.setUnread(chat.id, !unread) } } label: {
      unread ? Label("Mark as Read", systemImage: "envelope.open") : Label("Mark as Unread", systemImage: "envelope.badge")
    }
    Button { Task { await store.setMuted(chat.id, !chat.muted) } } label: {
      chat.muted ? Label("Unmute", systemImage: "bell") : Label("Mute", systemImage: "bell.slash")
    }
    Button { newTitle = chat.title; renaming = chat } label: { Label("Rename…", systemImage: "pencil") }
    Button { Task { await store.setArchived(chat.id, !chat.archived) } } label: {
      chat.archived ? Label("Unarchive", systemImage: "tray.and.arrow.up") : Label("Archive", systemImage: "archivebox")
    }
    Divider()
    Button(role: .destructive) { deleting = chat } label: { Label("Delete…", systemImage: "trash") }
  }

  var body: some View {
    ScrollViewReader { proxy in
    List {
      ForEach(shown) { chat in
        NavigationLink(value: chat.id) {
          ChatRow(chat: chat, typing: store.typing.contains(chat.id), thinking: store.isThinking(chat.id),
                  background: store.isWorkingInBackground(chat.id), draft: store.drafts[chat.id].flatMap { $0.isEmpty ? nil : $0 })
        }
        .swipeActions(edge: .leading) {
          // feature: chats.actions
          Button {
            Task { await store.setUnread(chat.id, !(chat.unreadCount > 0 || chat.markedUnread)) }
          } label: {
            chat.unreadCount > 0 || chat.markedUnread ? Label("Read", systemImage: "envelope.open") : Label("Unread", systemImage: "envelope.badge")
          }
          .tint(.blue)
        }
        .contextMenu { menu(chat) }
        .swipeActions(edge: .trailing) {
          Button { Task { await store.setArchived(chat.id, !archived) } } label: {
            archived ? Label("Unarchive", systemImage: "tray.and.arrow.up") : Label("Archive", systemImage: "archivebox")
          }
          .tint(.gray)
          Button { Task { await store.setPinned(chat.id, !chat.pinned) } } label: {
            chat.pinned ? Label("Unpin", systemImage: "pin.slash") : Label("Pin", systemImage: "pin")
          }
          .tint(.orange)
        }
      }
      if !archived && !store.archived.isEmpty && query.isEmpty {
        NavigationLink {
          ChatsScreen(store: store, path: $path, archived: true)
        } label: {
          Label("Archived Chats (\(store.archived.count))", systemImage: "archivebox").foregroundStyle(.secondary)
        }
      }
    }
    .listStyle(.plain)
    // Rows scrolled under the bars are veiled, not read through their glass; the last one rests clear above the tab bar.
    .scrollEdgeEffectStyle(.hard, for: .all)
    .task {
      guard PhoneLaunch.current.scrollEnd, !archived else { return }
      for _ in 0..<50 where store.chats.isEmpty { try? await Task.sleep(for: .milliseconds(100)) }
      try? await Task.sleep(for: .milliseconds(300))
      if let last = shown.last { proxy.scrollTo(last.id, anchor: .bottom) }
    }
    .overlay {
      if store.chats.isEmpty && store.lastError == nil && query.isEmpty && !archived {
        ProgressView()
      } else if shown.isEmpty {
        ContentUnavailableView.search(text: query)
      }
    }
    .searchable(text: $query, prompt: Text("Search chats"))
    .navigationTitle(archived ? String(localized: "Archived Chats") : String(localized: "Chats"))
    .alert("Rename Chat", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
      TextField("Name", text: $newTitle)
      Button("Cancel", role: .cancel) { renaming = nil }
      Button("Rename") {
        if let c = renaming {
          switch Store.renameIntent(newTitle) {
          case .title(let t): Task { await store.rename(c.id, to: t) }
          case .automatic: Task { await store.autoRename([c.id]) }
          }
        }
        renaming = nil
      }
    } message: { Text("Leave it empty and Suslik names it from the conversation.") }
    .confirmationDialog("Delete this chat?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
      Button("Delete", role: .destructive) { if let c = deleting { Task { await store.deleteChat(c.id) } }; deleting = nil }
    } message: { Text("It is deleted on every device.") }
    .toolbar {
      if !archived { ToolbarItem(placement: .topBarTrailing) {
        // feature: chats.new
        Button { Task { if let c = await store.newChat() { path = [c.id] } } } label: { Image(systemName: "square.and.pencil") }
          .accessibilityLabel("New Chat")
      } }
    }
    }
    .refreshable { await store.refresh() }
    .onChange(of: store.chats.isEmpty, initial: true) { _, empty in
      if !empty { DispatchQueue.main.async { LaunchTiming.firstContent() } }
    }
  }
}
