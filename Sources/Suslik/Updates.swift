import AppKit
import Sparkle
import SuslikKit
import SuslikUI
import SwiftUI

// feature: updates
/// Updates through Sparkle 2: its standard window, Suslik ▸ Check for Updates…, and the two switches in
/// Settings ▸ General (Sparkle keeps both in the app's defaults). The public key is in Info.plist (scripts/bundle.sh);
/// the feed is the appcast of the server the user signed in to (FeedSource), so the app ships no server of its own and
/// Sparkle starts only once there is one. CI publishes each build of main to the gateway, which lists it in the appcast.
///
/// Updates arrive by themselves: Info.plist turns on downloading and installing (SUAutomaticallyUpdate), and a downloaded
/// update installs and relaunches the app once the Mac has been left alone (UpdateInstallTime), not only on Quit. With
/// Sparkle's defaults a scheduled check found the update and then waited: for the app to be brought to the front and
/// "Install Update" clicked, or for a Quit that an app open for days never got.
@MainActor @Observable
final class Updates {
  static let shared = Updates()

  /// Off for the demo and screenshot runs, and for a binary that is not inside Suslik.app (`swift run`: no key).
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
  /// Sparkle holds its delegate weakly.
  @ObservationIgnored private let feed = FeedSource()
  private var started = false

  /// "2.1.4 (20261116190630)", from the running bundle.
  static var versionLine: String {
    let short = shortVersion, build = Self.build ?? "—"
    return short == build ? short : "\(short) (\(build))"
  }

  /// "2.1.4" (Settings ▸ Updates' "Version 2.1.4"); "—" for a binary outside Suslik.app.
  static var shortVersion: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—" }
  /// "20261116190630": what Sparkle compares.
  static var build: String? { Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String }

  private init() {
    available = !LaunchOptions.current.demo && Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") != nil
    controller = available ? SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: feed, userDriverDelegate: nil) : nil
    automaticallyChecks = controller?.updater.automaticallyChecksForUpdates ?? false
    automaticallyDownloads = controller?.updater.automaticallyDownloadsUpdates ?? false
    // Sparkle changes it on the main thread (its updater is main-actor bound).
    observation = controller?.updater.observe(\.canCheckForUpdates, options: [.initial, .new]) { [weak self] _, change in
      let can = change.newValue ?? false
      MainActor.assumeIsolated { self?.canCheck = can }
    }
    startIfSignedIn()
  }

  /// Starts Sparkle once there is a server to check (at launch for a saved session, else after the first sign-in).
  /// Sparkle cannot start without a feed: it would show an error instead.
  func startIfSignedIn() {
    guard let controller, !started, FeedSource.feed() != nil else { return }
    started = true
    controller.startUpdater()
  }

  func checkForUpdates() { controller?.checkForUpdates(nil) }

  /// Why Settings ▸ Updates offers no button now; nil when it can check.
  var cannotCheck: String? {
    if !available {
      return LaunchOptions.current.demo ? String(localized: "The demo doesn't install updates.")
        : String(localized: "This copy of Suslik can't update itself.")
    }
    if !started { return String(localized: "Updates start once you're signed in.") }
    return canCheck ? nil : String(localized: "Suslik is checking for updates now.")
  }

  @ObservationIgnored private var pendingInstall: (() -> Void)?
  @ObservationIgnored private var installTimer: Timer?

  /// A downloaded update waiting for Quit: installed (and the app relaunched) once no one is using the Mac.
  fileprivate func installWhenIdle(_ install: @escaping () -> Void) {
    pendingInstall = install
    installTimer?.invalidate()
    installTimer = Timer.scheduledTimer(withTimeInterval: UpdateInstallTime.recheckSeconds, repeats: true) { _ in
      MainActor.assumeIsolated { Updates.shared.installIfIdle() }
    }
  }

  private func installIfIdle() {
    // Any input event: keys, clicks, the pointer, the trackpad.
    let sinceInput = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
    guard let install = pendingInstall, UpdateInstallTime.now(secondsSinceInput: sinceInput, busy: LiveController.shared.active)
    else { return }
    pendingInstall = nil
    installTimer?.invalidate()
    installTimer = nil
    install()
  }
}

/// The feed: the appcast on the server of the session (or of the last one, after signing out). An install made before
/// the feed came from here has its session saved, so it keeps checking the same server it was built for.
final class FeedSource: NSObject, SPUUpdaterDelegate, Sendable {
  static func feed() -> String? { SessionStore.lastServer.flatMap(ServerAddress.feedURL) }
  func feedURLString(for updater: SPUUpdater) -> String? { Self.feed() }

  /// A check ended, with an update or without: the Updates page reads the server again (one fact, one list).
  func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
    NotificationCenter.default.post(name: UpdatesSettings.appChecked, object: nil)
  }
  func updaterDidNotFindUpdate(_ updater: SPUUpdater) {
    NotificationCenter.default.post(name: UpdatesSettings.appChecked, object: nil)
  }

  /// Sparkle has the update downloaded and would install it on Quit: the app installs it sooner, when the Mac is idle.
  /// Quitting before then still installs it.
  func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem,
               immediateInstallationBlock immediateInstallHandler: @escaping () -> Void) -> Bool {
    MainActor.assumeIsolated { Updates.shared.installWhenIdle(immediateInstallHandler) }
    return true
  }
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
