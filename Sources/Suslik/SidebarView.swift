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

  var body: some View {
    HStack(spacing: 8) {
      if let emoji, !emoji.isEmpty { Text(emoji).frame(width: 20) }
      else if let icon { Image(systemName: icon).foregroundStyle(Color.suslikGreen).frame(width: 20) }
      Text(title).lineLimit(1)
      Spacer(minLength: 4)
      if unread > 0 { Text("\(unread)").font(.callout).monospacedDigit().foregroundStyle(.secondary) }
    }
  }
}

struct ChatRow: View {
  let chat: Chat
  let typing: Bool

  var body: some View {
    HStack(spacing: 10) {
      AvatarView(avatar: chat.avatar, title: chat.displayTitle, size: 40)
      VStack(alignment: .leading, spacing: 2) {
        HStack {
          Text(chat.displayTitle).font(.headline).lineLimit(1)
          if chat.muted { Image(systemName: "bell.slash.fill").font(.caption2).foregroundStyle(.secondary) }
          Spacer(minLength: 4)
          Text(Dates.short(chat.updatedAt)).font(.caption).foregroundStyle(.secondary)
        }
        HStack(alignment: .top) {
          Group {
            if typing { Text("typing…").foregroundStyle(Color.suslikGreen) }
            else { Text(preview).foregroundStyle(.secondary) }
          }
          .font(.subheadline).lineLimit(2)
          Spacer(minLength: 4)
          if chat.unreadCount > 0 || chat.markedUnread {
            Text(chat.unreadCount > 0 ? "\(chat.unreadCount)" : " ")
              .font(.caption2.weight(.bold)).foregroundStyle(.white)
              .padding(.horizontal, 6).padding(.vertical, 2)
              .background(Capsule().fill(chat.muted ? Color.gray : Color.suslikGreen))
          }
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
