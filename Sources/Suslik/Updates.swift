import AppKit
import Sparkle
import SuslikKit
import SuslikUI
import SwiftUI

// feature: updates.self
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

  // MARK: what the updater said

  /// What went wrong in the last check or install, in plain words (kept across launches: a background update that fails
  /// is never shown by Sparkle, only logged, and that is how an install can keep an old version for weeks).
  private(set) var problem: String? = UserDefaults.standard.string(forKey: Keys.problem)
  /// An update downloaded and waiting to be installed: since when, which version.
  private(set) var pendingSince: Date? = UserDefaults.standard.object(forKey: Keys.pendingSince) as? Date
  private(set) var pendingVersion: String? = UserDefaults.standard.string(forKey: Keys.pendingVersion)
  /// Sparkle's last check (any outcome).
  var lastCheck: Date? { controller?.updater.lastUpdateCheckDate }

  enum Keys {
    static let problem = "suslik.updates.problem"
    static let pendingSince = "suslik.updates.pendingSince"
    static let pendingVersion = "suslik.updates.pendingVersion"
  }

  func noteProblem(_ text: String?) {
    problem = text
    UserDefaults.standard.set(text, forKey: Keys.problem)
    DiagnosticsReporter.report(AppModel.shared?.store)
  }

  fileprivate func notePending(_ version: String?) {
    if pendingSince == nil { pendingSince = Date() }
    pendingVersion = version
    UserDefaults.standard.set(pendingSince, forKey: Keys.pendingSince)
    UserDefaults.standard.set(version, forKey: Keys.pendingVersion)
    DiagnosticsReporter.report(AppModel.shared?.store)
  }

  fileprivate func clearPending() {
    pendingSince = nil; pendingVersion = nil
    UserDefaults.standard.removeObject(forKey: Keys.pendingSince)
    UserDefaults.standard.removeObject(forKey: Keys.pendingVersion)
  }

  /// Why this copy cannot replace itself, nil when it can (Sparkle refuses these, and says so only on a check by hand).
  nonisolated static func locationProblem(bundlePath: String = Bundle.main.bundlePath, fileManager: FileManager = .default) -> String? {
    if bundlePath.contains("/AppTranslocation/") {
      return String(localized: "Suslik is running from a copy macOS made in a temporary place. Move it to Applications and open it from there.")
    }
    let folder = (bundlePath as NSString).deletingLastPathComponent
    if bundlePath.hasPrefix("/Volumes/") && !fileManager.isWritableFile(atPath: folder) {
      return String(localized: "Suslik is running from the disk image. Drag it to Applications and open it from there.")
    }
    if !fileManager.isWritableFile(atPath: folder) || !fileManager.isWritableFile(atPath: bundlePath) {
      return String(localized: "Suslik's folder can only be changed with an administrator's password, so updates can't install by themselves.")
    }
    return nil
  }

  /// What this app knows of its own updates, for the warning (UpdateHealth).
  var local: UpdateHealth.Local {
    UpdateHealth.Local(problem: problem, pendingSince: pendingSince, pendingVersion: pendingVersion,
                       location: available ? Self.locationProblem() : nil, automatic: !available || automaticallyChecks)
  }

  /// The `updates` section of this Mac's diagnostics: the server says why an install keeps an old version.
  var report: [String: JSONValue] {
    guard available else { return [:] }
    var out: [String: JSONValue] = ["pending": .bool(pendingSince != nil)]
    if let lastCheck { out["checkedAt"] = .number(lastCheck.timeIntervalSince1970.rounded()) }
    if let why = UpdateHealth.reason(local, now: Date()) { out["problem"] = .string(String(why.prefix(200))) }
    if let pendingVersion { out["available"] = .string(pendingVersion) }
    return out
  }

  /// "Install the update": a downloaded update installs now (the app restarts); else a check by hand, whose window says
  /// what it finds and any error.
  func installNow() {
    if let install = pendingInstall, !LiveController.shared.active {
      pendingInstall = nil
      installTimer?.invalidate(); installTimer = nil
      install()
    } else {
      checkForUpdates()
    }
  }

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

  /// A downloaded update waiting for Quit: installed (and the app relaunched) once no one is using the Mac, or when its
  /// screen locks or sleeps. Ten idle minutes alone were not enough: a laptop whose display sleeps sooner, and an app
  /// never quit, kept the update waiting for good.
  fileprivate func installWhenIdle(_ install: @escaping () -> Void, version: String?) {
    pendingInstall = install
    notePending(version)
    installTimer?.invalidate()
    installTimer = Timer.scheduledTimer(withTimeInterval: UpdateInstallTime.recheckSeconds, repeats: true) { _ in
      MainActor.assumeIsolated { Updates.shared.installIfIdle() }
    }
    if screenObservers.isEmpty {
      let away = { (_: Notification) in MainActor.assumeIsolated { Updates.shared.installIfIdle(away: true) } }
      let ws = NSWorkspace.shared.notificationCenter
      screenObservers = [
        ws.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main, using: away),
        ws.addObserver(forName: NSWorkspace.sessionDidResignActiveNotification, object: nil, queue: .main, using: away),
        DistributedNotificationCenter.default().addObserver(forName: .init("com.apple.screenIsLocked"), object: nil, queue: .main, using: away),
      ]
    }
  }

  @ObservationIgnored private var screenObservers: [NSObjectProtocol] = []

  private func installIfIdle(away: Bool = false) {
    // Any input event: keys, clicks, the pointer, the trackpad.
    let sinceInput = away ? UpdateInstallTime.idleSeconds
      : CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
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
  func updaterDidNotFindUpdate(_ updater: SPUUpdater, error: any Error) {
    NotificationCenter.default.post(name: UpdatesSettings.appChecked, object: nil)
  }

  /// Every check ends here, a background one too: what went wrong is kept (Sparkle shows a background failure to no
  /// one), and a check that found nothing wrong clears it.
  func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: (any Error)?) {
    let text = Self.problem(error)
    MainActor.assumeIsolated { Updates.shared.noteProblem(text) }
  }

  func updater(_ updater: SPUUpdater, willInstallUpdate item: SUAppcastItem) {
    MainActor.assumeIsolated { Updates.shared.clearPending() }
  }

  /// What a finished check says in plain words; nil when nothing went wrong (no update is not a problem, nor is the
  /// person closing the window).
  nonisolated static func problem(_ error: (any Error)?) -> String? {
    guard let e = error as NSError? else { return nil }
    if e.domain == SUSparkleErrorDomain {
      switch e.code {
      case Int(SUError.noUpdateError.rawValue):
        let reason = (e.userInfo[SPUNoUpdateFoundReasonKey] as? NSNumber).flatMap { SPUNoUpdateFoundReason(rawValue: $0.int32Value) }
        return reason == .systemIsTooOld ? String(localized: "The newest version needs a newer version of macOS than this Mac has.") : nil
      case Int(SUError.installationCanceledError.rawValue), Int(SUError.installationAuthorizeLaterError.rawValue): return nil
      default: break
      }
    }
    return String(localized: "The last update didn't install: \(PlainReason.of(e))")
  }

  /// Sparkle has the update downloaded and would install it on Quit: the app installs it sooner, when the Mac is idle.
  /// Quitting before then still installs it.
  func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem,
               immediateInstallationBlock immediateInstallHandler: @escaping () -> Void) -> Bool {
    let version = item.displayVersionString
    MainActor.assumeIsolated { Updates.shared.installWhenIdle(immediateInstallHandler, version: version) }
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

// feature: updates
/// This Mac's update health above the chat list: the server's word on this device (GET /api/v1/updates `devices`,
/// `self`) with what its own updater said (Updates.local). Read on launch and when the app comes to the front, at most
/// every half hour, and again after each update check; nothing is shown unless there is something to do.
@MainActor @Observable
final class UpdateWatch {
  static let shared = UpdateWatch()
  private(set) var info: UpdatesInfo?
  @ObservationIgnored private var readAt: Date?
  @ObservationIgnored private var reading = false
  static let every: TimeInterval = 30 * 60

  func refresh(_ store: Store?, force: Bool = false) {
    guard let store, !reading, force || readAt.map({ Date().timeIntervalSince($0) >= Self.every }) ?? true else { return }
    reading = true
    Task {
      defer { reading = false }
      if let got = try? await store.backend.updates() { info = got; readAt = Date() }
    }
  }

  var warning: UpdateHealth.Warning? {
    guard let info else { return nil }
    return UpdateHealth.warning(me: info.me, newer: info.newerMac(than: Updates.shortVersion, build: Updates.build), local: Updates.shared.local)
  }
}
