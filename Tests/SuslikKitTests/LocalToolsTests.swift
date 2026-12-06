import CoreGraphics
import Foundation
import ImageIO
import Synchronization
import Testing
@testable import SuslikKit

// feature: local_mcp.host
// Local MCP servers on the Mac: framing, the client, the host's lifecycle with a real child
// process (Fixtures/local-tools/fake_mcp.py), Claude Desktop import, Node and Firefox discovery, the kill switch, and
// the bridge to the gateway.

private let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/local-tools/fake_mcp.py").path
private let python = ["/usr/bin/python3", "/opt/homebrew/bin/python3", "/usr/local/bin/python3"].first { FileManager.default.isExecutableFile(atPath: $0) } ?? "/usr/bin/python3"

@Suite struct LineFramerTests {
  @Test func joinsSplitReadsAndSplitsMergedOnes() {
    var f = LineFramer()
    #expect(f.feed(Data(#"{"jsonrpc":"2.0","id":1,"#.utf8)).isEmpty)
    let one = f.feed(Data(#""result":{}}"#.utf8) + Data("\n".utf8) + Data(#"{"jsonrpc":"2.0","method":"x"}"#.utf8) + Data("\r\n\n".utf8))
    #expect(one.count == 2)
    #expect(one.first == .message(.object(["jsonrpc": .string("2.0"), "id": .number(1), "result": .object([:])])))
    #expect(one.last == .message(.object(["jsonrpc": .string("2.0"), "method": .string("x")])))
  }

  @Test func handsBackLinesThatAreNotMCP() {
    var f = LineFramer()
    let items = f.feed(Data("Welcome!\n42\n{\"id\":1}\n".utf8))
    #expect(items == [.junk("Welcome!"), .junk("42"), .message(.object(["id": .number(1)]))])
  }

  @Test func dropsALineThatNeverEnds() {
    var f = LineFramer(maxLine: 1024)
    let items = f.feed(Data(repeating: 0x61, count: 2000))
    #expect(items.count == 1)
    if case .junk = items[0] {} else { Issue.record("expected junk") }
    #expect(f.feed(Data("{\"id\":2}\n".utf8)) == [.message(.object(["id": .number(2)]))], "the next message still reads")
  }

  @Test func aBlankLineWithACarriageReturnIsNothing() {
    var f = LineFramer()
    #expect(f.feed(Data("\r\n \r\n".utf8)).isEmpty)
  }

  @Test func encodesOneLinePerMessage() {
    let d = LineFramer.encode(.object(["text": .string("a\nb"), "url": .string("https://x/y")]))
    #expect(d.last == 0x0A)
    #expect(d.dropLast().contains(0x0A) == false, "a newline inside a string is escaped")
    #expect(String(decoding: d, as: UTF8.self).contains("https://x/y"))
  }
}

/// A transport in memory: what the client sends is answered by `respond`.
final class MemoryTransport: MCPTransport, @unchecked Sendable {
  let sent = Mutex<[JSONValue]>([])
  var onMessage: (@Sendable (JSONValue) -> Void)?
  var onClose: (@Sendable (String) -> Void)?
  let respond: @Sendable (JSONValue) -> [JSONValue]
  init(respond: @escaping @Sendable (JSONValue) -> [JSONValue]) { self.respond = respond }
  func start(onMessage: @escaping @Sendable (JSONValue) -> Void, onClose: @escaping @Sendable (String) -> Void) throws { self.onMessage = onMessage; self.onClose = onClose }
  func send(_ message: JSONValue) async throws {
    sent.withLock { $0.append(message) }
    for r in respond(message) { onMessage?(r) }
  }
  func close() { onClose?("closed") }
}

@Suite struct MCPClientTests {
  static func answer(_ m: JSONValue, _ result: JSONValue) -> JSONValue { .object(["jsonrpc": .string("2.0"), "id": m["id"]!, "result": result]) }

  @Test func handshakeListsAndCalls() async throws {
    let t = MemoryTransport { m in
      switch m["method"]?.string {
      case "initialize": [MCPClientTests.answer(m, .object(["serverInfo": .object(["name": .string("x")])]))]
      case "tools/list":
        m["params"]?["cursor"] == nil
          ? [MCPClientTests.answer(m, .object(["tools": .array([.object(["name": .string("a")])]), "nextCursor": .string("p2")]))]
          : [MCPClientTests.answer(m, .object(["tools": .array([.object(["name": .string("b"), "annotations": .object(["readOnlyHint": .bool(true)])])])]))]
      case "tools/call": [MCPClientTests.answer(m, .object(["content": .array([.object(["type": .string("text"), "text": .string("hi")])]), "isError": .bool(false)]))]
      default: []
      }
    }
    let c = MCPClient(transport: t)
    try await c.connect(timeout: 5)
    #expect(t.sent.withLock { $0 }.contains { $0["method"]?.string == "notifications/initialized" })
    let tools = try await c.listTools()
    #expect(tools.map(\.name) == ["a", "b"], "every page")
    #expect(tools[1].readOnly)
    let r = try await c.callTool("a", arguments: .object(["q": .number(1)]))
    #expect(r.text == "hi")
  }

  @Test func answersTheServersPingAndHandsOnNotifications() async throws {
    let got = Mutex<[String]>([])
    let t = MemoryTransport { m in
      m["method"]?.string == "initialize"
        ? [.object(["jsonrpc": .string("2.0"), "id": .string("s1"), "method": .string("ping")]),
           .object(["jsonrpc": .string("2.0"), "method": .string("notifications/tools/list_changed")]),
           MCPClientTests.answer(m, .object([:]))]
        : []
    }
    let c = MCPClient(transport: t, onNotification: { method, _ in got.withLock { $0.append(method) } })
    try await c.connect(timeout: 60)
    await until("the notification handed on") { !got.withLock { $0 }.isEmpty }
    #expect(got.withLock { $0 } == ["notifications/tools/list_changed"])
    await until("the ping answered") { t.sent.withLock { $0 }.contains { $0["id"]?.string == "s1" && $0["result"] != nil } }
  }

  @Test func aRequestWithoutAnswerTimesOutAndIsCancelled() async throws {
    let t = MemoryTransport { m in m["method"]?.string == "initialize" ? [MCPClientTests.answer(m, .object([:]))] : [] }
    let c = MCPClient(transport: t)
    try await c.connect(timeout: 60)
    await #expect(throws: MCPError.self) { _ = try await c.callTool("slow", arguments: .object([:]), timeout: 0.2) }
    await until("the server told it is cancelled") { t.sent.withLock { $0 }.contains { $0["method"]?.string == "notifications/cancelled" } }
  }

  @Test func aClosedConnectionFailsWhatWaits() async throws {
    let t = MemoryTransport { m in m["method"]?.string == "initialize" ? [MCPClientTests.answer(m, .object([:]))] : [] }
    let c = MCPClient(transport: t)
    try await c.connect(timeout: 60)
    let r = Task { try await c.callTool("x", arguments: .object([:]), timeout: 600) }
    await until("the call sent") { t.sent.withLock { $0 }.contains { $0["method"]?.string == "tools/call" } }
    t.onClose?("exited with code 3")
    await #expect(throws: MCPError.closed("exited with code 3")) { _ = try await r.value }
    await #expect(throws: MCPError.self) { _ = try await c.callTool("x", arguments: .object([:]), timeout: 1) }
  }
}

@MainActor @Suite(.serialized) struct LocalToolsHostTests {
  static func host(_ env: [String: String] = [:], backoff: [Double] = [0.2, 0.4, 0.8]) -> LocalToolsHost {
    let h = LocalToolsHost(folder: nil)
    h.discover = { ToolPaths(path: "/usr/bin:/bin:/opt/homebrew/bin:/usr/local/bin", node: nil, npx: nil, nodeVersion: nil) }
    h.backoff = backoff
    h.initializeTimeout = 120  // a limit for a server that hangs, not a wait: a busy Mac starts python slowly
    return h
  }

  static func fake(_ id: String = "fake", env: [String: String] = [:]) -> LocalServerConfig {
    LocalServerConfig(id: id, name: "Fake", command: python, args: [fixture], env: env, account: a)
  }

  /// The account the tools here are (invented: server srv-a, user 1).
  static let a = "srv-a/1"

  @Test func startsAServerListsItsToolsAndCallsThem() async throws {
    let h = Self.host()
    h.add(Self.fake(env: ["FAKE_BANNER": "1"]), account: LocalToolsHostTests.a)
    try await untilOrStop("running") { h.runtime["fake"]?.status == .running }
    #expect(h.runtime["fake"]?.tools.map(\.name) == ["echo", "crash", "change"])
    let r = await h.call(server: "fake", tool: "echo", arguments: .object(["b": .number(2), "a": .string("x")]))
    #expect(r.isError == false)
    #expect(r.text == #"{"a": "x", "b": 2}"#)
    let log = h.runtime["fake"]?.log.map(\.text) ?? []
    #expect(log.contains("fake server ready"), "stderr is its log")
    #expect(log.contains { $0.contains("not MCP") && $0.contains("Welcome") }, "a banner on stdout is skipped and logged")
    h.stopAll()
  }

  @Test func toolsChangingIsHeard() async throws {
    let h = Self.host()
    var changes = 0
    h.onToolsChanged = { changes += 1 }
    h.add(Self.fake(), account: LocalToolsHostTests.a)
    try await untilOrStop("running") { h.runtime["fake"]?.status == .running }
    let before = changes
    _ = await h.call(server: "fake", tool: "change", arguments: .object([:]))
    try await untilOrStop("relisted") { h.runtime["fake"]?.tools.contains { $0.name == "added" } == true }
    #expect(changes > before)
    h.stopAll()
  }

  /// Also with the stubborn child's shell slow to reach its trap (as on a busy Mac): it is stopped only once it says it
  /// ignores SIGTERM.
  @Test(arguments: [nil, "1"] as [String?]) func stopEndsTheWholeProcessGroup(slowStart: String?) async throws {
    let tmp = FileManager.default.temporaryDirectory
    let pidFile = tmp.appendingPathComponent("fake-child-\(UUID().uuidString)").path
    let stubbornFile = tmp.appendingPathComponent("fake-stubborn-\(UUID().uuidString)").path
    let h = Self.host()
    // The SIGKILL after a grace long enough that "gone before it" does not depend on how busy the Mac is.
    h.makeTransport = { _, launch, log in
      guard let launch else { throw MCPError.closed("no command") }
      return StdioTransport(launch, graceSeconds: 8, onStderr: log)
    }
    var env = ["FAKE_CHILD_PIDFILE": pidFile, "FAKE_STUBBORN_PIDFILE": stubbornFile]
    if let slowStart { env["FAKE_STUBBORN_SLOW_START"] = slowStart }
    h.add(Self.fake(env: env), account: LocalToolsHostTests.a)
    try await untilOrStop("running") { h.runtime["fake"]?.status == .running }
    // The stubborn child names itself once it ignores SIGTERM: stopped before, it would end with the SIGTERM.
    try await untilOrStop("the stubborn child ignoring SIGTERM") { FileManager.default.fileExists(atPath: stubbornFile) }
    func pid(_ f: String) throws -> Int32 { try #require(Int32((try String(contentsOfFile: f, encoding: .utf8)).trimmingCharacters(in: .whitespacesAndNewlines))) }
    let child = try pid(pidFile), stubborn = try pid(stubbornFile)
    #expect(kill(child, 0) == 0 && kill(stubborn, 0) == 0, "its children run")
    h.stop("fake")
    #expect(h.runtime["fake"]?.status == .stopped)
    // SIGTERM goes to the whole group at once: its child is gone before the SIGKILL that follows (the one that
    // ignores SIGTERM still runs then).
    await until("the server's own child gone") { kill(child, 0) != 0 }
    #expect(kill(stubborn, 0) == 0, "gone with the SIGTERM, before the SIGKILL")
    // A child that ignores SIGTERM goes with the SIGKILL to the group.
    await until("nothing of the server left running") { kill(stubborn, 0) != 0 }
  }

  @Test func aCrashRestartsAfterTheBackoff() async throws {
    let h = Self.host()
    h.add(Self.fake(), account: LocalToolsHostTests.a)
    try await untilOrStop("running") { h.runtime["fake"]?.status == .running }
    _ = await h.call(server: "fake", tool: "crash", arguments: .object([:]))
    // Counted, not caught in the act: the restart is 0.2 s away, and a busy Mac may look only after it.
    try await untilOrStop("crashed") { (h.runtime["fake"]?.crashes ?? 0) >= 1 }
    #expect(h.runtime["fake"]?.crashes == 1)
    try await untilOrStop("running again") { h.runtime["fake"]?.status == .running }
    #expect(h.runtime["fake"]?.log.contains { $0.text.contains("Starting again in 1 s") } == true)
    h.stopAll()
  }

  @Test func aServerThatNeverComesUpWaitsLongerEachTimeUpToTheMaximum() async throws {
    let h = Self.host(backoff: [0.1, 0.2, 0.3])
    h.add(Self.fake(env: ["FAKE_EXIT_AT_START": "1"]), account: LocalToolsHostTests.a)
    try await untilOrStop("four crashes") { (h.runtime["fake"]?.crashes ?? 0) >= 4 }
    guard case .crashed(let why, let at?) = h.runtime["fake"]?.status else { Issue.record("not crashed"); return }
    #expect(why.contains("exited with code 2") || why.contains("closed"), "\(why)")
    #expect(at.timeIntervalSinceNow <= 0.31, "the delay stops growing at the last step")
    #expect(h.runtime["fake"]?.log.contains { $0.text == "starting and failing" } == true)
    h.stop("fake")
    let crashes = h.runtime["fake"]?.crashes
    try await Task.sleep(for: .milliseconds(600))
    #expect(h.runtime["fake"]?.status == .stopped, "stopped by hand: no more restarts")
    #expect(h.runtime["fake"]?.crashes == crashes ?? 0 || h.runtime["fake"]?.crashes == 0)
  }

  @Test func nodeMissingIsAClearWaitNotACrashLoop() async throws {
    let h = Self.host()
    h.add(LocalServerConfig(id: "firefox", name: "Firefox", firefox: FirefoxSettings(profilePath: nil, profileName: "Separate")), account: LocalToolsHostTests.a)
    try await untilOrStop("waiting") { if case .waiting = h.runtime["firefox"]?.status { true } else { false } }
    guard case .waiting(let why) = h.runtime["firefox"]?.status else { return }
    #expect(why.contains("Install Node.js 20.19 or newer"))
    #expect(h.runtime["firefox"]?.crashes == 0)
    let r = await h.call(server: "firefox", tool: "navigate_page", arguments: .object([:]))
    #expect(r.isError && r.text.contains("Node.js"))
  }

  @Test func localToolsOffStopsEverythingOffersNothingAndRefusesCalls() async throws {
    let h = Self.host()
    h.add(Self.fake(), account: LocalToolsHostTests.a)
    try await untilOrStop("running") { h.runtime["fake"]?.status == .running }
    #expect(h.offered(for: Self.a).count == 1)
    var told = 0
    h.onToolsChanged = { told += 1 }
    h.setOff(true)
    #expect(h.offered(for: Self.a).isEmpty)
    #expect(h.runtime["fake"]?.status == .stopped)
    #expect(told >= 1, "the gateway is told at once")
    let r = await h.call(server: "fake", tool: "echo", arguments: .object([:]))
    #expect(r.isError && r.text.contains("Local tools are off"))
    #expect(h.runtime["fake"]?.status == .stopped, "a call does not start it while off")
    h.setOff(false)
    try await untilOrStop("running again") { h.runtime["fake"]?.status == .running }
    h.stopAll()
  }

  @Test func whileOffNothingIsOfferedEvenIfAServerStillReportsRunning() {
    let h = LocalToolsHost(folder: nil)
    var r = LocalToolsHost.Runtime()
    r.status = .running
    r.tools = [MCPTool(name: "t")]
    h.preview(servers: [Self.fake()], runtime: ["fake": r], paths: nil, firefox: .closed, off: true)
    #expect(h.offered(for: Self.a).isEmpty)
    h.preview(servers: [Self.fake()], runtime: ["fake": r], paths: nil, firefox: .closed, off: false)
    #expect(h.offered(for: Self.a).count == 1)
  }

  @Test func settingsAreSavedAndReadBack() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lt-\(UUID().uuidString)")
    let a = LocalToolsHost(folder: dir)
    var c = Self.fake()
    c.enabled = false
    a.add(c, account: LocalToolsHostTests.a)
    a.add(LocalServerConfig(id: "", name: "Fake", command: "x"), account: LocalToolsHostTests.a)
    a.setOff(true)
    let b = LocalToolsHost(folder: dir)
    #expect(b.servers.map(\.id) == ["fake", "fake_2"])
    #expect(b.off)
    let mode = try FileManager.default.attributesOfItem(atPath: dir.appendingPathComponent("servers.json").path)[.posixPermissions] as? Int
    #expect(mode == 0o600, "env and headers may hold tokens")
  }
}

@Suite struct ClaudeDesktopImportTests {
  static let config = #"""
  {"mcpServers": {
    "filesystem": {"command": "npx", "args": ["-y", "@modelcontextprotocol/server-filesystem", "/Users/me/Desktop"], "env": {"DEBUG": 1, "TOKEN": "abc"}},
    "local-http": {"url": "http://127.0.0.1:8931/mcp", "headers": {"Authorization": "Bearer x"}},
    "remote": {"url": "https://mcp.example.com/mcp"},
    "broken": {"args": ["x"]},
    "Firefox": {"command": "npx", "args": ["-y", "@mozilla/firefox-mcp@latest"]},
    "off": {"command": "uvx", "args": ["thing"], "disabled": true}
  }, "globalShortcut": "Cmd+Space"}
  """#

  @Test func takesLocalServersAndSaysWhyOthersWereLeftOut() {
    let existing = [LocalServerConfig(id: "firefox", name: "Firefox", firefox: FirefoxSettings(profilePath: nil, profileName: "x"))]
    let o = ClaudeDesktopImport.read(Data(Self.config.utf8), existing: existing)
    #expect(o.added.map(\.name) == ["filesystem", "local-http", "off"])
    let fs = o.added[0]
    #expect(fs.id == "filesystem" && fs.command == "npx" && fs.args.last == "/Users/me/Desktop")
    #expect(fs.env == ["DEBUG": "1", "TOKEN": "abc"])
    #expect(o.added[1].url == "http://127.0.0.1:8931/mcp" && o.added[1].headers["Authorization"] == "Bearer x" && o.added[1].id == "local_http")
    #expect(o.added[2].enabled == false)
    #expect(o.skipped["remote"]?.contains("not on this Mac") == true)
    #expect(o.skipped["broken"] == "no command or URL")
    #expect(o.skipped["Firefox"] == "already added")
  }

  @Test func idsStayUnique() {
    let existing = [LocalServerConfig(id: "filesystem", name: "Files", command: "other")]
    let o = ClaudeDesktopImport.read(Data(#"{"mcpServers":{"filesystem":{"command":"npx","args":["a"]}}}"#.utf8), existing: existing)
    #expect(o.added.first?.id == "filesystem_2")
  }

  @Test func notAConfigIsNothing() {
    #expect(ClaudeDesktopImport.read(Data("nope".utf8), existing: []) == .init())
  }
}

@Suite struct ToolPathsTests {
  @Test func nodeVersions() {
    #expect(ToolPaths.versionOK("v20.19.0"))
    #expect(ToolPaths.versionOK("v22.1.0\n"))
    #expect(!ToolPaths.versionOK("v20.18.3"))
    #expect(!ToolPaths.versionOK("v18.20.0"))
    #expect(!ToolPaths.versionOK(nil))
  }

  @Test func theLoginShellsPathComesFirstThenTheUsualPlacesOnce() {
    let p = ToolPaths.merge(shellPath: "/Users/me/.nvm/bin:/usr/bin:/opt/homebrew/bin", home: "/Users/me").split(separator: ":").map(String.init)
    #expect(p.prefix(3) == ["/Users/me/.nvm/bin", "/usr/bin", "/opt/homebrew/bin"])
    #expect(p.contains("/usr/local/bin") && p.contains("/Users/me/.volta/bin"))
    #expect(Set(p).count == p.count, "each once")
  }

  @Test func resolvesCommandsOnThePath() {
    #expect(StdioTransport.resolve("sh", path: "/nonexistent:/bin") == "/bin/sh")
    #expect(StdioTransport.resolve("/bin/sh", path: "") == "/bin/sh")
    #expect(StdioTransport.resolve("no-such-thing-here", path: "/bin:/usr/bin") == nil)
  }
}

@Suite struct FirefoxTests {
  static let ini = """
  [Install4F96D1932A9F858E]
  Default=Profiles/abcd.default-release
  Locked=1

  [Profile1]
  Name=default
  IsRelative=1
  Path=Profiles/wxyz.default
  Default=1

  [Profile0]
  Name=default-release
  IsRelative=1
  Path=Profiles/abcd.default-release

  [Profile2]
  Name=Work
  IsRelative=0
  Path=/Volumes/Work/ff

  [General]
  StartWithLastProfile=1
  Version=2
  """

  @Test func theInstallsDefaultIsHisProfile() {
    let p = Firefox.profiles(ini: Self.ini, base: "/Users/me/Library/Application Support/Firefox")
    #expect(p.first?.name == "default-release" && p.first?.isDefault == true)
    #expect(p.first?.path == "/Users/me/Library/Application Support/Firefox/Profiles/abcd.default-release")
    #expect(p.filter(\.isDefault).count == 1, "the install's default wins over Default=1")
    #expect(p.contains { $0.name == "Work" && $0.path == "/Volumes/Work/ff" })
  }

  @Test func withoutAnInstallSectionDefaultEquals1() {
    let ini = Self.ini.replacingOccurrences(of: "[Install4F96D1932A9F858E]\nDefault=Profiles/abcd.default-release\nLocked=1\n", with: "")
    let p = Firefox.profiles(ini: ini, base: "/b")
    #expect(p.first?.path == "/b/Profiles/wxyz.default" && p.first?.isDefault == true)
  }

  @Test func hisProfileAttachesToTheRunningFirefoxASeparateOneIsStartedByFirefoxMCP() {
    let mine = FirefoxSettings(profilePath: "/p/abcd", profileName: "default-release")
    let a = mine.arguments(separateProfileDir: "/sep", firefoxApp: "/Applications/Firefox.app")
    #expect(a == ["-y", "@mozilla/firefox-mcp@latest", "--tool-preset", "basic", "--connect-existing", "--marionette-port", "2828"])
    #expect(!a.contains("--profile-path") && !a.contains("--headless"), "his profile is never handed to a second Firefox")
    let sep = FirefoxSettings(profilePath: nil, profileName: "Suslik", toolPreset: "developer", headless: true)
    #expect(sep.arguments(separateProfileDir: "/sep", firefoxApp: "/Applications/Firefox.app") ==
            ["-y", "@mozilla/firefox-mcp@latest", "--tool-preset", "developer", "--profile-path", "/sep", "--start-url", "about:blank", "--headless",
             "--firefox-path", "/Applications/Firefox.app/Contents/MacOS/firefox"])
    #expect(FirefoxSettings(profilePath: nil, profileName: "x", toolPreset: "mozilla").arguments(separateProfileDir: "/s", firefoxApp: nil)[3] == "basic", "only the offered presets")
    #expect(Firefox.remoteArguments(profile: "/p/abcd") == ["--profile", "/p/abcd", "--marionette", "--remote-debugging-port"])
  }

  @Test func reopeningBringsHisTabsBackOnce() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ffp-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    try "user_pref(\"a\", 1);\n".write(to: dir.appendingPathComponent("prefs.js"), atomically: true, encoding: .utf8)
    try Firefox.resumeSessionOnce(profile: dir.path)
    let prefs = try String(contentsOf: dir.appendingPathComponent("prefs.js"), encoding: .utf8)
    #expect(prefs.hasPrefix("user_pref(\"a\", 1);\n"), "his prefs stay")
    #expect(prefs.hasSuffix("user_pref(\"browser.sessionstore.resume_session_once\", true);\n"))
  }

  @Test func nothingListensOnAClosedPort() async {
    #expect(await Firefox.listening(port: 1, timeout: 1) == false)
  }
}

/// His Firefox, played: running or not, listening or not.
final class FakeFirefox: FirefoxControl, @unchecked Sendable {
  let state = Mutex<(running: Bool, opened: [[String]], quits: Int)>((false, [], 0))
  func isRunning() async -> Bool { state.withLock { $0.running } }
  func open(app: String, arguments: [String]) async throws { state.withLock { $0.opened.append(arguments); $0.running = true } }
  func quit(timeout: Double) async -> Bool { state.withLock { $0.running = false; $0.quits += 1 }; return true }
}

@MainActor @Suite struct FirefoxHostTests {
  static func host(_ ff: FakeFirefox) -> LocalToolsHost {
    let h = LocalToolsHost(folder: nil)
    h.firefoxControl = ff
    h.firefoxApp = { "/Applications/Firefox.app" }
    h.firefoxWait = 0.5
    return h
  }

  // Port 1: nothing listens there, so Firefox never becomes ready in these tests.
  static let mine = FirefoxSettings(profilePath: "/tmp/no-such-profile", profileName: "default-release", marionettePort: 1)

  @Test func aFirefoxOpenWithoutRemoteControlIsNeverQuitBehindHisBack() async {
    let ff = FakeFirefox()
    ff.state.withLock { $0.running = true }
    let h = Self.host(ff)
    let problem = await h.readyFirefox(Self.mine)
    #expect(problem?.contains("Reopen Firefox") == true)
    #expect(h.firefoxState == .needsReopen)
    #expect(ff.state.withLock { $0.quits } == 0 && ff.state.withLock { $0.opened }.isEmpty)
  }

  @Test func aClosedFirefoxIsOpenedWithHisProfileAndRemoteControl() async throws {
    let ff = FakeFirefox()
    let h = Self.host(ff)
    try? await h.openFirefox(Self.mine)
    #expect(ff.state.withLock { $0.opened } == [["--profile", "/tmp/no-such-profile", "--marionette", "--remote-debugging-port"]])
  }

  @Test func noFirefoxIsSaid() async {
    let h = Self.host(FakeFirefox())
    h.firefoxApp = { nil }
    #expect(await h.readyFirefox(Self.mine) == "Firefox is not installed on the owner's Mac.")
  }
}

@MainActor @Suite(.serialized) struct LocalToolsBridgeTests {
  @Test func announcesOnConnectAndChangeAndAnswersCallsWithASummaryAndALogLine() async throws {
    let h = LocalToolsHostTests.host()
    var sent: [[String: Any]] = []
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("calls-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let b = LocalToolsBridge(host: h, logRoot: dir)
    let logURL = try #require(b.log(for: LocalToolsHostTests.a).url)
    b.onSent = { sent.append($0) }
    let line = ToolLine()
    b.attach(source: line, backend: line, address: "https://a.example", account: LocalToolsHostTests.a, mayClaim: true)
    let socket = line.connect()
    h.add(LocalToolsHostTests.fake(), account: LocalToolsHostTests.a)
    try await untilOrStop("running") { h.runtime["fake"]?.status == .running }
    #expect(sent.isEmpty, "nothing before the live socket is up")
    b.event(.mcpHello, from: line, on: socket)
    let tools = try #require(sent.last)
    #expect(tools["type"] as? String == "mcp.tools")
    let servers = try #require(tools["servers"] as? [[String: Any]])
    #expect(servers.first?["id"] as? String == "fake")
    #expect((servers.first?["tools"] as? [[String: Any]])?.map { $0["name"] as? String } == ["echo", "crash", "change"])

    b.event(.mcpCall(LocalToolCall(callId: "mc_1", server: "fake", tool: "echo", arguments: .object(["url": .string("https://www.example.com/x")]),
                                   chatId: 7, chatTitle: "Firefox check")), from: line, on: socket)
    try await untilOrStop("answered") { sent.contains { $0["type"] as? String == "mcp.result" } }
    let r = try #require(sent.first { $0["type"] as? String == "mcp.result" })
    #expect(r["callId"] as? String == "mc_1")
    #expect(r["isError"] as? Bool == false)
    #expect(r["summary"] as? String == #"example.com — {"url": "https://www.example.com/x"}"#)
    let entry = try #require(CallLog(url: logURL).entries().last)
    #expect(entry.chat == "Firefox check" && entry.tool == "echo" && entry.ok && entry.arguments == "url=https://www.example.com/x")

    h.setOff(true)
    #expect((sent.last?["servers"] as? [Any])?.isEmpty == true, "off: an empty list at once")
    b.event(.mcpCall(LocalToolCall(callId: "mc_2", server: "fake", tool: "echo", arguments: .object([:]))), from: line, on: socket)
    try await untilOrStop("refused") { sent.contains { $0["callId"] as? String == "mc_2" } }
    #expect(sent.last?["isError"] as? Bool == true)
    #expect(CallLog(url: logURL).entries().last?.ok == false, "a refused call is logged too")
  }

  @Test func argumentSummariesStayShort() {
    #expect(LocalToolsBridge.argumentsSummary(.object(["text": .string(String(repeating: "x", count: 200)), "n": .number(3), "list": .array([.null, .null])]))
            == "list=[2], n=3, text=" + String(repeating: "x", count: 79) + "…")
  }
}

@Suite struct LocalToolsWireTests {
  @Test func theGatewaysCallAndCancelAreDecoded() {
    let call = LiveEvent.decode(Data(#"{"type":"mcp.call","callId":"mc_1","server":"firefox","tool":"navigate_page","arguments":{"url":"https://example.com"},"chat":{"id":312,"title":"Check"},"timeoutMs":150000}"#.utf8))
    #expect(call == .mcpCall(LocalToolCall(callId: "mc_1", server: "firefox", tool: "navigate_page", arguments: .object(["url": .string("https://example.com")]), chatId: 312, chatTitle: "Check")))
    #expect(LiveEvent.decode(Data(#"{"type":"mcp.cancel","callId":"mc_1"}"#.utf8)) == .mcpCancel("mc_1"))
    #expect(LiveEvent.decode(Data(#"{"type":"mcp.hello","server":"suslik-mac"}"#.utf8)) == .mcpHello)
  }

  @Test func aReplyCarriesWhatRanOnTheMac() throws {
    let m = try JSONDecoder().decode(Message.self, from: Data(#"{"id":5,"chatId":1,"role":"assistant","text":"Done","localTools":[{"server":"Firefox","tool":"navigate_page","summary":"example.com — Example Domain","ok":true,"ms":1200}]}"#.utf8))
    #expect(m.localTools == [LocalToolRun(server: "Firefox", tool: "navigate_page", summary: "example.com — Example Domain", ok: true, ms: 1200)])
    #expect(try JSONDecoder().decode(Message.self, from: Data(#"{"id":5}"#.utf8)).localTools.isEmpty)
  }
}

/// Off the main actor, as the bridge runs it: seconds of CPU on the main thread here made DraftSyncTests' "within a
/// second" fail whenever the two ran in one process at once (Mac CI, 2026-11-24).
@Suite struct LocalToolsPictureTests {
  @Test func bigPicturesAreMadeSmaller() throws {
    // A noisy 3000×2000 PNG: several MB.
    let w = 3000, hgt = 2000
    var px = [UInt8](repeating: 0, count: w * hgt * 4)
    var seed: UInt32 = 7
    for i in 0..<px.count { seed = seed &* 1664525 &+ 1013904223; px[i] = UInt8(truncatingIfNeeded: seed >> 24) }
    let cs = CGColorSpaceCreateDeviceRGB()
    let ctx = try #require(CGContext(data: &px, width: w, height: hgt, bitsPerComponent: 8, bytesPerRow: w * 4, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    let img = try #require(ctx.makeImage())
    let data = NSMutableData()
    let dest = try #require(CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil))
    CGImageDestinationAddImage(dest, img, nil)
    #expect(CGImageDestinationFinalize(dest))
    let big = JSONValue.object(["type": .string("image"), "mimeType": .string("image/png"), "data": .string((data as Data).base64EncodedString())])
    let small = LocalToolsBridge.shrink([big, .object(["type": .string("text"), "text": .string("t")])], maxSide: 1600, limit: 700_000)
    #expect(small[1] == .object(["type": .string("text"), "text": .string("t")]))
    let out = try #require(small[0]["data"]?.string)
    #expect(small[0]["mimeType"]?.string == "image/jpeg")
    #expect(out.count <= 700_000 || out.count < (data as Data).base64EncodedString().count / 4)
    let src = try #require(CGImageSourceCreateWithData(Data(base64Encoded: out)! as CFData, nil))
    let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
    #expect((props?[kCGImagePropertyPixelWidth] as? Int ?? 9999) <= 1600)
  }
}
