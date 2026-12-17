import SwiftUI
import SuslikKit
import SuslikUI

// feature: settings
// iOS only: the iPhone's Settings list (the Mac's Settings is a window with tabs). Each page in it is the shared one
// (ConnectionsSettings, SecretsSettings, UpdatesSettings) or the kit's data in a standard iOS list (devices).
struct SettingsScreen: View {
  let model: PhoneModel
  let store: Store
  /// Whether this account may see Secrets (the owner's server publishes them): as the Mac's Settings hides its tab.
  @State private var secretsShown = false
  /// The key a Connections "Set the …" button asked for: its page opens over Connections.
  @State private var secretKey: String?
  /// The Backups row's few words (the page's banner); nil: the server has no Backups page for this account.
  @State private var backups: String?
  /// The server can copy chats to Telegram (as last heard): Settings ▸ Chats has its switch.
  @State private var mirror = TelegramMirrorSection.available

  var body: some View {
    List {
      Section {
        HStack(spacing: 12) {
          BrandMark(size: 44)
          VStack(alignment: .leading, spacing: 2) {
            Text(store.session.ownerName.isEmpty ? String(localized: "Signed in") : store.session.ownerName).font(.headline)
            Text(URLComponents(string: store.session.server)?.host ?? store.session.server).font(.subheadline).foregroundStyle(.secondary)
          }
        }
        .padding(.vertical, 4)
      }
      // feature: chats.auto_archive_level, settings.telegram_mirror
      // On a server whose organiser has levels, or that can copy chats to Telegram.
      if !store.organiser.levels.isEmpty || mirror {
        Section {
          NavigationLink(value: SettingsPage.chats) { Label("Chats", systemImage: "bubble.left.and.bubble.right") }
        }
      }
      // feature: settings.notifications, settings.appearance, settings.read_aloud
      Section {
        NavigationLink(value: SettingsPage.notifications) { Label("Notifications", systemImage: "bell.badge") }
        NavigationLink(value: SettingsPage.appearance) { Label("Appearance", systemImage: "paintpalette") }
        NavigationLink(value: SettingsPage.readAloud) { Label("Read Aloud", systemImage: "speaker.wave.2") }
      }
      Section {
        NavigationLink(value: SettingsPage.connections) { Label("Connections", systemImage: "link") }
        // feature: settings.secrets
        if secretsShown { NavigationLink(value: SettingsPage.secrets) { Label("Secrets", systemImage: "lock.shield") } }
        // feature: settings.backups
        if let backups {
          NavigationLink(value: SettingsPage.backups) {
            Label {
              VStack(alignment: .leading, spacing: 2) {
                Text("Backups")
                Text(backups).font(.subheadline).foregroundStyle(SecretsBadge.quietText)
              }
            } icon: {
              Image(systemName: "externaldrive.badge.timemachine")
            }
          }
        }
        NavigationLink(value: SettingsPage.devices) { Label("Devices", systemImage: "iphone.and.arrow.forward") }
        // feature: circles.settings
        // Settings ▸ Circles, where the server has circles: the shared screens (PhoneRoot pushes CirclesScreen).
        if store.circles.available == true {
          NavigationLink(value: CirclesRoute.home) { Label("Circles", systemImage: "circle.circle") }
        }
        // feature: peers.pair
        // Settings ▸ Connected Susliks, where the server has Suslik-to-Suslik (PhoneRoot pushes PeersScreen).
        if store.circles.available == true, store.peers.available == true {
          NavigationLink(value: PeersRoute.home) { Label("Connected Susliks", systemImage: "point.3.connected.trianglepath.dotted") }
        }
        // feature: auth.passkeys
        NavigationLink(value: SettingsPage.passkeys) { Label("Passkeys", systemImage: "person.badge.key") }
        NavigationLink(value: SettingsPage.updates) { Label("Updates", systemImage: "arrow.down.circle") }
      }
      // feature: settings.storage, settings.diagnostics
      Section {
        NavigationLink(value: SettingsPage.storage) { Label("Storage", systemImage: "internaldrive") }
        NavigationLink(value: SettingsPage.diagnostics) { Label("Diagnostics", systemImage: "stethoscope") }
      }
      Section {
        LabeledContent("Version", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")
      }
      Section {
        if model.demo {
          Button("Leave the Demo", role: .destructive) { model.signOut() }
        } else {
          Button("Sign Out", role: .destructive) { model.signOut() }
        }
      }
    }
    .navigationTitle("Settings")
    .task(id: store.session.token) {
      do { _ = try await store.backend.secretsOverview(); secretsShown = true }
      catch { secretsShown = SecretsProblem(error) != .unavailable }
    }
    .task(id: store.session.token) {
      if let s = try? await store.backend.serverSettings() { mirror = s.telegramMirror.available }
    }
    .task(id: store.session.token) {
      backups = (try? await store.backend.connections().extensions?.backup).map { BackupPage.banner($0).short }
    }
    .navigationDestination(for: SettingsPage.self) { page in
      switch page {
      case .connections:
        // feature: connect.list
        // A key a connection or an extension still needs opens its page here (the Mac's: Settings ▸ Secrets).
        ConnectionsSettings(backend: store.backend, server: store.session.server).navigationTitle("Connections").navigationBarTitleDisplayMode(.inline)
          // A key a connection or an extension still needs: its page over Connections, so back returns there (all of
          // Secrets is Settings ▸ Secrets).
          .environment(\.openSecret) { secretKey = $0 }
          // feature: addons.create_chat
          // The add-on chat the server made: in the Chats tab, as a notification opens a chat.
          .environment(\.openChat) { id in Task { @MainActor in await store.knowChat(id); model.chatRequest = id } }
          .navigationDestination(item: $secretKey) { key in SecretKeyScreen(key: key, backend: store.backend) }
      // feature: settings.secrets, secrets.payments
      case .secrets:
        SecretsSettings(backend: store.backend).id(store.session.token)
      case .backups:
        BackupsSettings(backend: store.backend).navigationTitle("Backups").navigationBarTitleDisplayMode(.inline)
      // feature: settings.devices, auth.pair.show_code
      case .devices:
        Form { DevicesSections(backend: store.backend, server: store.session.server) }.navigationTitle("Devices").navigationBarTitleDisplayMode(.inline)
      // feature: auth.passkeys
      case .passkeys:
        Form { PasskeysSection(backend: store.backend) }.navigationTitle("Passkeys").navigationBarTitleDisplayMode(.inline)
      // feature: chats.auto_archive_level, settings.telegram_mirror
      case .chats:
        Form {
          if !store.organiser.levels.isEmpty { AutoArchiveLevelSection(store: store) }
          TelegramMirrorSection(backend: store.backend)
        }
        .navigationTitle("Chats").navigationBarTitleDisplayMode(.inline)
      // feature: settings.notifications
      case .notifications:
        PushNotificationsPage().navigationTitle("Notifications").navigationBarTitleDisplayMode(.inline)
      // feature: settings.appearance
      case .appearance:
        Form {
          AppearanceLookSection()
          // feature: chat.text_size
          Section {
            TextSizeSlider()
          } header: {
            Text("Text size in chats")
          } footer: {
            Text("Or pinch with two fingers in a chat.").font(.caption).foregroundStyle(.secondary)
          }
        }
        .navigationTitle("Appearance").navigationBarTitleDisplayMode(.inline)
      // feature: settings.read_aloud
      case .readAloud:
        Form { ReadAloudSettings(backend: store.backend) }.id(store.session.token)
          .navigationTitle("Read Aloud").navigationBarTitleDisplayMode(.inline)
      // feature: settings.storage
      case .storage:
        StorageSettings(autoDownload: false).navigationTitle("Storage").navigationBarTitleDisplayMode(.inline)
      // feature: settings.diagnostics
      case .diagnostics:
        DiagnosticsPage(store: store).navigationTitle("Diagnostics").navigationBarTitleDisplayMode(.inline)
      // feature: updates
      case .updates:
        UpdatesSettings(backend: store.backend, appSymbol: "iphone",
                        appVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—",
                        appBuild: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String)
          .navigationTitle("Updates").navigationBarTitleDisplayMode(.inline)
      }
    }
  }
}

enum SettingsPage: Hashable { case chats, connections, secrets, backups, devices, passkeys, notifications, appearance, readAloud, storage, diagnostics, updates }

/// A suslik://settings/<page> link, read as the Mac's SettingsTab(page:) reads it: the page the iPhone has, the
/// connection to show for ext-<id>, connector-<id> and connections-<id>, and the Secrets page or key for secrets-<page>
/// and secrets-key-<KEY>. Pages the iPhone does not have (the Mac's tools, …) open Settings itself.
struct SettingsRequest: Hashable {
  let page: String?
  var settingsPage: SettingsPage? {
    switch page?.lowercased() {
    case "connections", "connect": .connections
    case let p? where p.hasPrefix("ext-") || p.hasPrefix("connector-") || p.hasPrefix("connections-"): .connections
    case let p? where p.hasPrefix("secrets") || p.hasPrefix("secure"): .secrets
    case "devices": .devices
    case "passkeys", "account": .passkeys
    case "notifications": .notifications
    case "themes", "appearance", "text-size": .appearance
    case "read-aloud", "readaloud", "voice": .readAloud
    case "storage": .storage
    case "advanced", "diagnostics": .diagnostics
    case "auto-archive", "organiser", "chats", "telegram-mirror": .chats
    case "backups": .backups
    case "updates": .updates
    default: nil
    }
  }
  /// The page of Secrets a secrets-<page> link names (secrets-key-<KEY>: API Keys); nil for Secrets' list.
  var secretsPage: SecretsPage? { page.flatMap(SecretsPage.init(link:)) }
  /// The key whose Set sheet a secrets-key-<KEY> link opens (the key's name as it is written).
  var secretKey: String? {
    guard let p = page, p.lowercased().hasPrefix("secrets-key-"), p.count > 12 else { return nil }
    return String(p.dropFirst(12))
  }
  var connection: String? {
    guard let p = page?.lowercased(), settingsPage == .connections, let dash = p.firstIndex(of: "-") else { return nil }
    return String(p[p.index(after: dash)...])
  }
}

// feature: secrets.keys
// iOS only: one API key of Settings ▸ Secrets in an iOS list, opened from a Connections "Set the …" button (the Mac's
// Secrets is a tab of its Settings window). The value is typed into a secure field, signed with this iPhone's own key
// (set up once with the authenticator code), sent once and emptied; it is never shown again.
struct SecretKeyScreen: View {
  let key: String
  let demo: Bool
  @State private var model: SecretsModel
  @State private var entry = SecretEntry()
  @State private var code = ""

  init(key: String, backend: Backend) {
    self.key = key
    demo = backend is DemoBackend
    _model = State(initialValue: SecretsModel(backend: backend, signer: demo ? DemoSigner.shared : MacKeySigner()))
  }

  var body: some View {
    let secret = model.overview?.settable(key)
    List {
      if let secret {
        Section {
          LabeledContent(secret.name) {
            SecretsBadge(text: secret.set ? String(localized: "Set") : String(localized: "Not set"), tone: secret.set ? .good : .warn)
          }
          if !secret.shownDescription.isEmpty {
            Text(secret.shownDescription).font(.callout).foregroundStyle(SecretsBadge.quietText).textSelection(.enabled)
          }
        }
        Section {
          SecureField(secret.set ? String(localized: "New value (replaces the current one)") : String(localized: "Value"), text: $entry.value)
            .textContentType(nil).autocorrectionDisabled().textInputAutocapitalization(.never)
          Button("Save") { save(secret) }
            .disabled(SecretFormat.check(ConnectFormat.secretValue(key: secret.key, entry.value), pattern: secret.pattern) != .ok || model.busy)
        } footer: {
          Text(secret.hint.isEmpty ? String(localized: "Sent once, signed on this iPhone, and never shown again.")
               : secret.hint + " " + String(localized: "Sent once, signed on this iPhone, and never shown again."))
        }
        if model.wantsEnrollment || (!model.enrolled && model.status?.ok == false) {
          Section {
            TextField("Authenticator code", text: $code).keyboardType(.numberPad).textContentType(.oneTimeCode)
            Button("Set Up This iPhone") { setUp() }.disabled(code.filter(\.isNumber).count != 6 || model.busy)
          } header: {
            Text("Set Up This iPhone")
          } footer: {
            Text("Once per iPhone: type the 6-digit code from your authenticator app. Changes to your secrets are then signed on this iPhone.")
          }
        }
        if let s = model.status {
          Section { Text(PlainText.flow(s.message)).foregroundStyle(s.ok ? SecretsBadge.quietText : SecretsBadge.badText).textSelection(.enabled) }
        }
      } else if model.overview != nil {
        Text("Your server does not list this key.").foregroundStyle(SecretsBadge.quietText)
      } else if let p = model.loadProblem {
        Label(p.message, systemImage: "exclamationmark.triangle").foregroundStyle(SecretsBadge.quietText)
      } else {
        ProgressView()
      }
    }
    .navigationTitle(secret?.name ?? String(localized: "API Key"))
    .navigationBarTitleDisplayMode(.inline)
    .task { await model.load() }
    // What he typed does not outlive the page.
    .onDisappear { entry.clear(); code = ""; model.stop() }
  }

  private func save(_ secret: SecretKey) {
    let name = secret.name
    Task { _ = await model.setSecret(secret.key, from: entry, reason: String(localized: "set \(name)")) }
  }

  private func setUp() {
    let c = code.filter(\.isNumber)
    code = ""
    Task {
      if await model.enroll(code: c, name: Platform.deviceName, reason: String(localized: "set up this iPhone for changes to your secrets")) == .done {
        model.wantsEnrollment = false
      }
    }
  }
}
