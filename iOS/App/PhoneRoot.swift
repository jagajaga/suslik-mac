import QuickLook
import SwiftUI
import SuslikKit
import SuslikUI

/// The iPhone's bottom row: Chats, Files, Meetings (the owner's). Everything else is one tap away in the menu.
enum PhoneTab: String, Hashable { case chats, files, meetings, search }

/// Every other place, as Android's side menu lists them; the menu opens from Суслик's picture at the top left of every
/// tab (feature: settings.root).
enum PhonePlace: String, Hashable, CaseIterable, Identifiable {
  case memory, inbox, asks, favourites, people, graphs, notes, settings
  var id: String { rawValue }
}

// iOS only: the iPhone's top level is a tab bar with a menu for the rest (the Mac's is a sidebar in one window,
// Android's a side menu); the screens in it are the shared ones or say why not.
struct PhoneRoot: View {
  let model: PhoneModel
  @Bindable var store: Store
  @State private var tab: PhoneTab
  @State private var chatPath: [Int64] = []
  @State private var menu: Bool
  @State private var menuPath = NavigationPath()
  /// The Inbox (SuslikKit's InboxModel, as the Mac's): its list, the item pages and the menu's count. feature: inbox
  @State private var inbox: InboxModel
  /// The Search tab: its results (feature: search.universal) and what it opened.
  @State private var finder: SearchPaletteModel
  @State private var searchPath = NavigationPath()

  init(model: PhoneModel, store: Store) {
    self.model = model
    self.store = store
    _inbox = State(initialValue: InboxModel(store: store))
    let screen = PhoneLaunch.current.screen ?? ""
    _tab = State(initialValue: screen == "files" || screen.hasPrefix("files-") ? .files : screen == "meetings" || screen == "map" || screen.hasPrefix("live") || screen.hasPrefix("meeting-") ? .meetings
                 : screen.hasPrefix("search") ? .search : .chats)
    let finder = SearchPaletteModel(backend: store.backend, presentation: .list)
    finder.recentsWhenEmpty = true
    finder.localChats = { [store] q in LocalChatFind.items(store.chats + store.archived, query: q) }
    // The captures' search: "search-<words>" typed in.
    if screen.hasPrefix("search-") { finder.query = String(screen.dropFirst("search-".count)).replacingOccurrences(of: "_", with: " ") }
    _finder = State(initialValue: finder)
    let connections = screen == "connections" || screen == "google-setup" || screen.hasPrefix("connections-module") || screen == "connections-phones"
      || screen.hasPrefix("connections-addon") || screen.hasPrefix("connections-ext")
    // The captures' module sheets: one of his own modules that stopped answering, with Restart, and one that leaks
    // processes, with its resources, history and a fix waiting (feature: connect.extensions).
    if screen == "connections-module" { ConnectionFocus.shared.id = "reading-list" }
    if screen == "connections-module-care" { ConnectionFocus.shared.id = "example" }
    // A service's sheet (feature: connect.extensions): Slack signed in with a way to add another account, and a row the
    // server shows before it moves (read-only: its state's word and the server's whole text).
    if screen == "connections-ext" { ConnectionFocus.shared.id = "slack" }
    if screen == "connections-ext-shown" { ConnectionFocus.shared.id = "demo-calendar-copy" }
    // WhatsApp's phones (feature: connect.whatsapp): the page scrolled to them.
    if screen == "connections-phones" { ConnectionFocus.shared.id = ConnectionsSettings.phonesAnchor }
    // His add-ons (feature: connect.list): the page scrolled to them, an add-on's sheet (one that ran, one that failed),
    // and the demo's add-on proposal's approval sheet.
    switch screen {
    case "connections-addons": ConnectionFocus.shared.id = ConnectionsSettings.addonsAnchor
    case "connections-addon": ConnectionFocus.shared.id = "my-slack-backup"
    case "connections-addon-failed": ConnectionFocus.shared.id = "my-bank-mail"
    case "connections-addon-proposal": ConnectionFocus.shared.id = "p00000000000000a1"
    // The copies of his backup (feature: settings.backups): Dropbox on, Google Drive waiting for its sign-in.
    case "connections-addon-copy": ConnectionFocus.shared.id = "my-copy-dropbox"
    case "connections-addon-copy-signin": ConnectionFocus.shared.id = "my-copy-drive"
    default: break
    }
    // The captures' Secrets (feature: settings.secrets): "secrets" its list, "secrets-<page>" a page, "secrets-key" API
    // Keys with a key's Set sheet open, as its link opens it.
    let secrets = screen.hasPrefix("secrets") ? SettingsRequest(page: screen == "secrets-key" ? "secrets-key-DEEPSEEK_API_KEY" : screen) : nil
    // The captures' Settings ▸ Updates (feature: updates): "updates" an update waiting, "updates-dev" a development
    // build with what changed day by day (the page is opened by the task below, once the demo is in that state).
    let updates = screen == "updates" || screen == "updates-dev"
    // The captures' Settings ▸ Backups (feature: settings.backups): "backups-<state>" the page in a demo state
    // (DemoBackupState), "backups-key" with the key sheet open on the demo's invented key, "backups-dest-<picture>" with
    // Change where backups go open.
    let backups = screen.hasPrefix("backups")
    // The captures' Settings ▸ Chats (feature: chats.auto_archive_level).
    let chatsSettings = screen == "settings-chats"
    // The captures' other Settings pages: "settings-<page>" (passkeys, devices, notifications, appearance, storage,
    // diagnostics), and "settings-connect-device" Devices with Connect a Device open (feature: auth.pair.show_code).
    let settingsPage: SettingsPage? = switch screen {
    case "settings-passkeys": .passkeys
    case "settings-devices", "settings-connect-device": .devices
    case "settings-notifications": .notifications
    case "settings-appearance": .appearance
    case "settings-storage": .storage
    case "settings-diagnostics": .diagnostics
    case "settings-read-aloud": .readAloud
    default: nil
    }
    if screen == "settings-connect-device" { DevicesSections.connectFirst = true }
    // a held verdict's own confirmation (feature: asks.decide): Edit on the sofa card, an answer naming someone, checked
    if screen == "asks-held" { CirclesCapture.heldText = "Sorry, I'm at the clinic with Marco Rossi that morning." }
    let place = PhonePlace(rawValue: connections || secrets != nil || updates || backups || chatsSettings || settingsPage != nil || screen.hasPrefix("peers") ? "settings"
                           : screen == "asked-by-me" ? "asks" : screen == "note" ? "notes" : screen.hasPrefix("person") || screen.hasPrefix("voices") ? "people"
                           : screen.hasPrefix("inbox") ? "inbox" : screen.hasPrefix("circles") ? "settings" : screen.hasPrefix("asks") ? "asks"
                           : screen.hasPrefix("graphs") ? "graphs" : screen.hasPrefix("memory-") ? "memory" : screen)
    _menu = State(initialValue: screen == "menu" || place != nil)
    var path = NavigationPath()
    if let place { path.append(place) }
    if connections { path.append(SettingsPage.connections) }
    if chatsSettings { path.append(SettingsPage.chats) }
    if let settingsPage { path.append(settingsPage) }
    if let secrets { PhoneRoot.append(secrets, to: &path) }
    // The captures' note page: the demo's note with a table (feature: notes).
    if screen == "note" { path.append(NoteTarget.vault("Projects/Notes on item 2.md")) }
    // The captures' person page (feature: people.person); "person-voice" at its end, their voice.
    if screen.hasPrefix("person") { path.append(PersonRoute.demo) }
    // The captures' Inbox (feature: inbox.open, inbox.reply, connect.proposals): "inbox" the list, "inbox-item" an item
    // with its buttons and Reply, "inbox-proposal" an add-on the assistant proposed, "inbox-approve" its Review and
    // Approve pressed (the approval sheet over Settings ▸ Connections).
    if screen == "inbox-item" { path.append(InboxItemRoute(id: "n_standup")) }
    if screen == "inbox-proposal" || screen == "inbox-approve" { path.append(InboxItemRoute(id: DemoSections.proposalItem)) }
    // The captures' Memory ▸ Details and a review (feature: memory.page): "memory-details", "memory-review-<kind>".
    if screen == "memory-details" { path.append(MemoryRoute.details) }
    if screen.hasPrefix("memory-review-") { path.append(MemoryRoute.review(String(screen.dropFirst("memory-review-".count)))) }
    // The captures' Connected Susliks (feature: peers.pair, peers.verify): "peers" the list, "peers-dana" a verified
    // Suslik's page, "peers-marco" an unverified one's, "peers-cards" the list with every card that asks him to act
    // (feature: peers.rejoin); "asked-by-me" Asks ▸ Asked by Me (feature: asks.outgoing).
    if screen == "peers" || screen == "peers-cards" { path.append(PeersRoute.home) }
    if screen == "peers-dana" { path.append(PeersRoute.home); path.append(PeersRoute.peer(DemoPeersShown.dana)) }
    if screen == "peers-marco" { path.append(PeersRoute.home); path.append(PeersRoute.peer(DemoPeersShown.marco)) }
    if screen == "asked-by-me" { path.append(AskedByMeRoute.list) }
    _menuPath = State(initialValue: path)
  }

  var body: some View {
    let _ = LaunchTiming.mark("root")
    // feature: look.glass
    // iOS 26's own Liquid Glass tab bar and navigation bars: the system's look, nothing drawn over it.
    TabView(selection: $tab) {
      Tab("Chats", systemImage: "bubble.left.and.bubble.right", value: PhoneTab.chats) {
        NavigationStack(path: $chatPath) {
          ChatsScreen(store: store, path: $chatPath)
            // feature: offline.cache
            // The chats as this iPhone kept them draw at once; the one indicator says when they are not fresh (in a
            // chat, at its top: the message box is at its foot).
            .freshness([store.chatsFreshness])
            .navigationDestination(for: Int64.self) { id in
              ChatScreen(store: store, chatId: id, open: { chatPath = [$0] }, back: { chatPath = [] })
                .freshness([store.chatsFreshness], alignment: .top)
            }
            .toolbar { menuButton }
        }
      }
      .badge(store.unreadChats.count)
      Tab("Files", systemImage: "folder", value: PhoneTab.files) {
        NavigationStack {
          FilesScreen(store: store) { f in model.openMessage(chatId: f.chatId, messageId: f.messageId) }.toolbar { menuButton }
        }
      }
      Tab("Meetings", systemImage: "waveform", value: PhoneTab.meetings) {
        NavigationStack {
          MeetingsScreen(store: store, request: Binding(get: { model.meetingRequest }, set: { model.meetingRequest = $0 }),
                         mapRequest: Binding(get: { model.mapRequest }, set: { model.mapRequest = $0 })).toolbar { menuButton }
        }
      }
      // feature: search.universal
      Tab(value: PhoneTab.search, role: .search) {
        NavigationStack(path: $searchPath) {
          SearchScreen(store: store, model: finder) { item, moment in openFound(item, moment: moment) }
            .toolbar { menuButton }
            .navigationDestination(for: PersonRoute.self) { r in PersonScreen(store: store, route: r) }
            .navigationDestination(for: NoteTarget.self) { t in NoteScreen(store: store, target: t) { searchPath.append($0) } }
            .navigationDestination(for: MeetingRoute.self) { r in MeetingLoader(store: store, route: r) }
            .navigationDestination(for: SkillRoute.self) { r in SkillScreen(store: store, route: r) }
            .navigationDestination(for: PhonePlace.self) { p in
              if p == .inbox { InboxScreen(inbox: inbox) }
            }
        }
      }
    }
    .sheet(isPresented: $menu) {
      PhoneMenu(model: model, store: store, inbox: inbox, path: $menuPath) { menu = false }
        .presentationDetents([.large])
    }
    // feature: deeplinks, notes
    // A link tapped anywhere stays in the app: a workspace file in Quick Look over the screen, a chat in Chats.
    .environment(\.openURL, Platform.openURLAction)
    .quickLookPreview(Binding(get: { model.preview }, set: { model.preview = $0 }))
    .overlay(alignment: .top) {
      if let name = model.opening {
        Label { Text("Opening \(name)…") } icon: { ProgressView() }
          .font(.callout).padding(.horizontal, 14).padding(.vertical, 8)
          .background(.regularMaterial, in: Capsule())
          .padding(.top, 8)
      }
    }
    .alert("Can't open this file", isPresented: Binding(get: { model.openProblem != nil }, set: { if !$0 { model.openProblem = nil } })) {
      Button("OK") { model.openProblem = nil }
    } message: { Text(model.openProblem ?? "") }
    .sheet(item: Binding(get: { menu ? nil : model.noteRequest }, set: { model.noteRequest = $0 })) { r in
      NoteSheet(store: store, request: r)
    }
    // feature: skills, deeplinks
    // suslik://skill/<name> (a "Learned" notice): the skill's page over the screen; in the menu, pushed there.
    .sheet(item: Binding(get: { menu ? nil : model.skillRequest }, set: { model.skillRequest = $0 })) { r in
      // The skill's page with its Done button (the Mac has no such sheet; its panel sits beside the chat).
      NavigationStack {
        SkillScreen(store: store, route: r)
          .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { model.skillRequest = nil } } }
      }
    }
    .onChange(of: model.skillRequest) { _, r in
      guard let r, menu else { return }
      model.skillRequest = nil
      menuPath.append(r)
    }
    .onChange(of: model.settingsRequest, initial: true) { _, r in
      guard let r else { return }
      model.settingsRequest = nil
      if let id = r.connection { ConnectionFocus.shared.id = id }
      var p = NavigationPath()
      p.append(PhonePlace.settings)
      PhoneRoot.append(r, to: &p)
      menuPath = p; menu = true
    }
    // suslik://chats, files, meetings, meeting/<id> (feature: deeplinks): that tab, over whatever was open.
    .onChange(of: model.tabRequest, initial: true) { _, t in
      guard let t else { return }
      model.tabRequest = nil; menu = false; tab = t
    }
    // suslik://peer#<code> (feature: peers.pair): Settings ▸ Connected Susliks, which asks whose Suslik it is.
    .onChange(of: model.peersRequest, initial: true) { _, r in
      guard let r else { return }
      model.peersRequest = nil
      var p = NavigationPath()
      p.append(PhonePlace.settings)
      p.append(r)
      menuPath = p; menu = true
    }
    // suslik://memory, people, notes (feature: deeplinks): that place in the menu.
    .onChange(of: model.placeRequest, initial: true) { _, p in
      guard let p else { return }
      model.placeRequest = nil
      var path = NavigationPath()
      path.append(p)
      menuPath = path; menu = true
    }
    // suslik://inbox[/<id>] (feature: inbox.open, deeplinks): the Inbox, or that item's page.
    .onChange(of: model.inboxRequest, initial: true) { _, r in
      guard let r else { return }
      model.inboxRequest = nil
      var p = NavigationPath()
      p.append(PhonePlace.inbox)
      if let id = r.id { p.append(InboxItemRoute(id: id)) }
      menuPath = p; menu = true
    }
    // suslik://person/<id> (feature: people.person, deeplinks): their page in People.
    .onChange(of: model.personRequest, initial: true) { _, r in
      guard let r else { return }
      model.personRequest = nil
      var p = NavigationPath()
      p.append(PhonePlace.people)
      p.append(r)
      menuPath = p; menu = true
    }
    .onChange(of: model.chatRequest, initial: true) { _, id in
      guard let id else { return }
      model.chatRequest = nil; menu = false; tab = .chats; chatPath = [id]
    }
    // feature: app.badge
    // The icon's number: the unread chats, as the Chats tab counts them.
    .onChange(of: PhonePush.badgeCount(store), initial: true) { _, n in PhonePush.shared.showBadge(n) }
    // feature: share_in
    // Files another app opened in Suslik: a new chat with them in its composer, in Chats.
    .onChange(of: model.sharedIn, initial: true) { _, list in
      guard !list.isEmpty else { return }
      model.sharedIn = []
      Task { if let id = await PhoneShareIn.open(list, in: store) { model.chatRequest = id } }
    }
    .task {
      // A new item the server announced: at the top of the Inbox, and counted in the menu (feature: inbox).
      store.onInbox = { [inbox] id in Task { await inbox.arrived(id) } }
      await inbox.load()
      if PhoneLaunch.current.screen == "inbox-approve" {
        try? await Task.sleep(for: .seconds(1.5))
        Platform.open(URL(string: "suslik://connector-proposal/p00000000000000a1")!)
      }
      // feature: connect.google_setup
      // The guided Google setup lives on Settings ▸ Connections (shared ConnectionsSettings, which shows it as a sheet):
      // whoever asks for it (Memory's Set Up Google…, Google's "Back to Suslik" link) gets that page in the menu.
      let path = $menuPath, shown = $menu
      GoogleSetupRouter.shared.show = {
        var p = NavigationPath()
        p.append(PhonePlace.settings)
        p.append(SettingsPage.connections)
        path.wrappedValue = p
        shown.wrappedValue = true
      }
      if PhoneLaunch.current.screen == "google-setup" { GoogleSetupRouter.shared.open() }
      // The notification prompt over a chat, as after his first message (feature: notify.push); "push-delivered":
      // allowed quietly, so the captures can show a pushed reply arriving.
      if PhoneLaunch.current.screen == "push-ask" || PhoneLaunch.current.screen == "push-delivered" {
        for _ in 0..<50 where store.chats.isEmpty { try? await Task.sleep(for: .milliseconds(100)) }
        if PhoneLaunch.current.screen == "push-ask", let first = store.chats.first { chatPath = [first.id] }
        try? await Task.sleep(for: .milliseconds(800))
        await PhonePush.shared.ask(options: PhoneLaunch.current.screen == "push-ask" ? [.alert, .sound, .badge] : [.alert, .sound, .provisional])
      }
      // The captures open a chat straight away (the demo's first).
      // "chat-<tool>" (feature: chats.picture, chat.export, chat.outbox, chat.read_aloud): ChatScreen.demoTools does the rest.
      if PhoneLaunch.current.screen == "chat" || PhoneLaunch.current.screen?.hasPrefix("chat-") == true {
        for _ in 0..<50 where store.chats.isEmpty { try? await Task.sleep(for: .milliseconds(100)) }
        if let first = store.chats.first { chatPath = [first.id] }
      }
      // "reply-<part>" (feature: chat.code, chat.tables, chat.images, chat.files, chat.selection.document): the demo chat
      // with that part; ChatViewers and OpensMessageFiles open it.
      if let chat = ChatViewers.demoChat(PhoneLaunch.current.screen) {
        for _ in 0..<50 where store.chat(chat) == nil { try? await Task.sleep(for: .milliseconds(100)) }
        chatPath = [chat]
      }
      // "favourite-open": the demo's starred reply opened from Favourites, at the message (feature: chat.favourites).
      if PhoneLaunch.current.screen == "favourite-open" {
        for _ in 0..<50 where store.favourites.isEmpty { try? await Task.sleep(for: .milliseconds(100)) }
        if let f = store.favourites.last { ChatScreen.focus[f.chatId] = f.message.id; chatPath = [f.chatId] }
      }
      // "file-link-message": the demo's reply with a workspace CSV link; "file-link": that link opened, as a tap on it
      // opens it (feature: notes, deeplinks).
      if let screen = PhoneLaunch.current.screen, screen.hasPrefix("file-link") {
        for _ in 0..<50 where store.chats.isEmpty { try? await Task.sleep(for: .milliseconds(100)) }
        chatPath = [109]
        if screen == "file-link" {
          try? await Task.sleep(for: .milliseconds(1500))
          Platform.open(URL(string: "suslik://workspace/research/supplier-calls.csv")!)
        }
      }
      // A new chat with its continue hint (feature: chats.tidy.hint).
      if PhoneLaunch.current.screen == "hint" {
        for _ in 0..<50 where store.chat(DemoTidy.hintChat) == nil { try? await Task.sleep(for: .milliseconds(100)) }
        chatPath = [DemoTidy.hintChat]
      }
      // Continue in New Chat (feature: chats.new_thread).
      if let screen = PhoneLaunch.current.screen, screen.hasPrefix("newthread") { await demoNewThread(screen) }
      // "chats-offline" (feature: offline.cache): the list as kept, the server gone, and the indicator saying so.
      if PhoneLaunch.current.screen == "chats-offline", let demo = store.backend as? DemoBackend {
        for _ in 0..<50 where store.chats.isEmpty { try? await Task.sleep(for: .milliseconds(100)) }
        await demo.setOffline(true)
        await demo.setChatsUnreachable(true)
        for _ in 0..<50 where store.live { try? await Task.sleep(for: .milliseconds(100)) }
        await store.refresh()
      }
      // "share-in" (feature: share_in): a CSV and a text note another app opened in Suslik, in a new chat's composer.
      if PhoneLaunch.current.screen == "share-in", store.backend is DemoBackend {
        for _ in 0..<50 where store.chats.isEmpty { try? await Task.sleep(for: .milliseconds(100)) }
        model.sharedIn = PhoneShareIn.demoFiles()
      }
      // The captures' source page (feature: memory.sources): Garmin fed but still empty, its Feed Now just done.
      // "memory-source-<id>": that source's page (feature: memory.sources.settings: Telegram's from-date, priority, what
      // it includes and Remove; with -scroll end, its end).
      if let screen = PhoneLaunch.current.screen, screen.hasPrefix("memory-source-") {
        menuPath.append(MemorySourceRoute(id: String(screen.dropFirst("memory-source-".count))))
      } else if PhoneLaunch.current.screen == "memory-source" {
        await (store.backend as? DemoBackend)?.showSourceAction("garmin", "feed-now", "done")
        menuPath.append(MemorySourceRoute(id: "garmin"))
      }
      // The captures' Contours (feature: contours.review): the demo in the state the screen needs, then the screen.
      if let screen = PhoneLaunch.current.screen, let c = PhoneRoot.contourScreen(screen) {
        if c.1 == .quote(nil) { ContoursPlace.captureFirst = "query:Alex" }
        await (store.backend as? DemoBackend)?.showContours(c.0)
        await store.contours.load()
        menuPath.append(c.1)
      }
      // The captures' Asks and Circles (feature: asks.list, circles.edit): "asks", "circles", "circles-circle",
      // "circles-person", each pushed from the menu.
      if let screen = PhoneLaunch.current.screen, ["asks", "circles", "circles-circle", "circles-person"].contains(screen) {
        switch screen {
        case "asks": break   // the menu opened on Asks
        case "circles": menuPath.append(CirclesRoute.home)
        case "circles-circle": menuPath.append(CirclesRoute.home); menuPath.append(CirclesRoute.circle("tc_CLOSEAAA"))
        default: menuPath.append(CirclesRoute.home); menuPath.append(CirclesRoute.person("pe_DANAAAAA"))
        }
      }
      if let screen = PhoneLaunch.current.screen, screen.hasPrefix("backups") {
        let state = screen == "backups-key" ? DemoBackupState.keyNotConfirmed : DemoBackupState(rawValue: String(screen.dropFirst("backups-".count))) ?? .working
        await (store.backend as? DemoBackend)?.demoBackups(state)
        BackupsSettings.openKeyFirst = screen == "backups-key"
        // "backups-dest-<picture>": Change where backups go open, filled in (BackupDestinationFlow.pictures).
        BackupsSettings.openDestinationFirst = screen.hasPrefix("backups-dest-") ? String(screen.dropFirst("backups-dest-".count)) : nil
        BackupsSettings.showCopiesFirst = screen == "backups-copies"
        menuPath.append(SettingsPage.backups)
      }
      if let screen = PhoneLaunch.current.screen, screen == "updates" || screen == "updates-dev" {
        await (store.backend as? DemoBackend)?.demoUpdates(upToDate: false, development: screen == "updates-dev")
        menuPath.append(SettingsPage.updates)
      }
    }
  }

  /// The captures' Continue in New Chat (feature: chats.new_thread), from the demo's trip chat: "newthread-menu" the
  /// trip chat (its menu needs a long press), "newthread-starting" the chat while the server makes the new one, "newthread-move" the
  /// new chat asking about the automation that can move, "newthread" the new chat once it moved, "newthread-source" the
  /// trip chat with its "→ Continued in" line, "newthread-offline" the action tried with no connection. The steps are the
  /// menu item's own (Store.startNewThread, then the new chat opens); only the clicks are the capture's.
  private func demoNewThread(_ screen: String) async {
    let trip = DemoNewThread.tripChat
    for _ in 0..<50 where store.chat(trip) == nil { try? await Task.sleep(for: .milliseconds(100)) }
    chatPath = [trip]
    try? await Task.sleep(for: .seconds(1.5))
    // The menu itself needs a long press: this screen is the trip chat it is opened on.
    if screen == "newthread-menu" { return }
    guard let m = store.messages[trip]?.first(where: { $0.id == DemoNewThread.tripMessage }) else { return }
    if screen == "newthread-offline" {
      await (store.backend as? DemoBackend)?.setOffline(true)
      for _ in 0..<50 where store.live { try? await Task.sleep(for: .milliseconds(100)) }
    }
    if screen == "newthread-starting" { Task { _ = await store.startNewThread(from: m) }; return }
    guard let id = await store.startNewThread(from: m) else { return }
    chatPath = [id]
    try? await Task.sleep(for: .seconds(1.5))
    switch screen {
    case "newthread": NotificationCenter.default.post(name: .suslikNewThreadPress, object: "move")
    case "newthread-source":
      NotificationCenter.default.post(name: .suslikNewThreadPress, object: "keep")
      try? await Task.sleep(for: .seconds(0.8))
      chatPath = [trip]
    default: break
    }
  }

  /// A search result opened (feature: search.universal): remembered and told to the server (its ranking), as the Mac's
  /// SearchPalette.open does, then shown where it lives on the iPhone: a person, note, meeting or the inbox in the Search
  /// tab itself, a chat in Chats, a file or workspace document in Quick Look, a place in the menu.
  private func openFound(_ item: FindItem, moment: Bool) {
    finder.opened(item)
    guard let link = moment ? item.momentLink ?? item.link : item.link else { return }
    switch link {
    case .chat(let id, _): model.chatRequest = id
    case .person(let id): searchPath.append(PersonRoute(id: id, name: item.title))
    case .meeting(let id, let t): searchPath.append(MeetingRoute(id: id, moment: t != nil))
    case .note(let p): searchPath.append(NoteTarget.vault(p))
    case .inbox: searchPath.append(PhonePlace.inbox)
    case .workspace(let p): model.openDocument(.workspace(p), backend: store.backend)
    case .file(let id):
      model.opening = item.title
      Task {
        defer { model.opening = nil }
        do { model.preview = try await FileCache.shared.url(fileId: id, name: item.title, backend: store.backend) }
        catch { model.openProblem = PlainReason.of(error) }
      }
    case .folder, .chats: tab = .chats
    case .newChat:
      Task { if let c = await store.newChat() { model.chatRequest = c.id } }
    case .meetings: tab = .meetings
    case .files: tab = .files
    case .people: menuPath = NavigationPath([PhonePlace.people]); menu = true
    case .notes: menuPath = NavigationPath([PhonePlace.notes]); menu = true
    case .memory: menuPath = NavigationPath([PhonePlace.memory]); menu = true
    case .asks: menuPath = NavigationPath([PhonePlace.asks]); menu = true
    case .settings(let page): model.settingsRequest = SettingsRequest(page: page)
    case .skill(let name, let at): searchPath.append(SkillRoute(name: name, at: at))
    case .newFolder: break
    }
  }

  /// The captures' Contours screens: "memory-contours-<state>" the page in that demo state; "memory-contour-proposal",
  /// "-floors", "-statements", "-quote", "-review-<id>" and "-<id>" a screen of it (the proposal and the floors in their
  /// first-run states, the rest with everything sorted).
  static func contourScreen(_ screen: String) -> (ContoursPage.State, ContourRoute)? {
    if screen.hasPrefix("memory-contours-"), let s = ContoursPage.State(rawValue: String(screen.dropFirst("memory-contours-".count))) { return (s, .page) }
    switch screen {
    case "memory-contour-proposal": return (.proposal, .proposal)
    case "memory-contour-floors": return (.floors, .floors)
    case "memory-contour-statements": return (.ready, .statements)
    case "memory-contour-quote": return (.ready, .quote(nil))
    default:
      guard screen.hasPrefix("memory-contour-"), let r = ContourRoute(rawValue: String(screen.dropFirst("memory-".count))) else { return nil }
      return (.ready, r)
    }
  }

  /// The Settings page [r] asks for, after Settings itself: a page, and in Secrets its page and the key whose sheet opens.
  static func append(_ r: SettingsRequest, to path: inout NavigationPath) {
    guard let page = r.settingsPage else { return }
    path.append(page)
    guard page == .secrets else { return }
    if let k = r.secretKey { SecretsFocus.shared.key = k }
    if let sp = r.secretsPage { path.append(sp) }
  }

  @ToolbarContentBuilder private var menuButton: some ToolbarContent {
    ToolbarItem(placement: .topBarLeading) {
      Button { menuPath = NavigationPath(); menu = true } label: { BrandMark(size: 30) }
        .buttonStyle(.plain)
        .accessibilityLabel("Menu")
    }
  }
}

// iOS only: the iPhone's menu of every other place (Android's side menu), a sheet that opens from every tab.
struct PhoneMenu: View {
  let model: PhoneModel
  let store: Store
  let inbox: InboxModel
  @Binding var path: NavigationPath
  let close: () -> Void
  private var feed: MemoryImportFeed { .shared }

  var body: some View {
    NavigationStack(path: $path) {
      List {
        Section {
          HStack(spacing: 12) {
            BrandMark(size: 52)
            VStack(alignment: .leading, spacing: 2) {
              Text(store.session.botName).font(.headline)
              Text(account).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            }
          }
          .padding(.vertical, 4)
        }
        Section {
          // Asks only where the server has circles (feature: asks.list)
          ForEach(PhonePlace.allCases.filter { $0 != .settings && ($0 != .asks || store.circles.available == true) }) { p in
            NavigationLink(value: p) { row(p) }
          }
        }
        Section {
          NavigationLink(value: PhonePlace.settings) { row(.settings) }
        }
      }
      .navigationTitle("Суслик")
      .navigationBarTitleDisplayMode(.inline)
      // whether the server has circles (Asks in the menu, Settings ▸ Circles), and Asks' count
      .task(id: store.session.token) {
        await store.circles.loadState()
        // the captures' "peers-cards": every card that asks him to act, and the revocation kept (its line at the end)
        let cards = PhoneLaunch.current.screen == "peers-cards"
        if cards { await (store.backend as? DemoBackend)?.demoRejoinCards() }
        if store.circles.available == true { await store.circles.loadAsks(); await store.peers.probe() }
        if cards, store.peers.available == true { await store.peers.keepRevocation(); await store.peers.load() }
      }
      .toolbar {
        ToolbarItem(placement: .confirmationAction) { Button("Done", action: close) }
      }
      .navigationDestination(for: PhonePlace.self) { p in destination(p) }
      // feature: notes
      .navigationDestination(for: NoteFolder.self) { f in NoteFolderScreen(store: store, folder: f) }
      .navigationDestination(for: NoteTarget.self) { t in NoteScreen(store: store, target: t) { path.append($0) } }
      // feature: people.person
      .navigationDestination(for: PersonRoute.self) { r in PersonScreen(store: store, route: r) }
      // feature: skills
      .navigationDestination(for: SkillRoute.self) { r in SkillScreen(store: store, route: r) }
      // feature: inbox.open, inbox.reply
      .navigationDestination(for: InboxItemRoute.self) { r in InboxItemScreen(inbox: inbox, id: r.id) { model.chatRequest = $0 } }
      // feature: memory.sources
      .navigationDestination(for: MemorySourceRoute.self) { r in
        MemorySourceScreen(store: store, id: r.id) { path.append(PhonePlace.settings); path.append(SettingsPage.connections) }
      }
      // feature: contours.review, contours.edit, contours.floors, contours.quote, statements.edit
      .navigationDestination(for: ContourRoute.self) { r in
        ContourScreen(store: store, route: r, open: { path.append($0) }, back: { if !path.isEmpty { path.removeLast() } })
      }
      // feature: circles.edit
      .navigationDestination(for: CirclesRoute.self) { r in
        CirclesScreen(store: store, route: r, open: { path.append($0) }, back: { if !path.isEmpty { path.removeLast() } })
      }
      // feature: peers.pair, peers.verify, peers.ask, peers.remove, peers.rejoin, peers.revoke
      .navigationDestination(for: PeersRoute.self) { r in
        PeersScreen(store: store, route: r, open: { path.append($0) }, back: { if !path.isEmpty { path.removeLast() } })
      }
      // feature: asks.outgoing
      .navigationDestination(for: AskedByMeRoute.self) { _ in AskedByMeScreen(store: store) }
      // feature: memory.page
      .navigationDestination(for: MemoryRoute.self) { r in
        switch r {
        case .details: MemoryDetailsScreen(store: store)
        case .review(let k): MemoryReviewScreen(store: store, kind: k) { id in model.chatRequest = id }
        }
      }
    }
  }

  private var account: String {
    let host = URLComponents(string: store.session.server)?.host ?? store.session.server
    return store.session.ownerName.isEmpty ? host : "\(store.session.ownerName) · \(host)"
  }

  @ViewBuilder private func row(_ p: PhonePlace) -> some View {
    let attention = p == .memory ? MemoryOverview(memoryImport: feed.status, connections: feed.connections, health: nil, setup: feed.sources).badge
      : p == .inbox ? inbox.unread : p == .asks ? store.circles.asksBadge : 0
    HStack {
      Label(p.title, systemImage: p.symbol)
      Spacer()
      if attention > 0 { Text("\(attention)").font(.caption.weight(.semibold)).foregroundStyle(.white).padding(.horizontal, 7).padding(.vertical, 2).background(Capsule().fill(.red)) }
    }
  }

  @ViewBuilder private func destination(_ p: PhonePlace) -> some View {
    switch p {
    case .memory:
      MemoryScreen(store: store, open: { r in
        switch r {
        case .memory(let m): path.append(m)
        case .source(let s): path.append(s)
        case .contours(let r): path.append(r)
        }
      }, openChat: { id in model.chatRequest = id }) { path.append(PhonePlace.settings); path.append(SettingsPage.connections) }
    case .inbox: InboxScreen(inbox: inbox)
    case .asks: AsksScreen(store: store)
    case .favourites:
      FavouritesScreen(store: store) { f in model.openMessage(chatId: f.chatId, messageId: f.message.id) }
    case .settings: SettingsScreen(model: model, store: store)
    case .notes: NotesScreen(store: store)
    case .people: PeopleScreen(store: store)
    case .graphs: GraphsScreen(store: store)
    }
  }
}

extension PhonePlace {
  var title: String {
    switch self {
    case .memory: String(localized: "Memory")
    case .inbox: String(localized: "Inbox")
    case .asks: String(localized: "Asks")
    case .favourites: String(localized: "Favourites")
    case .people: String(localized: "People")
    case .graphs: String(localized: "Graphs")
    case .notes: String(localized: "Notes")
    case .settings: String(localized: "Settings")
    }
  }

  var symbol: String {
    switch self {
    case .memory: "brain"
    case .inbox: "tray"
    case .asks: "questionmark.bubble"
    case .favourites: "star"
    case .people: "person.2"
    case .graphs: "circle.hexagongrid"
    case .notes: "doc.text"
    case .settings: "gearshape"
    }
  }
}
