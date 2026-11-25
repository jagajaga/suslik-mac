import AppKit
import IOKit.pwr_mgt
import Observation
import SwiftUI
import ServiceManagement
import SuslikKit
import UserNotifications

// feature: setup.local_mac

/// Whether the app opens when the user logs in.
protocol LoginItem {
  var enabled: Bool { get }
  func set(_ on: Bool) throws
}

/// Whether the Mac is kept from idle sleep.
protocol PowerAssertion {
  func hold(_ on: Bool)
}

/// The app as a login item (`SMAppService.mainApp`).
struct SystemLoginItem: LoginItem {
  var enabled: Bool { SMAppService.mainApp.status == .enabled }

  func set(_ on: Bool) throws {
    if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
  }
}

/// One IOKit assertion against idle system sleep, held while it is on.
final class SystemPowerAssertion: PowerAssertion {
  private var id = IOPMAssertionID(0)
  private var held = false

  func hold(_ on: Bool) {
    if on, !held {
      held = IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
                                         IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                         "Suslik is running on this Mac" as CFString, &id) == kIOReturnSuccess
    } else if !on, held {
      IOPMAssertionRelease(id)
      held = false
    }
  }
}

/// Keeps this Mac's Suslik up: starts its Linux system at launch when it is stopped, holds the Mac awake while it
/// runs, and owns the two choices (start at login, keep awake) and Start / Stop.
@MainActor @Observable final class LocalLifecycle {
  static let shared = LocalLifecycle(setup: LocalMacSetup.shared, vm: LocalMacSetup.vm, loginItem: SystemLoginItem(),
                                     power: SystemPowerAssertion(), publicName: { LocalMacSetup.store.publicName },
                                     watchesWake: true, notify: { LocalNotice.post($0) })

  enum Busy: Equatable { case starting, stopping }

  static let keepAwakeKey = "local.keepAwake"
  /// Set once the first choice about the login item was made (the default after setup is on).
  /// Set when the user presses Stop; launch and wake leave a stopped Suslik alone until Start (or a new install).
  static let userStoppedKey = "local.userStopped"
  static let loginChosenKey = "local.startAtLogin.chosen"

  /// What the last look at the Linux system found; nil before the first look.
  private(set) var vmState: VMState?
  private(set) var busy: Busy?
  /// Why the last Start, Stop, remove or login-item change did not work; nil when it did.
  private(set) var error: String?
  /// Why the Linux system is not running although it should be (a failed start or check); nil when nothing is wrong.
  /// Set from outside only by tests (to draw a long one).
  var problem: String?
  private var loginOn: Bool
  private var awakeOn: Bool

  @ObservationIgnored private let setup: LocalSetup
  @ObservationIgnored private let vm: LocalVM
  @ObservationIgnored private let loginItem: LoginItem
  @ObservationIgnored private let power: PowerAssertion
  @ObservationIgnored private let defaults: UserDefaults
  @ObservationIgnored private let publicName: () -> String?
  @ObservationIgnored private let watchesWake: Bool
  @ObservationIgnored private let notify: (String) -> Void
  @ObservationIgnored private var wakeObserver: NSObjectProtocol?

  init(setup: LocalSetup, vm: LocalVM, loginItem: LoginItem, power: PowerAssertion, defaults: UserDefaults = .standard,
       publicName: @escaping () -> String? = { nil }, watchesWake: Bool = false, notify: @escaping (String) -> Void = { _ in }) {
    self.setup = setup; self.vm = vm; self.loginItem = loginItem; self.power = power; self.defaults = defaults
    self.publicName = publicName; self.watchesWake = watchesWake; self.notify = notify
    loginOn = loginItem.enabled
    awakeOn = defaults.object(forKey: Self.keepAwakeKey) as? Bool ?? true
  }

  var installed: Bool { setup.installed }
  var address: String? { publicName() }

  /// The state line of Settings ("Running at <address>").
  var statusText: String { status(withAddress: true) }

  /// The state line; without the address where the screen already shows it (the setup window's installed screen).
  func status(withAddress: Bool) -> String {
    switch (busy, vmState) {
    case (.starting, _): String(localized: "Starting…")
    case (.stopping, _): String(localized: "Stopping…")
    case (_, .running): (withAddress ? address : nil).map { String(localized: "Running at \($0)") } ?? String(localized: "Running")
    default: problem.map { String(localized: "Stopped: \($0)") } ?? String(localized: "Stopped")
    }
  }

  /// At app launch, at login and after the Mac wakes: an installed Suslik whose system is stopped is started; a
  /// running one is left alone. Then the Mac is held awake if the user wants that.
  func launch() async {
    if watchesWake, wakeObserver == nil {
      wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
        Task { @MainActor in await self?.launch() }
      }
    }
    guard setup.installed else { power.hold(false); return }
    adoptLoginDefault()
    guard busy == nil else { return }
    do {
      vmState = try await vm.checkedState()
      problem = nil
    } catch {
      // Not the same as "not installed": the install is there and could not be looked at.
      let m = String(localized: "The Linux system could not be checked.")
      problem = m
      notify(m)
      return
    }
    if vmState == .stopped, !userStopped { await start(unattended: true) }
    applyPower()
  }

  private var userStopped: Bool { defaults.bool(forKey: Self.userStoppedKey) }

  /// Looks at the Linux system again (Settings shows it).
  func refresh() async {
    guard setup.installed, busy == nil else { return }
    vmState = await vm.state()
  }

  /// Starts the Linux system (its tunnel comes up with it).
  func start() async { await start(unattended: false) }

  private func start(unattended: Bool) async {
    guard busy == nil, setup.installed else { return }
    if !unattended { defaults.set(false, forKey: Self.userStoppedKey) }
    busy = .starting; error = nil; problem = nil
    defer { busy = nil }
    do {
      try await vm.start()
      vmState = .running
    } catch {
      let m = (error as? CommandError)?.message ?? error.localizedDescription
      self.error = m
      problem = m
      if unattended { notify(m) }
      vmState = await vm.state()
    }
    applyPower()
  }

  func stop() async {
    guard busy == nil else { return }
    busy = .stopping; error = nil
    defer { busy = nil }
    do {
      try await vm.stop()
      vmState = .stopped
      defaults.set(true, forKey: Self.userStoppedKey)
    } catch {
      self.error = (error as? CommandError)?.message ?? error.localizedDescription
      vmState = await vm.state()
    }
    applyPower()
  }

  /// After the owner confirmed removal and `LocalSetup.remove()` finished: nothing of Suslik stays on.
  func removed() {
    vmState = .missing
    power.hold(false)
    try? loginItem.set(false)
    loginOn = loginItem.enabled
    defaults.removeObject(forKey: Self.loginChosenKey)
    defaults.removeObject(forKey: Self.userStoppedKey)
    problem = nil
  }

  /// Open Suslik at login. The first time after setup it is on.
  var startAtLogin: Bool {
    get { loginOn }
    set {
      do {
        try loginItem.set(newValue)
        error = nil
      } catch {
        self.error = error.localizedDescription
      }
      loginOn = loginItem.enabled
      defaults.set(true, forKey: Self.loginChosenKey)
    }
  }

  /// Keep the Mac from idle sleep while Suslik runs. On unless the user turned it off.
  var keepAwake: Bool {
    get { awakeOn }
    set {
      awakeOn = newValue
      defaults.set(newValue, forKey: Self.keepAwakeKey)
      applyPower()
    }
  }

  private func applyPower() {
    power.hold(setup.installed && awakeOn && vmState == .running)
  }

  private func adoptLoginDefault() {
    guard defaults.object(forKey: Self.loginChosenKey) == nil else { return }
    do {
      try loginItem.set(true)
      defaults.set(true, forKey: Self.loginChosenKey)
    } catch {
      // A build outside an app bundle cannot register: leave it off, ask again next launch.
    }
    loginOn = loginItem.enabled
  }
}

/// The two choices, shared by the done screen and Settings so they cannot drift apart.
struct LocalStayOnToggles: View {
  @Bindable var lifecycle: LocalLifecycle

  var body: some View {
    Toggle("Start Suslik when I log in", isOn: $lifecycle.startAtLogin)
    Toggle("Keep this Mac awake while Suslik runs", isOn: $lifecycle.keepAwake)
    if let e = lifecycle.error {
      Text(e).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
    }
  }
}

/// A local notification for a Suslik that did not come back by itself.
@MainActor enum LocalNotice {
  static func post(_ message: String) {
    let c = UNMutableNotificationContent()
    c.title = String(localized: "Suslik is not running on this Mac")
    c.body = message
    Task { try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "local-mac-down", content: c, trigger: nil)) }
  }
}
