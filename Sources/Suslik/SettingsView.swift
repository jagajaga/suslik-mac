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
      Tab("Storage", systemImage: "internaldrive", value: SettingsTab.storage) { StorageSettings(autoDownload: true).page(300) }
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

/// No network and no answer in the contract's words ("You're offline…", "The server didn't answer in 15 s."), a
/// refusal in the server's. feature: offline.cache
private func message(_ error: Error) -> String { settingsMessage(error) }

// MARK: Account

// feature: auth.passkeys
private struct AccountSettings: View {
  @Bindable var model: AppModel
  @State private var confirming = false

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
        PasskeysSection(backend: store.backend).id(store.session.token)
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
    .confirmationDialog("Sign out of Suslik on this Mac?", isPresented: $confirming) {
      Button("Sign Out", role: .destructive) { model.signOut() }
    } message: {
      Text("This Mac is signed out on the server too. You sign in again with your password and authenticator code.")
    }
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
      // feature: settings.telegram_mirror
      if let backend = model.store?.backend { TelegramMirrorSection(backend: backend).id(model.store?.session.token) }
    }
  }
}

// MARK: Notifications

// feature: settings.notifications
/// Settings ▸ Notifications: the shared page, with the Mac's own reply text and sound in it.
private struct NotificationSettings: View {
  @Bindable private var prefs = Prefs.shared
  @State private var access: NotificationAccess = .unknown

  var body: some View {
    NotificationSettingsPage(access: access, openSystem: {
      if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") { Platform.open(url) }
    }, refresh: {
      await Notifier.shared.refreshStatus()
      access = NotificationAccess(Notifier.shared.authorization, alertsOn: Notifier.shared.alertsOn, demo: LaunchOptions.current.demo)
    }) {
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
  }
}

// MARK: Devices

// feature: settings.devices
private struct DevicesSettings: View {
  @Bindable var model: AppModel

  var body: some View {
    Form {
      if let store = model.store { DevicesSections(backend: store.backend, server: store.session.server).id(store.session.token) }
      else { Text("Not signed in.").foregroundStyle(.secondary) }
    }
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

// MARK: Advanced

private struct AdvancedSettings: View {
  @Bindable var model: AppModel
  @State private var report: Diagnostics?

  var body: some View {
    Form {
      // feature: settings.diagnostics
      // The Mac has no push: replies come over the live connection, which is up or not right now.
      DiagnosticsSections(version: DiagnosticsReporter.appVersion, device: (String(localized: "Mac"), DiagnosticsReporter.macModel), report: report,
                          replies: model.store?.live == true ? String(localized: "Over the live connection, connected now")
                            : String(localized: "Over the live connection, not connected now: they come when it reconnects")) {
        guard let store = model.store else { throw GatewayError(status: 0, message: String(localized: "Not signed in.")) }
        try await DiagnosticsReporter.sendNow(store)
      }
    }
    .task { report = await DiagnosticsReporter.current() }
  }
}
