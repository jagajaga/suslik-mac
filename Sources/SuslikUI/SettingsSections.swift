import SwiftUI
import SuslikKit
import UserNotifications

// The Settings pages both apps show, written once: the Mac's Settings window puts them in its tabs, the iPhone's
// Settings list opens each as a page.

/// What a page reports while it loads from the server, or why it could not (with Try Again: never an endless
/// "Loading…", feature: offline.cache).
public struct LoadState: View {
  let loading: Bool
  let error: String?
  var retry: (() async -> Void)?

  public init(loading: Bool, error: String?, retry: (() async -> Void)? = nil) {
    self.loading = loading; self.error = error; self.retry = retry
  }

  public var body: some View {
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
public func settingsMessage(_ error: Error) -> String { Freshness.text(Freshness.problem(error)) }

// MARK: passkeys

// feature: auth.passkeys
/// The account's passkeys, each with Remove (asked first). Adding one is the Android app's.
public struct PasskeysSection: View {
  let backend: Backend
  @State private var passkeys: [Passkey] = []
  @State private var loading = true
  @State private var error: String?
  @State private var removing: Passkey?

  public init(backend: Backend) { self.backend = backend }

  public var body: some View {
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
      Text("Add a passkey on your Android phone to sign in there without a password. Remove the ones you no longer use here.")
        .font(.caption).foregroundStyle(.secondary)
    }
    .task { await load() }
    .confirmationDialog("Remove this passkey?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { p in
      Button("Remove", role: .destructive) { Task { await remove(p) } }
    } message: { p in
      Text("“\(p.name)” can no longer be used to sign in.")
    }
  }

  private func load() async {
    loading = true
    error = nil
    defer { loading = false }
    do { passkeys = try await backend.passkeys(); error = nil } catch { self.error = settingsMessage(error) }
  }

  private func remove(_ p: Passkey) async {
    do { try await backend.removePasskey(id: p.id); passkeys.removeAll { $0.id == p.id } } catch { self.error = settingsMessage(error) }
  }
}

// MARK: devices

// feature: settings.devices
/// The account's signed-in devices, each but this one with Sign Out (asked first), and Connect a Device.
public struct DevicesSections: View {
  let backend: Backend
  let server: String
  @State private var devices: [DeviceInfo] = []
  @State private var loading = true
  @State private var error: String?
  @State private var revoking: DeviceInfo?
  @State private var connecting = false

  public init(backend: Backend, server: String) { self.backend = backend; self.server = server }

  /// The captures (`-screen settings-connect-device`): Connect a Device open once the page is up.
  @MainActor public static var connectFirst = false

  public var body: some View {
    Section {
      ForEach(devices) { d in
        HStack(spacing: 10) {
          Image(systemName: Self.icon(d)).font(.title2).foregroundStyle(.secondary).frame(width: 30)
          VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
              Text(d.name.isEmpty ? String(localized: "Device") : d.name).lineLimit(1)
              if d.current {
                Text("This \(Platform.deviceKind)").font(.caption.weight(.medium)).lineLimit(1).fixedSize()
                  .padding(.horizontal, 6).padding(.vertical, 1)
                  .background(Capsule().fill(Color.accentColor.opacity(0.18))).foregroundStyle(Color.accentColor)
              }
            }
            Text(Self.detail(d)).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
          }
          Spacer(minLength: 0)
          if !d.current { Button("Sign Out…") { revoking = d }.fixedSize() }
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
    // feature: auth.pair.show_code
    Section {
      Button("Connect a Device…") { connecting = true }
    } footer: {
      Text("Shows a code and a QR code another phone, tablet or Mac signs in with.")
        .font(.caption).foregroundStyle(.secondary)
    }
    .sheet(isPresented: $connecting) {
      ConnectDeviceSheet(server: backend is DemoBackend ? DemoBackend.pairServer : server, mint: { try await backend.mintPairCode() })
    }
    .task {
      await load()
      if Self.connectFirst { Self.connectFirst = false; connecting = true }
    }
    .confirmationDialog("Sign this device out?", isPresented: Binding(get: { revoking != nil }, set: { if !$0 { revoking = nil } }), presenting: revoking) { d in
      Button("Sign Out", role: .destructive) { Task { await revoke(d) } }
    } message: { d in
      Text("“\(d.name)” stops getting your chats until it signs in again.")
    }
  }

  static func icon(_ d: DeviceInfo) -> String {
    let n = d.name.lowercased()
    if n.hasPrefix("mac") || n.contains("macbook") || n.contains("imac") { return "laptopcomputer" }
    if n.contains("tab") || n.contains("ipad") { return "ipad.landscape" }
    return "iphone"
  }

  static func detail(_ d: DeviceInfo) -> String {
    let seen = d.current ? String(localized: "Active now") : d.lastSeenAt.map { String(localized: "Last seen \(When.relative($0))") } ?? ""
    let since = When.date(Date(timeIntervalSince1970: d.createdAt))
    let how: String = switch d.method {
    case "passkey": String(localized: "signed in \(since) with a passkey")
    default: String(localized: "signed in \(since)")
    }
    return seen.isEmpty ? how : "\(seen) · \(how)"
  }

  private func load() async {
    loading = true
    error = nil
    defer { loading = false }
    do { devices = try await backend.devices(); error = nil } catch { self.error = settingsMessage(error) }
  }

  private func revoke(_ d: DeviceInfo) async {
    do { try await backend.revokeDevice(id: d.id); devices.removeAll { $0.id == d.id } } catch { self.error = settingsMessage(error) }
  }
}

// feature: auth.pair.show_code
/// "Connect a Device": a new pairing code from this signed-in device, as a QR code for a phone's camera and as a link.
public struct ConnectDeviceSheet: View {
  let server: String
  let mint: @MainActor () async throws -> PairCode
  @Environment(\.dismiss) private var dismiss
  @State private var code: PairCode?
  @State private var error: String?

  public init(server: String, mint: @escaping @MainActor () async throws -> PairCode) { self.server = server; self.mint = mint }

  private var link: PairLink? { code.flatMap { PairLink(server: server, code: $0.code) } }

  public var body: some View {
    #if os(macOS)
    content.padding(24).frame(width: 440).frame(minHeight: 400, alignment: .top)
    #else
    NavigationStack {
      ScrollView { content.padding(20) }
        .navigationTitle("Connect a Device")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
    }
    #endif
  }

  private var content: some View {
    VStack(alignment: .leading, spacing: 14) {
      #if os(macOS)
      Text("Connect a Device").font(.title3.weight(.semibold))
      #endif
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
        #if os(macOS)
        Spacer()
        Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
        #endif
      }
    }
    .task { await load() }
  }

  private func load() async {
    error = nil
    do { code = try await mint() } catch { self.error = PlainReason.of(error) }
  }
}

// MARK: notifications

// feature: settings.notifications
/// Whether this device may show Suslik's notifications, in the words both Settings pages use.
public enum NotificationAccess: Equatable, Sendable {
  case on, off, notAsked, unknown

  /// [alertsOn]: banners or alerts are allowed (a Mac may allow notifications with every style off).
  public init(_ status: UNAuthorizationStatus, alertsOn: Bool = true, demo: Bool = false) {
    switch status {
    case .authorized, .provisional, .ephemeral: self = alertsOn ? .on : .off
    case .denied: self = .off
    case .notDetermined: self = demo ? .on : .notAsked
    @unknown default: self = .unknown
    }
  }

  public var text: LocalizedStringKey {
    switch self {
    case .on: "Allowed"
    case .off: "Off in System Settings"
    case .notAsked: "Not asked yet"
    case .unknown: "—"
    }
  }
}

/// Settings ▸ Notifications: whether they are allowed here and the way to the system's own settings for them, then
/// what this app chooses itself ([options]: the Mac's reply text and sound; the iPhone's come from the server's push).
public struct NotificationSettingsPage<Options: View>: View {
  let access: NotificationAccess
  /// The server's push to this device: nil where there is none (the Mac's replies come over its live connection).
  let push: Bool?
  let openSystem: () -> Void
  let refresh: () async -> Void
  let options: Options

  public init(access: NotificationAccess, push: Bool? = nil, openSystem: @escaping () -> Void, refresh: @escaping () async -> Void,
              @ViewBuilder options: () -> Options) {
    self.access = access; self.push = push; self.openSystem = openSystem; self.refresh = refresh; self.options = options()
  }

  public var body: some View {
    Form {
      Section {
        LabeledContent("Notifications") {
          Text(access.text).foregroundStyle(access == .on ? .primary : .secondary)
        }
        if let push {
          LabeledContent("Push from your server") {
            Text(push ? "On" : "Not set up").foregroundStyle(push ? .primary : .secondary)
          }
        }
        Button("Open Notification Settings…", action: openSystem)
      } footer: {
        Text(push == nil ? "Banners, sounds and the lock screen are set in System Settings. Chats you muted are never notified."
             : "Banners, sounds and the lock screen are set in the iPhone's Settings. A notification says “New reply”: the answer itself is never sent through Apple. Chats you muted are never notified.")
          .font(.caption).foregroundStyle(.secondary)
      }
      options
    }
    .task { await refresh() }
    .onReceive(NotificationCenter.default.publisher(for: Platform.didBecomeActive)) { _ in Task { await refresh() } }
  }
}

// MARK: storage

// feature: settings.storage
/// Settings ▸ Storage: what downloaded files take on this device, Clear Cache, and ([autoDownload]: where the app's
/// chat follows it, the Mac's) which files download by themselves.
public struct StorageSettings: View {
  let autoDownload: Bool
  @Bindable private var prefs = Prefs.shared
  @State private var size: Int64?
  @State private var confirming = false

  public init(autoDownload: Bool) { self.autoDownload = autoDownload }

  public var body: some View {
    Form {
      Section {
        LabeledContent("Used on this \(Platform.deviceKind)") {
          Text(size.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "…").monospacedDigit()
        }
        Button("Clear Cache…") { confirming = true }.disabled(size == 0)
      } footer: {
        Text("Downloaded files and pictures kept on this \(Platform.deviceKind). Chats and messages live on your server and are not affected.")
          .font(.caption).foregroundStyle(.secondary)
      }
      if autoDownload {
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
    }
    .task { size = await CacheInfo.size() }
    .confirmationDialog("Remove downloaded files from this \(Platform.deviceKind)?", isPresented: $confirming) {
      Button("Clear Cache", role: .destructive) { Task { await CacheInfo.clear(); size = await CacheInfo.size() } }
    } message: {
      Text("They stay on your server and download again when you open them.")
    }
  }
}

// MARK: Telegram mirror

// feature: settings.telegram_mirror
/// "Copy chats to Telegram": shown once the server says it can (kept, so the switch is there as soon as the page
/// opens), switched on the server.
public struct TelegramMirrorSection: View {
  /// nil: not signed in (the switch shows as last heard, and changes nothing).
  let backend: Backend?
  @AppStorage("server.telegramMirror.available") private var available = false
  @AppStorage("server.telegramMirror.enabled") private var on = true
  @State private var error: String?

  public init(backend: Backend?) { self.backend = backend }

  /// Whether the server offers the mirror (as last heard; the section reads it again when it shows).
  public static var available: Bool { UserDefaults.standard.bool(forKey: "server.telegramMirror.available") }

  public var body: some View {
    Group {
      if available {
        Section {
          Toggle("Copy chats to Telegram", isOn: Binding(get: { on }, set: { v in Task { await set(v) } }))
          if let error { Text(error).font(.caption).foregroundStyle(.red) }
        } header: {
          Text("Chats")
        } footer: {
          Text("Every Суслик chat also appears as a topic in your Telegram chat with the bot, with your messages and the replies. You can continue a chat there.")
            .font(.caption).foregroundStyle(.secondary)
        }
      }
    }
    .task {
      guard let s = try? await backend?.serverSettings() else { return }
      available = s.telegramMirror.available
      on = s.telegramMirror.enabled
    }
  }

  private func set(_ v: Bool) async {
    guard let backend else { return }
    let before = on
    on = v
    do {
      let s = try await backend.setTelegramMirror(v)
      available = s.telegramMirror.available; on = s.telegramMirror.enabled; error = nil
    } catch { on = before; self.error = settingsMessage(error) }
  }
}

// MARK: appearance

// feature: settings.appearance
/// Light, dark or as the device is: kept across launches and given to the whole app at once. The Android app's theme
/// pages are Telegram X's; on the Mac and the iPhone the system's own looks are the themes.
public enum AppAppearance: String, CaseIterable, Identifiable, Sendable {
  case system, light, dark
  public static let key = "appAppearance"

  public var id: String { rawValue }

  public var title: String {
    switch self {
    case .system: String(localized: "Automatic")
    case .light: String(localized: "Light")
    case .dark: String(localized: "Dark")
    }
  }

  /// The colour scheme a SwiftUI window takes (nil: the system's).
  public var scheme: ColorScheme? {
    switch self {
    case .system: nil
    case .light: .light
    case .dark: .dark
    }
  }

  public static func stored(_ defaults: UserDefaults = .standard) -> AppAppearance {
    AppAppearance(rawValue: defaults.string(forKey: key) ?? "") ?? .system
  }
}

/// The look's picker, the first section of Settings ▸ Appearance on both apps.
public struct AppearanceLookSection: View {
  @AppStorage(AppAppearance.key) private var look = AppAppearance.system
  let changed: (AppAppearance) -> Void

  public init(changed: @escaping (AppAppearance) -> Void = { _ in }) { self.changed = changed }

  public var body: some View {
    Section {
      Picker("Appearance", selection: $look) {
        ForEach(AppAppearance.allCases) { Text($0.title).tag($0) }
      }
      .pickerStyle(.segmented)
    } footer: {
      Text("Automatic follows this \(Platform.deviceKind)'s own setting: light by day and dark at night when it changes by itself.")
        .font(.caption).foregroundStyle(.secondary)
    }
    .onChange(of: look) { _, new in changed(new) }
  }
}

// MARK: diagnostics

// feature: settings.diagnostics
/// What this device tells the server about itself, as it would go now, and Send Now.
public struct DiagnosticsSections: View {
  let version: String
  /// "Mac" / "iPhone" and the model and system ("Mac15,12 · macOS 26.2").
  let device: (label: String, model: String)
  let report: Diagnostics?
  /// How replies reach this device, in a line.
  let replies: String
  let send: () async throws -> Void
  @State private var sending: ActionStatus?

  public init(version: String, device: (label: String, model: String), report: Diagnostics?, replies: String,
              send: @escaping () async throws -> Void) {
    self.version = version; self.device = device; self.report = report; self.replies = replies; self.send = send
  }

  public var body: some View {
    Section {
      LabeledContent("Version", value: version)
      LabeledContent(device.label, value: device.model)
    }
    Section {
      if let report {
        LabeledContent("Notifications allowed", value: report.notificationsPermission ? String(localized: "Yes") : String(localized: "No"))
        LabeledContent("Replies arrive", value: replies)
        LabeledContent("Cache", value: ByteCountFormatter.string(fromByteCount: Self.cacheBytes(report), countStyle: .file))
      }
      HStack {
        if let sending { ActionStatusLine(sending, probe: "diagnostics send") } else { Spacer() }
        Button("Send Now") { sendNow() }.disabled(sending?.settled == false).fixedSize()
      }
    } header: {
      Text("Diagnostics")
    } footer: {
      Text("Suslik tells your server its version, the \(Platform.deviceKind)'s system and whether notifications can reach this \(Platform.deviceKind), so problems can be seen from there. Nothing from your chats is sent.")
        .font(.caption).foregroundStyle(.secondary)
    }
  }

  private func sendNow() {
    sending = .running(since: Date())
    Task {
      do {
        try await send()
        sending = .done(at: Date(), result: String(localized: "your server has the report"))
      } catch {
        sending = .failed(at: Date(), reason: PlainReason.of(error))
      }
    }
  }

  static func cacheBytes(_ d: Diagnostics) -> Int64 {
    if case .number(let n) = d.files["cacheBytes"] { return Int64(n) }
    return 0
  }
}
