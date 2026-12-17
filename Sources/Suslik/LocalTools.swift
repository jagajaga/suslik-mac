import AppKit
import SuslikKit
import SuslikUI

// feature: local_mcp.host
/// This Mac's local tools for the bot: the host (Settings ▸ Tools) runs from launch to quit,
/// whether signed in or not; the bridge talks to the signed-in account's gateway over its live stream. The gateway
/// only takes tools from the owner's devices (it says so with `mcp.hello`). Each tool is one account's (ToolAccount):
/// only its server is offered it, and only it sees it in Settings ▸ Tools.
@MainActor
final class LocalTools {
  static let shared = LocalTools()
  let host: LocalToolsHost
  let bridge: LocalToolsBridge
  /// Where the accounts' call logs are (nil: none kept).
  let logRoot: URL?
  /// Accounts learned this run (a store's session is the one it opened with), by server address.
  private var identified: [String: String] = [:]

  private init() {
    // The app itself (tests and bare builds keep nothing on this Mac).
    let saving = Bundle.main.bundleIdentifier != nil && !LaunchOptions.current.demo && LaunchOptions.current.screenshotDir == nil
    let folder = saving ? LocalToolsHost.defaultFolder : nil
    host = LocalToolsHost(folder: folder)
    host.firefoxControl = WorkspaceFirefox()
    logRoot = folder
    bridge = LocalToolsBridge(host: host, logRoot: folder)
    // Who a saved session is (asked once): kept with it, so the next launch knows at once.
    bridge.onIdentified = { [weak self] id, server in
      self?.identified[server] = ToolAccount.key(serverId: id.serverId, userId: id.userId, address: server)
      if saving { SessionStore.saveIdentity(id, server: server) }
      // feature: meetings.call_record
      if saving { CallRecording.shared.identified() }
    }
    if saving && ToolOwnerChoices.deleteSharedOldLog { bridge.removeSharedOldLog() }
  }

  /// The signed-in account's call log, if it has one.
  var callLog: URL? { host.account.flatMap { bridge.log(for: $0).url } }

  /// At launch: the servers that start with Suslik start (not in demo runs, screenshots or tests).
  func launch() {
    guard !LaunchOptions.current.demo, LaunchOptions.current.screenshotDir == nil else { return }
    host.startEnabled()
    NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
      MainActor.assumeIsolated { LocalTools.shared.host.stopAll() }
    }
  }

  /// A signed-in account: its live stream carries its tools (and no longer the one's before it). The demo never
  /// claims tools that have no owner.
  func attach(_ store: Store) { bridge.attach(store, mayClaim: !AppRun.demo) }

  func detach() { bridge.detach() }

  /// [session] signed out or was replaced on this Mac: what goes with it (ToolOwnerChoices.signOutRemoves).
  func signedOut(_ session: Session) {
    if let key = session.toolAccount ?? identified[session.server] { bridge.signedOut(key) }
  }
}

// feature: local_mcp.firefox
/// His Firefox through the system: opened like from the Dock (with the arguments for remote control), quit like Quit
/// (its windows and tabs saved), never killed.
struct WorkspaceFirefox: FirefoxControl {
  func isRunning() async -> Bool {
    await MainActor.run { !NSRunningApplication.runningApplications(withBundleIdentifier: Firefox.bundleId).isEmpty }
  }

  func open(app: String, arguments: [String]) async throws {
    let cfg = NSWorkspace.OpenConfiguration()
    cfg.arguments = arguments
    cfg.activates = false
    cfg.createsNewApplicationInstance = false
    _ = try await NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: app), configuration: cfg)
  }

  func quit(timeout: Double) async -> Bool {
    await MainActor.run { for a in NSRunningApplication.runningApplications(withBundleIdentifier: Firefox.bundleId) { a.terminate() } }
    for _ in 0..<Int(timeout * 4) {
      if await !isRunning() { return true }
      try? await Task.sleep(for: .milliseconds(250))
    }
    return false
  }
}
