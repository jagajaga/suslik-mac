import AppKit
import SwiftUI
import UniformTypeIdentifiers
import SuslikKit
import SuslikUI

// feature: deeplinks
/// suslik:// links from other apps, notifications, the bot's inbox and replies: Settings opens here, everything else
/// goes to the one main window as a `.suslikShow` target (RootView.show and the sections), the window brought to the
/// front. No link ever makes a second main window: the scene takes no URL events of its own (SuslikApp), and the app
/// never hands its own links to the system (Platform.open), which would give them back as a new window.
@MainActor
enum DeepLinks {
  /// A suslik:// link, or an https:// one (opened in the browser).
  static func open(_ s: String, requests: ShowRequests = .shared) {
    if let u = URL(string: s) { open(u, requests: requests) }
  }

  static func open(_ url: URL, requests: ShowRequests = .shared) {
    guard Platform.isOwnLink(url) else {
      if url.scheme == "https" || url.scheme == "http" { Platform.openInSystem(url) }
      return
    }
    let s = url.absoluteString
    // A setup link always asks first, in the main window: feature: auth.pair
    if let pair = PairLink(string: s) { MainWindow.show(); AppModel.shared?.receive(pair) }
    else if let link = DeepLink(string: s) { route(link, requests: requests) }
    // Links only the search hands out (suslik://file, folder, chat/new ...): feature: search.universal
    else if let link = SuslikLink(string: s) { SearchPalette.route(link, requests: requests) }
    // One this version does not know (a newer bot's): the window, as it is.
    else { MainWindow.show() }
  }

  /// For a view's OpenURLAction, a link it does not handle itself: ours to DeepLinks, the rest to the system.
  static func fallback(_ url: URL) -> OpenURLAction.Result {
    guard Platform.isOwnLink(url) else { return .systemAction }
    open(url)
    return .handled
  }

  /// Held until a main window takes it (ShowRequests): no window misses it while it opens.
  static func route(_ link: DeepLink, requests: ShowRequests = .shared) {
    if case .settings(let page) = link { SettingsRouter.shared.open(page: page); return }
    requests.ask(link.showTarget)
  }

  /// The `.suslikShow` target of an own link that opens in the main window, as `open` would show it; nil for one that
  /// opens elsewhere (the browser, Settings, a pairing).
  static func inAppTarget(_ s: String) -> String? {
    guard let url = URL(string: s), Platform.isOwnLink(url), PairLink(string: s) == nil else { return nil }
    if let link = DeepLink(string: s) { if case .settings = link { return nil }; return link.showTarget }
    if let link = SuslikLink(string: s) { if case .settings = link { return nil }; return link.showTarget }
    return nil
  }
}

/// The Settings window's tabs; suslik://settings/<page> picks one (the phone's page names map onto them).
enum SettingsTab: String, CaseIterable, Hashable {
  case account, general, appearance, chats, thisMac, notifications, devices, readAloud, storage, connections, secure, backups, tools, updates, advanced

  init(page: String?) {
    switch page?.lowercased() {
    case "passkeys", "account": self = .account
    case "devices": self = .devices
    case "notifications": self = .notifications
    case "read-aloud", "readaloud", "tts": self = .readAloud
    case "storage": self = .storage
    case let p? where p.hasPrefix("secure") || p.hasPrefix("secrets"): self = .secure
    case "connections", "connect", "google-setup": self = .connections
    // One connection or service, as the assistant links it (suslik://settings/ext-google-drive, connections-telegram,
    // the older connector-<id>): the phone opens its sheet; here the Connections tab, at its row when it has one.
    case let p? where p.hasPrefix("ext-") || p.hasPrefix("connector-") || p.hasPrefix("connections-"): self = .connections
    case "updates": self = .updates
    case "backups": self = .backups
    case "advanced", "diagnostics": self = .advanced
    case "tools", "local-tools", "mcp": self = .tools
    case "interface", "general": self = .general
    case "auto-archive", "organiser": self = .chats
    case "themes", "chats", "appearance", "text-size": self = .appearance
    case "this-mac", "local", "local-mac": self = .thisMac
    default: self = .account
    }
  }
}

@MainActor @Observable
final class SettingsRouter {
  static let shared = SettingsRouter()
  var tab: SettingsTab = .account
  /// A key Settings ▸ Secrets is asked to open (its Set sheet), from a connection that needs it: the shared
  /// SecretsFocus, which the page (shared with the iPhone) reads.
  var secretKey: String? {
    get { SecretsFocus.shared.key }
    set { SecretsFocus.shared.key = newValue }
  }
  /// SwiftUI's openSettings, kept by the main window's content.
  @ObservationIgnored var openSettings: (() -> Void)?

  func open(page: String?) {
    if page != nil { tab = SettingsTab(page: page) }
    // suslik://settings/secrets-key-<KEY> (the key's name only; the assistant's button for a key it needs): Secrets with
    // that key's Set sheet, as a connection that needs it opens it.
    if let p = page, p.hasPrefix("secrets-key-"), p.count > 12 { secretKey = String(p.dropFirst(12)) }
    // suslik://settings/secrets-payments (…-google, -slack, -requests, -keys): that page of Secrets.
    else if let p = page, let shown = SecretsPage(link: p) { SecretsFocus.shared.page = shown }
    if let p = page?.lowercased(), tab == .connections, let dash = p.firstIndex(of: "-"), p != "google-setup" {
      ConnectionFocus.shared.id = String(p[p.index(after: dash)...])
    }
    // suslik://settings/google-setup: the guided setup (also the page Google's answer ends on, which brings the app
    // back: the setup open already stays as it is).
    if page?.lowercased() == "google-setup" { openGoogleSetup(); return }
    NSApp.activate()
    openSettings?()
  }

  // feature: memory.sources
  /// Settings ▸ Connections at [id]'s row: a Memory source's sign-in.
  func openConnection(_ id: String) {
    ConnectionFocus.shared.id = id
    open(page: "connections")
  }

  // feature: connect.list
  /// Settings ▸ Secrets ▸ API Keys with [key]'s sheet open: what a connection that needs it offers.
  func openSecret(_ key: String) {
    secretKey = key
    tab = .secure
  }

  // feature: connect.google_setup
  /// The guided Google setup in Settings ▸ Connections (GoogleSetupRouter, shared with the iPhone): [start] a step or
  /// nil for where he is; [done] is told `.done` or `.skipped` when it closes.
  func openGoogleSetup(start: GoogleSetup.Step? = nil, done: @escaping (GoogleSetupResult) -> Void = { _ in }) {
    GoogleSetupRouter.shared.show = { SettingsRouter.shared.showConnections() }
    GoogleSetupRouter.shared.open(start: start, done: done)
  }

  /// Settings ▸ Connections in front (where the guided Google setup shows).
  func showConnections() {
    tab = .connections
    NSApp.activate()
    openSettings?()
  }
}

/// Keeps the scene's openSettings action where AppKit callbacks (deep links) can reach it.
struct CatchOpenSettings: ViewModifier {
  @Environment(\.openSettings) private var openSettings
  func body(content: Content) -> some View {
    content.onAppear {
      SettingsRouter.shared.openSettings = { openSettings() }
      // feature: connect.google_setup
      // The shared screens open the guided Google setup in Settings ▸ Connections.
      GoogleSetupRouter.shared.show = { SettingsRouter.shared.showConnections() }
    }
  }
}

// MARK: diagnostics

// feature: settings.diagnostics
/// What this Mac tells the server about itself (version, system, notifications), on launch and on every activation
/// when it changed (the gateway's diagnostics, as the phone's SusDiagnostics).
@MainActor
enum DiagnosticsReporter {
  private static var gate = DiagnosticsGate()
  private static var sending = false

  static var appVersion: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev" }
  static var appBuild: Int? {
    (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String)?.split(separator: ".").last.flatMap { Int($0) }
  }

  /// What the demo shows for this Mac (`--demo`, so every screenshot and looks run, and "Try the Demo"): an invented
  /// model and system, so a picture taken on any machine names no real hardware.
  static let demoMacModel = "Mac15,12 · macOS 26.2"

  static var macModel: String { macModel(demo: AppRun.demo) }

  static func macModel(demo: Bool) -> String {
    if demo { return demoMacModel }
    var size = 0
    sysctlbyname("hw.model", nil, &size, nil, 0)
    var buf = [CChar](repeating: 0, count: max(size, 1))
    sysctlbyname("hw.model", &buf, &size, nil, 0)
    let hw = String(cString: buf)
    let v = ProcessInfo.processInfo.operatingSystemVersion
    return "\(hw.isEmpty ? "Mac" : hw) · macOS \(v.majorVersion).\(v.minorVersion)" + (v.patchVersion > 0 ? ".\(v.patchVersion)" : "")
  }

  static func collect(cacheBytes: Int64) -> Diagnostics {
    let n = Notifier.shared
    let auto: String = switch Prefs.shared.autoDownload {
    case .always: "always"
    case .never: "never"
    case .upTo(let mb): "upTo\(mb)MB"
    }
    return Diagnostics(appVersionName: appVersion, appVersionCode: appBuild, model: macModel,
                       notificationsPermission: n.authorization == .authorized || n.authorization == .provisional,
                       notificationsEnabled: n.alertsOn, backgroundConnection: true,
                       files: ["platform": .string("macOS"), "autoDownloadMode": .string(auto), "cacheBytes": .number(Double(cacheBytes))],
                       updates: Updates.shared.report)
  }

  /// The report as it would go now (Settings ▸ Advanced shows it).
  static func current() async -> Diagnostics {
    await Notifier.shared.refreshStatus()
    return collect(cacheBytes: await CacheInfo.size())
  }

  /// Settings ▸ Advanced ▸ Send Now: the report now, whatever was sent before; throws what stopped it.
  static func sendNow(_ store: Store) async throws {
    let d = await current()
    try await store.backend.reportDiagnostics(d)
    gate.sent(d)
  }

  static func report(_ store: Store?, force: Bool = false) {
    guard let store, !sending else { return }
    sending = true
    Task {
      defer { sending = false }
      let d = await current()
      guard force || gate.due(d) else { return }
      if (try? await store.backend.reportDiagnostics(d)) != nil { gate.sent(d) }
    }
  }
}

// MARK: cache

// feature: settings.storage
/// ~/Library/Caches/Suslik: downloaded files and pictures (chats and messages live on the server).
enum CacheInfo {
  static var root: URL {
    FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Suslik", isDirectory: true)
  }

  static func size() async -> Int64 { await Task.detached(priority: .utility) { sizeNow() }.value }

  nonisolated static func sizeNow() -> Int64 {
    var total: Int64 = 0
    let keys: [URLResourceKey] = [.totalFileAllocatedSizeKey, .isRegularFileKey]
    guard let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys) else { return 0 }
    while let u = e.nextObject() as? URL {
      guard let v = try? u.resourceValues(forKeys: Set(keys)), v.isRegularFile == true else { continue }
      total += Int64(v.totalFileAllocatedSize ?? 0)
    }
    return total
  }

  /// Removes the downloaded files (not files shared into a chat and still waiting in its composer).
  static func clear() async {
    await Task.detached(priority: .utility) {
      let fm = FileManager.default
      for u in (try? fm.contentsOfDirectory(at: CacheInfo.root, includingPropertiesForKeys: nil)) ?? [] where u.lastPathComponent != "shared" {
        try? fm.removeItem(at: u)
      }
    }.value
  }
}

// MARK: the Chat menu

/// A chat and the store it lives in, for the Chat menu's tools.
struct FocusedChat {
  let store: Store
  let chat: Chat
}

// feature: chats.picture
/// Chat ▸ Export as Markdown…, New Picture, Use Emoji Only (in ChatCommands' Chat menu).
struct ChatToolButtons: View {
  let chat: Chat?

  private var focused: FocusedChat? {
    guard let chat, let store = AppModel.shared?.store else { return nil }
    return FocusedChat(store: store, chat: store.chat(chat.id) ?? chat)
  }

  var body: some View {
    Button("Export as Markdown…") { if let focused { ChatTools.export(focused) } }
      .keyboardShortcut("e", modifiers: [.command, .shift])
      .disabled(chat == nil)
    Button("New Picture") { if let focused { ChatTools.newPicture(focused) } }
      .disabled(chat == nil || chat?.readOnly == true)
    Button("Use Emoji Only") { if let focused { ChatTools.emojiOnly(focused) } }
      .disabled(chat?.avatar.fileId == nil)
  }
}

@MainActor
enum ChatTools {
  // feature: chat.export
  /// GET /chats/:id/export, then a save panel with the server's file name.
  static func export(_ f: FocusedChat) {
    Task {
      do {
        let e = try await f.store.backend.exportChat(chatId: f.chat.id)
        let panel = NSSavePanel()
        panel.nameFieldStringValue = e.filename
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        try Data(e.markdown.utf8).write(to: url, options: .atomic)
      } catch { fail(String(localized: "The chat could not be exported"), error) }
    }
  }

  static func newPicture(_ f: FocusedChat) {
    Task {
      do { try await f.store.backend.regenerateAvatar(chatId: f.chat.id) }
      catch { fail(String(localized: "No new picture"), error) }
    }
  }

  static func emojiOnly(_ f: FocusedChat) {
    Task {
      do { try await f.store.backend.useEmojiAvatar(chatId: f.chat.id) }
      catch { fail(String(localized: "The picture was not changed"), error) }
    }
  }

  static func fail(_ title: String, _ error: Error) {
    let a = NSAlert()
    a.messageText = title
    a.informativeText = PlainReason.of(error)
    a.alertStyle = .warning
    a.runModal()
  }
}
