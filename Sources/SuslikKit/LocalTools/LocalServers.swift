import Foundation

// feature: local_mcp.host
/// One local MCP server the bot can use through this Mac (Settings ▸ Tools). stdio (`command` + `args`, `env`,
/// `directory`) unless `url` is set (streamable HTTP on this Mac). The Firefox preset keeps its choices in `firefox`
/// and its command line is made from them.
public struct LocalServerConfig: Codable, Hashable, Sendable, Identifiable {
  /// Lowercase letters, digits and `_`, unique: the bot sees the tools as `mac_<id>__<tool>`.
  public var id: String
  public var name: String
  public var command: String = ""
  public var args: [String] = []
  public var env: [String: String] = [:]
  public var directory: String?
  public var url: String?
  public var headers: [String: String] = [:]
  /// Started with Suslik (and kept running); off = only when started by hand.
  public var enabled = true
  public var firefox: FirefoxSettings?
  /// Whose it is (ToolAccount key): the account that added it. nil: saved before accounts (or by an older app, which
  /// drops the field); claimed by the first account whose server asks for tools (LocalToolsHost.claimUnowned).
  public var account: String?

  public init(id: String, name: String, command: String = "", args: [String] = [], env: [String: String] = [:], directory: String? = nil,
              url: String? = nil, headers: [String: String] = [:], enabled: Bool = true, firefox: FirefoxSettings? = nil, account: String? = nil) {
    self.id = id; self.name = name; self.command = command; self.args = args; self.env = env; self.directory = directory
    self.url = url; self.headers = headers; self.enabled = enabled; self.firefox = firefox; self.account = account
  }

  public init(from d: Decoder) throws {
    let c = try d.container(keyedBy: CodingKeys.self)
    id = try c.decode(String.self, forKey: .id)
    name = (try? c.decode(String.self, forKey: .name)) ?? id
    command = (try? c.decode(String.self, forKey: .command)) ?? ""
    args = (try? c.decode([String].self, forKey: .args)) ?? []
    env = (try? c.decode([String: String].self, forKey: .env)) ?? [:]
    directory = try? c.decodeIfPresent(String.self, forKey: .directory)
    url = try? c.decodeIfPresent(String.self, forKey: .url)
    headers = (try? c.decode([String: String].self, forKey: .headers)) ?? [:]
    enabled = (try? c.decode(Bool.self, forKey: .enabled)) ?? true
    firefox = try? c.decodeIfPresent(FirefoxSettings.self, forKey: .firefox)
    account = try? c.decodeIfPresent(String.self, forKey: .account)
  }

  public var isHTTP: Bool { !(url ?? "").isEmpty }

  /// A server id from any name: "Claude's Files!" → "claude_s_files".
  public static func slug(_ s: String) -> String {
    let lowered = s.lowercased().unicodeScalars.map { CharacterSet.alphanumerics.contains($0) && $0.isASCII ? Character($0) : "_" }
    let joined = String(lowered).split(separator: "_").joined(separator: "_")
    return joined.isEmpty ? "server" : String(joined.prefix(24))
  }

  /// `base` made unique among `taken` ("firefox", "firefox_2"…).
  public static func uniqueId(_ base: String, taken: Set<String>) -> String {
    let b = slug(base)
    if !taken.contains(b) { return b }
    var n = 2
    while taken.contains("\(b)_\(n)") { n += 1 }
    return "\(b)_\(n)"
  }

  /// What would run: the Firefox preset's command line, else the server's own.
  public func resolvedCommand(separateProfileDir: String, firefoxApp: String?) -> (command: String, args: [String], env: [String: String]) {
    guard let f = firefox else { return (command, args, env) }
    return ("npx", f.arguments(separateProfileDir: separateProfileDir, firefoxApp: firefoxApp), env)
  }
}

// feature: local_mcp.firefox
/// The Firefox preset: which profile, which of firefox-mcp's tool presets, headless (separate profile only).
public struct FirefoxSettings: Codable, Hashable, Sendable {
  /// His own Firefox profile (an absolute path), driven in the Firefox he has open; nil = a separate profile of
  /// Suslik's that firefox-mcp starts itself.
  public var profilePath: String?
  public var profileName: String
  /// firefox-mcp `--tool-preset`: slim, basic (default), developer.
  public var toolPreset: String
  public var headless: Bool
  public var marionettePort: Int
  /// The separate profile's folder (a name under LocalTools/), random, given when the tool is added: a tool added
  /// later never gets a removed one's cookies. nil: a tool from before, which keeps "firefox-profile".
  public var profileFolder: String?

  public static let presets = ["slim", "basic", "developer"]
  public static let package = "@mozilla/firefox-mcp@latest"

  public init(profilePath: String?, profileName: String, toolPreset: String = "basic", headless: Bool = false, marionettePort: Int = 2828,
              profileFolder: String? = nil) {
    self.profilePath = profilePath; self.profileName = profileName; self.toolPreset = toolPreset; self.headless = headless
    self.marionettePort = marionettePort; self.profileFolder = profileFolder
  }

  public var usesOwnProfile: Bool { profilePath != nil }

  /// firefox-mcp's arguments. His profile: attach to the running Firefox (`--connect-existing`; a second Firefox
  /// cannot open a profile that is in use). A separate profile: firefox-mcp starts Firefox itself.
  public func arguments(separateProfileDir: String, firefoxApp: String?) -> [String] {
    var a = ["-y", Self.package, "--tool-preset", Self.presets.contains(toolPreset) ? toolPreset : "basic"]
    if usesOwnProfile {
      a += ["--connect-existing", "--marionette-port", String(marionettePort)]
    } else {
      a += ["--profile-path", separateProfileDir, "--start-url", "about:blank"]
      if headless { a.append("--headless") }
      if let firefoxApp { a += ["--firefox-path", Firefox.binary(inApp: firefoxApp)] }
    }
    return a
  }
}

// feature: local_mcp.host
/// Servers from Claude Desktop's config (`~/Library/Application Support/Claude/claude_desktop_config.json`,
/// `mcpServers`): stdio ones as they are, HTTP ones only when they are on this Mac.
public enum ClaudeDesktopImport {
  public static var defaultFile: URL {
    FileManager.default.userHome.appendingPathComponent("Library/Application Support/Claude/claude_desktop_config.json")
  }

  public struct Outcome: Equatable, Sendable {
    public var added: [LocalServerConfig] = []
    /// name → why it was left out.
    public var skipped: [String: String] = [:]
  }

  /// [existing]: this account's tools ("already added" is said of those only); [taken]: every id on this Mac (ids
  /// are unique across accounts).
  public static func read(_ data: Data, existing: [LocalServerConfig], taken allIds: Set<String>? = nil) -> Outcome {
    var out = Outcome()
    guard let root = JSONValue.parse(data)?.object, let servers = root["mcpServers"]?.object else { return out }
    var taken = (allIds ?? []).union(existing.map(\.id))
    for name in servers.keys.sorted() {
      guard let s = servers[name]?.object else { out.skipped[name] = "not a server entry"; continue }
      let env = (s["env"]?.object ?? [:]).compactMapValues { v -> String? in v.string ?? v.number.map { n in n.rounded() == n ? String(Int64(n)) : String(n) } ?? v.bool.map { String($0) } }
      var config = LocalServerConfig(id: "", name: name)
      if let url = s["url"]?.string ?? s["serverUrl"]?.string {
        guard let u = URL(string: url), HTTPTransport.isLocal(u) else { out.skipped[name] = "not on this Mac (\(URL(string: url)?.host ?? url))"; continue }
        config.url = url
        config.headers = (s["headers"]?.object ?? [:]).compactMapValues(\.string)
      } else if let command = s["command"]?.string, !command.isEmpty {
        config.command = command
        config.args = s["args"]?.array.compactMap(\.string) ?? []
        config.env = env
        config.directory = s["cwd"]?.string
      } else {
        out.skipped[name] = "no command or URL"; continue
      }
      if existing.contains(where: { $0.name == name || (!$0.command.isEmpty && $0.command == config.command && $0.args == config.args && $0.url == config.url) }) {
        out.skipped[name] = "already added"; continue
      }
      if s["disabled"]?.bool == true { config.enabled = false }
      config.id = LocalServerConfig.uniqueId(name, taken: taken)
      taken.insert(config.id)
      out.added.append(config)
    }
    return out
  }
}

// feature: local_mcp.host
/// Where programs are. A Mac app started from the Dock does not get the shell's PATH (no Homebrew, nvm, volta…), so
/// the login shell is asked once, and the usual places are added after it.
public struct ToolPaths: Sendable, Equatable {
  public var path: String
  public var node: String?
  public var npx: String?
  public var nodeVersion: String?

  public static let minimumNode = (20, 19)

  /// Node new enough for firefox-mcp (>= 20.19).
  public var nodeOK: Bool { Self.versionOK(nodeVersion) }

  public static func versionOK(_ v: String?) -> Bool {
    guard let v else { return false }
    let parts = v.trimmingCharacters(in: .whitespacesAndNewlines).drop(while: { $0 == "v" }).split(separator: ".").compactMap { Int($0) }
    guard parts.count >= 2 else { return false }
    return (parts[0], parts[1]) >= minimumNode
  }

  /// The usual places, after whatever the login shell said.
  public static func commonDirs(home: String) -> [String] {
    var dirs = ["/opt/homebrew/bin", "/usr/local/bin", "\(home)/.volta/bin", "\(home)/.local/bin", "\(home)/.asdf/shims",
                "\(home)/.local/share/fnm/aliases/default/bin", "\(home)/Library/pnpm", "/opt/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"]
    // nvm: the newest installed version.
    let nvm = "\(home)/.nvm/versions/node"
    if let versions = try? FileManager.default.contentsOfDirectory(atPath: nvm) {
      let newest = versions.sorted { a, b in a.compare(b, options: .numeric) == .orderedAscending }.last
      if let newest { dirs.insert("\(nvm)/\(newest)/bin", at: 4) }
    }
    return dirs
  }

  /// `shellPath` (the login shell's PATH, may be empty) then the usual places, each once.
  public static func merge(shellPath: String, home: String) -> String {
    var seen = Set<String>()
    var out: [String] = []
    for d in shellPath.split(separator: ":").map(String.init) + commonDirs(home: home) where !d.isEmpty && !seen.contains(d) {
      seen.insert(d); out.append(d)
    }
    return out.joined(separator: ":")
  }

  /// Asks the login shell (5 s at most), finds node/npx and node's version.
  public static func discover(shell: String = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh",
                              home: String = FileManager.default.userHome.path) async -> ToolPaths {
    let shellPath = (await run(shell, ["-lic", "printf '%s' \"$PATH\""], timeout: 5))?.split(separator: "\n").last.map(String.init) ?? ""
    let path = merge(shellPath: shellPath, home: home)
    let node = StdioTransport.resolve("node", path: path)
    let npx = StdioTransport.resolve("npx", path: path)
    let version = node != nil ? await run(node!, ["--version"], timeout: 5) : nil
    return ToolPaths(path: path, node: node, npx: npx, nodeVersion: version?.trimmingCharacters(in: .whitespacesAndNewlines))
  }

  /// A program's stdout, or nil when it fails or takes longer than `timeout`.
  public static func run(_ exe: String, _ args: [String], timeout: Double) async -> String? {
    #if os(macOS)
    await withCheckedContinuation { (c: CheckedContinuation<String?, Never>) in
      let p = Process()
      p.executableURL = URL(fileURLWithPath: exe)
      p.arguments = args
      let out = Pipe()
      p.standardOutput = out
      p.standardError = FileHandle.nullDevice
      p.standardInput = FileHandle.nullDevice
      let once = OnceFlag()
      p.terminationHandler = { proc in
        let d = out.fileHandleForReading.readDataToEndOfFile()
        if once.take() { c.resume(returning: proc.terminationStatus == 0 ? String(decoding: d, as: UTF8.self) : nil) }
      }
      do { try p.run() } catch { if once.take() { c.resume(returning: nil) }; return }
      DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
        if once.take() { p.terminate(); c.resume(returning: nil) }
      }
    }
    #else
    nil   // iOS: no child processes
    #endif
  }
}

final class OnceFlag: @unchecked Sendable {
  private let lock = NSLock()
  private var done = false
  func take() -> Bool { lock.lock(); defer { lock.unlock() }; if done { return false }; done = true; return true }
}

extension FileManager {
  /// The user's home folder: `homeDirectoryForCurrentUser` on macOS (unavailable on iOS, where it is the app's container).
  public var userHome: URL {
    #if os(macOS)
    homeDirectoryForCurrentUser
    #else
    URL(fileURLWithPath: NSHomeDirectory())
    #endif
  }
}
