import CirclesCore
import SwiftUI
import SuslikKit
import SuslikUI

/// Launch options (the simulator's captures and UI checks): `-demo` runs on the in-process demo server, `-screen
/// <chats|chat|memory|settings|connections|connections-addons|connections-addon|connections-addon-failed|connections-addon-proposal|google-setup|login|file-link-message|file-link|tidy|tidy-confirm|tidy-all-confirm|
/// tidy-combining|tidy-closed|tidy-done|tidy-retry|tidy-combined|tidy-undo|tidy-offline|hint|newthread-menu|newthread-starting|
/// newthread-move|newthread|newthread-source|newthread-offline|push-ask|push-delivered|settings-chats|settings-passkeys|settings-devices|
/// settings-connect-device|settings-notifications|settings-appearance|settings-storage|settings-diagnostics|settings-read-aloud|chats-search|chat-failed|
/// chat-reading|chat-picture|chat-export|favourites|favourite-open|inbox|inbox-item|inbox-proposal|inbox-approve|sources|skill|
/// files-select|files-sort|chats-offline|share-in>`
/// opens that screen, `-folder <id>` the chat list's folder, `-appearance light|dark` fixes the look, `-memory-import
/// <state>` puts the demo's memory import in that state (MemoryImport.Demo).
struct PhoneLaunch {
  let demo: Bool
  let screen: String?
  let appearance: String?
  /// `-scroll end`: the screen's list scrolled to its end (the captures check the last row clears the tab bar).
  var scrollEnd = false
  /// `-folder <id>`: the chat list shows that folder (feature: chats.folders.tidy).
  var folder: Int64?
  /// `-memory-import <state>`: the demo's memory import in that state (feature: memory.page).
  var memoryImport: MemoryImport.Demo?

  static let current: PhoneLaunch = {
    let a = ProcessInfo.processInfo.arguments
    func value(_ k: String) -> String? { a.firstIndex(of: k).flatMap { a.indices.contains($0 + 1) ? a[$0 + 1] : nil } }
    return PhoneLaunch(demo: a.contains("-demo"), screen: value("-screen"), appearance: value("-appearance"), scrollEnd: value("-scroll") == "end",
                       folder: value("-folder").flatMap { Int64($0) }, memoryImport: value("-memory-import").flatMap(MemoryImport.Demo.init(rawValue:)))
  }()
}

// iOS only: the iPhone's session lifecycle (the Mac's AppModel also drives its windows, menu bar, updater and local
// tools); the steps themselves are SuslikKit's and the screens SuslikUI's.
@MainActor @Observable
final class PhoneModel: SignInModel {
  /// The account signed in. Another one (sign-in, sign-out, pairing, the demo) drops what the last one asked to open.
  /// feature: deeplinks
  var store: Store? {
    didSet {
      guard store?.instance != oldValue?.instance else { return }
      chatRequest = nil; noteRequest = nil; personRequest = nil; settingsRequest = nil; inboxRequest = nil; sourcesStep = nil; skillRequest = nil
      tabRequest = nil; meetingRequest = nil; placeRequest = nil
      mapRequest = nil; peersRequest = nil
    }
  }
  /// The account's voice changes, app-wide (feature: meetings.voice_naming_progress): set with `store`.
  var naming: PhoneNaming?
  var signingIn = false
  var error: String?
  var pendingPair: PairLink?
  var currentServer: String? { store?.session.server }

  static var support: URL {
    AppIdentity.current.supportDirectory
  }

  init() {
    LaunchTiming.mark("model")
    AppRun.demo = PhoneLaunch.current.demo
    // The app's own links, tapped anywhere in it, come here (feature: deeplinks).
    Platform.openOwnLink = { [weak self] in self?.handle($0) }
    if PhoneLaunch.current.demo {
      if PhoneLaunch.current.screen != "login" { openDemo() }
      // The captures' first run (feature: connect.setup): the step as it is offered after a sign-in.
      // The captures' skill page (feature: skills).
      if PhoneLaunch.current.screen == "skill" { skillRequest = SkillRoute(name: "gmail-bulk-triage", at: nil) }
      if PhoneLaunch.current.screen == "sources", let d = UserDefaults(suiteName: "suslik.captures.sources") {
        d.removePersistentDomain(forName: "suslik.captures.sources")
        Task { await offerSources(memory: SourcesStepMemory(defaults: d)) }
      }
    } else if let s = SessionStore.load() {
      open(s, backend: Self.gateway(s), persist: true)
    }
  }

  // feature: offline.cache
  /// The gateway for [s], its answers kept in the account's folder on this iPhone (SuslikKit's ResponseCache, as the
  /// Mac's): every place opens from what it showed last time, and still opens with the network gone.
  static func gateway(_ s: Session) -> GatewayClient {
    GatewayClient(server: s.server, token: s.token, cache: ResponseCache(dir: AccountFiles(root: support, session: s).responses))
  }

  /// What the account keeps in its folder besides the answers (AccountFiles): the chats, folders, favourites and recent
  /// messages, drawn in the first frame (Store.useKept), and the changes made offline (read, mute, archive, rename,
  /// Inbox), sent when the server is back. [persist] false keeps nothing (the demo, tests). Called before `start()`.
  static func keep(_ store: Store, root: URL, persist: Bool) {
    let files = AccountFiles(root: root, session: store.session)
    store.useKept(url: persist ? files.store : nil)
    store.actions = ActionQueue(url: persist ? files.actions : nil)
    // Contours' changes made offline (review answers, marks, names, flags, floors, statements), as the Mac keeps them.
    store.useContours(url: persist ? files.contours : nil)
    // feature: asks.list
    store.useCircles(dir: persist ? files.dir : nil, keychain: AppIdentity.current.keychainService("me.jagajaga.suslik.circles"))
  }

  /// The in-process demo is on screen (the sign-in's "Try the Demo", or `-demo`): nothing of it is kept, and it signs
  /// in nowhere and sends nothing anywhere.
  private(set) var demo = false

  /// "Try the Demo" (feature: auth.demo): the in-process demo server, with nothing kept on disk and no session saved.
  /// The Keychain's sign-in and the last server stay as they were.
  func openDemo() {
    demo = true
    AppRun.demo = true
    error = nil
    // `-memory-import <state>` (the captures): the memory import in that demo state (MemoryImport.Demo) from the start.
    open(Self.demoSession, backend: DemoBackend(tidy: true, organiser: true, memoryImport: PhoneLaunch.current.memoryImport), persist: false)
  }

  static let demoSession = Session(server: "demo", token: "demo", ownerName: "Alex", botName: "Суслик")

  func open(_ s: Session, backend: Backend, persist: Bool) {
    let dir = Self.support
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let store = Store(session: s, backend: backend, outbox: Outbox(url: persist ? dir.appendingPathComponent("outbox.json") : nil),
                      finishedRuns: FinishedRuns(url: persist ? dir.appendingPathComponent("thinking-steps.json") : nil))
    store.drafts = Drafts(url: persist ? dir.appendingPathComponent("drafts.json") : nil)
    store.changes = PendingChanges(url: persist ? dir.appendingPathComponent("pending-changes.json") : nil)
    store.draftClock = DraftClock(url: persist ? dir.appendingPathComponent("draft-sync.json") : nil)
    // feature: chat.comments.selection
    // Comments waiting to go with the next message, kept when the app is closed (as the Mac keeps them).
    store.useComments(url: persist ? dir.appendingPathComponent("comments.json") : nil)
    // feature: chats.folders.tidy
    store.useTidyCache(url: persist ? dir.appendingPathComponent("tidy.json") : nil)
    // feature: offline.cache
    Self.keep(store, root: dir, persist: persist)
    LaunchTiming.mark("backend")
    store.start()
    if persist { store.sweepComposerFiles() }
    naming = PhoneNaming(backend: backend, demo: !persist)
    self.store = store
    LaunchTiming.mark("store")
    // feature: notify.push
    PhonePush.shared.model = self
    Task {
      await PhonePush.shared.refresh()
      // feature: settings.diagnostics
      if persist { PhoneDiagnostics.report(store) }
    }
  }

  func signIn(server: String, username: String, password: String, totp: String) async {
    signingIn = true; error = nil
    defer { signingIn = false }
    do {
      let s = try await GatewayClient(server: server, token: nil).login(username: username, password: password, totp: totp, deviceName: Platform.deviceName)
      SessionStore.save(s)
      open(s, backend: Self.gateway(s), persist: true)
      await offerSources()
    } catch {
      self.error = PlainReason.of(error)
    }
  }

  // feature: auth.pair
  func receive(_ link: PairLink) { error = nil; pendingPair = link }

  /// Pairs with a server: link and device name in, session out. Tests swap it, with `backendFor`.
  var pairer: @Sendable (PairLink, String) async throws -> Session = { link, device in
    try await GatewayClient(server: link.server, token: nil).pair(code: link.code, deviceName: device, deviceID: DeviceID.current())
  }
  var backendFor: (Session) -> Backend = { PhoneModel.gateway($0) }
  /// False in tests: nothing reaches the Keychain.
  var persists = true

  func confirmPair() async {
    guard let link = pendingPair, !signingIn else { return }
    signingIn = true; error = nil
    defer { signingIn = false }
    do {
      let s = try await pairer(link, Platform.deviceName)
      if let old = store {
        Task { try? await old.backend.logout() }
        old.stop(); store = nil
        // feature: offline.cache
        // What the last account kept on this iPhone (its chats and pages) goes with it.
        if persists && !demo { AccountFiles(root: Self.support, session: old.session).remove() }
      }
      // The last account's notifications and push token go before the new one registers its own.
      if persists { PhonePush.shared.signedOut(); SessionStore.save(s) }
      pendingPair = nil
      open(s, backend: backendFor(s), persist: persists)
      if persists { await offerSources() }
    } catch PairError.invalid {
      error = String(localized: "This setup link has expired or was already used. Show a new code in Suslik on a Mac or iPhone that is signed in (Settings ▸ Devices ▸ Connect a Device).")
    } catch PairError.tooManyTries(let seconds) {
      error = String(localized: "Too many tries. Wait \(max(1, seconds / 60)) minutes and try again.")
    } catch {
      self.error = PlainReason.of(error)
    }
  }

  /// Revokes this iPhone's token on the server, then forgets the session and everything cached for it.
  func signOut() {
    guard let store else { return }
    // Leaving the demo: back to the sign-in, with no server asked and the saved sign-in untouched.
    if demo {
      store.stop()
      self.store = nil
      demo = false
      AppRun.demo = PhoneLaunch.current.demo
      // feature: app.badge
      PhonePush.shared.showBadge(0)
      return
    }
    Task {
      try? await store.backend.logout()
      store.stop()
      self.store = nil
      SessionStore.clear()
      PhonePush.shared.signedOut()
      // feature: offline.cache
      // What this account kept on this iPhone (its chats and pages) goes with it.
      AccountFiles(root: Self.support, session: store.session).remove()
    }
  }

  // feature: connect.setup
  /// The first run's optional "Connect your sources" (the Mac's ConnectSourcesSheet), offered after a sign-in or a
  /// pairing: once per server on this iPhone (SourcesStepMemory), and only when the server answers Connections (its
  /// owner, with the connector); otherwise nothing is said. The answer seeds the sheet.
  var sourcesStep: SourcesStep?

  func offerSources(memory: SourcesStepMemory = SourcesStepMemory()) async {
    guard let store else { return }
    let server = store.session.server
    guard !memory.offered(server), let list = try? await store.backend.connections(), self.store === store else { return }
    memory.markOffered(server)
    sourcesStep = SourcesStep(server: server, seed: list)
  }

  struct SourcesStep: Identifiable {
    let server: String
    let seed: Connections
    var id: String { server }
  }

  /// A file a link opened (feature: notes): downloaded, then shown in Quick Look over whatever is on screen.
  var preview: URL?
  /// The file's name while it downloads; why it did not open.
  var opening: String?
  var openProblem: String?
  /// A chat a link opened (PhoneRoot shows it in Chats).
  var chatRequest: Int64?
  /// A chat opened at one of its messages (a Favourites row; feature: chat.favourites): Chats shows the chat, and the
  /// chat scrolls to the message and marks it for a moment (ChatScreen.focus).
  func openMessage(chatId: Int64, messageId: Int64) {
    ChatScreen.focus[chatId] = messageId
    chatRequest = chatId
  }
  /// A vault note a link opened (PhoneRoot shows it in a sheet).
  var noteRequest: NoteRequest?
  /// A person a link opened (PhoneRoot shows their page in People).
  var personRequest: PersonRoute?
  /// A Settings page a link opened (PhoneRoot shows it in the menu).
  var settingsRequest: SettingsRequest?
  /// The Inbox, or one item, a link opened (PhoneRoot shows it in the menu).
  var inboxRequest: InboxRequest?
  /// A tab a link opened (suslik://chats, files, meetings), and the meeting it opens there (suslik://meeting/<id>).
  var tabRequest: PhoneTab?
  var meetingRequest: String?
  /// The meetings map a link opened (suslik://map[/person/<id>|/meeting/<id>]), over the Meetings tab. feature: meetings.map
  var mapRequest: MeetingsMapRoute?
  /// A place of the menu a link opened (suslik://memory, people, notes).
  var placeRequest: PhonePlace?
  /// A learned skill's page a link opened (suslik://skill/<name>).
  var skillRequest: SkillRoute?
  /// Settings ▸ Connected Susliks, opened by another owner's invite (suslik://peer#<code>; the code waits in
  /// `store.peers.incoming`). feature: peers.pair
  var peersRequest: PeersRoute?

  // feature: share_in
  /// Files another app gave Suslik (its share sheet's "Open in Suslik" / "Copy to Suslik", Files' Share): PhoneRoot
  /// opens a new chat with them in its composer (PhoneShareIn). Held until an account is signed in.
  var sharedIn: [URL] = []

  /// A suslik:// or https://…/pair link: opened from outside (the camera, Safari, Messages) or tapped in the app
  /// (Platform.open). A workspace file opens here in Quick Look (CSV as a table), downloaded once into the cache it
  /// shares with Files; a chat in Chats. Never handed back to the system. A file (feature: share_in) goes into a new
  /// chat.
  func handle(_ url: URL) {
    if url.isFileURL { sharedIn.append(url); return }
    if let link = PairLink(string: url.absoluteString) { receive(link); return }
    // Another owner's Suslik invite (suslik://peer#<code>, ?c=<code>): Connected Susliks asks whose it is.
    // feature: peers.pair
    if url.host()?.lowercased() == "peer", let code = PeerInvite.code(in: url.absoluteString) {
      guard let store else { return }
      store.peers.incoming = code
      peersRequest = .home
      return
    }
    // Google's "Back to Suslik" (the server's page after Link account) and suslik://settings/google-setup: the guided
    // setup, which is still open when he comes back from the browser.
    if url.scheme == "suslik", url.host() == "settings", url.path() == "/google-setup", store != nil { GoogleSetupRouter.shared.open() }
    guard let store else { return }
    // The meetings map, all of it, one person's meetings or one meeting's place (feature: meetings.map, deeplinks).
    if case .map(let person, let meeting)? = DeepLink(url) {
      tabRequest = .meetings
      mapRequest = MeetingsMapRoute(person: person, meeting: meeting)
      return
    }
    switch SuslikLink(url) {
    case .workspace(let p)?: openDocument(.workspace(p), backend: store.backend)
    // A vault note opens in the note viewer (feature: notes); the assistant's workspace files in Quick Look.
    case .note(let p)?: noteRequest = NoteRequest(target: .vault(p))
    // A chat, at the message the link names (feature: deeplinks).
    case .chat(let id, let m)?: if let m { openMessage(chatId: id, messageId: m) } else { chatRequest = id }
    // feature: people.person
    case .person(let id)?: personRequest = PersonRoute(id: id)
    // feature: inbox.open
    case .inbox(let id)?: inboxRequest = InboxRequest(id: id)
    // feature: deeplinks
    // The bottom row's places, a meeting in Meetings, and the menu's places (as the Mac's sidebar opens them); the map
    // is above.
    case .chats?: tabRequest = .chats
    case .files?: tabRequest = .files
    case .meetings?: tabRequest = .meetings
    case .meeting(let id, _)?: tabRequest = .meetings; meetingRequest = id
    case .memory?: placeRequest = .memory
    case .people?: placeRequest = .people
    case .notes?: placeRequest = .notes
    // feature: asks.list
    case .asks?: placeRequest = .asks
    // feature: skills
    case .skill(let name, let at)?: skillRequest = SkillRoute(name: name, at: at)
    // suslik://settings/<page> (a chat card's button, a reply's link): that page of Settings in the menu
    // (feature: deeplinks). google-setup is handled above.
    case .settings(let page)? where page?.lowercased() != "google-setup": settingsRequest = SettingsRequest(page: page)
    default: break
    }
  }

  func openDocument(_ target: NoteTarget, backend: SectionsBackend) {
    opening = target.fileName; openProblem = nil
    Task {
      defer { opening = nil }
      do { preview = try await WorkspaceFiles.localCopy(target, backend: backend) } catch {
        switch NoteFailure.of(error, target: target) {
        case .fileGone(let name): openProblem = String(localized: "\(name) is no longer in the assistant's workspace. Ask Suslik to send it again.")
        case .workspaceUnavailable: openProblem = String(localized: "This server can't open assistant files yet.")
        case .other: openProblem = PlainReason.of(error)
        }
      }
    }
  }
}

/// suslik://inbox[/<id>]: the Inbox, or one item in it.
struct InboxRequest: Hashable { let id: String? }

@main
struct SuslikPhoneApp: App {
  // feature: notify.push
  @UIApplicationDelegateAdaptor(PhoneAppDelegate.self) private var appDelegate
  @State private var model = PhoneModel()
  @Environment(\.scenePhase) private var phase
  @AppStorage(AppAppearance.key) private var look = AppAppearance.system.rawValue

  var body: some Scene {
    WindowGroup {
      Group {
        if let store = model.store {
          PhoneRoot(model: model, store: store).environment(\.backend, store.backend).environment(model.naming)
            // Another account starts with a root of its own: nothing of the last one's places. feature: deeplinks
            .id(store.instance)
        } else {
          LoginView(model: model)
        }
      }
      .sheet(isPresented: Binding(get: { model.pendingPair != nil }, set: { if !$0 { model.pendingPair = nil } })) {
        PairConfirmSheet(model: model)
      }
      // feature: connect.setup
      .sheet(item: Binding(get: { model.sourcesStep }, set: { model.sourcesStep = $0 })) { step in
        if let store = model.store {
          ConnectSourcesSheet(backend: store.backend, server: step.server, seed: step.seed) { model.sourcesStep = nil }
            // A key it needs opens Settings ▸ Secrets at that key, over the chats.
            .environment(\.openSecret) { key in model.sourcesStep = nil; model.settingsRequest = SettingsRequest(page: "secrets-key-\(key)") }
        }
      }
      .onOpenURL { model.handle(AppIdentity.current.internalLink($0)) }
      // feature: settings.appearance
      // The captures' `-appearance` first, then Settings ▸ Appearance's choice.
      .preferredColorScheme(PhoneLaunch.current.appearance == "dark" ? .dark : PhoneLaunch.current.appearance == "light" ? .light
                            : AppAppearance(rawValue: look)?.scheme)
    }
    .onChange(of: phase) { _, p in
      model.store?.appActive = p == .active
      if p == .active {
        model.store?.checkLive()
        Task {
          await PhonePush.shared.refresh()
          if !model.demo { PhoneDiagnostics.report(model.store) }
        }
      }
    }
  }
}
