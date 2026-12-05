import AppKit
import SwiftUI
import Testing
@testable import Suslik
@testable import SuslikKit

// feature: setup.local_mac

struct LifecycleMemVault: SecretVault {
  func read(_ account: String) -> Data? { nil }
  func write(_ data: Data, account: String) -> Bool { true }
  func delete(_ account: String) {}
}

/// Answers `colima list --json` and records every call. Runs nothing.
final class LifecycleRunner: CommandRunner, @unchecked Sendable {
  private let lock = NSLock()
  private var _calls: [[String]] = []
  private var status: String
  var listFails = false
  var startFails = false
  init(status: String?) { self.status = status ?? "" }
  var calls: [[String]] { lock.withLock { _calls } }
  var starts: Int { calls.filter { $0.starts(with: ["colima", "start"]) }.count }

  func run(_ argv: [String], stdin: Data?, env: [String: String],
           onLine: @escaping @Sendable (String) -> Void) async throws -> CommandResult {
    lock.withLock { _calls.append(argv) }
    if argv.starts(with: ["colima", "list"]) {
      if listFails { return CommandResult(status: 1, tail: ["boom"]) }
      let line = status.isEmpty ? [] : [#"{"name":"suslik","status":"\#(status)"}"#]
      return CommandResult(status: 0, tail: line)
    }
    if argv.starts(with: ["colima", "stop"]) { lock.withLock { status = "Stopped" } }
    if argv.starts(with: ["colima", "start"]), startFails { return CommandResult(status: 1, tail: ["no space"]) }
    if argv.starts(with: ["colima", "start"]) { lock.withLock { status = "Running" } }
    return CommandResult(status: 0, tail: [])
  }
}

final class FakeLogin: LoginItem, @unchecked Sendable {
  var enabled = false
  var fails = false
  struct Failure: Error {}
  func set(_ on: Bool) throws { if fails { throw Failure() }; enabled = on }
}

final class FakePower: PowerAssertion, @unchecked Sendable {
  var held: [Bool] = []
  func hold(_ on: Bool) { held.append(on) }
}

@MainActor @Suite struct LocalLifecycleTests {
  struct Rig {
    let lifecycle: LocalLifecycle
    let runner: LifecycleRunner
    let login: FakeLogin
    let power: FakePower
    let defaults: UserDefaults
    let notes: Notes
  }

  final class Notes: @unchecked Sendable { var all: [String] = [] }

  static func rig(installed: Bool, vm status: String?, login: FakeLogin = FakeLogin(), listFails: Bool = false, startFails: Bool = false) -> Rig {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent("lifecycle-\(UUID().uuidString)")
    let store = LocalSetupStore(dir: base, vault: LifecycleMemVault())
    store.done = installed
    let runner = LifecycleRunner(status: status)
    runner.listFails = listFails; runner.startFails = startFails
    let notes = Notes()
    let rt = Runtime(root: base.appendingPathComponent("runtime"), runner: runner, downloader: URLSessionDownloader())
    let vm = LocalVM(runtime: rt, runner: runner)
    let setup = LocalSetup(runtime: rt, vm: vm, funnel: Funnel(vm: vm), status: { SetupStatusClient(publicName: $0, code: $1) },
                           store: store, demo: false, openURL: { _ in })
    let power = FakePower()
    let defaults = UserDefaults(suiteName: "lifecycle-\(UUID().uuidString)")!
    return Rig(lifecycle: LocalLifecycle(setup: setup, vm: vm, loginItem: login, power: power, defaults: defaults,
                                         publicName: { "suslik.tail1.ts.net" }, notify: { notes.all.append($0) }),
               runner: runner, login: login, power: power, defaults: defaults, notes: notes)
  }

  @Test func launchStartsAStoppedProfile() async {
    let r = Self.rig(installed: true, vm: "Stopped")
    await r.lifecycle.launch()
    #expect(r.runner.calls.filter { $0.starts(with: ["colima", "start"]) } == [["colima", "start", "suslik"]])
    #expect(r.lifecycle.vmState == .running)
  }

  @Test func launchLeavesARunningOneAlone() async {
    let r = Self.rig(installed: true, vm: "Running")
    await r.lifecycle.launch()
    #expect(r.runner.starts == 0)
    #expect(r.lifecycle.vmState == .running)
  }

  @Test func launchDoesNothingWithoutAnInstall() async {
    let r = Self.rig(installed: false, vm: "Stopped")
    await r.lifecycle.launch()
    #expect(r.runner.calls.isEmpty)
    #expect(r.login.enabled == false)
    #expect(r.power.held.allSatisfy { !$0 })
  }

  @Test func keepAwakeHoldsWhileOn() async {
    let r = Self.rig(installed: true, vm: "Stopped")
    #expect(r.lifecycle.keepAwake, "on by default")
    await r.lifecycle.launch()
    #expect(r.power.held.last == true)
    r.lifecycle.keepAwake = false
    #expect(r.power.held.last == false)
    #expect(r.defaults.bool(forKey: LocalLifecycle.keepAwakeKey) == false)
    r.lifecycle.keepAwake = true
    #expect(r.power.held.last == true)
    await r.lifecycle.stop()
    #expect(r.power.held.last == false, "a stopped Suslik does not hold the Mac awake")
  }

  @Test func aUserStopSticksAcrossLaunchAndWake() async {
    let r = Self.rig(installed: true, vm: "Running")
    await r.lifecycle.launch()
    await r.lifecycle.stop()
    #expect(r.runner.starts == 0)
    await r.lifecycle.launch()
    await r.lifecycle.launch()
    #expect(r.runner.starts == 0, "launch and wake leave a stopped profile alone")
    #expect(r.lifecycle.vmState == .stopped)
    await r.lifecycle.start()
    #expect(r.runner.starts == 1)
    #expect(!r.defaults.bool(forKey: LocalLifecycle.userStoppedKey), "Start clears the stop")
  }

  @Test func aFailedUnattendedStartIsShownAndNotified() async {
    let r = Self.rig(installed: true, vm: "Stopped", startFails: true)
    await r.lifecycle.launch()
    #expect(r.lifecycle.problem == "The Linux system did not start.")
    #expect(r.notes.all == ["The Linux system did not start."])
    let text = LocalMacSettingsSection(lifecycle: r.lifecycle, setup: LocalSetupHolder.setup(r)).status
    #expect(text == "Stopped: The Linux system did not start.")
  }

  @Test func aFailingListIsAnErrorNotAMissingInstall() async {
    let r = Self.rig(installed: true, vm: "Running", listFails: true)
    await r.lifecycle.launch()
    #expect(r.lifecycle.problem != nil)
    #expect(r.notes.all.count == 1)
    #expect(r.runner.starts == 0)
    let text = LocalMacSettingsSection(lifecycle: r.lifecycle, setup: LocalSetupHolder.setup(r)).status
    #expect(text.hasPrefix("Stopped: "))
    // no install: nothing to report
    let none = Self.rig(installed: false, vm: nil, listFails: true)
    await none.lifecycle.launch()
    #expect(none.lifecycle.problem == nil && none.notes.all.isEmpty)
  }

  @Test func startAtLoginIsOnAfterSetupUntilTheUserChoosesOtherwise() async {
    let r = Self.rig(installed: true, vm: "Running")
    await r.lifecycle.launch()
    #expect(r.login.enabled && r.lifecycle.startAtLogin)
    r.lifecycle.startAtLogin = false
    #expect(!r.login.enabled && !r.lifecycle.startAtLogin)
    await r.lifecycle.launch()
    #expect(!r.login.enabled, "a choice to turn it off is kept")
  }

  @Test func aLoginItemThatCannotRegisterShowsOffAndSaysWhy() {
    let login = FakeLogin()
    login.fails = true
    let r = Self.rig(installed: true, vm: "Running", login: login)
    r.lifecycle.startAtLogin = true
    #expect(!r.lifecycle.startAtLogin)
    #expect(r.lifecycle.error != nil)
  }

  @Test func removedTurnsEverythingOff() async {
    let r = Self.rig(installed: true, vm: "Running")
    await r.lifecycle.launch()
    r.lifecycle.removed()
    #expect(r.power.held.last == false)
    #expect(!r.login.enabled)
    #expect(r.lifecycle.vmState == .missing)
  }

  /// `remove()` deletes the VM and everything in it: it is only ever called from the destructive button of a
  /// confirmation dialog.
  @Test func removeAsksFirst() throws {
    var calls = 0
    for url in try SelectionSummaryGuardTests.swiftFiles() {
      let lines = try String(contentsOf: url, encoding: .utf8).components(separatedBy: "\n")
      for (i, l) in lines.enumerated() {
        let code = l.components(separatedBy: "//").first ?? l
        guard !url.path.contains("/Tests/"), code.contains(".remove()"), code.contains("await"), !code.contains("func ") else { continue }
        calls += 1
        let before = lines[max(0, i - 4)...i].joined(separator: "\n")
        #expect(before.contains("role: .destructive"), "\(url.lastPathComponent):\(i + 1): remove() outside a destructive button")
        let file = lines.joined(separator: "\n")
        #expect(file.contains(".confirmationDialog("), "\(url.lastPathComponent): the button is in a confirmation")
      }
    }
    #expect(calls >= 2, "the setup window and Settings both ask")
  }

  @Test func theRemoveWarningIsTheAgreedText() throws {
    let text = try String(contentsOf: URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("Sources/Suslik/Setup/LocalMacSettings.swift"), encoding: .utf8)
    #expect(text.contains("This deletes this Mac's Suslik and everything in it: chats, notes, the graph. Devices signed in to it stop working."))
  }

  /// Removing this Mac's Suslik ends a session on it (the server is gone); a session elsewhere stays.
  @Test func removeSignsOutOfTheRemovedServerOnly() async {
    let on = AppModel.forTests(signedInTo: "https://suslik.tail1.ts.net")
    let gone = on.store?.backend as? DemoBackend
    on.signOut(ifOn: "suslik.tail1.ts.net")
    await until("signed out") { on.store == nil }
    #expect(on.store == nil)
    // The removed server is not asked to log out: it is gone, and the request would only wait for its timeout.
    #expect(await gone?.account.loggedOut == false)
    let elsewhere = AppModel.forTests(signedInTo: "https://other.example.com")
    elsewhere.signOut(ifOn: "suslik.tail1.ts.net")
    elsewhere.signOut(ifOn: nil)
    await never("a session elsewhere signed out", within: .milliseconds(100)) { elsewhere.store == nil }
    // Both remove buttons hand the removed name to it.
    for file in ["Sources/Suslik/Setup/LocalMacSettings.swift", "Sources/Suslik/Setup/LocalSetupView.swift"] {
      let text = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent(file), encoding: .utf8)) ?? ""
      #expect(text.contains("let gone = try await setup.remove()") && text.contains("signOut(ifOn: gone)"), "\(file)")
    }
  }

  // MARK: Looks

  /// The bottom of what is drawn on [rep] (points from the top): the last row with ink.
  static func inkBottom(_ rep: NSBitmapImageRep) -> CGFloat {
    let k = CGFloat(rep.pixelsWide) / rep.size.width
    guard let base = rep.colorAt(x: 2, y: rep.pixelsHigh - 2) else { return 0 }
    for y in stride(from: rep.pixelsHigh - 1, through: 0, by: -1) {
      for x in stride(from: 0, to: rep.pixelsWide, by: 2) {
        guard let c = rep.colorAt(x: x, y: y) else { continue }
        if abs(c.redComponent - base.redComponent) + abs(c.greenComponent - base.greenComponent) + abs(c.blueComponent - base.blueComponent) > 0.25 {
          return CGFloat(y + 1) / k
        }
      }
    }
    return 0
  }

  /// Settings ▸ General and Settings ▸ This Mac at their real size (640 wide), light and dark: General without this
  /// Mac's section (it had made the page 889 pt, taller than a 13-inch screen, so it scrolled), This Mac running and
  /// stopped with a problem that takes two lines. Drawn tall, the content's bottom says how much a page needs; each
  /// page shows all of it (nothing to scroll) with a margin and no large gap.
  @Test func settingsPagesFitTheirContent() async throws {
    let dir = ProcessInfo.processInfo.environment["SUSLIK_SNAPSHOTS"]
    if let dir { try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true) }
    let model = AppModel.forTests(pairer: { _, _ in throw PairError.invalid })
    var needed: [String: CGFloat] = [:]
    for name in ["general", "running", "stopped-problem"] {
      let r = Self.rig(installed: true, vm: name == "running" ? "Running" : "Stopped")
      await r.lifecycle.refresh()
      if name == "stopped-problem" {
        r.lifecycle.problem = "The Linux system did not start: colima reported that the disk image could not be resized, so the VM was left stopped."
        #expect(r.lifecycle.statusText.count > 60, "the problem is long enough to take two lines")
      }
      func page() -> AnyView {
        name == "general" ? AnyView(GeneralSettings(model: model))
          : AnyView(LocalMacSettingsPage(lifecycle: r.lifecycle, setup: LocalSetupHolder.setup(r), model: model))
      }
      let h = name == "general" ? GeneralSettings.height : LocalMacSettingsPage.height
      for (look, lname) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
        let tall = page().formStyle(.grouped).frame(width: 640, height: 1400, alignment: .top)
        let rep = try #require(await Offscreen.draw(tall, size: NSSize(width: 640, height: 1400), look: look, settle: 0.5))
        needed[name] = max(needed[name] ?? 0, Self.inkBottom(rep))
        let shot = try #require(await Offscreen.draw(page().formStyle(.grouped).frame(width: 640, height: h), size: NSSize(width: 640, height: h), look: look, settle: 0.5))
        if let dir { try Offscreen.write(shot, "\(dir)/settings-\(name == "general" ? "general" : "this-mac-\(name)")-\(lname).png") }
      }
    }
    print("settings content bottom:", needed.sorted { $0.key < $1.key }.map { "\($0.key)=\(Int($0.value))" }.joined(separator: " "))
    let general = try #require(needed["general"]), local = max(try #require(needed["running"]), try #require(needed["stopped-problem"]))
    #expect(GeneralSettings.height >= general + 30 && GeneralSettings.height <= general + 70, "General (\(GeneralSettings.height)) for content ending at \(general)")
    #expect(LocalMacSettingsPage.height >= local + 30 && LocalMacSettingsPage.height <= local + 70,
            "This Mac (\(LocalMacSettingsPage.height)) for content ending at \(local)")
  }

  /// "Open Settings" on the installed screen lands on the tab that holds this Mac's section, and only that tab has it:
  /// it is in view at once, never below General's other sections.
  @Test func openSettingsLandsOnThisMac() throws {
    #expect(SetupInstalledView.settingsTab == .thisMac)
    #expect(SettingsTab(page: "this-mac") == .thisMac)
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let settings = try String(contentsOf: root.appendingPathComponent("Sources/Suslik/SettingsView.swift"), encoding: .utf8)
    #expect(!settings.contains("LocalMacSettingsSection("), "General (or any other tab) does not hold the section")
    let page = try String(contentsOf: root.appendingPathComponent("Sources/Suslik/Setup/LocalMacSettings.swift"), encoding: .utf8)
    #expect(page.contains("Form { LocalMacSettingsSection("))
  }

  /// The installed screen says the address once: under its title, not again in the status line.
  @Test func theInstalledScreenSaysTheAddressOnce() async {
    let r = Self.rig(installed: true, vm: "Running")
    await r.lifecycle.refresh()
    let address = "suslik.tail1.ts.net"
    #expect(r.lifecycle.address == address)
    #expect(r.lifecycle.statusText.contains(address), "Settings has no title line: its status names the address")
    let line = SetupInstalledView(lifecycle: r.lifecycle).statusLine
    #expect(line == "Running", "the installed screen's status line: \(line)")
  }

  @Test func settingsSectionStates() async throws {
    let dir = ProcessInfo.processInfo.environment["SUSLIK_SNAPSHOTS"]
    if let dir { try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true) }
    for (name, status) in [("running", "Running"), ("stopped", "Stopped"), ("stopped-problem", "Stopped")] {
      let r = Self.rig(installed: true, vm: status)
      await r.lifecycle.refresh()
      if name == "stopped-problem" { r.lifecycle.problem = "The Linux system did not start: colima reported that the disk image could not be resized." }
      let text = LocalMacSettingsSection(lifecycle: r.lifecycle, setup: LocalSetupHolder.setup(r)).status
      #expect(text == (name == "running" ? "Running at suslik.tail1.ts.net" : name == "stopped" ? "Stopped" : "Stopped: \(r.lifecycle.problem!)"))
      for (look, lname) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
        for width in [720, 1180] as [CGFloat] {
          if dir == nil && (lname == "dark" || width == 1180) { continue }
          let view = Form { LocalMacSettingsSection(lifecycle: r.lifecycle, setup: LocalSetupHolder.setup(r)) }
            .formStyle(.grouped).frame(width: min(width, 640))
          let rep = try #require(await Offscreen.draw(view, size: NSSize(width: width, height: 330), look: look, settle: 0.4), Comment(rawValue: name))
          #expect(Offscreen.ink(rep, in: CGRect(x: 20, y: 20, width: 300, height: 280)) > 0.01, "\(name) is drawn")
          if let dir { try Offscreen.write(rep, "\(dir)/settings-\(name)-\(Int(width))-\(lname).png") }
        }
      }
    }
  }

  @Test func doneViewShowsTheTogglesAndKeepsTheStayOnNote() async throws {
    let dir = ProcessInfo.processInfo.environment["SUSLIK_SNAPSHOTS"]
    if let dir { try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true) }
    let r = Self.rig(installed: true, vm: "Running")
    for (look, lname) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
      for width in [720, 1180] as [CGFloat] {
        if dir == nil && (lname == "dark" || width == 1180) { continue }
        let (st, _) = SetupDoneTests.state(now: SetupDoneTests.expires.addingTimeInterval(-300))
        let view = SetupDoneView(result: st.result, model: st.model, setup: st.setup, lifecycle: r.lifecycle, state: st)
        let rep = try #require(await Offscreen.draw(view, size: NSSize(width: width, height: 1700), look: look, settle: 0.4))
        if let dir { try Offscreen.write(rep, "\(dir)/done-toggles-\(Int(width))-\(lname).png") }
      }
    }
  }
}

/// A LocalSetup for the section's remove button; the tests never press it.
@MainActor enum LocalSetupHolder {
  static func setup(_ r: LocalLifecycleTests.Rig) -> LocalSetup {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent("holder-\(UUID().uuidString)")
    let runner = LifecycleRunner(status: nil)
    let rt = Runtime(root: base.appendingPathComponent("runtime"), runner: runner, downloader: URLSessionDownloader())
    let vm = LocalVM(runtime: rt, runner: runner)
    return LocalSetup(runtime: rt, vm: vm, funnel: Funnel(vm: vm), status: { SetupStatusClient(publicName: $0, code: $1) },
                      store: LocalSetupStore(dir: base, vault: LifecycleMemVault()), demo: false, openURL: { _ in })
  }
}
