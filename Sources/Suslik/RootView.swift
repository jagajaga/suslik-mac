import SwiftUI
import SuslikKit
import SuslikUI

/// What the first column shows: chats (all, or one folder), the starred messages, every file, the AI's folder
/// suggestions, or one of the sections (Inbox, Meetings, People, Graphs, Memory, Notes, Map).
enum Place: Hashable {
  case all, folder(Int64), favourites, files, suggestions, archive
  case section(SectionPlace)

  var folderId: Int64? { if case .folder(let id) = self { id } else { nil } }
}

// feature: look.glass
/// Places · list · detail (the Mail layout: every folder visible with its count, nothing cut off).
struct RootView: View {
  let store: Store
  let signOut: () -> Void
  @State private var place: Place = .all
  /// When the window's "working · N min" was last worked out (feature: chat.background_work).
  @State private var subtitleClock = Date()
  @State private var selection: Int64?
  /// Every chat selected in the list (feature: chats.multiselect); `selection` is the one clicked last.
  @State private var chosen: Set<Int64> = []
  @State private var favourite: String?
  /// A message to scroll to in that chat ("Show in Chat" from Files).
  @State private var focus: (chat: Int64, message: Int64)?
  /// The toolbar field's search: its results fill the middle column, the one picked the detail. feature: search.universal
  @State private var finder: SearchPaletteModel
  @State private var columns: NavigationSplitViewVisibility = .all
  @State private var files: FilesModel
  @State private var forwarding: Forwarding?
  /// The chat being renamed (the Rename alert) and the name typed so far.
  @State private var renaming: Chat?
  @State private var newTitle = ""
  /// The chat waiting for Delete's confirmation.
  @State private var deleting: Chat?
  @State private var sections: Sections
  @State private var merging: Set<Int64>?
  /// The folder whose Tidy up sheet is open (feature: chats.folders.tidy).
  @State private var tidying: TidyFolder?
  @State private var inspector: InspectorTarget?
  /// The columns before the inspector made room for itself in a narrow window (restored when it closes).
  @State private var columnsBeforeInspector: NavigationSplitViewVisibility?
  @State private var windowWidth: CGFloat = 0
  /// What the inspector shows and the chat it was opened beside (another chat gets what is its own: `carried(to:)`).
  @State private var inspectorBeside: (target: InspectorTarget, chat: Int64)?
  @Environment(\.openWindow) private var openWindow
  /// What was asked for from outside this window, until a window takes it. feature: deeplinks
  private let requests: ShowRequests
  /// Whether this view's window is there (a closed one takes no request).
  @State private var presence = WindowPresence()

  init(store: Store, requests: ShowRequests = .shared, signOut: @escaping () -> Void) {
    self.store = store
    self.requests = requests
    self.signOut = signOut
    _files = State(initialValue: FilesModel(backend: store.backend))
    _sections = State(initialValue: Sections(store: store, requests: requests))
    let finder = SearchPaletteModel(backend: store.backend, presentation: .list)
    // The chats here (and the archived ones) at once, in the list's order.
    finder.localChats = { [store] q in LocalChatFind.items(store.chats + store.archived, query: q) }
    _finder = State(initialValue: finder)
  }

  var body: some View {
    events(actions(sheets(chrome(split))))
      // Also for the sheets and alerts above (they hang outside `chrome`): without the backend a chat's picture did
      // not load there, and Forward listed "Trip to Golvik" with its emoji beside the list's photo (9-forward).
      .environment(\.backend, store.backend)
      .focusedSceneValue(\.shownChat, shownChat)
      .focusedSceneValue(\.chosenChats, chosenChats)
      .modifier(ChatSelectionHandler(store: store, chosen: $chosen, selection: $selection, place: $place))
      .environment(sections)
      .task { await sections.loadInbox() }
      // Whether the server has circles: the Asks section and Settings ▸ Circles show only then (feature: asks.list).
      .task {
        await store.circles.loadState()
        // …and Suslik-to-Suslik: Settings ▸ Connected Susliks and Asks ▸ Asked by Me (feature: peers.pair)
        if store.circles.available == true { await store.peers.probe() }
      }
      // Graphs' place in the sidebar, and the Memory badge's answers (feature: memory.page): the import and the
      // connections every minute, data health every five.
      .task { await sections.followMemory() }
      .task(id: store.session.token) { await MemoryImportFeed.shared.follow(store.backend, account: store.session.token, sources: store.memorySources) }
      // A source turned on or off changes what data health says of its backup ("off", or behind): asked again at once.
      .onChange(of: MemoryImportFeed.shared.connections?.connections.map(\.history)) { old, _ in
        guard old != nil, sections.graphs.available == true else { return }
        Task { await sections.graphs.loadHealth(force: true) }
      }
      .onChange(of: store.live) { _, live in if live { Task { await sections.loadInbox() } } }
      .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { windowWidth = $0 }
      .onChange(of: inspector) { _, new in inspectorBeside = new.flatMap { t in shownChat.map { (t, $0.id) } } }
      .onChange(of: shownChat?.id) { _, id in
        // Another chat under the same inspector (not one opened together with it: a skill's notice, a link).
        guard let id, let chat = shownChat, let beside = inspectorBeside, beside.target == inspector, beside.chat != id else { return }
        let next = beside.target.carried(to: chat)
        inspectorBeside = (next, id)
        if next != inspector { inspector = next }
      }
      .onChange(of: inspector) { old, new in
        // A narrow window: the inspector would leave the chat a sliver, so the chat list steps aside while it is open
        // (as Notes does) and comes back when it closes.
        if new != nil, old == nil, windowWidth < 1100, columns != .detailOnly {
          columnsBeforeInspector = columns
          withAnimation { columns = .detailOnly }
        } else if new == nil, let before = columnsBeforeInspector {
          columnsBeforeInspector = nil
          withAnimation { columns = before }
        }
      }
  }

  private var split: some View {
    NavigationSplitView(columnVisibility: $columns) {
      FoldersView(store: store, place: $place)
        // 190 at least: "Предложения" with its count is cut at 170 (the width an open inspector squeezes it to).
        .navigationSplitViewColumnWidth(min: 190, ideal: 200, max: 260)
    } content: {
      Group {
        switch place {
        case .favourites: FavouritesList(store: store, selection: $favourite)
        case .files: FilesFilterList(store: store, model: files)
        case .suggestions: SuggestionsList(store: store)
        case .section(let s): SectionContent(place: s, sections: sections)
        default: SidebarView(store: store, selection: $selection, chosen: $chosen, place: $place, finder: finder)
        }
      }
      // feature: offline.cache
      // The one indicator of the window: how fresh what the place shows is (the list and the page beside it). Above
      // the Inbox's Mark All as Read bar.
      .freshness(onScreen, footer: Self.indicatorFooter(place))
      // feature: chats.tidy_now
      // The chat list's menu, over its column (as Mail's filter over its messages): always there, whatever the column
      // shows (a toolbar item that comes and goes sent AppKit into a constraint loop).
      .toolbar {
        ToolbarItem {
          Menu {
            TidyNowButton()
            // feature: chats.folders.rebuild
            FoldersRebuildButton(store: store)
          } label: { Label("Chat List", systemImage: "ellipsis.circle") }
            .help("Chat list actions")
            .accessibilityIdentifier("chat-list-menu")
        }
      }
      .navigationSplitViewColumnWidth(min: 240, ideal: 300, max: 400)
      .navigationTitle(placeTitle)
      .navigationSubtitle(windowSubtitle)
      // "working · 6 min" counts on while the chat on screen has a task in the background.
      .task(id: shownChat.flatMap { store.runningBackground($0.id).first?.id }) {
        while !Task.isCancelled, let chat = shownChat, !store.runningBackground(chat.id).isEmpty {
          subtitleClock = Date()
          try? await Task.sleep(nanoseconds: 15_000_000_000)
        }
      }
    } detail: {
      detail
        // One notice at a time: a late answer's "Chat ready · Open" in this window (feature: deeplinks), else a change
        // the server refused (put back), said once (feature: offline.cache). Inset as the message field is.
        .overlay(alignment: .bottom) { NoticeSlot(store: store, requests: requests, presence: presence).padding(.bottom, 64).padding(.horizontal, 20) }
        // The list column hidden (a narrow window with the inspector): the indicator at the top of the page instead.
        .freshness(columns == .detailOnly ? onScreen : [], alignment: .top)
        // The system's inspector (Notes, Pages, Xcode), on the detail column itself: it stays put while chats change
        // under it (an inspector on each chat view came and went with them, and its toolbar part crashed AppKit).
        .inspector(isPresented: Binding(get: { inspector != nil && shownChat != nil }, set: { if !$0 { inspector = nil } })) {
          Group {
            if let chat = shownChat, let target = inspector {
              InspectorPanel(store: store, chat: chat, target: target, inspector: $inspector).id(chat.id)
            }
          }
          .inspectorColumnWidth(min: 240, ideal: 300, max: 420)
        }
    }
  }

  /// What the place on screen shows from this Mac's copies (the window's one indicator speaks for them).
  private var onScreen: [Freshness] { Self.freshness(for: place, store: store, sections: sections, files: files) }

  // feature: offline.cache
  /// Each place's freshness: every place is here (FreshnessGuardTests).
  static func freshness(for place: Place, store: Store, sections: Sections, files: FilesModel) -> [Freshness] {
    switch place {
    case .all, .folder, .archive, .favourites, .suggestions: [store.chatsFreshness]
    case .files: [files.freshness]
    case .section(.memory): [MemoryImportFeed.shared.freshness] + sections.freshness(for: .memory)
    case .section(let s): sections.freshness(for: s)
    }
  }

  /// The height of a bar at the foot of the place's list the indicator stands above (the Inbox's Mark All as Read, the
  /// Meetings' Upload Recording…).
  static func indicatorFooter(_ place: Place) -> CGFloat { place == .section(.inbox) || place == .section(.meetings) ? 40 : 0 }

  private func chrome(_ v: some View) -> some View {
    v.environment(\.backend, store.backend)
    .toolbar {
      // feature: search.universal
      ToolbarItem {
        Button { SearchPalette.shared.show(store: store) } label: { Label("Search", systemImage: "magnifyingglass") }
          .help("Search everything (⌘K)")
      }
      ToolbarItem {
        // feature: chats.new
        Button { newChat() } label: { Label("New Chat", systemImage: "square.and.pencil") }
          .help("New chat (⌘N)")
      }
      // The chat's own buttons live here, always present and only disabled when they do not apply: toolbar items
      // that came and went with each chat view sent AppKit into an endless constraint-update loop (a crash).
      ToolbarItem {
        let meeting = shownChat?.meetingIds.first
        Button { if let meeting { inspector = inspector == .meeting(meeting) ? nil : .meeting(meeting) } } label: {
          Label("Meeting", systemImage: "person.2.wave.2")
        }
        .help(meeting == nil ? "This chat is not about a meeting" : "The meeting this chat is about")
        .disabled(meeting == nil)
      }
      ToolbarItem {
        Button { inspector = inspector == .files ? nil : .files } label: { Label("Files in This Chat", systemImage: "paperclip") }
          .help("Files in this chat")
          .disabled(shownChat == nil)
      }
      ToolbarItem {
        Button { inspector = inspector == nil ? .files : nil } label: { Label("Inspector", systemImage: "sidebar.trailing") }
          .help(inspector == nil ? "Show the inspector (⌥⌘I)" : "Hide the inspector (⌥⌘I)")
          .keyboardShortcut("i", modifiers: [.command, .option])
          .disabled(shownChat == nil)
      }
    }
  }

  private func sheets(_ v: some View) -> some View {
    v.meetingExport(sections)
    // feature: chats.tidy_now
    .tidyNowSheet(store)
    .sheet(item: $forwarding) { f in
      // The chat they are in is a target too (a copy at the end of it), and so is a new chat.
      ChatPickerSheet(store: store, title: String(localized: "Forward to…"),
                      subtitle: f.messages.count == 1 ? Markdown.preview(f.messages[0].text, limit: 120) : String(localized: "\(f.messages.count) messages"),
                      action: String(localized: "Forward"),
                      newChat: { Task { if let c = await store.forwardToNewChat(f.messages) { place = .all; finder.query = ""; selection = c.id } } }) { ids in
        store.forward(f.messages, to: ids)
      }
    }
    // feature: chats.folders.tidy
    .sheet(item: $tidying) { t in
      TidySheet(store: store, folderId: t.id, close: { tidying = nil }) { id in
        // The new chat is in the folder he combined from: shown there.
        place = .folder(t.id); finder.query = ""; open(id)
      }
      .environment(\.backend, store.backend)
    }
    .sheet(isPresented: Binding(get: { merging != nil }, set: { if !$0 { merging = nil } })) {
      ChatPickerSheet(store: store, title: String(localized: "Chat about these"),
                      subtitle: String(localized: "A new chat that has read the chats you pick (up to 10)."), action: String(localized: "Start Chat"),
                      minimum: 2, maximum: 10, initial: merging ?? []) { ids in
        Task { if let c = await store.merge(ids) { place = .all; selection = c.id } }
      }
    }
  }

  private func events(_ v: some View) -> some View {
    v.onReceive(NotificationCenter.default.publisher(for: .suslikNewChat)) { _ in newChat() }
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
      store.appActive = true
      store.checkLive()
    }
    .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)) { _ in store.checkLive() }
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in store.appActive = false }
    .onReceive(NotificationCenter.default.publisher(for: .suslikForward)) { n in
      if let m = n.object as? Message { forwarding = Forwarding(messages: [m]) }
      else if let list = n.object as? [Message], !list.isEmpty { forwarding = Forwarding(messages: list) }
    }
    .onReceive(NotificationCenter.default.publisher(for: .suslikMerge)) { n in merging = (n.object as? Int64).map { [$0] } ?? [] }
    .onReceive(NotificationCenter.default.publisher(for: .suslikChatFiles)) { n in
      if let id = n.object as? Int64 { showFiles(of: id) }
    }
    // feature: deeplinks
    // A request from outside the window: the one window it is for takes it, once. A plain post (a link or a menu item
    // in the window) is shown as before.
    .onReceive(requests.center.publisher(for: .suslikShow)) { n in
      if ShowRequests.isRequest(n) { showWaiting() } else { show(n.object as? String ?? "") }
    }
    .background(WindowPresenceReader(presence: presence, requests: requests))
    // Asked for while this window was opening, or before this account's window was made.
    .onChange(of: requests.waitingNumber, initial: true) { _, _ in showWaiting() }
    .onChange(of: presence.isThere, initial: true) { _, _ in showWaiting() }
    .onReceive(NotificationCenter.default.publisher(for: .suslikFolder)) { n in
      guard let i = n.object as? Int else { return }
      if i == 0 { place = .all } else if store.folders.indices.contains(i - 1) { place = .folder(store.folders[i - 1].id) }
    }
    .onAppear {
      // What waits for this window comes before its first chat.
      showWaiting()
      if selection == nil, !requests.waits(for: store) { selection = store.chats.first?.id }
      MainWindow.open = { openWindow(id: "main") }
    }
    // feature: app.badge
    .onChange(of: store.unreadChats.count, initial: true) { _, n in NSApp.dockTile.badgeLabel = n > 0 ? "\(n)" : nil }
    .onChange(of: store.chats.first?.id) { _, first in if selection == nil, !requests.waits(for: store) { selection = first } }
    // Searching inside a folder (or the Archive): its chats, and their messages, first. feature: search.universal
    .onChange(of: searchScope, initial: true) { _, ids in finder.scope = ids }
    .onChange(of: finder.selected) { _, _ in
      // A meeting found by a moment in its transcript opens there, as it does from the palette.
      guard let item = found, case .meeting(let id, _)? = item.link else { return }
      if let m = item.moment {
        sections.recordingTab = .transcript
        sections.meetingSeek = MeetingSeek(id: id, t: m.t)
      } else {
        sections.recordingTab = .summary
      }
    }
  }

  @ViewBuilder private var detail: some View {
    switch place {
    case .suggestions:
      // The selected suggestion's chat with the decision bar above it (owner: "when I press on a suggestion
      // I want to see that chat").
      SuggestionReview(store: store, inspector: $inspector)
    case .section(let s):
      SectionDetail(place: s, sections: sections)
    case .files:
      FilesBrowser(store: store, model: files)
        .navigationTitle("Files")
        .navigationSubtitle(files.chatId.flatMap { store.chat($0)?.displayTitle } ?? String(localized: "All chats"))
    case .favourites:
      if let id = favourite, let f = store.favourites.first(where: { $0.id == id }), let chat = store.chat(f.chatId) {
        ChatView(store: store, chat: chat, focus: f.message.id, inspector: $inspector).id("fav-\(id)")
      } else {
        ContentUnavailableView("Favourites", systemImage: "star", description: Text("Pick a starred message to see it in its chat."))
      }
    default:
      // Only a chat of the list beside it (owner: Archive was empty but the last chat still showed).
      if let item = found {
        FindPreview(item: item, store: store, model: finder, inspector: $inspector)
      } else if let several = chosenChats {
        ChatsSelectedView(store: store, selection: ChatSelection(several))
      } else if let id = selection, let chat = store.chat(id), listed(id) {
        let m = focus?.chat == id ? focus?.message : nil
        ChatView(store: store, chat: chat, focus: m, inspector: $inspector).id("\(id)-\(m ?? 0)")
      } else {
        ContentUnavailableView("No chat selected", systemImage: "bubble.left.and.bubble.right",
                               description: Text("Pick a chat on the left, or start a new one with ⌘N."))
      }
    }
  }

  /// The search result picked in the middle column, while it shows the search's results.
  private var found: FindItem? {
    guard !finder.trimmed.isEmpty, place == .all || place == .archive || place.folderId != nil else { return nil }
    return finder.selectedRow?.item
  }

  /// The middle column's title and subtitle, as Mail names the mailbox and its unread count.
  private var placeTitle: String {
    switch place {
    case .all: String(localized: "All Chats")
    case .favourites: String(localized: "Favourites")
    case .files: String(localized: "Files")
    case .suggestions: String(localized: "Suggestions")
    case .archive: String(localized: "Archive")
    case .folder(let id): store.folders.first { $0.id == id }?.title ?? String(localized: "Folder")
    case .section(let s): s.title
    }
  }

  /// The window's subtitle: the list's, and "working · 6 min" while the chat on screen has a task running in the
  /// background (feature: chat.background_work). The connection's state alone when it is wrong.
  private var windowSubtitle: String {
    let list = placeSubtitle
    guard ConnectionStatus.text(live: store.live, bot: store.botConnected) == nil, let chat = shownChat,
          let working = store.backgroundSubtitle(chat.id, now: subtitleClock.timeIntervalSince1970 * 1000) else { return list }
    return list.isEmpty ? working : "\(list) · \(working)"
  }

  private var placeSubtitle: String {
    // feature: connection.status
    // The connection, where Mail and Messages say it: the list's subtitle, in the system's quiet text (an orange
    // capsule in the toolbar looked like a button, owner: "bad design").
    if let status = ConnectionStatus.text(live: store.live, bot: store.botConnected) { return status }
    switch place {
    case .favourites: let n = store.favourites.count; return String(localized: "\(n) messages")
    case .files: return ""
    case .suggestions: let n = store.reviewCount; return String(localized: "\(n) to decide")
    case .archive: let n = store.archived.count; return n == 0 ? "" : String(localized: "\(n) chats")
    case .section(.inbox): let n = sections.inboxUnread; return n == 0 ? "" : String(localized: "\(n) unread")
    case .section(.memory): let n = sections.memoryOverview.badge; return n == 0 ? "" : String(localized: "\(n) to look at")
    case .section: return ""
    default: let n = store.unread(inFolder: place.folderId); return n == 0 ? "" : String(localized: "\(n) unread")
    }
  }

  /// The chat in the detail column, if one is there.
  private var shownChat: Chat? {
    switch place {
    case .files, .section: return nil
    case .suggestions:
      let picked = store.reviewPicked
      return picked.count == 1 ? picked[0].chatId.flatMap { store.chat($0) } : nil
    case .favourites: return favourite.flatMap { id in store.favourites.first { $0.id == id } }.flatMap { store.chat($0.chatId) }
    default:
      if let item = found {
        if case .chat(let id, _)? = item.link { return store.chat(id) }
        return nil
      }
      return chosenChats == nil ? selection.flatMap { store.chat($0) } : nil
    }
  }

  /// The chats selected together in the list, in its order, when there are two or more of them.
  private var chosenChats: [Chat]? {
    guard chosen.count > 1, place == .all || place == .archive || place.folderId != nil else { return nil }
    let list = store.chatsListed(in: place).filter { chosen.contains($0.id) }
    return list.count > 1 ? list : nil
  }

  /// Shows the request that waits, if it is for this window. feature: deeplinks
  private func showWaiting() {
    guard let r = requests.take(for: presence, of: store) else { return }
    if let share = r.share {
      // feature: share_in
      Task { if let c = await store.shareIntoNewChat(files: share.files, text: share.text) { place = .all; finder.query = ""; selection = c.id } }
    } else {
      show(r.target)
    }
  }

  /// "chat:<id>[:<messageId>]", "select:<id>,<id>…", "files", "favourites", "forward:<chatId>" (the chat's last message), "merge",
  /// "suggestions", "folder:<id>", "new-folder" (FoldersView also takes "drop-preview:<id>", "delete-folder:<id>").
  private func show(_ target: String) {
    let parts = target.split(separator: ":").map(String.init)
    switch parts.first {
    case "chat":
      guard parts.count > 1, let id = Int64(parts[1]) else { return }
      place = .all; finder.query = ""
      focus = parts.count > 2 ? Int64(parts[2]).map { (id, $0) } : nil
      open(id)
      // Opened from the menu bar, a notification or a link: read now, also when it was already the selected chat
      // (its view does not appear again, so it would not mark itself read).
      Task { if let c = store.chat(id), c.unreadCount > 0 || c.markedUnread { await store.setUnread(id, false) } }
    case "found":
      // A search hit: the chat, scrolled to the message, the search left as it is (as Mail keeps it).
      guard parts.count > 2, let id = Int64(parts[1]), let mid = Int64(parts[2]) else { return }
      if store.archived.contains(where: { $0.id == id }) { if place != .archive { place = .archive } }
      else if !listed(id) { place = .all }
      focus = (id, mid)
      open(id)
    case "open":
      // "open:<id>[:<messageId>]" (a suslik://chat link, a search result): as a click in the list opens it, so it is read as
      // far as he sees it (ChatView), never more (feature: search.universal).
      guard parts.count > 1, let id = Int64(parts[1]) else { return }
      if store.archived.contains(where: { $0.id == id }) { if place != .archive { place = .archive } }
      else if !listed(id) { place = .all; finder.query = "" }
      focus = parts.count > 2 ? Int64(parts[2]).map { (id, $0) } : nil
      open(id)
    case "file":
      if parts.count > 1 { QuickLookFile.shared.show(fileId: parts.dropFirst().joined(separator: ":"), name: nil, backend: store.backend) }
    case "new-chat": newChat()
    case "settings": SettingsRouter.shared.open(page: parts.count > 1 ? parts[1] : nil)
    case "select":
      // "select:<id>,<id>…": several chats selected together, the last one as if clicked last (the demo captures).
      let ids = parts.count > 1 ? parts[1].split(separator: ",").compactMap { Int64($0) } : []
      place = .all; finder.query = ""
      selection = ids.last; chosen = Set(ids)
    case "search": place = .all; finder.query = parts.dropFirst().joined(separator: ":")
    case "search-in":
      // "search-in:<folder>:<query>": searching inside a folder (the demo captures).
      guard parts.count > 2, let id = Int64(parts[1]) else { return }
      place = .folder(id); finder.query = parts.dropFirst(2).joined(separator: ":")
    case "search-pick":
      // "search-pick:<ref prefix>": the first result whose ref starts so, picked as a click picks it (the demo captures).
      let prefix = parts.dropFirst().joined(separator: ":")
      if let row = finder.rows.first(where: { $0.item?.ref.hasPrefix(prefix) == true }) { finder.pick(row.id) }
    case "archive": place = .archive; selection = store.archived.first?.id
    case "rename": if parts.count > 1, let id = Int64(parts[1]), let c = store.chat(id) { newTitle = c.title; renaming = c }
    case "files": place = .files
    case "chats": place = .all; finder.query = ""
    case "suggestions": place = .suggestions
    case "suggestions-select":
      // "suggestions-select[:<row>,<row>…]": several rows of Suggestions selected together, all without ids (the demo captures).
      place = .suggestions
      let ids = parts.count > 1 ? Set(parts.dropFirst().joined(separator: ":").split(separator: ",").map(String.init)) : Set(store.reviewItems.map(\.id))
      store.pick(ids)
    case "folder":
      if parts.count > 1, let id = Int64(parts[1]), store.folders.contains(where: { $0.id == id }) { place = .folder(id) }
    case "tidy":
      // "tidy:<folder>": that folder's Tidy up (its row above the chats; the demo captures). feature: chats.folders.tidy
      if parts.count > 1, let id = Int64(parts[1]), store.folders.contains(where: { $0.id == id }) {
        place = .folder(id); finder.query = ""; tidying = TidyFolder(id: id)
      }
    case "deselect":
      // Back to the list with no chat open (after Undo in a chat a combine made).
      selection = nil; chosen = []
    case "new-folder": NotificationCenter.default.post(name: .suslikNewFolder, object: nil)
    case "favourites": place = .favourites; favourite = favourite ?? store.favourites.first?.id
    case "forward":
      if parts.count > 1, let id = Int64(parts[1]), let m = store.messages[id]?.last(where: { $0.id > 0 }) { forwarding = Forwarding(messages: [m]) }
    case "merge": merging = [store.chats.first?.id ?? 0]
    // feature: chats.tidy_now
    case TidyNowCommand.target: Self.tidyNow(store, place: &place); finder.query = ""
    case "dismiss": forwarding = nil; merging = nil; renaming = nil; deleting = nil; tidying = nil; sections.namingSheet = nil; sections.speakerChange = nil
      sections.exportRequest = nil
    case "inspect":
      // "inspect:close" shuts it (the demo captures).
      guard parts.count > 2 else { if parts.count == 2, parts[1] == "close" { inspector = nil }; return }
      inspector = parts[1] == "person" ? .person(parts[2]) : parts[1] == "meeting" ? .meeting(parts[2]) : .files
    case "skill":
      // A learned skill opens beside the chat that announced it.
      guard parts.count > 1 else { return }
      if shownChat == nil { place = .all; selection = selection ?? store.chats.first?.id }
      inspector = .skill(parts[1], parts.count > 2 ? Int64(parts[2]) : nil)
    default:
      if let s = sections.show(target) { inspector = nil; place = .section(s) }
    }
  }

  /// That chat alone in the detail column. Also when it was one of several selected together: a link, a notification
  /// or a search result that opens it must show the chat, not "3 Chats Selected" still (Looks run 43949826956, 32-skill).
  private func open(_ id: Int64) {
    selection = id
    if chosen != [id] { chosen = [id] }
  }

  /// The chats the place lists, which a search there shows first.
  private var searchScope: Set<Int64> {
    switch place {
    case .archive: Set(store.archived.map(\.id))
    case .folder(let f): Set(store.folders.first { $0.id == f }?.chatIds ?? [])
    default: []
    }
  }

  /// Whether the middle column lists the chat now.
  private func listed(_ id: Int64) -> Bool {
    switch place {
    case .all: return store.chats.contains { $0.id == id }
    case .archive: return store.archived.contains { $0.id == id }
    case .folder(let f): return store.folders.first { $0.id == f }?.chatIds.contains(id) ?? false
    default: return false
    }
  }

  // feature: chats.tidy_now
  /// Tidy Chats Now (⇧⌘T, the Chat menu, the chat list's toolbar menu): the chats in the list behind the sheet (from
  /// a section, All Chats), and the store's Tidy, whose sheet this window shows.
  static func tidyNow(_ store: Store, place: inout Place) {
    switch place {
    case .all, .folder: break
    default: place = .all
    }
    store.tidyChatsNow()
  }

  private func showFiles(of id: Int64) {
    if !listed(id) { place = store.archived.contains { $0.id == id } ? .archive : .all }
    selection = id
    inspector = .files
  }

  /// A new chat; started in a folder's list, it goes into that folder and stays listed there (feature: chats.tidy.hint).
  private func newChat() {
    let folder = place.folderId
    Task {
      guard let c = await store.newChat(folderId: folder) else { return }
      if folder == nil || !listed(c.id) { place = .all }
      finder.query = ""
      selection = c.id
    }
  }
}

/// What the window says about the connection, if anything is wrong with it.
enum ConnectionStatus {
  static func text(live: Bool, bot: Bool) -> String? {
    if !live { return String(localized: "Connecting…") }
    if !bot { return String(localized: "Bot offline") }
    return nil
  }
}

/// Messages on their way to the forward sheet (one, or several picked together).
struct Forwarding: Identifiable {
  let id = UUID()
  let messages: [Message]
}

extension RootView {
  /// Chat actions from the list's context menu and the Chat menu; Rename and Delete ask first.
  fileprivate func actions(_ v: some View) -> some View {
    v.onReceive(NotificationCenter.default.publisher(for: .suslikChatAction)) { n in
      guard let a = n.object as? ChatAction, let chat = store.chat(a.chatId) else { return }
      switch a.kind {
      case .rename: newTitle = chat.title; renaming = chat
      case .delete: deleting = chat
      case .pin: Task { await store.setPinned(chat.id, !chat.pinned) }
      case .mute: Task { await store.setMuted(chat.id, !chat.muted) }
      case .unread: Task { await store.setUnread(chat.id, !(chat.unreadCount > 0 || chat.markedUnread)) }
      case .archive:
        // Out of this list: the selection moves on to the next chat, as in Mail.
        if selection == chat.id && place != .favourites && place != .files { selection = neighbour(of: chat.id) }
        Task { await store.setArchived(chat.id, !chat.archived) }
      }
    }
    .alert("Rename Chat", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }), presenting: renaming) { chat in
      TextField("Name", text: $newTitle)
      Button("Rename") {
        switch Store.renameIntent(newTitle) {
        case .title(let t): Task { await store.rename(chat.id, to: t) }
        case .automatic: Task { await store.autoRename([chat.id]) }
        }
      }
      Button("Cancel", role: .cancel) {}
    } message: { _ in
      Text("A name you give stays: Суслик no longer renames this chat. Leave just a space and Суслик names it from the conversation.")
    }
    .confirmationDialog(deleting.map { "Delete “\($0.displayTitle)”?" } ?? "",
                        isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { chat in
      Button("Delete Chat", role: .destructive) {
        if selection == chat.id { selection = neighbour(of: chat.id) }
        Task { await store.deleteChat(chat.id) }
      }
      Button("Cancel", role: .cancel) {}
    } message: { _ in
      Text("The chat and its messages are deleted on all your devices. This cannot be undone.")
    }
  }

  /// The chat after [id] in the list on screen (or before it, at the end).
  private func neighbour(of id: Int64) -> Int64? {
    let list = place == .archive ? store.archived : store.chats(inFolder: place.folderId)
    guard let i = list.firstIndex(where: { $0.id == id }) else { return selection }
    if i + 1 < list.count { return list[i + 1].id }
    return i > 0 ? list[i - 1].id : nil
  }
}
