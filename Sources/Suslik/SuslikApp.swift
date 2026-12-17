import SwiftUI
import SuslikKit
import SuslikUI

/// Launch options: `--demo` runs on the in-process demo server; `--screenshot DIR` (with `--demo`) saves window
/// captures for CI and quits; `--appearance light|dark` and `--size WxH` fix the look for those captures.
struct LaunchOptions {
  let demo: Bool
  let screenshotDir: String?
  let appearance: String?
  let size: CGSize?
  /// `--stress N` (with `--screenshot DIR` for its log): N rounds of switching chats, places and panels, then quit.
  let stress: Int?
  /// `--bench-scroll` (with `--demo`): scroll a 500-message chat and log its frame times, then quit (ScrollBench.swift);
  /// `--bench-out FILE` for where the report goes.
  var benchScroll = false
  var benchOut: String?
  /// `--captures graphs` (with `--screenshot DIR`): only the Graphs section's pictures, light and dark at two window
  /// sizes in one run (a short run on the owner's Mac). feature: graphs
  var captures: String?
  /// `--capture-display` (with `--screenshot DIR`): the run's window on a Retina display of its own (CaptureDisplay),
  /// for a Mac without a monitor (CI's Mac builder).
  var captureDisplay = false
  /// `--demo-time HH:MM` (with `--demo`): the demo's own clock starts today at that local time, so its chats read the
  /// same whenever the pictures are taken (the landing page's screenshots are taken late in the morning).
  var demoTime: Date?

  static let current: LaunchOptions = {
    let a = ProcessInfo.processInfo.arguments
    func value(_ k: String) -> String? { a.firstIndex(of: k).flatMap { a.indices.contains($0 + 1) ? a[$0 + 1] : nil } }
    var size: CGSize?
    if let s = value("--size")?.split(separator: "x"), s.count == 2, let w = Double(s[0]), let h = Double(s[1]) {
      size = CGSize(width: w, height: h)
    }
    /// "HH:MM" -> today at that local time; nil for anything else.
    func todayAt(_ hm: String) -> Date? {
      let p = hm.split(separator: ":").compactMap { Int($0) }
      guard p.count == 2, (0..<24).contains(p[0]), (0..<60).contains(p[1]) else { return nil }
      return Calendar.current.date(bySettingHour: p[0], minute: p[1], second: 0, of: Date())
    }
    return LaunchOptions(demo: a.contains("--demo"), screenshotDir: value("--screenshot"), appearance: value("--appearance"), size: size,
                         stress: value("--stress").flatMap(Int.init), benchScroll: a.contains("--bench-scroll"), benchOut: value("--bench-out"),
                         captures: value("--captures"), captureDisplay: a.contains("--capture-display"),
                         demoTime: value("--demo-time").flatMap(todayAt))
  }()
}

@MainActor @Observable
final class AppModel {
  /// The one model (the hot key, notifications and the menu bar reach the store through it).
  static weak var shared: AppModel?
  /// The account signed in. Whatever changes it (sign-in, sign-out, pairing, the demo), all that was the last one's
  /// goes with it here: what it asked the window to open, the notifications' account, the Ask panel and the search.
  var store: Store? {
    didSet {
      requests.account(is: store)
      notifier.store = store
      if store?.instance != oldValue?.instance {
        quickAsk.accountChanged()
        SearchPalette.shared.accountChanged()
      }
    }
  }
  var signingIn = false
  var error: String?
  /// A pairing link waiting for the user's yes; every route (suslik:// link, pasted link) ends here and nowhere else. feature: auth.pair
  var pendingPair: PairLink?
  /// The first run's optional "Connect your sources" (ConnectSourcesSheet), offered after a sign-in. feature: connect.list
  var sourcesStep: SourcesStep?
  /// Pairs with a server: link and device name in, session out. Tests swap it.
  var pairer: @Sendable (PairLink, String) async throws -> Session = { link, device in
    try await GatewayClient(server: link.server, token: nil).pair(code: link.code, deviceName: device, deviceID: DeviceID.current())
  }
  /// The backend a session talks to; tests give a demo one.
  var backendFor: @MainActor (Session) -> Backend = { AppModel.gateway(for: $0) }

  // feature: offline.cache
  /// Where the app keeps its files (Application Support/Suslik).
  static var supportDir: URL { AppIdentity.current.supportDirectory }

  /// The gateway of a signed-in session, its answers kept in the account's folder on this Mac (AccountFiles).
  static func gateway(for s: Session) -> GatewayClient {
    GatewayClient(server: s.server, token: s.token, cache: ResponseCache(dir: AccountFiles(root: supportDir, session: s).responses))
  }
  /// False in tests: nothing reaches the Keychain, the disk or the updater.
  var persists = true
  /// What the main window is asked to open, the notifications and the Ask panel (tests: their own). feature: deeplinks
  @ObservationIgnored let requests: ShowRequests
  @ObservationIgnored let notifier: Notifier
  @ObservationIgnored let quickAsk: QuickAsk

  init() {
    requests = .shared
    notifier = .shared
    quickAsk = .shared
    defer { AppModel.shared = self }
    AppRun.demo = LaunchOptions.current.demo
    if LaunchOptions.current.demo {
      openDemo()
      requests.account(is: store)
    } else {
      launch(with: SessionStore.load())
    }
  }

  /// The session this Mac kept, opened as the app starts: what a link or a notification that started the app asked
  /// for still opens in it. With none, it is signed out, and what is asked for before he signs in is for nobody.
  func launch(with s: Session?) {
    if let s { open(s, backend: backendFor(s), persistOutbox: persists) }
    requests.account(is: store)
  }

  /// Test-only: no session loaded, no demo, no keychain.
  init(testing: Void, requests: ShowRequests = ShowRequests(showWindow: { nil }), notifier: Notifier? = nil, quickAsk: QuickAsk? = nil) {
    self.requests = requests
    self.notifier = notifier ?? Notifier(requests: requests)
    self.quickAsk = quickAsk ?? QuickAsk(requests: requests)
    persists = false
  }

  // feature: auth.sign_in
  /// The in-process demo is on screen (the sign-in's "Try the Demo", or `--demo`): nothing of it is kept, it signs in
  /// nowhere and sends nothing anywhere.
  private(set) var demo = false

  /// "Try the Demo": the in-process demo server, the same one `--demo` opens, without a restart. Nothing is kept on
  /// disk and no session is saved; the Keychain's sign-in and the last server stay as they were.
  func openDemo() {
    guard store == nil else { return }
    demo = true
    AppRun.demo = true
    error = nil
    let backend = DemoBackend(now: LaunchOptions.current.demoTime ?? Date(), benchMessages: LaunchOptions.current.benchScroll ? ScrollBench.messages : 0, tidy: true,
                              organiser: true)
    open(Self.demoSession, backend: backend, persistOutbox: false)
  }

  static let demoSession = Session(server: "demo", token: "demo", ownerName: "Alex", botName: "Суслик")

  /// Leaving the demo: back to the sign-in, with no server asked and the saved sign-in untouched.
  private func leaveDemo() {
    guard let store else { return }
    LocalTools.shared.detach()
    store.stop()
    self.store = nil
    demo = false
    AppRun.demo = LaunchOptions.current.demo
  }

  func open(_ s: Session, backend: Backend, persistOutbox: Bool) {
    let dir = AppModel.supportDir
    let store = Store(session: s, backend: backend, outbox: Outbox(url: persistOutbox ? dir.appendingPathComponent("outbox.json") : nil),
                      finishedRuns: FinishedRuns(url: persistOutbox ? dir.appendingPathComponent("thinking-steps.json") : nil))
    store.drafts = Drafts(url: persistOutbox ? dir.appendingPathComponent("drafts.json") : nil)
    store.changes = PendingChanges(url: persistOutbox ? dir.appendingPathComponent("pending-changes.json") : nil)
    // feature: chats.sync.drafts
    store.draftClock = DraftClock(url: persistOutbox ? dir.appendingPathComponent("draft-sync.json") : nil)
    store.useComments(url: persistOutbox ? dir.appendingPathComponent("comments.json") : nil)
    // feature: offline.cache
    // The chats as this Mac last saw them, drawn in the first frame; the server's list follows.
    store.useKept(url: persistOutbox ? AccountFiles(root: dir, session: s).store : nil)
    // feature: chats.folders.tidy
    store.useTidyCache(url: persistOutbox ? dir.appendingPathComponent("tidy.json") : nil)
    // Changes made offline (read, mute, archive, rename, Inbox), sent when the server is back.
    store.actions = ActionQueue(url: persistOutbox ? AccountFiles(root: dir, session: s).actions : nil)
    // feature: memory.sources
    store.memorySources = Self.memorySources(root: dir, session: s, backend: backend, keep: persistOutbox)
    // feature: notify.actions
    // Each notification says the account it is from: this one's, whichever is signed in when it is made.
    store.onBotReply = { [weak store, notifier] chat, message, shown in
      if let store { notifier.botReplied(chat: chat, message: message, shown: shown, in: store) }
    }
    store.onChatRead = { [notifier] in notifier.chatRead($0) }
    store.onInboxNotify = { [weak store, notifier] id in if let store { notifier.inboxArrived(id, in: store) } }
    store.start()
    // feature: chat.attach
    // Composer copies nothing refers to any more (demo runs keep no outbox or drafts, so they leave them alone).
    if persistOutbox { store.sweepComposerFiles() }
    self.store = store
    // feature: live.session
    // Live calls an earlier run could not hand over (the gateway was away at Stop, the app quit mid-call): finished now.
    if persistOutbox {
      let transport = GatewayLiveTransport(server: s.server, token: s.token)
      Task { await LiveRecovery.shared.run(transport: transport, mayStartSession: LiveController.noCallLive) }
    }
    // feature: meetings.call_record
    // Calls are recorded from now on; what an earlier run left (a call cut off by a crash, an upload not done) is
    // finished and sent to this account's server.
    if persistOutbox { CallRecording.shared.attach() }
    // feature: local_mcp.relay
    LocalTools.shared.attach(store)
    // The demo reports nothing (its answers are made up, and the report's gate is kept on disk).
    if persistOutbox { DiagnosticsReporter.report(store) }
    // feature: updates
    UpdateWatch.shared.refresh(store, force: true)
  }

  // feature: memory.sources
  /// The account's Memory source changes: its own file in the account's folder (gone at sign-out with the folder; the
  /// file every account shared before moves in once, if it was this account's), sent to this session's server only.
  /// [keep] false keeps them in memory (the demo, tests).
  static func memorySources(root: URL, session s: Session, backend: Backend, keep: Bool) -> MemorySourceCache {
    let account = MemorySourceCache.tag(s.token)
    let file = AccountFiles(root: root, session: s).memorySources
    if keep { MemorySourceCache.adopt(shared: root.appendingPathComponent("memory-sources.json"), into: file, account: account) }
    return MemorySourceCache(url: keep ? file : nil, account: account, backend: backend as? SectionsBackend)
  }

  func signIn(server: String, username: String, password: String, totp: String) async {
    signingIn = true; error = nil
    defer { signingIn = false }
    do {
      let device = "Mac · " + (Host.current().localizedName ?? "Suslik for macOS")
      let s = try await GatewayClient(server: server, token: nil).login(username: username, password: password, totp: totp, deviceName: device)
      SessionStore.save(s)
      Updates.shared.startIfSignedIn()
      open(s, backend: AppModel.gateway(for: s), persistOutbox: true)
      Task { await offerSources() }
    } catch {
      self.error = PlainReason.of(error)
    }
  }

  // feature: auth.pair
  /// Any route's pairing link: ask first, never pair on arrival.
  func receive(_ link: PairLink) {
    error = nil
    pendingPair = link
    if persists { MainWindow.show() }
  }

  /// The only caller of `pairer`. Pairs first, then (if another session is open) signs it out, so a refused code
  /// never costs the user the session they have.
  func confirmPair() async {
    guard let link = pendingPair else { return }
    await pair(with: link)
  }

  /// Pairs with [link] after the user has said yes: through the sheet, or by running this Mac's own setup
  /// (the done screen), which is the only caller that skips the sheet.
  /// [offerSources] false: the caller offers "Connect your sources" itself (this Mac's own setup's done screen).
  func pair(with link: PairLink, offerSources offer: Bool = true) async {
    guard !signingIn else { return }
    signingIn = true; error = nil
    defer { signingIn = false }
    do {
      let device = "Mac · " + (Host.current().localizedName ?? "Suslik for macOS")
      let s = try await pairer(link, device)
      if let old = store {
        Task { try? await old.backend.logout() }
        LocalTools.shared.detach()
        old.stop()
        self.store = nil
        old.memorySources?.close()   // before its folder goes: a late save would bring it back
        if persists && !demo {
          AccountFiles(root: AppModel.supportDir, session: old.session).remove(); notifier.signedOut()
          LocalTools.shared.signedOut(old.session)
          // feature: meetings.call_record
          // Another account stops the call being recorded; the same one, paired again, goes on.
          CallRecording.shared.paired(old.session, with: s)
        }
        demo = false; AppRun.demo = LaunchOptions.current.demo
      }
      if persists { SessionStore.save(s); Updates.shared.startIfSignedIn() }
      pendingPair = nil
      open(s, backend: backendFor(s), persistOutbox: persists)
      if offer && persists { Task { await offerSources() } }
    } catch PairError.invalid {
      error = String(localized: "This setup link has expired or was already used. Show a new code in Suslik on a device that is signed in (Settings ▸ Devices ▸ Connect a Device).")
    } catch PairError.tooManyTries(let seconds) {
      error = String(localized: "Too many tries. Wait \(max(1, seconds / 60)) minutes and try again.")
    } catch {
      self.error = PlainReason.of(error)
    }
  }

  var signingOut = false

  /// Revokes this Mac's token on the server first (so it is no longer valid anywhere), then forgets the session here.
  /// Offline, the local sign-out still happens; the device stays listed until it is signed out from another one.
  func signOut() { signOut(revoke: true) }

  /// [revoke] false skips the server (one that no longer exists would only make it wait for the request to time out).
  func signOut(revoke: Bool) {
    guard let store, !signingOut else { return }
    if demo { leaveDemo(); return }
    signingOut = true
    // feature: memory.sources
    let unsent = store.memorySources?.unsent ?? 0
    store.memorySources?.close()   // nothing more is sent or saved: its folder goes below
    Task {
      if revoke { try? await store.backend.logout() }
      LocalTools.shared.detach()
      store.stop()
      self.store = nil
      signingOut = false
      if persists {
        // feature: offline.cache
        // What this account kept on this Mac (its chats and pages) goes with it.
        AccountFiles(root: AppModel.supportDir, session: store.session).remove()
        // feature: meetings.call_record
        // A call being recorded stops and is saved; its recordings wait on this Mac for this account.
        CallRecording.shared.signedOut()
        // feature: local_mcp.host
        // Its tools stay for its next sign-in; its call log goes (ToolOwnerChoices.signOutRemoves).
        LocalTools.shared.signedOut(store.session)
        notifier.signedOut()
        SessionStore.clear()
        // What Connections showed (account names) does not outlive the session.
        ConnectCache(server: store.session.server).forget()
        if MemorySourceChoices.sayUnsentAtSignOut, unsent > 0 { self.error = String(localized: "\(unsent) Memory changes weren't sent.") }
      }
    }
  }

  // feature: connect.list
  /// The first run's optional "Connect your sources", once per server on this Mac (SourcesStepMemory), and only when the
  /// server answers Connections (its owner, with the connector); otherwise nothing is said. The answer seeds the sheet.
  func offerSources() async {
    guard let store else { return }
    let server = store.session.server
    let memory = SourcesStepMemory()
    guard !memory.offered(server), let list = try? await store.backend.connections(), self.store === store else { return }
    memory.markOffered(server)
    sourcesStep = SourcesStep(server: server, seed: list)
  }

  struct SourcesStep: Identifiable {
    let server: String
    let seed: Connections
    var id: String { server }
  }

  // feature: setup.local_mac
  /// After this Mac's Suslik was removed: a session on it (its public name [host]) would talk to nothing, so it ends
  /// here at once, without asking the deleted server. A session on any other server is left alone.
  func signOut(ifOn host: String?) {
    guard let host, !host.isEmpty, let s = store?.session,
          URLComponents(string: ServerAddress.normalize(s.server) ?? s.server)?.host?.lowercased() == host.lowercased() else { return }
    signOut(revoke: false)
  }
}

extension AppModel: SignInModel {
  var currentServer: String? { store?.session.server }
}

// feature: setup.local_mac
/// The sign-in screen's way to a server of his own on this Mac.
struct RunOnThisMacLink: View {
  @Environment(\.openWindow) private var openWindow
  var body: some View { Button("Run Suslik on This Mac…") { openWindow(id: "setup") }.buttonStyle(.link) }
}

/// Suslik's menu entry for "Run Suslik on This Mac". feature: setup.local_mac
private struct RunOnThisMacButton: View {
  @Environment(\.openWindow) private var openWindow
  var body: some View { Button("Run Suslik on This Mac…") { openWindow(id: "setup") } }
}

/// What the main window shows: the account's window, or the sign-in form.
struct MainContent: View {
  @Bindable var model: AppModel

  /// The account's window's identity: its store's own (an ObjectIdentifier comes back once a store is freed).
  static func identity(of store: Store) -> AnyHashable { store.instance }

  var body: some View {
    if let store = model.store {
      RootView(store: store, requests: model.requests, signOut: model.signOut)
        // feature: deeplinks
        // Another account starts with a window of its own: its place, its chats and its models, nothing of the last one.
        .id(Self.identity(of: store))
        // feature: connect.list
        .sheet(item: $model.sourcesStep) { step in
          ConnectSourcesSheet(backend: store.backend, server: step.server, seed: step.seed) { model.sourcesStep = nil }
            // A key opens in Settings ▸ Secrets, the MCP servers on this Mac in Settings ▸ Tools.
            .environment(\.openSecret) { SettingsRouter.shared.openSecret($0); SettingsRouter.shared.open(page: nil) }
            .environment(\.openLocalTools) { SettingsRouter.shared.open(page: "tools") }
            .environment(\.askSuslik) { SharedIn.post(files: [], text: $0) }
        }
    } else {
      LoginView(model: model) { RunOnThisMacLink() }
    }
  }
}

@main
struct SuslikApp: App {
  @State private var model = AppModel()
  @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

  var body: some Scene {
    // Suslik Exp names its windows so (AppIdentity), the experimental app beside Suslik.
    WindowGroup(AppIdentity.current.name, id: "main") {
      MainContent(model: model)
      .frame(minWidth: 720, minHeight: 480)
      .sheet(isPresented: Binding(get: { model.pendingPair != nil }, set: { if !$0 { model.pendingPair = nil } })) { PairConfirmSheet(model: model) }
      .modifier(CatchOpenSettings())
      // feature: deeplinks
      // An own link clicked anywhere in the window stays in the app (a view that knows better handles it first).
      .environment(\.openURL, Platform.openURLAction)
      .preferredColorScheme(LaunchOptions.current.appearance == "dark" ? .dark : LaunchOptions.current.appearance == "light" ? .light : nil)
    }
    // feature: deeplinks
    // No URL makes a window: without this SwiftUI answers every URL opened from outside (and every own link the app
    // handed to the system) with one more main window (the "supplier-calls.csv" link, owner). The
    // AppDelegate routes them all to the one window (DeepLinks).
    .handlesExternalEvents(matching: [])
    .defaultSize(LaunchOptions.current.size ?? CGSize(width: 1180, height: 780))
    .windowToolbarStyle(.unified)
    .commands {
      UpdateCommands()
      TextSizeCommands()
      CommandGroup(replacing: .newItem) {
        Button("New Chat") { NotificationCenter.default.post(name: .suslikNewChat, object: nil) }.keyboardShortcut("n")
      }
      CommandGroup(after: .textEditing) {
        // feature: search.universal
        Button("Search Everything…") { SearchPalette.shared.toggle(store: model.store) }.keyboardShortcut("k")
      }
      CommandGroup(after: .newItem) {
        RunOnThisMacButton()
        Button("Ask Суслик…") { QuickAsk.shared.show(store: model.store) }
          // The global shortcut (Settings ▸ General) opens it from anywhere; no fixed menu shortcut to go stale.
        // feature: live.session
        Button(LiveController.shared.listening ? "Stop Live Assistant" : "Live Assistant…") {
          if LiveController.shared.listening { LiveController.shared.stop() } else { LiveController.shared.open(store: model.store) }
        }
        // feature: live.room
        Button("Listen to a Meeting in the Room…") { LiveController.shared.start(store: model.store, room: true) }
          .disabled(LiveController.shared.active)
        Button("Chat About Chats…") { NotificationCenter.default.post(name: .suslikShow, object: "merge") }
          .keyboardShortcut("n", modifiers: [.command, .shift])
        Button("New Folder…") { NotificationCenter.default.post(name: .suslikNewFolder, object: nil) }
          .keyboardShortcut("n", modifiers: [.command, .option])
      }
      CommandMenu("Go") {
        Button("Favourites") { NotificationCenter.default.post(name: .suslikShow, object: "favourites") }
          .keyboardShortcut("f", modifiers: [.command, .shift])
        Button("Files") { NotificationCenter.default.post(name: .suslikShow, object: "files") }
          .keyboardShortcut("o", modifiers: [.command, .shift])
        Button("Folder Suggestions") { NotificationCenter.default.post(name: .suslikShow, object: "suggestions") }
        Button("Archive") { NotificationCenter.default.post(name: .suslikShow, object: "archive") }
        Divider()
        Button("Inbox") { NotificationCenter.default.post(name: .suslikShow, object: "inbox") }
          .keyboardShortcut("i", modifiers: [.command, .shift])
        Button("Meetings") { NotificationCenter.default.post(name: .suslikShow, object: "meetings") }
          .keyboardShortcut("m", modifiers: [.command, .shift])
        Button("People") { NotificationCenter.default.post(name: .suslikShow, object: "people") }
          .keyboardShortcut("p", modifiers: [.command, .shift])
        // feature: graphs
        Button("Graphs") { NotificationCenter.default.post(name: .suslikShow, object: "graphs") }
          .keyboardShortcut("r", modifiers: [.command, .shift])
        Button("Notes") { NotificationCenter.default.post(name: .suslikShow, object: "notes") }
          .keyboardShortcut("e", modifiers: [.command, .shift])
        Button("Map") { NotificationCenter.default.post(name: .suslikShow, object: "map") }
      }
      ChatCommands()
      // feature: chats.folders.shortcuts
      CommandMenu("Folders") {
        Button("All Chats") { NotificationCenter.default.post(name: .suslikFolder, object: 0) }.keyboardShortcut("1")  // ⌘0 is View ▸ Actual Size (text size), as on every Mac
        ForEach(1..<9) { i in
          Button("Folder \(i)") { NotificationCenter.default.post(name: .suslikFolder, object: i) }
            .keyboardShortcut(KeyEquivalent(Character(String(i + 1))))  // as Mail numbers its mailboxes
        }
      }
    }
    // feature: setup.local_mac
    Window("Run Suslik on This Mac", id: "setup") {
      LocalSetupView(setup: LocalMacSetup.shared, model: model)
        .preferredColorScheme(LaunchOptions.current.appearance == "dark" ? .dark : LaunchOptions.current.appearance == "light" ? .light : nil)
    }
    // feature: deeplinks
    // No URL opens it either: with the main window declining them, SwiftUI gave the next scene that takes them (this
    // one) every link opened from outside (`--captures file-links`, 2026-11-27).
    .handlesExternalEvents(matching: [])
    .defaultSize(width: 760, height: 640)
    Settings {
      SettingsView(model: model).environment(\.openURL, Platform.openURLAction)
    }
    // Each tab's frame sizes the window; only Secrets lets it be resized.
    .windowResizability(.contentSize)
    MenuBarExtra {
      MenuBarContent(model: model).environment(\.backend, model.store?.backend).environment(\.openURL, Platform.openURLAction)
    } label: {
      let n = model.store?.unreadChats.count ?? 0
      // feature: live.panel
      // While the live assistant listens the menu bar says so, whatever else is open.
      if LiveController.shared.listening {
        Image(systemName: "waveform.circle.fill").symbolRenderingMode(.palette).foregroundStyle(.white, .red)
      } else {
        Image(systemName: n > 0 ? "bubble.left.and.text.bubble.right.fill" : "bubble.left.and.text.bubble.right")
      }
      if n > 0 { Text("\(n)") }
    }
    .menuBarExtraStyle(.window)
  }
}

extension Notification.Name {
  static let suslikNewChat = Notification.Name("suslik.newChat")
  static let suslikSearch = Notification.Name("suslik.search")
  static let suslikFolder = Notification.Name("suslik.folder")
  /// "chat:<id>[:<messageId>]", "files", "favourites", "forward:<chatId>", "merge" (RootView.show).
  static let suslikShow = Notification.Name("suslik.show")
  static let suslikForward = Notification.Name("suslik.forward")
  static let suslikMerge = Notification.Name("suslik.merge")
  static let suslikChatFiles = Notification.Name("suslik.chatFiles")
  /// Open the steps of a reply (object: its message id).
  static let suslikShowSteps = Notification.Name("suslik.showSteps")
}

final class AppDelegate: NSObject, NSApplicationDelegate {
  /// The app's own links, wherever they are clicked or opened, go to DeepLinks (feature: deeplinks).
  @MainActor func applicationWillFinishLaunching(_ notification: Notification) {
    Platform.openOwnLink = { DeepLinks.open($0) }
    // A graph's links (a tie's chat, a circle's meetings) go where the Graphs section always sent them.
    GraphLinks.follow = { Sections.follow($0) }
    // feature: deeplinks, notify.actions
    // Before anything can end the launch early (the offer to move to Applications): a notification click that
    // started the app reaches it, and his typing and clicks in the window count from the first.
    if !LaunchOptions.current.demo { Notifier.shared.becomeDelegate() }
    ShowRequests.shared.watchInput()
  }

  func applicationDidFinishLaunching(_ notification: Notification) {
    // A bare executable launched outside a bundle starts as a background app: make it a regular one with a window.
    NSApp.setActivationPolicy(.regular)
    AppAppearance.apply()  // feature: settings.appearance
    NSApp.activate()
    // Launched from Downloads or the disk image: offer once to move to Applications (and relaunch from there).
    if MoveToApplications.offerIfNeeded() { return }
    _ = Updates.shared  // starts Sparkle: its scheduled check, and the menu item's state
    if !LaunchOptions.current.demo { Notifier.shared.requestPermission() }
    // feature: local_mcp.host
    LocalTools.shared.launch()
    // feature: setup.local_mac
    if !LaunchOptions.current.demo { Task { await LocalLifecycle.shared.launch() } }
    HotKey.pressed = { QuickAsk.shared.toggle(store: AppModel.shared?.store) }
    HotKey.livePressed = { LivePanel.shared.toggle() }
    NSApp.servicesProvider = self
    // AppKit registers the provider under the process name, "Suslik" in Suslik Exp too: that app's Services go to
    // its own port (scripts/bundle.sh, NSPortName), or the system hands them to whichever app took "Suslik" first.
    if let port = (Bundle.main.infoDictionary?["NSServices"] as? [[String: Any]])?.first?["NSPortName"] as? String,
       port != ProcessInfo.processInfo.processName {
      NSRegisterServicesProvider(self, NSServiceProviderName(port))
    }
    NSUpdateDynamicServices()
    if LaunchOptions.current.screenshotDir == nil { HotKey.register() }
    if let dir = LaunchOptions.current.screenshotDir, LaunchOptions.current.captureDisplay {
      // The display takes a moment to reach NSScreen.screens.
      CaptureDisplay.start()
      DispatchQueue.main.asyncAfter(deadline: .now() + 2) { MainActor.assumeIsolated { Screenshots.run(into: dir) } }
    } else if let dir = LaunchOptions.current.screenshotDir { Screenshots.run(into: dir) }
    else if LaunchOptions.current.benchScroll, LaunchOptions.current.demo { ScrollBench.run() }
    NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
      MainActor.assumeIsolated {
        DiagnosticsReporter.report(AppModel.shared?.store)
        UpdateWatch.shared.refresh(AppModel.shared?.store)
      }
    }
    NotificationCenter.default.addObserver(forName: UpdatesSettings.appChecked, object: nil, queue: .main) { _ in
      MainActor.assumeIsolated { UpdateWatch.shared.refresh(AppModel.shared?.store, force: true) }
    }
  }

  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

  /// suslik:// links (other apps, the browser, `open suslik://…`) go where they point, in the main window there is;
  /// files dropped on the Dock icon or opened with Suslik (Finder ▸ Open With) make a new chat with them in its composer.
  /// Only here: the scene takes no URL events (SuslikApp), or SwiftUI opens one more main window for each.
  @MainActor func application(_ application: NSApplication, open urls: [URL]) {
    for u in urls where Platform.isOwnLink(u) { DeepLinks.open(AppIdentity.current.internalLink(u)) }
    SharedIn.post(files: urls.filter(\.isFileURL), text: "")
  }

  /// Services ▸ "New Suslik Chat" from Finder (files) or any app (selected text).
  @MainActor @objc func newChatWithSelection(_ pboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
    let files = (pboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
    let text = files.isEmpty ? (pboard.string(forType: .string) ?? "") : ""
    SharedIn.post(files: files, text: text)
  }
}

// feature: share_in
/// Something shared into Suslik from outside the app; RootView opens a new chat with it.
struct SharedIn {
  let files: [URL]
  let text: String

  /// Held until a main window takes it (ShowRequests), in the account signed in now.
  @MainActor static func post(files: [URL], text: String, requests: ShowRequests = .shared) {
    guard !files.isEmpty || !text.isEmpty else { return }
    requests.share(SharedIn(files: files, text: text))
  }
}
