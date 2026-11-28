import SwiftUI
import SuslikKit
import SuslikUI

/// Launch options (the simulator's captures and UI checks): `-demo` runs on the in-process demo server, `-screen
/// <chats|chat|memory|settings|connections|google-setup|login|file-link-message|file-link|tidy|tidy-confirm|tidy-all-confirm|
/// tidy-combining|tidy-closed|tidy-done|tidy-retry|tidy-combined|tidy-undo|tidy-offline|hint|newthread-menu|newthread-starting|
/// newthread-move|newthread|newthread-source|newthread-offline>`
/// opens that screen, `-folder <id>` the chat list's folder, `-appearance light|dark` fixes the look.
struct PhoneLaunch {
  let demo: Bool
  let screen: String?
  let appearance: String?
  /// `-scroll end`: the screen's list scrolled to its end (the captures check the last row clears the tab bar).
  var scrollEnd = false
  /// `-folder <id>`: the chat list shows that folder (feature: chats.folders.tidy).
  var folder: Int64?

  static let current: PhoneLaunch = {
    let a = ProcessInfo.processInfo.arguments
    func value(_ k: String) -> String? { a.firstIndex(of: k).flatMap { a.indices.contains($0 + 1) ? a[$0 + 1] : nil } }
    return PhoneLaunch(demo: a.contains("-demo"), screen: value("-screen"), appearance: value("-appearance"), scrollEnd: value("-scroll") == "end",
                       folder: value("-folder").flatMap { Int64($0) })
  }()
}

// iOS only: the iPhone's session lifecycle (the Mac's AppModel also drives its windows, menu bar, updater and local
// tools); the steps themselves are SuslikKit's and the screens SuslikUI's.
@MainActor @Observable
final class PhoneModel: SignInModel {
  var store: Store?
  var signingIn = false
  var error: String?
  var pendingPair: PairLink?
  var currentServer: String? { store?.session.server }

  static var support: URL {
    FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Suslik")
  }

  init() {
    LaunchTiming.mark("model")
    AppRun.demo = PhoneLaunch.current.demo
    // The app's own links, tapped anywhere in it, come here (feature: deeplinks).
    Platform.openOwnLink = { [weak self] in self?.handle($0) }
    if PhoneLaunch.current.demo {
      if PhoneLaunch.current.screen != "login" {
        open(Session(server: "demo", token: "demo", ownerName: "Alex", botName: "Суслик"), backend: DemoBackend(tidy: true), persist: false)
      }
    } else if let s = SessionStore.load() {
      open(s, backend: Self.gateway(s), persist: true)
    }
  }

  /// The gateway for [s]. The account's kept answers (offline first) come with SuslikKit's cache when it lands
  /// (jagajaga/suslik-mac#29 and on): the iPhone uses the same one as the Mac.
  static func gateway(_ s: Session) -> GatewayClient {
    GatewayClient(server: s.server, token: s.token)
  }

  func open(_ s: Session, backend: Backend, persist: Bool) {
    let dir = Self.support
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let store = Store(session: s, backend: backend, outbox: Outbox(url: persist ? dir.appendingPathComponent("outbox.json") : nil),
                      finishedRuns: FinishedRuns(url: persist ? dir.appendingPathComponent("thinking-steps.json") : nil))
    store.drafts = Drafts(url: persist ? dir.appendingPathComponent("drafts.json") : nil)
    store.changes = PendingChanges(url: persist ? dir.appendingPathComponent("pending-changes.json") : nil)
    store.draftClock = DraftClock(url: persist ? dir.appendingPathComponent("draft-sync.json") : nil)
    // feature: chats.folders.tidy
    store.useTidyCache(url: persist ? dir.appendingPathComponent("tidy.json") : nil)
    LaunchTiming.mark("backend")
    store.start()
    if persist { store.sweepComposerFiles() }
    self.store = store
    LaunchTiming.mark("store")
  }

  func signIn(server: String, username: String, password: String, totp: String) async {
    signingIn = true; error = nil
    defer { signingIn = false }
    do {
      let s = try await GatewayClient(server: server, token: nil).login(username: username, password: password, totp: totp, deviceName: Platform.deviceName)
      SessionStore.save(s)
      open(s, backend: Self.gateway(s), persist: true)
    } catch {
      self.error = (error as? GatewayError)?.message ?? error.localizedDescription
    }
  }

  // feature: auth.pair
  func receive(_ link: PairLink) { error = nil; pendingPair = link }

  func confirmPair() async {
    guard let link = pendingPair, !signingIn else { return }
    signingIn = true; error = nil
    defer { signingIn = false }
    do {
      let s = try await GatewayClient(server: link.server, token: nil).pair(code: link.code, deviceName: Platform.deviceName, deviceID: DeviceID.current())
      if let old = store {
        Task { try? await old.backend.logout() }
        old.stop(); store = nil
      }
      SessionStore.save(s)
      pendingPair = nil
      open(s, backend: Self.gateway(s), persist: true)
    } catch PairError.invalid {
      error = String(localized: "This setup link has expired or was already used. Show a new code in Suslik on a device that is signed in (Settings ▸ Devices ▸ Connect a Device).")
    } catch PairError.tooManyTries(let seconds) {
      error = String(localized: "Too many tries. Wait \(max(1, seconds / 60)) minutes and try again.")
    } catch {
      self.error = (error as? GatewayError)?.message ?? error.localizedDescription
    }
  }

  /// Revokes this iPhone's token on the server, then forgets the session and everything cached for it.
  func signOut() {
    guard let store else { return }
    Task {
      try? await store.backend.logout()
      store.stop()
      self.store = nil
      if !PhoneLaunch.current.demo {
        SessionStore.clear()
      }
    }
  }

  /// A file a link opened (feature: notes): downloaded, then shown in Quick Look over whatever is on screen.
  var preview: URL?
  /// The file's name while it downloads; why it did not open.
  var opening: String?
  var openProblem: String?
  /// A chat a link opened (PhoneRoot shows it in Chats).
  var chatRequest: Int64?

  /// A suslik:// or https://…/pair link: opened from outside (the camera, Safari, Messages) or tapped in the app
  /// (Platform.open). A workspace file opens here in Quick Look (CSV as a table), downloaded once into the cache it
  /// shares with Files; a chat in Chats. Never handed back to the system.
  func handle(_ url: URL) {
    if let link = PairLink(string: url.absoluteString) { receive(link); return }
    // Google's "Back to Suslik" (the server's page after Link account) and suslik://settings/google-setup: the guided
    // setup, which is still open when he comes back from the browser.
    if url.scheme == "suslik", url.host() == "settings", url.path() == "/google-setup", store != nil { GoogleSetupRouter.shared.open() }
    guard let store else { return }
    switch SuslikLink(url) {
    case .workspace(let p)?: openDocument(.workspace(p), backend: store.backend)
    case .note(let p)?: openDocument(.vault(p), backend: store.backend)
    case .chat(let id, _)?: chatRequest = id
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
        case .other: openProblem = (error as? GatewayError)?.message ?? error.localizedDescription
        }
      }
    }
  }
}

@main
struct SuslikPhoneApp: App {
  @State private var model = PhoneModel()
  @Environment(\.scenePhase) private var phase

  var body: some Scene {
    WindowGroup {
      Group {
        if let store = model.store {
          PhoneRoot(model: model, store: store).environment(\.backend, store.backend)
        } else {
          LoginView(model: model)
        }
      }
      .sheet(isPresented: Binding(get: { model.pendingPair != nil }, set: { if !$0 { model.pendingPair = nil } })) {
        PairConfirmSheet(model: model)
      }
      .onOpenURL { model.handle($0) }
      .preferredColorScheme(PhoneLaunch.current.appearance == "dark" ? .dark : PhoneLaunch.current.appearance == "light" ? .light : nil)
    }
    .onChange(of: phase) { _, p in
      model.store?.appActive = p == .active
      if p == .active { model.store?.checkLive() }
    }
  }
}
