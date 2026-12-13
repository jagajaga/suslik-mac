import AppKit
import AVFoundation
import SwiftUI
import SuslikKit
import SuslikUI

// feature: settings
/// Suslik ▸ Settings… (⌘,): a standard macOS settings window, one tab per page (the phone's Settings pages).
struct SettingsView: View {
  @Bindable var model: AppModel
  @Bindable private var router = SettingsRouter.shared
  /// Settings ▸ Secrets is the owner's only (403) and needs the server's panel (501): hidden otherwise.
  @State private var secretsHidden = false
  /// Settings ▸ Connections likewise: the owner's only (403), and only on a server with the connector (501 otherwise).
  /// Hidden until the server says it has them, so a server without them never shows the tab for a moment.
  @State private var connectionsHidden = true

  init(model: AppModel) {
    self.model = model
    SettingsOverflow.install()
  }

  var body: some View {
    TabView(selection: $router.tab) {
      Tab("Account", systemImage: "person.crop.circle", value: SettingsTab.account) { AccountSettings(model: model).page(420) }
      // (Two pieces as one, for the builder's ten.)
      Group {
        Tab("General", systemImage: "gearshape", value: SettingsTab.general) { GeneralSettings(model: model).page(GeneralSettings.height) }
        // feature: settings.appearance
        Tab("Appearance", systemImage: "paintpalette", value: SettingsTab.appearance) { AppearanceSettings().page(AppearanceSettings.height) }
      }
      // feature: setup.local_mac
      if localInstalled {
        Tab("This Mac", systemImage: "desktopcomputer", value: SettingsTab.thisMac) {
          LocalMacSettingsPage(lifecycle: .shared, setup: LocalMacSetup.shared, model: model).page(LocalMacSettingsPage.height)
        }
      }
      // (Two pieces as one, for the builder's ten.)
      Group {
        // feature: chats.auto_archive_level
        // On a server whose organiser has levels.
        if let store = model.store, !store.organiser.levels.isEmpty {
          Tab("Chats", systemImage: "bubble.left.and.bubble.right", value: SettingsTab.chats) {
            Form { AutoArchiveLevelSection(store: store) }.page(ChatsSettingsPage.height)
          }
        }
        Tab("Notifications", systemImage: "bell.badge", value: SettingsTab.notifications) { NotificationSettings().page(360) }
      }
      Tab("Devices", systemImage: "laptopcomputer.and.iphone", value: SettingsTab.devices) { DevicesSettings(model: model).page(360) }
      Tab("Read Aloud", systemImage: "speaker.wave.2", value: SettingsTab.readAloud) { ReadAloudSettings(model: model).page(520) }
      Tab("Storage", systemImage: "internaldrive", value: SettingsTab.storage) { StorageSettings().page(300) }
      // (A tab builder takes ten pieces at most: the server's two owner-only tabs are one.)
      Group {
        // feature: connect.list
        if !connectionsHidden {
          Tab("Connections", systemImage: "link", value: SettingsTab.connections) {
            Group {
              if let backend = model.store?.backend, let server = model.store?.session.server {
                ConnectionsSettings(backend: backend, server: server).id(model.store?.session.token)
                  .environment(\.openSecret) { SettingsRouter.shared.openSecret($0) }
                  .environment(\.openLocalTools) { SettingsRouter.shared.tab = .tools }
                  .environment(\.askSuslik) { SharedIn.post(files: [], text: $0) }
              }
              else { Form { Text("Not signed in.").foregroundStyle(.secondary) } }
            }
            .frame(minWidth: 640, idealWidth: 640, maxWidth: 1000, minHeight: 560, idealHeight: 640, maxHeight: 1200)
          }
        }
        if !secretsHidden {
          Tab("Secrets", systemImage: "lock.shield", value: SettingsTab.secure) {
            Group {
              if let backend = model.store?.backend { SecretsSettings(backend: backend).id(model.store?.session.token) }
              else { Form { Text("Not signed in.").foregroundStyle(.secondary) } }
            }
            // The one page that grows with the window: 19 keys, diffs and payment pages read better taller and wider.
            .frame(minWidth: 640, idealWidth: 640, maxWidth: 1000, minHeight: 560, idealHeight: 640, maxHeight: 1200)
          }
        }
        // feature: settings.backups
        // The owner's, on a server with the connector (as Connections); its banner is the page's first line.
        if !connectionsHidden {
          Tab("Backups", systemImage: "externaldrive.badge.timemachine", value: SettingsTab.backups) {
            Group {
              if let backend = model.store?.backend { BackupsSettings(backend: backend).id(model.store?.session.token) }
              else { Form { Text("Not signed in.").foregroundStyle(.secondary) }.formStyle(.grouped) }
            }
            .frame(minWidth: 640, idealWidth: 640, maxWidth: 1000, minHeight: 560, idealHeight: 640, maxHeight: 1200)
          }
        }
      }
      // feature: local_mcp.host
      Tab("Tools", systemImage: "wrench.and.screwdriver", value: SettingsTab.tools) {
        LocalToolsSettings(host: LocalTools.shared.host, callLog: LocalTools.shared.callLog)
          .formStyle(.grouped)
          .frame(minWidth: 640, idealWidth: 640, maxWidth: 1000, minHeight: 560, idealHeight: 640, maxHeight: 1200)
      }
      // (Two pieces as one, for the builder's ten.)
      Group {
        // feature: updates
        Tab("Updates", systemImage: "arrow.down.circle", value: SettingsTab.updates) {
          Group {
            if let backend = model.store?.backend {
              UpdatesSettings(backend: backend, appSymbol: "macbook", appVersion: Updates.shortVersion, appBuild: Updates.build,
                              checkForUpdates: { Updates.shared.checkForUpdates() },
                              canCheck: Updates.shared.canCheck, cannotCheck: Updates.shared.cannotCheck,
                              local: Updates.shared.local, installNow: { Updates.shared.installNow() })
                .id(model.store?.session.token)
            }
            else { Form { Text("Not signed in.").foregroundStyle(.secondary) }.formStyle(.grouped) }
          }
          // Release notes read better wider and taller: the page grows with the window, as Connections does.
          .frame(minWidth: 640, idealWidth: 640, maxWidth: 1000, minHeight: 560, idealHeight: 640, maxHeight: 1200)
        }
        Tab("Advanced", systemImage: "gearshape.2", value: SettingsTab.advanced) { AdvancedSettings(model: model).page(400) }
      }
    }
    .task(id: model.store?.session.token) {
      guard let backend = model.store?.backend else { return }
      do { _ = try await backend.secretsOverview(); secretsHidden = false }
      catch { secretsHidden = SecretsProblem(error) == .unavailable }
      if secretsHidden && router.tab == .secure { router.tab = .account }
    }
    .task(id: model.store?.session.token) {
      guard let backend = model.store?.backend else { connectionsHidden = true; return }
      do { _ = try await backend.connections(); connectionsHidden = false }
      catch { connectionsHidden = ConnectProblem(error) == .unavailable }
      if connectionsHidden && (router.tab == .connections || router.tab == .backups) { router.tab = .account }
    }
    // Removed while its tab was open: the tab is gone, General is shown.
    .onChange(of: localInstalled) { _, on in if !on && router.tab == .thisMac { router.tab = .general } }
  }

  private var localInstalled: Bool { LocalMacSetup.shared.installed }
}

// feature: settings
/// The tabs that do not fit the Settings window's toolbar go into its » menu. SwiftUI gives each tab there a menu item
/// with no action, so they were grey and did nothing (macOS 26: Secrets, Backups, Tools, Updates and Advanced at 640).
/// Each tab's menu item here sends what a click on the tab sends (SwiftUI's own action, from the tab itself), so every
/// tab can be picked at any window width.
@MainActor enum SettingsOverflow {
  /// Mends each toolbar item as it is added (the tabs, and those shown later, once the server answers). Called before
  /// the Settings window makes its toolbar.
  static func install() {
    guard observer == nil else { return }
    observer = NotificationCenter.default.addObserver(forName: NSToolbar.willAddItemNotification, object: nil, queue: nil) { note in
      guard let item = note.userInfo?["item"] as? NSToolbarItem else { return }
      MainActor.assumeIsolated { mend(item) }
    }
  }
  private static var observer: NSObjectProtocol?

  /// An item that does something when clicked, whose menu form does nothing, gets a menu form that clicks it; again
  /// each time SwiftUI sets a new one (it does on every update of the tabs).
  static func mend(_ item: NSToolbarItem) {
    guard item.action != nil, item.target != nil else { return }
    if objc_getAssociatedObject(item, &watchKey) == nil {
      let watch = item.observe(\.menuFormRepresentation) { item, _ in MainActor.assumeIsolated { mend(item) } }
      objc_setAssociatedObject(item, &watchKey, watch, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }
    guard item.menuFormRepresentation?.action == nil else { return }
    let menu = NSMenuItem(title: item.label, action: #selector(Click.click(_:)), keyEquivalent: "")
    menu.target = Click.shared
    menu.representedObject = Click.Weak(item)
    menu.image = item.image
    item.menuFormRepresentation = menu
  }
  nonisolated(unsafe) private static var watchKey: UInt8 = 0

  @MainActor final class Click: NSObject {
    static let shared = Click()
    /// The menu item's tab, weakly: the tab holds its menu item.
    final class Weak: NSObject { weak var item: NSToolbarItem?; init(_ item: NSToolbarItem) { self.item = item } }
    @objc func click(_ sender: NSMenuItem) {
      guard let item = (sender.representedObject as? Weak)?.item, let action = item.action else { return }
      NSApp.sendAction(action, to: item.target, from: item)
    }
  }
}

private extension View {
  /// A settings page of this height (the window takes each tab's size, as System Settings' panes do).
  func page(_ height: CGFloat) -> some View { formStyle(.grouped).frame(width: 640, height: height) }
}

// feature: chats.auto_archive_level
/// Settings ▸ Chats: Auto-archive (AutoArchiveLevelSection, shared with the iPhone).
enum ChatsSettingsPage {
  /// The three levels, each with its line, the header and the footer, without a scroll.
  static let height: CGFloat = 330
}

/// What a page reports while it loads from the server, or why it could not (with Try Again: never an endless
/// "Loading…", feature: offline.cache).
private struct LoadState: View {
  let loading: Bool
  let error: String?
  var retry: (() async -> Void)?
  var body: some View {
    if let error {
      HStack {
        Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
        if let retry {
          Spacer()
          Button(Freshness.tryAgainLabel) { Task { await retry() } }
        }
      }
    } else if loading {
      HStack { ProgressView().controlSize(.small); Text("Loading…").foregroundStyle(.secondary) }
    }
  }
}

/// No network and no answer in the contract's words ("You're offline…", "The server didn't answer in 15 s."), a
/// refusal in the server's. feature: offline.cache
private func message(_ error: Error) -> String { Freshness.text(Freshness.problem(error)) }

private func ago(_ t: TimeInterval) -> String {
  When.relative(t)
}

// MARK: Account

// feature: auth.passkeys
private struct AccountSettings: View {
  @Bindable var model: AppModel
  @State private var confirming = false
  @State private var passkeys: [Passkey] = []
  @State private var loading = true
  @State private var error: String?
  @State private var removing: Passkey?

  var body: some View {
    Form {
      if let store = model.store {
        Section {
          LabeledContent("Signed in as", value: store.session.ownerName.isEmpty ? "—" : store.session.ownerName)
          LabeledContent("Assistant", value: store.session.botName.isEmpty ? "—" : store.session.botName)
          LabeledContent("Server", value: store.session.server)
          LabeledContent("Status") {
            Text(!store.live ? "Connecting…" : store.botConnected ? "Connected" : "Assistant offline")
              .foregroundStyle(!store.live || !store.botConnected ? .secondary : .primary)
          }
        }
        Section {
          ForEach(passkeys) { p in
            HStack {
              Image(systemName: "person.badge.key").foregroundStyle(.secondary).frame(width: 22)
              VStack(alignment: .leading, spacing: 1) {
                Text(p.name.isEmpty ? String(localized: "Passkey") : p.name)
                Text("Added \(When.date(Date(timeIntervalSince1970: p.createdAt)))")
                  .font(.caption).foregroundStyle(.secondary)
              }
              Spacer()
              Button("Remove…") { removing = p }
            }
          }
          if passkeys.isEmpty && !loading && error == nil { Text("No passkeys.").foregroundStyle(.secondary) }
          LoadState(loading: loading && passkeys.isEmpty, error: error) { await load() }
        } header: {
          Text("Passkeys")
        } footer: {
          Text("Add a passkey on your phone to sign in there without a password. Remove the ones you no longer use here.")
            .font(.caption).foregroundStyle(.secondary)
        }
        Section {
          HStack {
            Spacer()
            if model.signingOut { ProgressView().controlSize(.small) }
            // feature: auth.sign_in
            // The demo has no account to sign out of: straight back to the sign-in, nothing to confirm.
            if model.demo {
              Button("Leave the Demo", role: .destructive) { model.signOut() }
            } else {
              Button("Sign Out…", role: .destructive) { confirming = true }.disabled(model.signingOut)
            }
          }
        }
      } else {
        Text("Not signed in.").foregroundStyle(.secondary)
      }
    }
    .task(id: model.store?.session.token) { await load() }
    .confirmationDialog("Sign out of Suslik on this Mac?", isPresented: $confirming) {
      Button("Sign Out", role: .destructive) { model.signOut() }
    } message: {
      Text("This Mac is signed out on the server too. You sign in again with your password and authenticator code.")
    }
    .confirmationDialog("Remove this passkey?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { p in
      Button("Remove", role: .destructive) { Task { await remove(p) } }
    } message: { p in
      Text("“\(p.name)” can no longer be used to sign in.")
    }
  }

  private func load() async {
    guard let backend = model.store?.backend else { return }
    loading = true
    error = nil
    defer { loading = false }
    do { passkeys = try await backend.passkeys(); error = nil } catch { self.error = message(error) }
  }

  private func remove(_ p: Passkey) async {
    guard let backend = model.store?.backend else { return }
    do { try await backend.removePasskey(id: p.id); passkeys.removeAll { $0.id == p.id } } catch { self.error = message(error) }
  }
}

// MARK: General

struct GeneralSettings: View {
  @Bindable var model: AppModel

  /// The page's height, measured at its real width (LocalLifecycleTests.settingsPagesFitTheirContent): the content
  /// ends at 696 pt, so 740 shows all of it. This Mac's Suslik has its own tab (LocalMacSettingsPage): in General it
  /// made the page about 1015 pt, taller than a 13-inch screen holds, and it scrolled.
  static let height: CGFloat = 740

  @State private var quickAsk = HotKey.enabled
  @State private var liveShortcut = HotKey.liveEnabled
  @AppStorage(LiveController.languageKey) private var liveLanguage = "auto"
  /// What the server last said, kept here so the switch is there as soon as the page opens (as on the phone).
  @AppStorage("server.telegramMirror.available") private var mirrorAvailable = false
  @AppStorage("server.telegramMirror.enabled") private var mirrorOn = true
  @State private var error: String?

  var body: some View {
    Form {
      // feature: keyboard_shortcuts
      Section("Shortcuts") {
        Toggle("Ask Суслик from anywhere", isOn: Binding(get: { quickAsk }, set: { quickAsk = $0; HotKey.enabled = $0 }))
        LabeledContent("Shortcut") { ShortcutRecorder() }
          .disabled(!quickAsk)
        LabeledContent("New chat", value: "⌘ N")
        LabeledContent("Search chats", value: "⌘ K")
        LabeledContent("Export the chat", value: "⇧⌘ E")
      }
      // feature: live.session
      Section {
        Picker("Language of calls", selection: $liveLanguage) {
          Text("Find out by itself").tag("auto")
          Text("English").tag("en")
          Text("Russian").tag("ru")
        }
        Toggle("Shortcut ⌥⇧Space", isOn: Binding(get: { liveShortcut }, set: { liveShortcut = $0; HotKey.liveEnabled = $0 }))
      } header: {
        Text("Live assistant")
      } footer: {
        Text("Transcribes your calls on this Mac and answers your questions during them. Only the transcript is kept, never the sound.")
          .font(.caption).foregroundStyle(.secondary)
      }
      UpdateSettingsSection()
      if mirrorAvailable {
        Section {
          Toggle("Copy chats to Telegram", isOn: Binding(get: { mirrorOn }, set: { on in Task { await setMirror(on) } }))
          if let error { Text(error).font(.caption).foregroundStyle(.red) }
        } header: {
          Text("Chats")
        } footer: {
          Text("Every Суслик chat also appears as a topic in your Telegram chat with the bot, with your messages and the replies. You can continue a chat there.")
            .font(.caption).foregroundStyle(.secondary)
        }
      }
    }
    .task(id: model.store?.session.token) {
      guard let backend = model.store?.backend, let s = try? await backend.serverSettings() else { return }
      mirrorAvailable = s.telegramMirror.available
      mirrorOn = s.telegramMirror.enabled
    }
  }

  // feature: settings.telegram_mirror
  private func setMirror(_ on: Bool) async {
    guard let backend = model.store?.backend else { return }
    let before = mirrorOn
    mirrorOn = on
    do {
      let s = try await backend.setTelegramMirror(on)
      mirrorAvailable = s.telegramMirror.available; mirrorOn = s.telegramMirror.enabled; error = nil
    } catch { mirrorOn = before; self.error = message(error) }
  }
}

// MARK: Notifications

// feature: settings.notifications
private struct NotificationSettings: View {
  @Bindable private var prefs = Prefs.shared
  @State private var status: UNAuthorizationStatusView = .unknown

  var body: some View {
    Form {
      Section {
        LabeledContent("Notifications") {
          HStack {
            Text(status.text).foregroundStyle(status == .on ? .primary : .secondary)
            Button("Open Notification Settings…") {
              if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") { Platform.open(url) }
            }
          }
        }
      } footer: {
        Text("Banners, sounds and the lock screen are set in System Settings. Chats you muted are never notified.")
          .font(.caption).foregroundStyle(.secondary)
      }
      Section {
        Toggle(isOn: $prefs.notificationPreview) {
          Text("Show reply text in notifications")
          Text("Off: a notification only says “New reply”, so nothing of the answer shows on screen.")
        }
        Toggle(isOn: $prefs.soundsInOpenChat) {
          Text("Sounds in the open chat")
          Text("A soft sound when a reply finishes in the chat you are looking at.")
        }
      }
    }
    .task {
      await Notifier.shared.refreshStatus()
      status = UNAuthorizationStatusView(Notifier.shared)
    }
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
      Task { await Notifier.shared.refreshStatus(); status = UNAuthorizationStatusView(Notifier.shared) }
    }
  }
}

private enum UNAuthorizationStatusView: Equatable {
  case on, off, notAsked, unknown

  @MainActor init(_ n: Notifier) {
    switch n.authorization {
    case .authorized, .provisional, .ephemeral: self = n.alertsOn ? .on : .off
    case .denied: self = .off
    case .notDetermined: self = LaunchOptions.current.demo ? .on : .notAsked
    @unknown default: self = .unknown
    }
  }

  var text: LocalizedStringKey {
    switch self {
    case .on: "Allowed"
    case .off: "Off in System Settings"
    case .notAsked: "Not asked yet"
    case .unknown: "—"
    }
  }
}

// MARK: Devices

// feature: settings.devices
private struct DevicesSettings: View {
  @Bindable var model: AppModel
  @State private var devices: [DeviceInfo] = []
  @State private var loading = true
  @State private var error: String?
  @State private var revoking: DeviceInfo?
  @State private var connecting = false

  var body: some View {
    Form {
      Section {
        ForEach(devices) { d in
          HStack(spacing: 10) {
            Image(systemName: icon(d)).font(.title2).foregroundStyle(.secondary).frame(width: 30)
            VStack(alignment: .leading, spacing: 2) {
              HStack(spacing: 6) {
                Text(d.name.isEmpty ? String(localized: "Device") : d.name).lineLimit(1)
                if d.current {
                  Text("This Mac").font(.caption.weight(.medium)).padding(.horizontal, 6).padding(.vertical, 1)
                    .background(Capsule().fill(Color.accentColor.opacity(0.18))).foregroundStyle(Color.accentColor)
                }
              }
              Text(detail(d)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            if !d.current { Button("Sign Out…") { revoking = d } }
          }
          .padding(.vertical, 2)
        }
        LoadState(loading: loading && devices.isEmpty, error: error) { await load() }
      } header: {
        Text("Signed-in devices")
      } footer: {
        Text("Signing a device out ends its session at once; it signs in again with your password and code.")
          .font(.caption).foregroundStyle(.secondary)
      }
      // feature: auth.pair, auth.pair.show_code
      Section {
        Button("Connect a Device…") { connecting = true }.disabled(model.store == nil)
      }
    }
    .sheet(isPresented: $connecting) {
      if let s = model.store?.session {
        ConnectDeviceSheet(server: s.server, mint: { try await GatewayClient(server: s.server, token: s.token).mintPairCode() })
      }
    }
    .task(id: model.store?.session.token) { await load() }
    .confirmationDialog("Sign this device out?", isPresented: Binding(get: { revoking != nil }, set: { if !$0 { revoking = nil } }), presenting: revoking) { d in
      Button("Sign Out", role: .destructive) { Task { await revoke(d) } }
    } message: { d in
      Text("“\(d.name)” stops getting your chats until it signs in again.")
    }
  }

  private func icon(_ d: DeviceInfo) -> String {
    let n = d.name.lowercased()
    if n.hasPrefix("mac") || n.contains("macbook") || n.contains("imac") { return "laptopcomputer" }
    if n.contains("tab") || n.contains("ipad") { return "ipad.landscape" }
    return "iphone"
  }

  private func detail(_ d: DeviceInfo) -> String {
    let seen = d.current ? String(localized: "Active now") : d.lastSeenAt.map { String(localized: "Last seen \(ago($0))") } ?? ""
    let since = When.date(Date(timeIntervalSince1970: d.createdAt))
    let how: String = switch d.method {
    case "passkey": String(localized: "signed in \(since) with a passkey")
    default: String(localized: "signed in \(since)")
    }
    return seen.isEmpty ? how : "\(seen) · \(how)"
  }

  private func load() async {
    guard let backend = model.store?.backend else { return }
    loading = true
    error = nil
    defer { loading = false }
    do { devices = try await backend.devices(); error = nil } catch { self.error = message(error) }
  }

  private func revoke(_ d: DeviceInfo) async {
    guard let backend = model.store?.backend else { return }
    do { try await backend.revokeDevice(id: d.id); devices.removeAll { $0.id == d.id } } catch { self.error = message(error) }
  }
}

// feature: auth.pair
/// "Connect a Device": a new pairing code from this signed-in Mac, as a QR code for a phone's camera and as a link.
struct ConnectDeviceSheet: View {
  let server: String
  let mint: @MainActor () async throws -> PairCode
  @Environment(\.dismiss) private var dismiss
  @State private var code: PairCode?
  @State private var error: String?

  private var link: PairLink? { code.flatMap { PairLink(server: server, code: $0.code) } }

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text("Connect a Device").font(.title3.weight(.semibold))
      if let code, let link {
        Text("Scan with your phone's camera, then tap Open in Suslik. Or open this link on the device.")
          .fixedSize(horizontal: false, vertical: true)
        HStack { Spacer(); PairQR(link: link, points: 230); Spacer() }
        Text(link.landingURL.absoluteString).font(.callout.monospaced()).textSelection(.enabled)
          .lineLimit(3).truncationMode(.middle).frame(maxWidth: .infinity, alignment: .leading)
        Text("This code works for up to 5 devices, until \(When.time(code.expires)).")
          .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      } else if let error {
        Text(error).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
      } else {
        HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Getting a code…") }
      }
      HStack {
        Button("New Code") { Task { await load() } }.disabled(code == nil && error == nil)
        Spacer()
        Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
      }
    }
    .padding(24)
    .frame(width: 440)
    .frame(minHeight: 400, alignment: .top)
    .task { await load() }
  }

  private func load() async {
    error = nil
    do { code = try await mint() } catch { self.error = PlainReason.of(error) }
  }
}

// MARK: Read Aloud

/// Plays voice samples: one at a time, the row that plays shows it.
@MainActor @Observable
final class SamplePlayer: NSObject, AVAudioPlayerDelegate {
  static let shared = SamplePlayer()
  private(set) var playing: String?
  private(set) var loading: String?
  @ObservationIgnored private var player: AVAudioPlayer?
  @ObservationIgnored private let speech = AVSpeechSynthesizer()

  func play(_ id: String, data: () async throws -> Data) async throws {
    stop()
    loading = id
    defer { if loading == id { loading = nil } }
    let d = try await data()
    let p = try AVAudioPlayer(data: d)
    p.delegate = self
    player = p
    playing = id
    p.play()
  }

  func speak(_ text: String) {
    stop()
    let u = AVSpeechUtterance(string: text)
    if let v = AVSpeechSynthesisVoice(language: nil) { u.voice = v }
    speech.speak(u)
  }

  func stop() {
    player?.stop(); player = nil; playing = nil
    if speech.isSpeaking { speech.stopSpeaking(at: .immediate) }
  }

  nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
    Task { @MainActor in SamplePlayer.shared.playing = nil }
  }
}

// feature: chat.read_aloud, settings.read_aloud
private struct ReadAloudSettings: View {
  @Bindable var model: AppModel
  @Bindable private var prefs = Prefs.shared
  @State private var player = SamplePlayer.shared
  @State private var info: TTSInfo?
  @State private var loading = true
  @State private var error: String?

  var body: some View {
    Form {
      Section {
        Picker("Voice", selection: $prefs.readAloud.engine) {
          Text("ElevenLabs").tag(TTSEngine.elevenLabs)
          Text("System voice").tag(TTSEngine.system)
        }
        .pickerStyle(.radioGroup)
      } footer: {
        Text("ElevenLabs reads answers in a natural voice, Russian and English alike, through your server. Without a connection, or if it fails, the Mac's own voice reads instead.")
          .font(.caption).foregroundStyle(.secondary)
      }
      if prefs.readAloud.engine == .elevenLabs {
        Section {
          if let info, !info.voices.isEmpty {
            ForEach(info.voices) { v in voiceRow(v, chosen: prefs.readAloud.voice(in: info) == v.id) }
          }
          LoadState(loading: loading && info == nil, error: error) { await load() }
        } header: {
          Text("ElevenLabs voice")
        } footer: {
          if let info, info.limits.perDay > 0 {
            VStack(alignment: .leading, spacing: 4) {
              Text("Click a voice to hear it.").font(.caption).foregroundStyle(.secondary)
              ProgressView(value: info.usedFraction)
              Text("Today: \(info.usedToday.formatted()) of \(info.limits.perDay.formatted()) characters")
                .font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
          }
        }
      } else {
        Section {
          HStack {
            Button("Hear a Sample") { player.speak(String(localized: "This is how I read answers aloud.")) }
            Spacer()
            Button("Spoken Content Settings…") {
              if let url = URL(string: "x-apple.systempreferences:com.apple.Accessibility-Settings.extension?SpokenContent") { Platform.open(url) }
            }
          }
        } footer: {
          Text("The voice, its speed and language are set in System Settings ▸ Accessibility ▸ Spoken Content.")
            .font(.caption).foregroundStyle(.secondary)
        }
      }
    }
    .task(id: model.store?.session.token) { await load() }
    .onDisappear { player.stop() }
  }

  private func voiceRow(_ v: TTSInfo.Voice, chosen: Bool) -> some View {
    Button { pick(v) } label: {
      HStack(spacing: 10) {
        Image(systemName: chosen ? "checkmark.circle.fill" : "circle")
          .font(.title3).foregroundStyle(chosen ? Color.accentColor : .secondary)
        VStack(alignment: .leading, spacing: 1) {
          Text(v.name)
          Text(v.description).font(.caption).foregroundStyle(.secondary)
        }
        Spacer()
        if player.loading == v.id { ProgressView().controlSize(.small) }
        else { Image(systemName: player.playing == v.id ? "speaker.wave.2.fill" : "speaker.wave.2").foregroundStyle(.secondary) }
      }
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityAddTraits(chosen ? .isSelected : [])
  }

  private func pick(_ v: TTSInfo.Voice) {
    prefs.readAloud.voiceId = v.id
    prefs.readAloud.voiceName = v.name
    guard let backend = model.store?.backend else { return }
    if player.playing == v.id { player.stop(); return }
    Task {
      do {
        try await player.play(v.id) { try await backend.ttsPreview(voice: v.id) }
        if let i = try? await backend.ttsInfo() { info = i }  // today's count went up
      } catch { self.error = message(error) }
    }
  }

  private func load() async {
    guard let backend = model.store?.backend else { return }
    loading = true
    error = nil
    defer { loading = false }
    do { info = try await backend.ttsInfo(); error = nil }
    catch { self.error = String(localized: "ElevenLabs is not available: \(message(error))") }
  }
}

// MARK: Storage

// feature: settings.storage
private struct StorageSettings: View {
  @Bindable private var prefs = Prefs.shared
  @State private var size: Int64?
  @State private var confirming = false

  var body: some View {
    Form {
      Section {
        LabeledContent("Used on this Mac") {
          HStack {
            Text(size.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "…").monospacedDigit()
            Button("Clear Cache…") { confirming = true }.disabled(size == 0)
          }
        }
      } footer: {
        Text("Downloaded files and pictures kept on this Mac. Chats and messages live on your server and are not affected.")
          .font(.caption).foregroundStyle(.secondary)
      }
      Section {
        Picker("Download files automatically", selection: $prefs.autoDownload) {
          Text("Always").tag(AutoDownload.always)
          ForEach(AutoDownload.limits, id: \.self) { mb in Text("Up to \(mb) MB").tag(AutoDownload.upTo(mb)) }
          Text("Never").tag(AutoDownload.never)
        }
      } footer: {
        Text("Pictures larger than the limit, and all of them when it is Never, wait for a click.")
          .font(.caption).foregroundStyle(.secondary)
      }
    }
    .task { size = await CacheInfo.size() }
    .confirmationDialog("Remove downloaded files from this Mac?", isPresented: $confirming) {
      Button("Clear Cache", role: .destructive) { Task { await CacheInfo.clear(); size = await CacheInfo.size() } }
    } message: {
      Text("They stay on your server and download again when you open them.")
    }
  }
}

// MARK: Advanced

private struct AdvancedSettings: View {
  @Bindable var model: AppModel
  @State private var report: Diagnostics?
  /// Send Now: sending, then sent once the server has it, or why not (ActionStatus).
  @State private var sending: ActionStatus?

  var body: some View {
    Form {
      Section {
        LabeledContent("Version", value: DiagnosticsReporter.appVersion)
        LabeledContent("Mac", value: DiagnosticsReporter.macModel)
      }
      Section {
        if let report {
          LabeledContent("Notifications allowed", value: report.notificationsPermission ? String(localized: "Yes") : String(localized: "No"))
          // The Mac has no push: replies come over the live connection, which is up or not right now.
          LabeledContent("Replies arrive", value: model.store?.live == true ? String(localized: "Over the live connection, connected now")
                         : String(localized: "Over the live connection, not connected now: they come when it reconnects"))
          LabeledContent("Cache", value: ByteCountFormatter.string(fromByteCount: cacheBytes(report), countStyle: .file))
        }
        HStack {
          if let sending { ActionStatusLine(sending, probe: "diagnostics send") } else { Spacer() }
          Button("Send Now") { send() }.disabled(model.store == nil || sending?.settled == false)
        }
      } header: {
        Text("Diagnostics")
      } footer: {
        Text("Suslik tells your server its version, the Mac's system and whether notifications can reach this Mac, so problems can be seen from there. Nothing from your chats is sent.")
          .font(.caption).foregroundStyle(.secondary)
      }
    }
    .task { report = await DiagnosticsReporter.current() }
  }

  private func send() {
    guard let store = model.store else { return }
    sending = .running(since: Date())
    Task {
      do {
        try await DiagnosticsReporter.sendNow(store)
        sending = .done(at: Date(), result: String(localized: "your server has the report"))
      } catch {
        sending = .failed(at: Date(), reason: PlainReason.of(error))
      }
    }
  }

  private func cacheBytes(_ d: Diagnostics) -> Int64 {
    if case .number(let n) = d.files["cacheBytes"] { return Int64(n) }
    return 0
  }
}
