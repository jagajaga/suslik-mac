import SwiftUI
import SuslikKit

/// The chats of the selected folder, newest first, with search.
struct SidebarView: View {
  let store: Store
  @Binding var selection: Int64?
  @Binding var place: Place
  @Binding var search: String
  @FocusState private var searchFocused: Bool

  private var visible: [Chat] {
    let list = store.chats(inFolder: place.folderId)
    let q = search.trimmingCharacters(in: .whitespaces).lowercased()
    guard !q.isEmpty else { return list }
    return list.filter { $0.displayTitle.lowercased().contains(q) || ($0.lastMessage?.text.lowercased().contains(q) ?? false) }
  }

  var body: some View {
    VStack(spacing: 0) {
      List(selection: $selection) {
        if let f = place.folderId, search.isEmpty {
          let pending = store.suggestions(about: f)
          if !pending.isEmpty {
            Section {
              ForEach(pending) { s in FolderSuggestionBanner(store: store, suggestion: s) }
            }
          }
        }
        ForEach(visible) { chat in
          ChatRow(chat: chat, typing: store.typing.contains(chat.id)).tag(chat.id)
            // Drag a chat onto a folder in the first column to put it there.
            .draggable(chat.dragURL) {
              Label { Text(chat.displayTitle) } icon: { AvatarView(avatar: chat.avatar, title: chat.displayTitle, size: 20) }
                .padding(6)
            }
            .contextMenu {
              ChatFolderMenu(store: store, chat: chat, folderId: place.folderId)
              Divider()
              Button("Chat About This and Others…") { NotificationCenter.default.post(name: .suslikMerge, object: chat.id) }
              Button("Files in This Chat") { NotificationCenter.default.post(name: .suslikChatFiles, object: chat.id) }
            }
        }
      }
      .listStyle(.sidebar)
      .overlay {
        if visible.isEmpty {
          ContentUnavailableView(search.isEmpty ? "No chats here" : "Nothing found", systemImage: search.isEmpty ? "tray" : "magnifyingglass")
        }
      }
    }
    .searchable(text: $search, placement: .sidebar, prompt: "Search chats")
    .searchFocused($searchFocused)
    .onReceive(NotificationCenter.default.publisher(for: .suslikSearch)) { _ in searchFocused = true }
  }
}

/// The first column: All chats, Favourites, Files, the AI's suggestions, then the folders, each with its emoji and
/// unread count. Folders are made with + (or File > New Folder), renamed and deleted from their context menu, dragged
/// to reorder, and take chats dropped on them, as Mail's and Finder's sidebars do.
struct FoldersView: View {
  let store: Store
  @Binding var place: Place
  @State private var sheet: FolderSheetMode?
  @State private var deleting: Folder?
  /// The folder a chat is being dragged over (highlighted as Finder highlights a drop target).
  @State private var dropTarget: Int64?
  @State private var headerHovered = false

  var body: some View {
    List(selection: Binding<Place?>(get: { place }, set: { if let p = $0 { place = p } })) {
      Section {
        FolderRow(title: "All Chats", icon: "bubble.left.and.bubble.right", emoji: nil, unread: store.unread(inFolder: nil)).tag(Place.all)
        FolderRow(title: "Favourites", icon: "star", emoji: nil, unread: 0).tag(Place.favourites)
        FolderRow(title: "Files", icon: "folder", emoji: nil, unread: 0).tag(Place.files)
        if !store.suggestions.isEmpty || place == .suggestions {
          FolderRow(title: "Suggestions", icon: "sparkles", emoji: nil, unread: store.suggestions.count).tag(Place.suggestions)
            .help("Folder changes Суслик suggests")
        }
      }
      Section {
        ForEach(store.folders) { f in
          FolderRow(title: f.title, icon: nil, emoji: f.emoji, unread: store.unread(inFolder: f.id), dropTarget: dropTarget == f.id)
            .tag(Place.folder(f.id))
            .dropDestination(for: URL.self) { urls, _ in
              let ids = urls.compactMap { if case .chat(let id) = SuslikLink($0) { id } else { nil } }
              guard !ids.isEmpty else { return false }
              Task { await store.add(ids, to: f.id) }
              return true
            } isTargeted: { on in
              if on { dropTarget = f.id } else if dropTarget == f.id { dropTarget = nil }
            }
            .contextMenu {
              Button("Rename…") { sheet = .edit(f, emojiFirst: false) }
              Button("Change Emoji…") { sheet = .edit(f, emojiFirst: true) }
              Divider()
              Button("New Folder…") { sheet = .new(chatIds: []) }
              Divider()
              Button("Delete Folder…", role: .destructive) { deleting = f }
            }
        }
        .onMove { from, to in Task { await store.moveFolders(from: from, to: to) } }
      } header: {
        // Mail's sidebar section: the + shows while the pointer is over the header.
        HStack {
          Text("Folders")
          Spacer()
          Button { sheet = .new(chatIds: []) } label: { Image(systemName: "plus") }
            .buttonStyle(.borderless)
            .help("New folder (⌥⌘N)")
            .opacity(headerHovered ? 1 : 0)
            .accessibilityLabel("New Folder")
        }
        .contentShape(Rectangle())
        .onHover { headerHovered = $0 }
      }
    }
    .listStyle(.sidebar)
    // Notes' sidebar: New Folder at the foot of the column, always there.
    .safeAreaInset(edge: .bottom, spacing: 0) {
      HStack {
        Button { sheet = .new(chatIds: []) } label: { Label("New Folder", systemImage: "plus.circle") }
          .buttonStyle(.borderless)
          .foregroundStyle(.secondary)
          .help("New folder (⌥⌘N)")
        Spacer()
      }
      .padding(.horizontal, 14).padding(.vertical, 10)
    }
    .sheet(item: $sheet) { mode in
      FolderSheet(store: store, mode: mode) { f in place = .folder(f.id) }
    }
    .confirmationDialog(deleting.map { "Delete \u{201C}\($0.title)\u{201D}?" } ?? "", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                        presenting: deleting) { f in
      Button("Delete Folder", role: .destructive) {
        if place == .folder(f.id) { place = .all }
        Task { await store.deleteFolder(f.id) }
      }
      Button("Cancel", role: .cancel) {}
    } message: { _ in
      Text("Its chats stay in All Chats and in their other folders.")
    }
    .alert("Could not change the folders", isPresented: Binding(get: { store.folderError != nil }, set: { if !$0 { store.folderError = nil } })) {
      Button("OK") { store.folderError = nil }
    } message: { Text(store.folderError ?? "") }
    .onReceive(NotificationCenter.default.publisher(for: .suslikNewFolder)) { n in sheet = .new(chatIds: n.object as? [Int64] ?? []) }
    .onReceive(NotificationCenter.default.publisher(for: .suslikShow)) { n in
      let target = n.object as? String ?? ""
      if target == "dismiss" { sheet = nil; deleting = nil; dropTarget = nil }
      // Screenshots: a drop target highlighted as it is while a chat is dragged over it.
      if target.hasPrefix("drop-preview:") { dropTarget = Int64(target.dropFirst("drop-preview:".count)) }
      if target.hasPrefix("delete-folder:"), let id = Int64(target.dropFirst("delete-folder:".count)) {
        deleting = store.folders.first { $0.id == id }
      }
    }
    .onChange(of: store.folders.map(\.id)) { _, ids in
      if let f = place.folderId, f > 0, !ids.contains(f) { place = .all }
    }
  }
}

struct FolderRow: View {
  let title: String
  let icon: String?
  let emoji: String?
  let unread: Int
  var dropTarget = false

  // A sidebar label as in Mail: the system tints the symbol with the accent colour and draws the count.
  var body: some View {
    Label {
      Text(title).lineLimit(1)
    } icon: {
      if let emoji, !emoji.isEmpty { Text(emoji) } else if let icon { Image(systemName: icon) }
    }
    .badge(unread)
    // A chat dragged over the folder: an accent outline around the row, as Finder and Mail mark the drop target.
    .listRowBackground(
      dropTarget ? RoundedRectangle(cornerRadius: 7).fill(Color.accentColor.opacity(0.18))
        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Color.accentColor, lineWidth: 2))
        .padding(.horizontal, 10) : nil
    )
  }
}

struct ChatRow: View {
  let chat: Chat
  let typing: Bool

  private var unread: Bool { chat.unreadCount > 0 || chat.markedUnread }

  var body: some View {
    HStack(spacing: 6) {
      // Unread as in Mail and Messages: a dot before the row (grey when muted), not a count bubble.
      Circle().fill(unread ? (chat.muted ? Color.secondary : Color.accentColor) : Color.clear)
        .frame(width: 8, height: 8)
        .accessibilityLabel(unread ? "Unread" : "")
      AvatarView(avatar: chat.avatar, title: chat.displayTitle, size: 40)
        .padding(.trailing, 4)
      VStack(alignment: .leading, spacing: 2) {
        HStack {
          Text(chat.displayTitle).font(.headline.weight(unread ? .bold : .semibold)).lineLimit(1)
          if chat.muted { Image(systemName: "bell.slash.fill").font(.caption2).foregroundStyle(.secondary) }
          Spacer(minLength: 4)
          Text(Dates.short(chat.updatedAt)).font(.caption).foregroundStyle(.secondary)
        }
        HStack(alignment: .top) {
          Group {
            if typing { Text("typing…").foregroundStyle(Color.accentColor) }
            else { Text(preview).foregroundStyle(.secondary) }
          }
          .font(.subheadline).lineLimit(2)
          Spacer(minLength: 0)
        }
      }
    }
    .padding(.vertical, 4)
  }

  private var preview: String {
    guard let m = chat.lastMessage else { return "" }
    let body = m.text.isEmpty ? (m.attachments.first.map { "📎 " + $0.name } ?? "") : Markdown.preview(m.text)
    return m.fromBot ? body : "You: " + body
  }
}

enum Dates {
  static func short(_ t: TimeInterval) -> String {
    guard t > 0 else { return "" }
    let d = Date(timeIntervalSince1970: t)
    let cal = Calendar.current
    if cal.isDateInToday(d) { return d.formatted(date: .omitted, time: .shortened) }
    if let days = cal.dateComponents([.day], from: d, to: Date()).day, days < 7 { return d.formatted(.dateTime.weekday(.abbreviated)) }
    return d.formatted(.dateTime.day().month(.abbreviated))
  }
}
