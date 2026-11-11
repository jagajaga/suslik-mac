import SwiftUI
import SuslikKit

/// Folders as a row of glass chips (All first, unread counts), a search field, then the chats.
struct SidebarView: View {
  let store: Store
  @Binding var selection: Int64?
  @Binding var folder: Int64?
  @Binding var search: String
  @FocusState private var searchFocused: Bool

  private var visible: [Chat] {
    let list = store.chats(inFolder: folder)
    let q = search.trimmingCharacters(in: .whitespaces).lowercased()
    guard !q.isEmpty else { return list }
    return list.filter { $0.displayTitle.lowercased().contains(q) || ($0.lastMessage?.text.lowercased().contains(q) ?? false) }
  }

  var body: some View {
    VStack(spacing: 0) {
      if !store.folders.isEmpty {
        ScrollView(.horizontal, showsIndicators: false) {
          GlassEffectContainer(spacing: 6) {
            HStack(spacing: 6) {
              FolderChip(title: "All", emoji: nil, unread: store.unread(inFolder: nil), selected: folder == nil) { folder = nil }
              ForEach(store.folders) { f in
                FolderChip(title: f.title, emoji: f.emoji, unread: store.unread(inFolder: f.id), selected: folder == f.id) { folder = f.id }
              }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
          }
        }
        .scrollIndicators(.never)
        // The strip scrolls: fade its ends instead of cutting a chip at the sidebar's edge.
        .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.03),
                                     .init(color: .black, location: 0.9), .init(color: .clear, location: 1)],
                             startPoint: .leading, endPoint: .trailing))
      }
      List(selection: $selection) {
        ForEach(visible) { chat in
          ChatRow(chat: chat, typing: store.typing.contains(chat.id)).tag(chat.id)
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
    .onReceive(NotificationCenter.default.publisher(for: .suslikFolder)) { n in
      guard let i = n.object as? Int else { return }
      folder = i == 0 ? nil : store.folders.indices.contains(i - 1) ? store.folders[i - 1].id : folder
    }
  }
}

struct FolderChip: View {
  let title: String
  let emoji: String?
  let unread: Int
  let selected: Bool
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      HStack(spacing: 5) {
        if let emoji, !emoji.isEmpty { Text(emoji) }
        Text(title).fontWeight(selected ? .semibold : .regular)
        if unread > 0 {
          Text("\(unread)").font(.caption2.weight(.bold)).foregroundStyle(.white)
            .padding(.horizontal, 5).padding(.vertical, 1)
            .background(Capsule().fill(Color.suslikGreen))
        }
      }
      .padding(.horizontal, 10).padding(.vertical, 5)
    }
    .buttonStyle(.plain)
    .glassEffect(selected ? .regular.tint(Color.suslikGreen.opacity(0.35)).interactive() : .regular.interactive(), in: .capsule)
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
