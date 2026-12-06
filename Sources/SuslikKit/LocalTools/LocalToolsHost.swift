import Foundation
import Observation

// feature: local_mcp.host
/// The Mac's MCP host: the local servers he added (Settings ▸ Tools), each started with the app (or by hand), kept
/// running (a crash restarts it after 1, 2, 4 … 60 s), its tools listed and called for the bot. One switch,
/// "Local tools off", stops them all and offers the bot nothing. No approvals (owner, 2026-11-24: local tools run like
/// any other bot tool); every call is shown in the chat and written to the local log (LocalToolsBridge, CallLog).
@MainActor @Observable
public final class LocalToolsHost {
  public enum Status: Equatable, Sendable {
    case stopped
    case starting
    case running
    /// Can't start yet: what is missing ("Install Node.js 20.19 or newer…").
    case waiting(String)
    /// Stopped by itself; started again at `retryAt` (nil: gave up until started by hand).
    case crashed(String, retryAt: Date?)
  }

  public struct LogLine: Identifiable, Hashable, Sendable {
    public var id: Int
    public var at: Date
    public var text: String
  }

  public struct Runtime: Sendable {
    public var status: Status = .stopped
    public var tools: [MCPTool] = []
    public var log: [LogLine] = []
    /// Crashes in a row (reset once it has run a minute).
    public var crashes = 0
    public var startedAt: Date?
  }

  public private(set) var servers: [LocalServerConfig] = []
  public private(set) var runtime: [String: Runtime] = [:]
  /// "Local tools off": nothing runs, nothing is offered, every call is refused.
  public private(set) var off = false
  public private(set) var paths: ToolPaths?
  public private(set) var firefoxState: FirefoxRemote = .closed
  /// The signed-in account (ToolAccount key; nil: signed out, or not known yet): Settings ▸ Tools shows its tools,
  /// and Firefox in his own profile is this account's. Set by the bridge.
  public private(set) var account: String?
  /// The account old tools were claimed for, until it has seen "These tools now belong to …" once (Settings).
  public private(set) var claimNotice: String?
  /// ToolOwnerChoices, per host (tests try the other answers).
  @ObservationIgnored public var claimOldTools = ToolOwnerChoices.claimOldTools
  @ObservationIgnored public var runOtherAccountsTools = ToolOwnerChoices.runOtherAccountsTools

  /// The tools on offer changed (a server started, stopped or re-listed; the switch): the bridge tells the server.
  @ObservationIgnored public var onToolsChanged: (() -> Void)?

  @ObservationIgnored private let folder: URL?
  @ObservationIgnored private var clients: [String: MCPClient] = [:]
  @ObservationIgnored private var restartTasks: [String: Task<Void, Never>] = [:]
  @ObservationIgnored private var generation: [String: Int] = [:]
  /// How often each server was stopped (not restarted): a call from before a Stop does not run after it. Not in
  /// `runtime`, which goes with a removed server.
  @ObservationIgnored private var stops: [String: Int] = [:]
  @ObservationIgnored private var lineId = 0
  @ObservationIgnored public var backoff: [Double] = [1, 2, 4, 8, 16, 32, 60]
  @ObservationIgnored public var initializeTimeout: Double = 180
  @ObservationIgnored public var callTimeout: Double = 140
  /// How long a Firefox opened here gets to start listening for remote control.
  @ObservationIgnored public var firefoxWait: Double = 30
  /// How a server is reached; tests give their own.
  @ObservationIgnored public var makeTransport: (LocalServerConfig, StdioTransport.Launch?, @escaping @Sendable (String) -> Void) throws -> MCPTransport
  @ObservationIgnored public var firefoxControl: FirefoxControl?
  @ObservationIgnored public var firefoxApp: () -> String? = { Firefox.app() }
  /// Whether Firefox listens for remote control on a port, within a time limit (tests give their own).
  @ObservationIgnored var firefoxListening: (Int, Double) async -> Bool = { await Firefox.listening(port: $0, timeout: $1) }
  @ObservationIgnored public var discover: () async -> ToolPaths = { await ToolPaths.discover() }

  public static let logLimit = 500

  /// `folder`: where servers.json and the separate Firefox profile live (nil: nothing saved, for tests).
  public init(folder: URL?) {
    self.folder = folder
    makeTransport = { config, launch, log in
      if let launch { return StdioTransport(launch, onStderr: log) }
      guard let s = config.url, let u = URL(string: s) else { throw MCPError.closed("no URL") }
      return HTTPTransport(url: u, headers: config.headers)
    }
    load()
  }

  public static var defaultFolder: URL {
    FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Suslik/LocalTools")
  }

  private var base: URL { folder ?? FileManager.default.temporaryDirectory.appendingPathComponent("Suslik-LocalTools") }

  /// The separate Firefox profile of [config]: its own folder (FirefoxSettings.profileFolder), or "firefox-profile"
  /// for a tool from before.
  public func separateProfileDir(for config: LocalServerConfig) -> String {
    base.appendingPathComponent(Self.profileFolder(config)).path
  }

  static func profileFolder(_ config: LocalServerConfig) -> String {
    let name = config.firefox?.profileFolder ?? ""
    // Only a plain name: never a path out of the folder.
    return name.isEmpty || name.contains("/") || name.hasPrefix(".") ? "firefox-profile" : name
  }

  // MARK: saved settings

  private struct Saved: Codable { var servers: [LocalServerConfig]; var off: Bool; var claimNotice: String? }

  private func load() {
    guard let folder, let d = try? Data(contentsOf: folder.appendingPathComponent("servers.json")),
          let s = try? JSONDecoder().decode(Saved.self, from: d) else { return }
    servers = s.servers
    off = s.off
    claimNotice = s.claimNotice
  }

  private func save() {
    guard let folder else { return }
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let enc = JSONEncoder()
    enc.outputFormatting = [.prettyPrinted, .sortedKeys]
    guard let d = try? enc.encode(Saved(servers: servers, off: off, claimNotice: claimNotice)) else { return }
    let url = folder.appendingPathComponent("servers.json")
    try? d.write(to: url, options: .atomic)
    // It may hold tokens (env, headers): his only.
    try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
  }

  // MARK: editing

  /// Adds a tool for [account] (the account its sheet was opened for, not whoever is signed in when it is saved).
  /// Its id is unique on this Mac; a Firefox gets a separate profile folder of its own.
  public func add(_ config: LocalServerConfig, account: String?) {
    var c = config
    c.id = LocalServerConfig.uniqueId(c.id.isEmpty ? c.name : c.id, taken: Set(servers.map(\.id)))
    c.account = account
    if c.firefox != nil { c.firefox?.profileFolder = "firefox-profile-" + UUID().uuidString.prefix(8).lowercased() }
    servers.append(c)
    save()
    if c.enabled && !off && mayRun(c) { start(c.id) }
  }

  /// Saves a changed server; a running one restarts with it. Whose it is and its profile folder stay.
  public func update(_ config: LocalServerConfig) {
    guard let i = servers.firstIndex(where: { $0.id == config.id }) else { return }
    let wasRunning = isActive(config.id)
    var c = config
    c.account = servers[i].account
    if c.firefox != nil, let old = servers[i].firefox { c.firefox?.profileFolder = old.profileFolder }
    servers[i] = c
    save()
    if wasRunning { restart(config.id) }
  }

  /// Stops and forgets the tool; a separate Firefox profile's folder goes with it (its cookies are nobody's next).
  public func remove(_ id: String) {
    let gone = config(id)
    stop(id)
    servers.removeAll { $0.id == id }
    runtime[id] = nil
    save()
    if let gone, gone.firefox != nil, folder != nil { try? FileManager.default.removeItem(atPath: separateProfileDir(for: gone)) }
    onToolsChanged?()
  }

  // MARK: accounts

  /// Whether [config] is [account]'s (nil: nobody's yet, so nobody's to use).
  public func belongs(_ config: LocalServerConfig, to account: String?) -> Bool {
    guard let account else { return false }
    return config.account == account || (!claimOldTools && config.account == nil)
  }

  /// [account]'s tools, in their order.
  public func servers(of account: String?) -> [LocalServerConfig] { servers.filter { belongs($0, to: account) } }

  /// The tools on this Mac that are not [account]'s.
  public func others(than account: String?) -> [LocalServerConfig] { servers.filter { !belongs($0, to: account) } }

  /// [id] when it is [account]'s.
  public func config(_ id: String, of account: String?) -> LocalServerConfig? { config(id).flatMap { belongs($0, to: account) ? $0 : nil } }

  /// The signed-in account changed (the bridge). With ToolOwnerChoices.runOtherAccountsTools off, the others' tools
  /// stop and this account's start.
  public func setAccount(_ key: String?) {
    guard key != account else { return }
    account = key
    guard !runOtherAccountsTools else { return }
    for s in servers where !belongs(s, to: key) && isActive(s.id) { stop(s.id) }
    startEnabled()
  }

  private func mayRun(_ c: LocalServerConfig) -> Bool { runOtherAccountsTools || belongs(c, to: account) }

  /// Tools with no owner (saved before accounts) become [account]'s, saved at once, and he is told once. Called at
  /// the first `mcp.hello` of a session that is not the demo (only a server's owner is said hello to).
  @discardableResult public func claimUnowned(_ account: String) -> Bool {
    guard claimOldTools, servers.contains(where: { $0.account == nil }) else { return false }
    for i in servers.indices where servers[i].account == nil { servers[i].account = account }
    claimNotice = account
    save()
    onToolsChanged?()
    return true
  }

  /// "Move to This Account": [ids] become [account]'s (the server they were offered to drops them at once).
  public func move(_ ids: [String], to account: String) {
    var moved = false
    for i in servers.indices where ids.contains(servers[i].id) && servers[i].account != account {
      servers[i].account = account
      moved = true
    }
    guard moved else { return }
    save()
    onToolsChanged?()
  }

  /// Import from Claude Desktop for [account]: "already added" is said of its own tools only (another account's are
  /// not seen), and ids stay unique among all.
  public func importClaude(_ data: Data, account: String) -> ClaudeDesktopImport.Outcome {
    let o = ClaudeDesktopImport.read(data, existing: servers(of: account), taken: Set(servers.map(\.id)))
    for c in o.added { add(c, account: account) }
    return o
  }

  /// "These tools now belong to …" was seen.
  public func dismissClaimNotice() {
    guard claimNotice != nil else { return }
    claimNotice = nil
    save()
  }

  /// "Local tools off" (or on again: the servers that start with Suslik start).
  public func setOff(_ value: Bool) {
    guard value != off else { return }
    off = value
    save()
    if value { for s in servers { stop(s.id) } } else { startEnabled() }
    onToolsChanged?()
  }

  public func config(_ id: String) -> LocalServerConfig? { servers.first { $0.id == id } }

  /// Looks for node/npx again (after he installed Node).
  public func refreshPaths() async { paths = await discover() }

  /// For pictures and previews: a host in a given state without running anything.
  public func preview(servers: [LocalServerConfig], runtime: [String: Runtime], paths: ToolPaths?, firefox: FirefoxRemote, off: Bool = false,
                      account: String? = nil, claimNotice: String? = nil) {
    self.servers = servers
    self.runtime = runtime
    self.paths = paths
    self.firefoxState = firefox
    self.off = off
    self.account = account
    self.claimNotice = claimNotice
  }

  // MARK: running

  public func startEnabled() {
    guard !off else { return }
    for s in servers where s.enabled && !isActive(s.id) && mayRun(s) { start(s.id) }
  }

  public func isActive(_ id: String) -> Bool {
    switch runtime[id]?.status ?? .stopped {
    case .starting, .running: true
    default: false
    }
  }

  public func log(_ id: String, _ text: String) {
    lineId += 1
    var r = runtime[id] ?? Runtime()
    r.log.append(LogLine(id: lineId, at: Date(), text: text))
    if r.log.count > Self.logLimit { r.log.removeFirst(r.log.count - Self.logLimit) }
    runtime[id] = r
  }

  private func set(_ id: String, _ status: Status) {
    var r = runtime[id] ?? Runtime()
    r.status = status
    if status != .running { r.tools = [] }
    runtime[id] = r
  }

  public func start(_ id: String) {
    guard let config = config(id), !off else { return }
    restartTasks[id]?.cancel()
    restartTasks[id] = nil
    clients[id]?.close()
    clients[id] = nil
    let gen = (generation[id] ?? 0) + 1
    generation[id] = gen
    set(id, .starting)
    log(id, "Starting")
    Task { await launch(config, gen: gen) }
  }

  public func stop(_ id: String) {
    stops[id, default: 0] += 1
    end(id)
  }

  /// Stop, and the first half of a restart.
  private func end(_ id: String) {
    generation[id] = (generation[id] ?? 0) + 1
    restartTasks[id]?.cancel()
    restartTasks[id] = nil
    let had = clients[id] != nil || isActive(id)
    clients[id]?.close()
    clients[id] = nil
    if had { log(id, "Stopped") }
    var r = runtime[id] ?? Runtime()
    r.crashes = 0
    runtime[id] = r
    set(id, .stopped)
    if had { onToolsChanged?() }
  }

  public func restart(_ id: String) {
    end(id)
    start(id)
  }

  /// Everything stops (the app quits).
  public func stopAll() { for s in servers { stop(s.id) } }

  private func launch(_ config: LocalServerConfig, gen: Int) async {
    let id = config.id
    var launch: StdioTransport.Launch?
    if !config.isHTTP {
      if paths == nil { paths = await discover() }
      guard generation[id] == gen, let paths else { return }
      let profileDir = separateProfileDir(for: config)
      let (command, args, env) = config.resolvedCommand(separateProfileDir: profileDir, firefoxApp: config.firefox?.usesOwnProfile == false ? firefoxApp() : nil)
      let needsNode = ["npx", "node", "npm"].contains((command as NSString).lastPathComponent)
      if needsNode && !paths.nodeOK {
        let why = paths.node == nil
          ? String(localized: "Install Node.js 20.19 or newer (brew install node, or nodejs.org), then Start.")
          : String(localized: "Node.js \(paths.nodeVersion ?? "?") is too old: install 20.19 or newer (brew upgrade node), then Start.")
        set(id, .waiting(why)); log(id, why)
        return
      }
      if config.firefox != nil, firefoxApp() == nil {
        let why = String(localized: "Install Firefox (firefox.com), then Start.")
        set(id, .waiting(why)); log(id, why)
        return
      }
      guard let exe = StdioTransport.resolve(command, path: paths.path) else {
        let why = String(localized: "\(command) was not found on this Mac.")
        set(id, .waiting(why)); log(id, why)
        return
      }
      var environment = ProcessInfo.processInfo.environment
      // The child finds node (and whatever it starts) where the login shell would.
      environment["PATH"] = paths.path
      for (k, v) in env { environment[k] = v }
      if let f = config.firefox, !f.usesOwnProfile {
        try? FileManager.default.createDirectory(atPath: profileDir, withIntermediateDirectories: true)
      }
      launch = StdioTransport.Launch(executable: exe, arguments: args, environment: environment, directory: config.directory)
      log(id, "$ \(([command] + args).joined(separator: " "))")
    }
    // Stopped (or started again) meanwhile: nothing is reached. From here to `clients` nothing else can run.
    guard generation[id] == gen else { return }
    let transport: MCPTransport
    do {
      transport = try makeTransport(config, launch) { [weak self] line in Task { @MainActor in self?.log(id, line) } }
    } catch {
      crashed(id, gen: gen, error.localizedDescription)
      return
    }
    let client = MCPClient(transport: transport, onNotification: { [weak self] method, _ in
      guard method == "notifications/tools/list_changed" else { return }
      Task { @MainActor in await self?.relist(id, gen: gen) }
    }, onClose: { [weak self] why in
      Task { @MainActor in self?.crashed(id, gen: gen, why) }
    })
    clients[id] = client
    do {
      try await client.connect(timeout: initializeTimeout)
      let tools = try await client.listTools()
      guard generation[id] == gen else { client.close(); return }
      var r = runtime[id] ?? Runtime()
      r.status = .running
      r.tools = tools
      r.startedAt = Date()
      runtime[id] = r
      log(id, "Running · \(EnglishCount.of(tools.count, "tool"))")
      onToolsChanged?()
    } catch {
      guard generation[id] == gen else { return }
      client.close()
      crashed(id, gen: gen, error.localizedDescription)
    }
  }

  private func relist(_ id: String, gen: Int) async {
    guard generation[id] == gen, let client = clients[id], let tools = try? await client.listTools(), generation[id] == gen else { return }
    runtime[id]?.tools = tools
    log(id, "Tools changed · \(EnglishCount.of(tools.count, "tool"))")
    onToolsChanged?()
  }

  /// The server stopped by itself (or never came up): started again after the backoff.
  private func crashed(_ id: String, gen: Int, _ why: String) {
    guard generation[id] == gen, !off else { return }
    // Once per start: the client's own close (and anything else of this start) is not a second crash.
    generation[id] = gen + 1
    clients[id]?.close()
    clients[id] = nil
    var r = runtime[id] ?? Runtime()
    if let at = r.startedAt, Date().timeIntervalSince(at) >= 60 { r.crashes = 0 }
    r.crashes += 1
    r.startedAt = nil
    runtime[id] = r
    let delay = backoff[min(r.crashes - 1, backoff.count - 1)]
    set(id, .crashed(why, retryAt: Date().addingTimeInterval(delay)))
    log(id, "Stopped: \(why). Starting again in \(Int(delay.rounded(.up))) s")
    onToolsChanged?()
    restartTasks[id] = Task { [weak self] in
      try? await Task.sleep(for: .seconds(delay))
      guard !Task.isCancelled else { return }
      self?.start(id)
    }
  }

  // MARK: the bot's side

  /// [account]'s running servers and their tools, for its gateway (empty while "Local tools off", and for an account
  /// not known yet).
  public func offered(for account: String?) -> [(config: LocalServerConfig, tools: [MCPTool])] {
    guard !off else { return [] }
    return servers.compactMap { s in
      guard belongs(s, to: account), let r = runtime[s.id], r.status == .running, !r.tools.isEmpty else { return nil }
      return (s, r.tools)
    }
  }

  /// How often the server was stopped: a call brings what it was when it came.
  func stopCount(_ id: String) -> Int { stops[id] ?? 0 }

  /// Why a call goes no further now; nil: it may.
  private func refusal(_ id: String, stops before: Int, allowed: () -> Bool) -> MCPCallResult? {
    if !allowed() { return .error("The call ended before the tool was asked.") }
    if off { return .error("Local tools are off on the owner's Mac (Suslik ▸ Settings ▸ Tools).") }
    guard let config = config(id) else { return .error("No local server \(id) on the owner's Mac.") }
    if stopCount(id) != before { return .error("\(config.name) was stopped on the owner's Mac.") }
    return nil
  }

  /// One call from the bot. A crashed server is started first (a stopped one only by the owner); Firefox in his own
  /// profile is made ready first. [stops]: `stopCount` when the call came (nil: now). [allowed] is asked after every
  /// wait and last of all right before the tool is: from then on the call counts as sent.
  public func call(server id: String, tool: String, arguments: JSONValue, stops: Int? = nil, allowed: () -> Bool = { true }) async -> MCPCallResult {
    let stops = stops ?? stopCount(id)
    if let no = refusal(id, stops: stops, allowed: allowed) { return no }
    guard let config = config(id) else { return .error("No local server \(id) on the owner's Mac.") }
    if (runtime[id]?.status ?? .stopped) == .stopped {
      return .error("\(config.name) is stopped on the owner's Mac. He can start it in Suslik ▸ Settings ▸ Tools.")
    }
    if !isActive(id) { start(id) }
    // A first start downloads firefox-mcp (npx): up to two minutes.
    for _ in 0..<Int(min(initializeTimeout, 120) * 4) {
      if let no = refusal(id, stops: stops, allowed: allowed) { return no }
      if runtime[id]?.status == .running { break }
      if case .waiting(let why) = runtime[id]?.status { return .error("\(config.name) can't start on the owner's Mac: \(why)") }
      try? await Task.sleep(for: .milliseconds(250))
    }
    if let no = refusal(id, stops: stops, allowed: allowed) { return no }
    guard runtime[id]?.status == .running, let client = clients[id] else {
      return .error("\(config.name) is not running on the owner's Mac.")
    }
    if let f = config.firefox, f.usesOwnProfile {
      let problem = await readyFirefox(f, mayOpen: { refusal(id, stops: stops, allowed: allowed) == nil })
      if let no = refusal(id, stops: stops, allowed: allowed) { return no }
      if let problem { return .error(problem) }
    }
    do {
      return try await client.callTool(tool, arguments: arguments, timeout: callTimeout)
    } catch {
      return .error("\(config.name) on the owner's Mac failed: \(error.localizedDescription)")
    }
  }

  // MARK: Firefox in his own profile

  /// The signed-in account's Firefox in his own profile. Every such tool, of any account, drives the one Firefox
  /// that listens on its port (a stated limit).
  private var ownProfileFirefox: FirefoxSettings? {
    servers(of: account).first(where: { $0.firefox?.usesOwnProfile == true })?.firefox
  }

  /// Where his Firefox stands now (shown in the pane, checked before each call).
  public func checkFirefox() async {
    guard let f = ownProfileFirefox else { return }
    firefoxState = await firefoxRemote(f)
  }

  private func firefoxRemote(_ f: FirefoxSettings) async -> FirefoxRemote {
    if firefoxApp() == nil { return .notInstalled }
    if await firefoxListening(f.marionettePort, 1) { return .ready }
    if await firefoxControl?.isRunning() == true { return .needsReopen }
    return .closed
  }

  /// nil when Firefox listens for remote control; Firefox closed: opened now with his profile and remote control.
  /// Firefox open without it: the bot is told to ask him (a browser he is using is never quit behind his back).
  /// [mayOpen] is asked right before Firefox is opened: the call may have ended while its state was looked up.
  func readyFirefox(_ f: FirefoxSettings, mayOpen: () -> Bool = { true }) async -> String? {
    let state = await firefoxRemote(f)
    firefoxState = state
    switch state {
    case .ready: return nil
    case .notInstalled: return "Firefox is not installed on the owner's Mac."
    case .needsReopen:
      return "Firefox is open on the owner's Mac without remote control. Ask him to click \"Reopen Firefox\" in Suslik ▸ Settings ▸ Tools (his windows and tabs come back), then try again."
    case .closed:
      guard mayOpen() else { return "Firefox was not opened on the owner's Mac." }
      do { try await openFirefox(f) } catch { return "Could not open Firefox on the owner's Mac: \(error.localizedDescription)" }
      return firefoxState == .ready ? nil : "Firefox did not start listening for remote control on the owner's Mac."
    }
  }

  /// Opens Firefox with his profile and remote control on, and waits (`firefoxWait`) until it listens.
  public func openFirefox(_ f: FirefoxSettings) async throws {
    guard let app = firefoxApp(), let control = firefoxControl, let profile = f.profilePath else { throw MCPError.closed("Firefox is not installed") }
    try await control.open(app: app, arguments: Firefox.remoteArguments(profile: profile))
    for _ in 0..<max(1, Int(firefoxWait * 2)) {
      if await firefoxListening(f.marionettePort, 0.5) { firefoxState = .ready; return }
      try? await Task.sleep(for: .milliseconds(500))
    }
    firefoxState = await firefoxRemote(f)
  }

  /// "Reopen Firefox with remote control": quits it like Quit (his windows and tabs come back once), opens it again.
  public func reopenFirefox() async throws {
    guard let f = ownProfileFirefox, let control = firefoxControl, let profile = f.profilePath else { return }
    if await control.isRunning() {
      guard await control.quit(timeout: 30) else { throw MCPError.closed(String(localized: "Firefox did not quit (a dialog may be asking something).")) }
    }
    try? Firefox.resumeSessionOnce(profile: profile)
    try await openFirefox(f)
  }
}
