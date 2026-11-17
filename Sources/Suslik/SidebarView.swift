import SwiftUI
import SuslikKit

// feature: chats.list
/// The chats of the selected folder, newest first, with search.
struct SidebarView: View {
  let store: Store
  /// The chat in the detail column: the one clicked last.
  @Binding var selection: Int64?
  /// Every chat selected (⌘-click, ⇧-click, ⌘A); two or more are acted on together. feature: chats.multiselect
  @Binding var chosen: Set<Int64>
  @Binding var place: Place
  @Binding var search: String
  @FocusState private var searchFocused: Bool
  /// Messages that match the search, from every chat (Mail's "Messages" results under the mailboxes).
  @State private var found: SearchModel?

  private var query: String { search.trimmingCharacters(in: .whitespaces) }

  private var visible: [Chat] {
    let list = place == .archive ? store.archived : store.chats(inFolder: place.folderId)
    let q = query.lowercased()
    guard !q.isEmpty else { return list }
    return list.filter { $0.displayTitle.lowercased().contains(q) || ($0.lastMessage?.text.lowercased().contains(q) ?? false) }
  }

  private var hits: [Message] { query.isEmpty || found?.query != query ? [] : found?.results ?? [] }

  var body: some View {
    VStack(spacing: 0) {
      List(selection: $chosen) {
        if let f = place.folderId, search.isEmpty {
          let pending = store.suggestions(about: f)
          if !pending.isEmpty {
            Section {
              ForEach(pending) { s in FolderSuggestionBanner(store: store, suggestion: s) }
            }
          }
        }
        if !query.isEmpty {
          // The list filters chats; everything else (people, meetings, files, notes...) is the ⌘K search's.
          // feature: search.universal
          Button { SearchPalette.shared.show(store: store, query: query) } label: {
            Label("Search everything for “\(query)”", systemImage: "sparkle.magnifyingglass")
          }
          .buttonStyle(.plain)
          .foregroundStyle(Color.accentColor)
          .help("People, meetings, files, notes and more (⌘K)")
        }
        Section {
          ForEach(visible) { chat in
            ChatRow(chat: chat, typing: store.typing.contains(chat.id), thinking: store.activities[chat.id]?.active == true,
                    background: store.isWorkingInBackground(chat.id),
                    draft: selection == chat.id ? nil : store.drafts[chat.id]).tag(chat.id)
              // Drag a chat onto a folder in the first column to put it there.
              .draggable(chat.dragURL) {
                Label { Text(chat.displayTitle) } icon: { AvatarView(avatar: chat.avatar, title: chat.displayTitle, size: 20) }
                  .padding(6)
              }
          }
        } header: {
          if !query.isEmpty && !visible.isEmpty { Text("Chats") }
        }
        if !hits.isEmpty {
          Section("Messages") {
            // By chat and message: two chats' messages can share a number (the demo's do), and a list keyed by the
            // number alone drew the first of them twice (Looks run 43946103820, 22-search).
            ForEach(hits, id: \.hitKey) { m in
              MessageHitRow(message: m, chat: store.chat(m.chatId), query: query)
                .onTapGesture { NotificationCenter.default.post(name: .suslikShow, object: "found:\(m.chatId):\(m.id)") }
            }
          }
        }
      }
      .listStyle(.sidebar)
      // Finder's rule: a right-click on a selected row acts on the whole selection, on another row on that row alone.
      .contextMenu(forSelectionType: Int64.self) { ids in
        if ids.count > 1 {
          ChatsActionButtons(store: store, selection: ChatSelection(visible.filter { ids.contains($0.id) }))
        } else if let id = ids.first, let chat = store.chat(id) {
          ChatActionButtons(chat: chat)
          Divider()
          ChatFolderMenu(store: store, chat: chat, folderId: place.folderId)
          Divider()
          Button("Chat About This and Others…") { NotificationCenter.default.post(name: .suslikMerge, object: chat.id) }
          Button("Files in This Chat") { NotificationCenter.default.post(name: .suslikChatFiles, object: chat.id) }
        }
      }
      // ⌫ archives the selected chats, as Mail's ⌫ moves a message out of the inbox (owner, 2026-11-17). Nothing is lost:
      // they are in Archive. In Archive itself ⌫ does nothing (deleting stays ⌘⌫, which asks first).
      // Space renames the selected chat (Finder's Return); with several selected, Суслик names each from its
      // conversation (owner, 2026-11-17).
      .onKeyPress(.space) {
        let ids = visible.filter { chosen.contains($0.id) }.map(\.id)
        if ids.count > 1 { ChatsAction(ids: ids, kind: .autoRename).post(); return .handled }
        guard let id = selection else { return .ignored }
        ChatAction(chatId: id, kind: .rename).post()
        return .handled
      }
      .onDeleteCommand {
        guard let ids = SidebarView.archiveOnDelete(place: place, chosen: visible.filter { chosen.contains($0.id) }.map(\.id),
                                                    selection: selection) else { return }
        if ids.count > 1 { ChatsAction(ids: ids, kind: .archive).post() } else { ChatAction(chatId: ids[0], kind: .archive).post() }
      }
      .onChange(of: chosen) { old, new in
        // The detail column follows the chat clicked last (⌘-click adds one), or the first still selected.
        let added = new.subtracting(old)
        if new.isEmpty { selection = nil }
        else if added.count == 1 { selection = added.first }
        else if selection.map({ !new.contains($0) }) ?? true { selection = visible.first { new.contains($0.id) }?.id ?? new.first }
      }
      .onChange(of: selection, initial: true) { _, id in
        // Picked elsewhere (a link, a notification, New Chat, the next chat after a delete): that chat alone.
        if let id { if !chosen.contains(id) { chosen = [id] } } else if !chosen.isEmpty { chosen = [] }
      }
      .overlay {
        if visible.isEmpty && hits.isEmpty {
          if !query.isEmpty && found?.loading == true { ProgressView() }
          else {
            ContentUnavailableView(search.isEmpty ? (place == .archive ? "No archived chats" : "No chats here") : "Nothing found",
                                   systemImage: search.isEmpty ? (place == .archive ? "archivebox" : "tray") : "magnifyingglass")
          }
        }
      }
    }
    .task(id: query) {
      if found == nil { found = SearchModel(backend: store.backend) }
      guard !query.isEmpty else { await found?.run(""); return }
      try? await Task.sleep(nanoseconds: 250_000_000)
      guard !Task.isCancelled else { return }
      await found?.run(query)
    }
    .searchable(text: $search, placement: .sidebar, prompt: "Search Chats")  // short: the longer "chats and messages" was cut in the field at 900 wide
    .searchFocused($searchFocused)
    .onReceive(NotificationCenter.default.publisher(for: .suslikSearch)) { _ in searchFocused = true }
  }
}

private extension Message {
  var hitKey: String { "\(chatId):\(id)" }
}

// feature: chats.folders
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
        FolderRow(title: String(localized: "All Chats"), icon: "bubble.left.and.bubble.right", emoji: nil, unread: store.unread(inFolder: nil)).tag(Place.all)
        FolderRow(title: String(localized: "Archive"), icon: "archivebox", emoji: nil, unread: 0).tag(Place.archive)
        FolderRow(title: String(localized: "Favourites"), icon: "star", emoji: nil, unread: 0).tag(Place.favourites)
        FolderRow(title: String(localized: "Files"), icon: "folder", emoji: nil, unread: 0).tag(Place.files)
        // The number is the rows of the Suggestions page (a suggestion about several chats is a row per chat).
        if store.reviewCount > 0 || place == .suggestions {
          FolderRow(title: String(localized: "Suggestions"), icon: "sparkles", emoji: nil, unread: store.reviewCount).tag(Place.suggestions)
            .help("Folder changes Суслик suggests")
        }
      }
      SectionPlaces()
      Section {
        ForEach(store.folders) { f in
          FolderRow(title: f.title, icon: nil, emoji: f.emoji, unread: store.unread(inFolder: f.id), dropTarget: dropTarget == f.id)
            .tag(Place.folder(f.id))
            .dropDestination(for: URL.self) { urls, _ in
              // A chat from the chat list is added; a row from Suggestions is answered too (Store.drop).
              let ids = urls.compactMap { if case .chat(let id, _)? = SuslikLink($0) { id } else { nil } }
              guard !ids.isEmpty else { return false }
              Task { await store.drop(urls, onFolder: f.id) }
              return true
            } isTargeted: { on in
              if on { dropTarget = f.id } else if dropTarget == f.id { dropTarget = nil }
            }
            .contextMenu {
              Button("Rename…") { sheet = .edit(f, emojiFirst: false) }
              Button("Change Emoji…") { sheet = .edit(f, emojiFirst: true) }
              Divider()
              Button("Find Similar Chats") {
                // Its finds come up on top of Suggestions, to go through with each chat open.
                place = .suggestions
                Task { _ = await store.findSimilar(folderId: f.id); store.pick(Set(store.reviewItems.prefix(1).map(\.id))) }
              }
              .disabled(f.id <= 0)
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
  /// Work going on in this place (voices being named): a small spinner at the row's end, as Mail shows a mailbox it
  /// is busy with, and what it does as the row's tooltip.
  var busy: String? = nil

  // A sidebar label as in Mail: the system tints the symbol with the accent colour and draws the count.
  var body: some View {
    row
    .badge(unread)
    // A chat dragged over the folder: an accent outline around the row, as Finder and Mail mark the drop target.
    .listRowBackground(
      dropTarget ? RoundedRectangle(cornerRadius: 7).fill(Color.accentColor.opacity(0.18))
        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Color.accentColor, lineWidth: 2))
        .padding(.horizontal, 10) : nil
    )
  }

  @ViewBuilder private var row: some View {
    let label = Label {
      Text(title).lineLimit(1)
    } icon: {
      if let emoji, !emoji.isEmpty { Text(emoji) } else if let icon { Image(systemName: icon) }
    }
    if let busy {
      HStack(spacing: 6) {
        label
        Spacer(minLength: 0)
        ProgressView().controlSize(.small)
      }
      .help(busy)
    } else {
      label
    }
  }
}

// feature: chats.list
struct ChatRow: View {
  let chat: Chat
  let typing: Bool
  var thinking = false
  /// The bot runs a task in the background for this chat (feature: chat.background_work).
  var background = false
  /// What he has typed here and not sent (shown as Mail shows a draft, in red).
  var draft: ChatDraft? = nil

  private var unread: Bool { chat.unreadCount > 0 || chat.markedUnread }

  var body: some View {
    HStack(spacing: 6) {
      // Unread as in Mail and Messages: a dot before the row (grey when muted), not a count bubble.
      Circle().fill(unread ? (chat.muted ? Color.secondary : Color.accentColor) : Color.clear)
        .frame(width: 8, height: 8)
        .accessibilityLabel(unread ? String(localized: "Unread") : "")
      AvatarView(avatar: chat.avatar, title: chat.displayTitle, size: 40)
        .padding(.trailing, 4)
      VStack(alignment: .leading, spacing: 2) {
        HStack {
          Text(chat.displayTitle).font(.headline.weight(unread ? .bold : .semibold)).lineLimit(1)
          // feature: chats.telegram
          if chat.isTelegram {
            Image(systemName: "paperplane.fill").font(.caption2).foregroundStyle(.secondary)
              .help("A Telegram chat").accessibilityLabel("Telegram")
          }
          if chat.muted { Image(systemName: "bell.slash.fill").font(.caption2).foregroundStyle(.secondary) }
          if chat.pinned {
            Image(systemName: "pin.fill").font(.caption2).foregroundStyle(.secondary).help("Pinned").accessibilityLabel("Pinned")
          }
          Spacer(minLength: 4)
          Text(Dates.short(chat.updatedAt)).font(.caption).foregroundStyle(.secondary)
        }
        HStack(alignment: .top) {
          Group {
            if thinking { Text("thinking…").foregroundStyle(Color.accentColor) }
            else if typing { Text("typing…").foregroundStyle(Color.accentColor) }
            else if background { Text("working in background…").foregroundStyle(Color.accentColor) }
            else if let draft { Text("Draft: ").foregroundStyle(.red) + Text(draft.preview).foregroundStyle(.secondary) }
            else { previewText.foregroundStyle(.secondary) }
          }
          .font(.subheadline).lineLimit(2)
          Spacer(minLength: 0)
        }
      }
    }
    .padding(.vertical, 4)
  }

  /// The last message: "You: " for his own, a photo or file symbol before one with attachments.
  private var previewText: Text {
    guard let m = chat.lastMessage else { return Text("") }
    var t = Text(m.fromBot ? "" : "You: ")
    if let a = m.attachments.first {
      let photos = m.attachments.allSatisfy(\.isImage)
      t = t + Text(Image(systemName: photos ? "photo" : "doc")) + Text(" ")
      if m.text.isEmpty {
        let n = m.attachments.count
        return t + Text(photos ? String(localized: "\(n) photos") : (n == 1 ? a.name : String(localized: "\(n) files")))
      }
    }
    return t + Text(Markdown.preview(m.text))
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

extension SidebarView {
  /// The chats ⌫ archives: the selection (several, or the one open), never from Archive itself.
  static func archiveOnDelete(place: Place, chosen: [Int64], selection: Int64?) -> [Int64]? {
    guard place != .archive else { return nil }
    if chosen.count > 1 { return chosen }
    return selection.map { [$0] }
  }
}
