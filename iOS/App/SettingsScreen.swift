import SwiftUI
import SuslikKit
import SuslikUI

// feature: settings.root
// iOS only: the iPhone's Settings list (the Mac's Settings is a window with tabs). Each page in it is the shared one
// (ConnectionsSettings) or the kit's data in a standard iOS list (devices).
struct SettingsScreen: View {
  let model: PhoneModel
  let store: Store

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
    .navigationDestination(for: SettingsPage.self) { page in
      switch page {
      case .connections:
        ConnectionsSettings(backend: store.backend, server: store.session.server).navigationTitle("Connections").navigationBarTitleDisplayMode(.inline)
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

enum SettingsPage: Hashable { case connections, devices, updates }

/// A suslik://settings/<page> link, read as the Mac's SettingsTab(page:) reads it: the page the iPhone has, and the
/// connection to show for ext-<id>, connector-<id> and connections-<id>. Pages the iPhone does not have yet (secrets,
/// notifications, …) open Settings itself.
struct SettingsRequest: Hashable {
  let page: String?
  var settingsPage: SettingsPage? {
    switch page?.lowercased() {
    case "connections", "connect": .connections
    case let p? where p.hasPrefix("ext-") || p.hasPrefix("connector-") || p.hasPrefix("connections-"): .connections
    case "devices": .devices
    case "updates": .updates
    default: nil
    }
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
