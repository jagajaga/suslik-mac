import AppKit
import SuslikKit

// feature: local_mcp.host
/// This Mac's local tools for the bot (the design notes): the host (Settings ▸ Tools) runs from launch to quit,
/// whether signed in or not; the bridge talks to the signed-in account's gateway over its live stream. The gateway
/// only takes tools from the owner's devices (it says so with `mcp.hello`).
@MainActor
final class LocalTools {
  static let shared = LocalTools()
  let host: LocalToolsHost
  let bridge: LocalToolsBridge
  let callLog: URL?

  private init() {
    // The app itself (tests and bare builds keep nothing on this Mac).
    let saving = Bundle.main.bundleIdentifier != nil && !LaunchOptions.current.demo && LaunchOptions.current.screenshotDir == nil
    let folder = saving ? LocalToolsHost.defaultFolder : nil
    host = LocalToolsHost(folder: folder)
    host.firefoxControl = WorkspaceFirefox()
    callLog = folder?.appendingPathComponent("calls.jsonl")
    bridge = LocalToolsBridge(host: host, log: CallLog(url: callLog))
  }

  /// At launch: the servers that start with Suslik start (not in demo runs, screenshots or tests).
  func launch() {
    guard !LaunchOptions.current.demo, LaunchOptions.current.screenshotDir == nil else { return }
    host.startEnabled()
    NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
      MainActor.assumeIsolated { LocalTools.shared.host.stopAll() }
    }
  }

  /// A signed-in account: its live stream carries the tools (and no longer the one's before it).
  func attach(_ store: Store) { bridge.attach(store) }

  func detach() { bridge.detach() }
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
