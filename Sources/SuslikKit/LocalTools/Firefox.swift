import Foundation
import Network

// feature: local_mcp.firefox
/// Firefox on this Mac: its profiles, its app, and whether it is open for remote control (Marionette + the Remote
/// Agent, both needed by firefox-mcp `--connect-existing`).
public enum Firefox {
  public static let bundleId = "org.mozilla.firefox"

  public struct Profile: Hashable, Sendable, Identifiable {
    public var name: String
    public var path: String
    public var isDefault: Bool
    public var id: String { path }
  }

  public static var supportDir: String {
    FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Firefox").path
  }

  /// The profiles in `profiles.ini` (absolute paths), the default one marked: the `[Install…]` section's `Default=`
  /// (the profile this Firefox install opens), else the profile with `Default=1`, else the only one.
  public static func profiles(ini text: String, base: String) -> [Profile] {
    var sections: [(name: String, keys: [String: String])] = []
    for raw in text.components(separatedBy: .newlines) {
      let line = raw.trimmingCharacters(in: .whitespaces)
      if line.isEmpty || line.hasPrefix(";") || line.hasPrefix("#") { continue }
      if line.hasPrefix("["), line.hasSuffix("]") { sections.append((String(line.dropFirst().dropLast()), [:])); continue }
      guard let eq = line.firstIndex(of: "="), !sections.isEmpty else { continue }
      sections[sections.count - 1].keys[String(line[..<eq]).trimmingCharacters(in: .whitespaces)] = String(line[line.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
    }
    func absolute(_ path: String, relative: Bool) -> String { relative ? (base as NSString).appendingPathComponent(path) : path }
    let installDefault = sections.first { $0.name.hasPrefix("Install") && $0.keys["Default"] != nil }?.keys["Default"]
    var out: [Profile] = []
    for s in sections where s.name.hasPrefix("Profile") {
      guard let path = s.keys["Path"] else { continue }
      let rel = s.keys["IsRelative"] != "0"
      out.append(Profile(name: s.keys["Name"] ?? path, path: absolute(path, relative: rel), isDefault: false))
    }
    let defaultPath: String? = installDefault.map { d in
      out.first(where: { $0.path == absolute(d, relative: true) || $0.path == d })?.path ?? absolute(d, relative: !d.hasPrefix("/"))
    } ?? sections.first(where: { $0.name.hasPrefix("Profile") && $0.keys["Default"] == "1" }).flatMap { s in s.keys["Path"].map { absolute($0, relative: s.keys["IsRelative"] != "0") } }
      ?? (out.count == 1 ? out[0].path : nil)
    for i in out.indices where out[i].path == defaultPath { out[i].isDefault = true }
    // The default first, then by name.
    return out.sorted { ($0.isDefault ? 0 : 1, $0.name) < ($1.isDefault ? 0 : 1, $1.name) }
  }

  public static func profiles() -> [Profile] {
    let ini = (supportDir as NSString).appendingPathComponent("profiles.ini")
    guard let text = try? String(contentsOfFile: ini, encoding: .utf8) else { return [] }
    return profiles(ini: text, base: supportDir)
  }

  /// Firefox.app: an override (tests, a copy elsewhere), else /Applications or ~/Applications.
  public static func app(override: String? = ProcessInfo.processInfo.environment["SUSLIK_FIREFOX_APP"]) -> String? {
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    for p in [override, "/Applications/Firefox.app", "\(home)/Applications/Firefox.app"].compactMap({ $0 }) where FileManager.default.fileExists(atPath: binary(inApp: p)) {
      return p
    }
    return nil
  }

  public static func binary(inApp app: String) -> String { (app as NSString).appendingPathComponent("Contents/MacOS/firefox") }

  /// The arguments that open Firefox with `profile` and remote control on (Marionette and the Remote Agent).
  public static func remoteArguments(profile: String, headless: Bool = false) -> [String] {
    ["--profile", profile, "--marionette", "--remote-debugging-port"] + (headless ? ["--headless"] : [])
  }

  /// Before reopening: Firefox brings his windows and tabs back once (the pref its own restart uses), whatever his
  /// "open previous windows" setting is. Written to prefs.js while Firefox is closed; Firefox clears it after use.
  public static func resumeSessionOnce(profile: String) throws {
    let prefs = (profile as NSString).appendingPathComponent("prefs.js")
    let line = "user_pref(\"browser.sessionstore.resume_session_once\", true);\n"
    if let h = FileHandle(forWritingAtPath: prefs) {
      defer { try? h.close() }
      try h.seekToEnd()
      try h.write(contentsOf: Data(line.utf8))
    } else {
      try line.write(toFile: prefs, atomically: true, encoding: .utf8)
    }
  }

  /// Whether something answers on 127.0.0.1:`port` within `timeout` (Marionette listens there while remote control
  /// is on).
  public static func listening(port: Int, timeout: Double = 1) async -> Bool {
    guard let p = NWEndpoint.Port(rawValue: UInt16(clamping: port)) else { return false }
    let conn = NWConnection(host: "127.0.0.1", port: p, using: .tcp)
    return await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
      let once = OnceFlag()
      conn.stateUpdateHandler = { state in
        switch state {
        case .ready: if once.take() { conn.cancel(); c.resume(returning: true) }
        case .failed, .waiting, .cancelled: if once.take() { conn.cancel(); c.resume(returning: false) }
        default: break
        }
      }
      conn.start(queue: .global())
      DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { if once.take() { conn.cancel(); c.resume(returning: false) } }
    }
  }
}

// feature: local_mcp.firefox
/// What the app does to his Firefox (the app uses NSWorkspace/NSRunningApplication; SuslikCheck and tests their own).
public protocol FirefoxControl: Sendable {
  /// Firefox is running (any profile).
  func isRunning() async -> Bool
  /// Opens Firefox.app with these arguments (only when it is not running: a running Firefox ignores them).
  func open(app: String, arguments: [String]) async throws
  /// Asks Firefox to quit as if he chose Quit; true once it is gone (within `timeout`).
  func quit(timeout: Double) async -> Bool
}

/// The state of his Firefox for the bot, shown in Settings ▸ Tools.
public enum FirefoxRemote: Equatable, Sendable {
  case notInstalled
  /// Firefox is closed: the first call opens it with remote control.
  case closed
  /// Firefox is open without remote control: he has to reopen it once (Settings ▸ Tools).
  case needsReopen
  case ready
}
