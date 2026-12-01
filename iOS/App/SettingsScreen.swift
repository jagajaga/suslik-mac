import SwiftUI
import SuslikKit
import SuslikUI

// feature: settings.root
// iOS only: the iPhone's Settings list (the Mac's Settings is a window with tabs). Each page in it is the shared one
// (ConnectionsSettings, SecretsSettings, UpdatesSettings) or the kit's data in a standard iOS list (devices).
struct SettingsScreen: View {
  let model: PhoneModel
  let store: Store
  /// Whether this account may see Secrets (the owner's server publishes them): as the Mac's Settings hides its tab.
  @State private var secretsShown = false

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
      Section {
        NavigationLink(value: SettingsPage.connections) { Label("Connections", systemImage: "link") }
        // feature: settings.secrets
        if secretsShown { NavigationLink(value: SettingsPage.secrets) { Label("Secrets", systemImage: "lock.shield") } }
        NavigationLink(value: SettingsPage.devices) { Label("Devices", systemImage: "iphone.and.arrow.forward") }
        NavigationLink(value: SettingsPage.updates) { Label("Updates", systemImage: "arrow.down.circle") }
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
    .navigationDestination(for: SettingsPage.self) { page in
      switch page {
      case .connections:
        ConnectionsSettings(backend: store.backend, server: store.session.server).navigationTitle("Connections").navigationBarTitleDisplayMode(.inline)
          // A key a connection still needs: its Set sheet in Secrets ▸ API Keys, as on the Mac.
          .environment(\.openSecret) { model.settingsRequest = SettingsRequest(page: "secrets-key-" + $0) }
      // feature: settings.secrets, secrets.payments
      case .secrets:
        SecretsSettings(backend: store.backend).id(store.session.token)
      case .devices:
        DevicesScreen(backend: store.backend)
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

enum SettingsPage: Hashable { case connections, secrets, devices, updates }

/// A suslik://settings/<page> link, read as the Mac's SettingsTab(page:) reads it: the page the iPhone has, the
/// connection to show for ext-<id>, connector-<id> and connections-<id>, and the Secrets page or key for secrets-<page>
/// and secrets-key-<KEY>. Pages the iPhone does not have yet (notifications, …) open Settings itself.
struct SettingsRequest: Hashable {
  let page: String?
  var settingsPage: SettingsPage? {
    switch page?.lowercased() {
    case "connections", "connect": .connections
    case let p? where p.hasPrefix("ext-") || p.hasPrefix("connector-") || p.hasPrefix("connections-"): .connections
    case let p? where p.hasPrefix("secrets") || p.hasPrefix("secure"): .secrets
    case "devices": .devices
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

// feature: auth.devices
// iOS only: the account's signed-in devices in an iOS list (the Mac's Devices tab is its Settings window's).
struct DevicesScreen: View {
  let backend: Backend
  @State private var devices: [DeviceInfo]?
  @State private var problem: String?

  var body: some View {
    List {
      if let devices {
        ForEach(devices) { d in
          VStack(alignment: .leading, spacing: 2) {
            HStack {
              Text(d.name.isEmpty ? String(localized: "Device") : d.name).font(.body)
              if d.current { Text("This iPhone").font(.caption).foregroundStyle(.secondary) }
            }
            if let seen = d.lastSeenAt {
              Text("Last seen \(Date(timeIntervalSince1970: seen).formatted(.relative(presentation: .named)))")
                .font(.caption).foregroundStyle(SecretsBadge.quietText)
            }
          }
          .swipeActions {
            if !d.current {
              Button("Sign Out", role: .destructive) { Task { try? await backend.revokeDevice(id: d.id); await load() } }
            }
          }
        }
      } else if let problem {
        Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(SecretsBadge.quietText)
      } else {
        ProgressView()
      }
    }
    .navigationTitle("Devices")
    .navigationBarTitleDisplayMode(.inline)
    .refreshable { await load() }
    .task { await load() }
  }

  private func load() async {
    do { devices = try await backend.devices(); problem = nil }
    catch { problem = (error as? GatewayError)?.message ?? error.localizedDescription }
  }
}
