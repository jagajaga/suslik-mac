import AppKit
import Sparkle
import SwiftUI

// feature: updates
/// Updates through Sparkle 2: its standard window, Suslik ▸ Check for Updates…, and the two switches in
/// Settings ▸ General (Sparkle keeps both in the app's defaults). The feed and the public key are in Info.plist
/// (scripts/bundle.sh); CI publishes each build of main to the gateway, which lists it in the appcast.
@MainActor @Observable
final class Updates {
  static let shared = Updates()

  /// Off for the demo and screenshot runs, and for a binary that is not inside Suslik.app (`swift run`: no feed).
  let available: Bool
  private(set) var canCheck = false
  var automaticallyChecks: Bool {
    didSet { controller?.updater.automaticallyChecksForUpdates = automaticallyChecks }
  }
  var automaticallyDownloads: Bool {
    didSet { controller?.updater.automaticallyDownloadsUpdates = automaticallyDownloads }
  }

  @ObservationIgnored private let controller: SPUStandardUpdaterController?
  @ObservationIgnored private var observation: NSKeyValueObservation?

  /// "2.1.4 (20261116190630)", from the running bundle.
  static var versionLine: String {
    let info = Bundle.main.infoDictionary ?? [:]
    let short = info["CFBundleShortVersionString"] as? String ?? "—"
    let build = info["CFBundleVersion"] as? String ?? "—"
    return short == build ? short : "\(short) (\(build))"
  }

  private init() {
    available = !LaunchOptions.current.demo && Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") != nil
    controller = available ? SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil) : nil
    automaticallyChecks = controller?.updater.automaticallyChecksForUpdates ?? false
    automaticallyDownloads = controller?.updater.automaticallyDownloadsUpdates ?? false
    // Sparkle changes it on the main thread (its updater is main-actor bound).
    observation = controller?.updater.observe(\.canCheckForUpdates, options: [.initial, .new]) { [weak self] _, change in
      let can = change.newValue ?? false
      MainActor.assumeIsolated { self?.canCheck = can }
    }
  }

  func checkForUpdates() { controller?.checkForUpdates(nil) }
}

/// Suslik ▸ Check for Updates…, under About, as in every Mac app that updates itself.
struct UpdateCommands: Commands {
  var body: some Commands {
    CommandGroup(after: .appInfo) {
      Button("Check for Updates…") { Updates.shared.checkForUpdates() }
        .disabled(!Updates.shared.canCheck)
    }
  }
}

/// Settings ▸ General ▸ Updates.
struct UpdateSettingsSection: View {
  @Bindable private var updates = Updates.shared

  var body: some View {
    Section {
      Toggle("Automatically check for updates", isOn: $updates.automaticallyChecks)
      Toggle("Automatically download and install", isOn: $updates.automaticallyDownloads)
        .disabled(!updates.automaticallyChecks)
      LabeledContent("Version") {
        HStack {
          Text(Updates.versionLine).foregroundStyle(.secondary).textSelection(.enabled)
          Button("Check Now") { updates.checkForUpdates() }.disabled(!updates.canCheck)
        }
      }
    } header: {
      Text("Updates")
    }
    .disabled(!updates.available)
  }
}
