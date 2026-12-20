import SwiftUI
import SuslikKit
import SuslikUI

// feature: chats.list
// iOS only: the iPhone's chat list is a SwiftUI List of the shared ChatRow with swipe actions (the Mac's is
// TGUIKit's AppKit table, Android's Telegram X's).
struct ChatsScreen: View {
  @Bindable var store: Store
  @Binding var path: [Int64]
  /// `-screen chats-search` (the captures, feature: chats.search): the demo's chats and messages about "scale".
  @State private var query = PhoneLaunch.current.screen == "chats-search" ? "scale" : ""
  @State private var renaming: Chat?
  @State private var newTitle = ""
  @State private var deleting: Chat?
  /// The archived chats instead (feature: chats.archive).
  var archived = false
  /// The folder shown (nil: all chats), picked from the title's menu (feature: chats.folders).
  @State private var folderId: Int64? = PhoneLaunch.current.folder
  /// The folder whose Tidy up sheet is open (feature: chats.folders.tidy).
  @State private var tidying: TidyFolder?
  /// The chat organiser's review sheet is open (OrganiserViews.swift).
  @State private var reviewingOrganiser = false
  /// The server's message search for the query (GET /api/v1/search), newest first; nil while it is asked.
  /// feature: chats.search
  @State private var hits: [Message]?
  /// The folder sheet (SuslikUI's FolderSheet: New Folder with a chat), and the Folders page (feature: chats.folders.manage).
  @State private var folderSheet: FolderSheetMode?
  @State private var editingFolders = false
  /// The Suggestions page (feature: chats.folders.suggestions.review).
  @State private var reviewingSuggestions = PhoneLaunch.current.screen?.hasPrefix("suggestions") == true
  /// Select mode (feature: chats.multiselect): the chats ticked, acted on together; Delete asks first.
  @State private var selecting = PhoneLaunch.current.screen?.hasPrefix("chats-select") == true
  @State private var chosen: Set<Int64> = []
  @State private var deletingChosen: [Int64]?

  private var folder: Folder? { folderId.flatMap { id in store.folders.first { $0.id == id } } }

  private var title: String {
    if archived { return String(localized: "Archived Chats") }
    return folder.map { "\($0.emoji) \($0.title)" } ?? String(localized: "Chats")
  }

  // feature: chats.search
  private var shown: [Chat] {
    let q = query.trimmingCharacters(in: .whitespaces).lowercased()
    let all = archived ? store.archived : store.chats(inFolder: folder?.id)
    guard !q.isEmpty else { return all }
    return all.filter { $0.displayTitle.lowercased().contains(q) || ($0.lastMessage?.text.lowercased().contains(q) ?? false) }
  }

  /// The query as the server's search takes it: two letters at least (one finds everything), not in the archive.
  private var searchWords: String { Self.searchWords(query, archived: archived) }
  static func searchWords(_ query: String, archived: Bool) -> String {
    let q = query.trimmingCharacters(in: .whitespaces)
    return q.count >= 2 && !archived ? q : ""
  }

  // feature: chats.search
  /// A message the search found: its chat's picture and title, when, and the line around the words.
  private func hitRow(_ m: Message) -> some View {
    let chat = store.chat(m.chatId)
    return HStack(alignment: .top, spacing: 12) {
      if let chat { AvatarView(avatar: chat.avatar, title: chat.displayTitle, size: 40) }
      else { Image(systemName: "bubble.left").frame(width: 40, height: 40).foregroundStyle(.secondary) }
      VStack(alignment: .leading, spacing: 2) {
        HStack(alignment: .firstTextBaseline) {
          Text(chat?.displayTitle ?? String(localized: "Chat")).font(.subheadline.weight(.semibold)).lineLimit(1)
          Spacer(minLength: 4)
          Text(Dates.short(m.date)).font(.caption).foregroundStyle(.secondary)
        }
        Text((m.fromBot ? "" : String(localized: "You: ")) + Search.snippet(m.text, query: searchWords))
          .font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
      }
    }
    .padding(.vertical, 2)
    .contentShape(Rectangle())
  }

  /// The hit's chat, opened at the message (ChatScreen.focus).
  private func openHit(_ m: Message) {
    ChatScreen.focus[m.chatId] = m.id
    path = [m.chatId]
  }

  // feature: chats.actions
  /// The chat's menu (touch and hold): as the Mac's and Android's.
  @ViewBuilder private func menu(_ chat: Chat) -> some View {
    let unread = chat.unreadCount > 0 || chat.markedUnread
    // feature: chats.sync.pins_favourites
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
    // feature: chats.folders.manage
    // Its folders, ticked, and New Folder with This Chat…: the Mac's menu (SuslikUI's ChatFolderMenu).
    ChatFolderMenu(store: store, chat: chat, folderId: folder?.id)
    Button { Task { await store.setArchived(chat.id, !chat.archived) } } label: {
      chat.archived ? Label("Unarchive", systemImage: "tray.and.arrow.up") : Label("Archive", systemImage: "archivebox")
    }
    // The chat organiser never archives a chat kept visible.
    if store.organiser.enabled {
      Button { Task { await store.setKeepVisible(chat.id, !store.isKeptVisible(chat.id)) } } label: {
        store.isKeptVisible(chat.id) ? Label("Stop Keeping Visible", systemImage: "eye.slash") : Label("Keep Visible", systemImage: "eye")
      }
    }
    Button { chosen = [chat.id]; selecting = true } label: { Label("Select", systemImage: "checkmark.circle") }
    Divider()
    Button(role: .destructive) { deleting = chat } label: { Label("Delete…", systemImage: "trash") }
  }

  // feature: chats.pins.reorder
  /// Pinned chats moved in Select mode: the whole pinned order (PinOrder, the Mac's too), the same on every device.
  private func movePins(_ from: IndexSet, _ to: Int) {
    guard let order = PinOrder.moved(shown.map(\.id), pinned: store.pinnedOrder, from: from, to: to) else { return }
    Task { await store.reorderPins(order) }
  }

  /// A chat's row in the list, with its swipe actions and menu (split out of `body`: one expression the type checker can
  /// read in time).
  @ViewBuilder private func listRow(_ chat: Chat) -> some View {
    NavigationLink(value: chat.id) {
      // feature: chat.background_work
      // The row says when its chat works in the background (no live cards in the chat on the iPhone).
      ChatRow(chat: chat, typing: store.typing.contains(chat.id), thinking: store.isThinking(chat.id),
              background: store.isWorkingInBackground(chat.id), draft: store.drafts[chat.id].flatMap { $0.isEmpty ? nil : $0 },
              combining: store.combiningText(chat), reason: archived ? store.organiserReason(chat.id) : nil)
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
    // feature: chats.pins.reorder
    // In Select mode a pinned chat has its handle: dragged among the pinned ones, the order is every device's.
    .moveDisabled(!chat.pinned)
  }

  /// Moving rows: the pinned chats in Select mode, in the whole list (no search, not the archive); else none.
  private var pinMove: ((IndexSet, Int) -> Void)? {
    guard selecting, !archived, query.isEmpty else { return nil }
    return { from, to in movePins(from, to) }
  }

  /// The chats ticked, in the list's order.
  private var selection: ChatSelection { ChatSelection(shown.filter { chosen.contains($0.id) }) }

  var body: some View {
    ScrollViewReader { proxy in
    List(selection: $chosen) {
      // feature: chats.folders.shortcuts
      // The folders as a strip of tabs over the chats (Android's folder strip): one tap switches.
      if !archived, !selecting, query.isEmpty, !store.folders.isEmpty {
        FolderStrip(folders: store.folders, folderId: $folderId)
          .listRowSeparator(.hidden)
          .listRowInsets(EdgeInsets())
      }
      // feature: chats.folders.rebuild
      // Re-sort Chats with AI running, or how it ended; Review… opens the Suggestions page.
      if !archived, !selecting, query.isEmpty, store.foldersRebuild != nil {
        FoldersRebuildBanner(store: store) { reviewingSuggestions = true }
          .listRowSeparator(.hidden)
          .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
      }
      if !archived, !selecting, query.isEmpty, folder == nil, store.session.userId == nil || store.session.userId == 1, let client = store.backend as? GatewayClient {
        AgentsEntry(client: client, store: store) { id in path = [id] }
      }
      // feature: chats.organiser
      // The chat organiser above all the chats: its preview to review, then the last run's note with Undo.
      if !archived, query.isEmpty, folder == nil, let card = store.organiserCard {
        OrganiserEntry(store: store, card: card) { reviewingOrganiser = true }
          .listRowSeparator(.hidden)
          .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
      }
      // feature: chats.folders.suggestions.review
      // Above all the chats, as the Mac's sidebar has its Suggestions place: how many there are to go through.
      if !archived, !selecting, query.isEmpty, folder == nil, store.reviewCount > 0 {
        Button { reviewingSuggestions = true } label: {
          HStack {
            Label("Folder Suggestions", systemImage: "sparkles")
            Spacer()
            Text("\(store.reviewCount)").monospacedDigit().foregroundStyle(.secondary)
            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
          }
        }
        .tint(.primary)
      }
      // feature: chats.folders.suggestions
      // What Суслик suggests about this folder, with Accept and Dismiss (the Mac's banner, SuslikUI).
      if !archived, query.isEmpty, let f = folder?.id {
        ForEach(store.suggestions(about: f)) { s in
          FolderSuggestionBanner(store: store, suggestion: s)
            .listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
        }
      }
      // feature: chats.folders.tidy
      // Groups of similar chats in this folder (from the kept view: offline too), on the folder suggestions' banner; while
      // combines run (feature: chats.folders.tidy.background), what they say, above any list but the archive.
      if !archived, query.isEmpty, let entry = store.tidyEntry(in: folder?.id) {
        TidyEntry(entry: entry) { tidying = TidyFolder(id: entry.folderId) }
          .listRowSeparator(.hidden)
          .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
      }
      ForEach(shown) { chat in listRow(chat) }
      .onMove(perform: pinMove)
      // feature: chats.search
      // Every message on the server with the words, under the chats whose titles or last messages have them: a tap opens
      // the chat at the message (Android's and the Mac's search find them too).
      if !searchWords.isEmpty, let hits, !hits.isEmpty {
        Section {
          ForEach(hits, id: \.self) { m in
            Button { openHit(m) } label: { hitRow(m) }
              .buttonStyle(.plain)
          }
        } header: {
          Text("Messages").font(.subheadline.weight(.semibold))
        }
      }
      // feature: chats.archive
      if !archived && !store.archived.isEmpty && query.isEmpty {
        NavigationLink {
          ChatsScreen(store: store, path: $path, archived: true)
        } label: {
          Label("Archived Chats (\(store.archived.count))", systemImage: "archivebox").foregroundStyle(.secondary)
        }
      }
    }
    .listStyle(.plain)
    // feature: chats.multiselect
    // Select: a tick on each row, the actions in the bottom bar (the Mac's menu of them, SuslikUI's ChatsActionButtons).
    .environment(\.editMode, .constant(selecting ? .active : .inactive))
    .onChange(of: selecting) { _, on in if !on { chosen = [] } }
    .onReceive(NotificationCenter.default.publisher(for: .suslikChatsAction)) { n in
      guard selecting, let a = n.object as? ChatsAction, !a.ids.isEmpty else { return }
      act(a)
    }
    .confirmationDialog(deletingChosen.map { String(localized: "Delete \($0.count) chats?") } ?? "",
                        isPresented: Binding(get: { deletingChosen != nil }, set: { if !$0 { deletingChosen = nil } }),
                        titleVisibility: .visible, presenting: deletingChosen) { ids in
      Button(String(localized: "Delete \(ids.count) Chats"), role: .destructive) {
        selecting = false
        Task { await ChatsAction(ids: ids, kind: .delete).perform(on: store) }
      }
      Button("Cancel", role: .cancel) {}
    } message: { _ in
      Text("The chats and their messages are deleted on all your devices. This cannot be undone.")
    }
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
        if !searchWords.isEmpty && hits == nil { ProgressView() }
        else if hits?.isEmpty ?? true { ContentUnavailableView.search(text: query) }
      }
    }
    .searchable(text: $query, prompt: Text("Search chats and messages"))
    // feature: chats.search
    // The server's search a moment after he stops typing (each key would ask it again); the chats above answer at once.
    .task(id: searchWords) {
      let q = searchWords
      hits = nil
      guard !q.isEmpty else { return }
      try? await Task.sleep(for: .milliseconds(300))
      guard !Task.isCancelled else { return }
      let found = (try? await store.backend.search(query: q, chatId: nil, limit: 50)) ?? []
      guard !Task.isCancelled else { return }
      hits = found.filter { !$0.text.isEmpty }
    }
    .navigationTitle(title)
    .sheet(isPresented: $reviewingOrganiser) { OrganiserReview(store: store) { reviewingOrganiser = false } }
    .sheet(item: $folderSheet) { mode in FolderSheet(store: store, mode: mode) { f in folderId = f.id } }
    .sheet(isPresented: $editingFolders) {
      FoldersScreen(store: store, show: { folderId = $0 }) { f in
        // Find Similar Chats: its finds on top of the Suggestions page (the Mac's way), to go through one by one.
        // The Folders sheet goes down first: one sheet at a time.
        editingFolders = false
        Task { _ = await store.findSimilar(folderId: f) }
        Task { try? await Task.sleep(for: .milliseconds(600)); reviewingSuggestions = true }
      }
    }
    .sheet(isPresented: $reviewingSuggestions) { SuggestionsScreen(store: store) { path = [$0] } }
    .onReceive(NotificationCenter.default.publisher(for: .suslikNewFolder)) { n in
      guard !archived else { return }
      folderSheet = .new(chatIds: n.object as? [Int64] ?? [])
    }
    // feature: chats.tidy_now
    // Tidy Chats Now's sheet, and "Archived N chats" with Undo over the list's foot after its Archive.
    .tidyNowSheet(store)
    .overlay(alignment: .bottom) {
      if !archived { TidyNowUndoNotice(store: store, maxWidth: .infinity).padding(.horizontal, 16).padding(.bottom, 12) }
    }
    .sheet(item: $tidying) { t in
      TidySheet(store: store, folderId: t.id, close: { tidying = nil }) { path = [$0] }
    }
    .task { await pressForCaptures() }
    .task { if !archived { await ChatListPhoneCaptures.run(store) } }
    // feature: chats.auto_rename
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
      if selecting { selectToolbar } else { listToolbar }
    }
    .navigationBarBackButtonHidden(selecting)
    }
    .refreshable { await store.refresh() }
    .onChange(of: store.chats.isEmpty, initial: true) { _, empty in
      if !empty { DispatchQueue.main.async { LaunchTiming.firstContent() } }
    }
  }

  // feature: chats.multiselect, chats.merge
  /// While selecting: Cancel and Select All at the top; New Chat About These and the other actions at the bottom.
  @ToolbarContentBuilder private var selectToolbar: some ToolbarContent {
    ToolbarItem(placement: .topBarLeading) { Button("Cancel") { selecting = false } }
    ToolbarItem(placement: .principal) {
      Text(chosen.isEmpty ? String(localized: "Select Chats") : String(localized: "\(chosen.count) Selected")).font(.headline)
    }
    ToolbarItem(placement: .topBarTrailing) {
      Button(chosen.count == shown.count ? "Deselect All" : "Select All") {
        chosen = chosen.count == shown.count ? [] : Set(shown.map(\.id))
      }
    }
    ToolbarItemGroup(placement: .bottomBar) {
      let sel = selection
      let merge = ChatsActionItem.merge(sel)
      Button { act(ChatsAction(ids: sel.ids, kind: .merge)) } label: { Label(merge.title, systemImage: merge.icon).labelStyle(.titleAndIcon) }
        .disabled(!merge.enabled)
        .accessibilityHint(merge.help ?? "")
      Spacer()
      Menu { ChatsActionButtons(store: store, selection: sel) } label: { Label("Actions", systemImage: "ellipsis.circle") }
        .disabled(sel.count == 0)
        .accessibilityIdentifier("chats-selection-menu")
    }
  }

  /// One action on the chats ticked: as the Mac does them (ChatsAction.perform), then out of Select mode; a merge opens
  /// the new chat, Delete asks first, New Folder opens its sheet with them.
  private func act(_ a: ChatsAction) {
    switch a.kind {
    case .delete: deletingChosen = a.ids
    case .newFolder: selecting = false; folderSheet = .new(chatIds: a.ids)
    case .merge:
      selecting = false
      Task { if let c = await a.perform(on: store) { path = [c.id] } }
    default:
      selecting = false
      Task { await a.perform(on: store) }
    }
  }

  @ToolbarContentBuilder private var listToolbar: some ToolbarContent {
      // feature: chats.folders, chats.folders.shortcuts
      // The title is the folder's; this menu picks another (a title menu shows no mark on a large title: nothing said
      // it could be tapped).
      if !archived { ToolbarItem(placement: .topBarTrailing) {
        Menu {
          Picker("Folder", selection: $folderId) {
            Label("All Chats", systemImage: "bubble.left.and.bubble.right").tag(Int64?.none)
            ForEach(store.folders) { f in Text("\(f.emoji) \(f.title)").tag(Int64?.some(f.id)) }
          }
          // feature: chats.folders.manage
          Section {
            Button("New Folder…", systemImage: "folder.badge.plus") { folderSheet = .new(chatIds: []) }
            if !store.folders.isEmpty { Button("Edit Folders…", systemImage: "pencil") { editingFolders = true } }
            // feature: chats.folders.suggestions.review
            Button(store.reviewCount > 0 ? String(localized: "Suggestions (\(store.reviewCount))") : String(localized: "Suggestions"),
                   systemImage: "sparkles") { reviewingSuggestions = true }
            // feature: chats.folders.rebuild
            FoldersRebuildButton(store: store)
          }
        } label: { Image(systemName: "folder") }
          .accessibilityLabel("Folder")
      } }
      // feature: chats.tidy_now, chats.multiselect
      // The list's ⋯ menu: Select Chats, and Tidy Chats Now on a server with the organiser.
      ToolbarItem(placement: .topBarTrailing) {
        Menu {
          Button("Select Chats", systemImage: "checkmark.circle") { selecting = true }.disabled(shown.isEmpty)
          if !archived, store.organiser.enabled {
            Button("Tidy Chats Now", systemImage: "archivebox") { store.tidyChatsNow() }
          }
        } label: { Image(systemName: "ellipsis.circle") }
          .accessibilityLabel("More")
          .accessibilityIdentifier("chat-list-menu")
      }
      if !archived { ToolbarItem(placement: .topBarTrailing) {
        // feature: chats.new
        // Started in a folder: the chat goes into it, and its first message is matched against the folder's recent chats
        // (feature: chats.tidy.hint).
        Button { Task { if let c = await store.newChat(folderId: folder?.id) { path = [c.id] } } } label: { Image(systemName: "square.and.pencil") }
          .accessibilityLabel("New Chat")
      } }
  }

  /// The captures' Tidy up screens (`-screen tidy…`, `-folder <id>`): the sheet open, then its buttons pressed as a
  /// finger would (TidySheet's suslikTidyPress).
  private func pressForCaptures() async {
    // The chat organiser's captures (`-screen organiser`, `organiser-archiving`, `organiser-failed`, `organiser-note`):
    // its review sheet open; Archive pressed with the week plan unticked and the demo's archiving held, so "Archiving 2
    // chats…" stays (both chats already gone from the list); the job stopped after one chat (the other back, why); or
    // the note left once the demo archived both.
    // Tidy Chats Now's captures (`-screen tidy-now`, `tidy-now-looking`, `tidy-now-empty`, `tidy-now-undo`): the sheet
    // with the demo's chats (one kept), still looking, with nothing to tidy, or "Archived N chats" after Archive.
    if !archived, let screen = PhoneLaunch.current.screen, screen.hasPrefix("tidy-now") {
      for _ in 0..<50 where !store.organiser.enabled { try? await Task.sleep(for: .milliseconds(100)) }
      let demo = store.backend as? DemoBackend
      switch screen {
      case "tidy-now-looking": await demo?.holdOrganiserTidy(true); store.tidyChatsNow()
      case "tidy-now-empty":
        // Gentle, and what it would offer kept visible: nothing left to tidy.
        await store.setOrganiserLevel("gentle")
        for id in [102, 105, 110] as [Int64] { await store.setKeepVisible(id, true) }
        store.tidyChatsNow()
      case "tidy-now-undo":
        await demo?.holdOrganiser(true)
        await store.tidyChatsNow()?.value
        store.closeTidyNow()
        store.approveOrganiser(exclude: [105])
      default: store.tidyChatsNow()
      }
      return
    }
    if !archived, let screen = PhoneLaunch.current.screen, screen.hasPrefix("organiser") {
      for _ in 0..<50 where store.organiserCard == nil { try? await Task.sleep(for: .milliseconds(100)) }
      if screen == "organiser" { reviewingOrganiser = true; return }
      // The folder part: beside the chats, alone, and done (the note with Undo).
      if screen.hasPrefix("organiser-folders") {
        await (store.backend as? DemoBackend)?.offerFolders(only: screen != "organiser-folders")
        for _ in 0..<50 where store.organiser.preview?.folders == nil { try? await Task.sleep(for: .milliseconds(100)) }
        if screen == "organiser-folders-done" { store.approveOrganiser(exclude: [], folders: true) }
        else { reviewingOrganiser = true }
        return
      }
      if screen == "organiser-archiving" { await (store.backend as? DemoBackend)?.holdOrganiser(true) }
      // The job stops after its first chat: the other one back in the list, why, and Try again.
      if screen == "organiser-failed" { await (store.backend as? DemoBackend)?.failOrganiser(true) }
      store.approveOrganiser(exclude: [105])
      return
    }
    guard !archived, let screen = PhoneLaunch.current.screen, screen.hasPrefix("tidy"), let f = PhoneLaunch.current.folder else { return }
    for _ in 0..<50 where store.tidyGroups(in: f).isEmpty { try? await Task.sleep(for: .milliseconds(100)) }
    tidying = TidyFolder(id: f)
    let group = store.tidyGroups(in: f).first?.id ?? 0
    func press(_ what: String, _ seconds: Double) async {
      try? await Task.sleep(for: .seconds(seconds))
      NotificationCenter.default.post(name: .suslikTidyPress, object: what)
    }
    switch screen {
    case "tidy-confirm": await press("combine:\(group)", 1.5)
    // Scrolled to the end of the groups: Combine All stays pinned over them.
    case "tidy-scrolled": await press("scroll-end", 2.0)
    // Combine All and the background combines (their rows, the sheet closed, done, Retry, Undo, Open).
    case "tidy-all-confirm": await press("combine-all", 1.5)
    case "tidy-combining": await press("combine-all", 1.5); await press("confirm-all", 1.0)
    case "tidy-closed":
      await press("combine-all", 1.5); await press("confirm-all", 1.0)
      try? await Task.sleep(for: .seconds(1))
      tidying = nil
    case "tidy-done": await press("combine-all", 1.5); await press("confirm-all", 1.0)
    case "tidy-retry": await press("combine-all", 1.5); await press("confirm-all", 1.0); await press("retry:4", 15)
    case "tidy-undo": await press("combine-all", 1.5); await press("confirm-all", 1.0); await press("undo-group:\(group)", 15)
    case "tidy-combined": await press("combine-all", 1.5); await press("confirm-all", 1.0); await press("open:\(group)", 15)
    case "tidy-offline":
      await (store.backend as? DemoBackend)?.setUnreachable(true)
      await press("combine:\(group)", 1.5)
    default: break
    }
  }
}
