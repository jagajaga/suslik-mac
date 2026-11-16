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
        ForEach(visible) { chat in
          ChatRow(chat: chat, typing: store.typing.contains(chat.id)).tag(chat.id)
            .contextMenu {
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

/// The first column: All chats, Favourites, Files, then the AI-built folders, each with its emoji and unread count.
struct FoldersView: View {
  let store: Store
  @Binding var place: Place

  var body: some View {
    List(selection: Binding<Place?>(get: { place }, set: { if let p = $0 { place = p } })) {
      Section {
        FolderRow(title: "All Chats", icon: "bubble.left.and.bubble.right", emoji: nil, unread: store.unread(inFolder: nil)).tag(Place.all)
        FolderRow(title: "Favourites", icon: "star", emoji: nil, unread: 0).tag(Place.favourites)
        FolderRow(title: "Files", icon: "folder", emoji: nil, unread: 0).tag(Place.files)
      }
      if !store.folders.isEmpty {
        Section("Folders") {
          ForEach(store.folders) { f in
            FolderRow(title: f.title, icon: nil, emoji: f.emoji, unread: store.unread(inFolder: f.id)).tag(Place.folder(f.id))
          }
        }
      }
    }
    .listStyle(.sidebar)
  }
}

struct FolderRow: View {
  let title: String
  let icon: String?
  let emoji: String?
  let unread: Int

  // A sidebar label as in Mail: the system tints the symbol with the accent colour and draws the count.
  var body: some View {
    Label {
      Text(title).lineLimit(1)
    } icon: {
      if let emoji, !emoji.isEmpty { Text(emoji) } else if let icon { Image(systemName: icon) }
    }
    .badge(unread)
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
