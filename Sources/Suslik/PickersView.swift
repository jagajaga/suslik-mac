import SwiftUI
import SuslikKit
import SuslikUI

// feature: chat.forward
/// Pick chats: where to forward a message, or which chats a new "chat about these" should know.
struct ChatPickerSheet: View {
  let store: Store
  let title: String
  let subtitle: String?
  let action: String
  var minimum = 1
  var maximum = 10
  var initial: Set<Int64> = []
  var excluded: Set<Int64> = []
  /// A "New Chat" row first (forwarding): picking it makes a chat and sends there.
  var newChat: (() -> Void)?
  let done: ([Int64]) -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var selected: Set<Int64> = []
  @State private var search = ""

  private var chats: [Chat] {
    let q = search.trimmingCharacters(in: .whitespaces).lowercased()
    return store.chats.filter { !excluded.contains($0.id) && !$0.readOnly && (q.isEmpty || $0.displayTitle.lowercased().contains(q)) }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      VStack(alignment: .leading, spacing: 3) {
        Text(title).font(.title3.weight(.semibold))
        if let subtitle { Text(subtitle).foregroundStyle(.secondary).lineLimit(2) }
      }
      TextField("Search chats", text: $search).textFieldStyle(.roundedBorder)
      List {
        if let newChat {
          Button { newChat(); dismiss() } label: {
            HStack(spacing: 10) {
              Image(systemName: "plus.circle.fill").font(.title3).foregroundStyle(Color.accentColor)
              Image(systemName: "square.and.pencil").frame(width: 28, height: 28).foregroundStyle(.secondary)
              Text("New Chat").lineLimit(1)
              Spacer()
            }
            .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
        }
        ForEach(chats) { c in row(c) }
      }
      .listStyle(.inset)
      .clipShape(RoundedRectangle(cornerRadius: 10))
      HStack {
        Text(selected.isEmpty ? (minimum > 1 ? String(localized: "Pick \(minimum) or more") : String(localized: "Pick a chat")) : String(localized: "\(selected.count) selected"))
          .foregroundStyle(.secondary)
        Spacer()
        Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
        Button(action) { done(store.chats.map(\.id).filter(selected.contains)); dismiss() }
          .buttonStyle(.glassProminent)
          .keyboardShortcut(.defaultAction)
          .disabled(selected.count < minimum)
      }
    }
    .padding(20)
    .frame(width: 440, height: 520)
    .onAppear { selected = initial }
  }

  private func row(_ c: Chat) -> some View {
        Button { toggle(c.id) } label: {
          HStack(spacing: 10) {
            Image(systemName: selected.contains(c.id) ? "checkmark.circle.fill" : "circle")
              .font(.title3).foregroundStyle(selected.contains(c.id) ? Color.accentColor : .secondary)
            AvatarView(avatar: c.avatar, title: c.displayTitle, size: 28)
            Text(c.displayTitle).lineLimit(1)
            Spacer()
          }
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!selected.contains(c.id) && selected.count >= maximum)
  }

  private func toggle(_ id: Int64) {
    if selected.contains(id) { selected.remove(id) } else if selected.count < maximum { selected.insert(id) }
  }
}

// feature: chat.favourites, chats.sync.pins_favourites
/// Starred messages, newest star first; picking one opens its chat at that message.
struct FavouritesList: View {
  let store: Store
  @Binding var selection: String?
  @State private var search = ""
  @FocusState private var searchFocused: Bool

  private var visible: [Favourite] {
    let q = search.trimmingCharacters(in: .whitespaces)
    guard !q.isEmpty else { return store.favourites }
    return store.favourites.filter { f in
      f.message.text.localizedCaseInsensitiveContains(q) || f.chatTitle.localizedCaseInsensitiveContains(q)
        || f.message.attachments.contains { $0.name.localizedCaseInsensitiveContains(q) }
    }
  }

  var body: some View {
    List(selection: $selection) {
      ForEach(visible) { f in
        VStack(alignment: .leading, spacing: 4) {
          HStack(spacing: 6) {
            if let c = store.chat(f.chatId) { AvatarView(avatar: c.avatar, title: c.displayTitle, size: 18) }
            Text(f.chatTitle).font(.subheadline.weight(.semibold)).lineLimit(1)
            Spacer()
            Text(Dates.short(f.message.date)).font(.caption).foregroundStyle(.secondary)
          }
          if let a = f.message.attachments.first {
            // The file's kind at a glance, as Mail marks attachments.
            Label {
              Text(f.message.attachments.count > 1 ? "\(a.name) +\(f.message.attachments.count - 1)" : a.name).lineLimit(1).truncationMode(.middle)
            } icon: {
              Image(systemName: FileThumbnail.symbol(kind: FavouritesList.kind(a.mimeType), name: a.name)).foregroundStyle(Color.accentColor)
            }
            .font(.caption)
          }
          if !f.message.text.isEmpty {
            Text(preview(f.message)).font(.callout).foregroundStyle(.secondary).lineLimit(3)
          }
        }
        .padding(.vertical, 4)
        .tag(f.id)
        .contextMenu {
          Button("Remove from Favourites") { Task { await store.setFavourite(f.message, false) } }
          Button("Copy") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(f.message.text, forType: .string) }
        }
      }
    }
    .listStyle(.sidebar)
    .overlay {
      if store.favourites.isEmpty {
        ContentUnavailableView("No favourites", systemImage: "star", description: Text("Right-click a message and choose Add to Favourites."))
      } else if visible.isEmpty {
        ContentUnavailableView.search(text: search)
      }
    }
    .searchable(text: $search, placement: .sidebar, prompt: "Search Favourites")
    .searchFocused($searchFocused)
    .onReceive(NotificationCenter.default.publisher(for: .suslikSearch)) { _ in searchFocused = true }
    .task {
      await store.loadFavourites()
      if selection == nil { selection = store.favourites.first?.id }  // like Mail: the newest one is open
    }
  }

  static func kind(_ mime: String) -> String {
    mime.hasPrefix("image/") ? "photo" : mime.hasPrefix("video/") ? "video" : mime.hasPrefix("audio/") ? "audio" : "document"
  }

  private func preview(_ m: Message) -> String {
    let text = Markdown.preview(m.text, limit: 220)
    let body = text.isEmpty ? (m.attachments.first.map { "📎 " + $0.name } ?? "") : text
    return m.fromBot ? body : String(localized: "You: \(body)")
  }
}
