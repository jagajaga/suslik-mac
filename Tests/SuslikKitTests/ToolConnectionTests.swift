import Foundation
import Synchronization
import Testing
@testable import SuslikKit

// feature: local_mcp.relay
// A local tool's calls, cancels and results stay with the live connection they came on, and Stop beats a start that is
// still on its way. The tools, web requests and process starts and signals here are played. The socket tests use this
// Mac's own loopback address, and the process tests use real pipes and the exit watcher. Call logs are in the test's
// own folder. Most steps are held at a Gate; a few checks use a short wait or yield.

// MARK: what the tests play with

/// Holds whoever waits until it opens.
final class Gate: Sendable {
  private struct State { var open = false; var waiting: [CheckedContinuation<Void, Never>] = [] }
  private let state = Mutex(State())
  var waiting: Int { state.withLock { $0.waiting.count } }

  func wait() async {
    await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
      let open = state.withLock { s -> Bool in
        if !s.open { s.waiting.append(c) }
        return s.open
      }
      if open { c.resume() }
    }
  }

  func open() {
    let all = state.withLock { s -> [CheckedContinuation<Void, Never>] in
      s.open = true
      defer { s.waiting = [] }
      return s.waiting
    }
    for c in all { c.resume() }
  }
}

/// A tool's runs: what each was asked, and where one is held.
final class ToolPlan: Sendable {
  struct State {
    var starts = 0
    var acts = 0
    var methods: [String] = []
    /// Holds the first run's `initialize` (taken by that run).
    var firstRun: Gate?
    var call: Gate?
    var close: (@Sendable (String) -> Void)?
  }
  let state = Mutex(State())
  var starts: Int { state.withLock { $0.starts } }
  var acts: Int { state.withLock { $0.acts } }
  var methods: [String] { state.withLock { $0.methods } }
  func holdFirstRun(_ g: Gate) { state.withLock { $0.firstRun = g } }
  func holdCalls(_ g: Gate) { state.withLock { $0.call = g } }
  /// The running tool ends by itself.
  func crash() { state.withLock { $0.close }?("exited with code 3") }
}

final class PlannedTool: MCPTransport, @unchecked Sendable {
  private let plan: ToolPlan
  private let hold: Gate?
  private let reply = Mutex<(@Sendable (JSONValue) -> Void)?>(nil)

  init(_ plan: ToolPlan) {
    self.plan = plan
    hold = plan.state.withLock { s in
      defer { s.firstRun = nil }
      return s.firstRun
    }
  }

  func start(onMessage: @escaping @Sendable (JSONValue) -> Void, onClose: @escaping @Sendable (String) -> Void) throws {
    plan.state.withLock { $0.starts += 1; $0.close = onClose }
    reply.withLock { $0 = onMessage }
  }

  func send(_ message: JSONValue) async throws {
    let method = message["method"]?.string ?? ""
    plan.state.withLock { $0.methods.append(method) }
    let result: JSONValue
    switch method {
    case "initialize":
      await hold?.wait()
      result = .object([:])
    case "tools/list":
      result = .object(["tools": .array([.object(["name": .string("act")])])])
    case "tools/call":
      let gate = plan.state.withLock { s -> Gate? in
        s.acts += 1
        return s.call
      }
      await gate?.wait()
      result = .object(["content": .array([.object(["type": .string("text"), "text": .string("done")])])])
    default: return
    }
    reply.withLock { $0 }?(MCPClientTests.answer(message, result))
  }

  func close() {}
}

/// Firefox, played: closed, held at each question when there is a gate for it.
final class HeldFirefox: FirefoxControl, Sendable {
  let opened = Mutex(0)
  let asked: Gate?
  init(asked: Gate? = nil) { self.asked = asked }
  func isRunning() async -> Bool { await asked?.wait(); return false }
  func open(app: String, arguments: [String]) async throws { opened.withLock { $0 += 1 } }
  func quit(timeout: Double) async -> Bool { true }
}

/// A server whose live socket the test replaces and ends. It records what went out on which socket.
final class ToolLine: Backend, @unchecked Sendable {
  struct Sent: Equatable { var on: UUID; var type: String; var callId: String?; var isError: Bool? }
  private struct State {
    var connection: UUID?
    var sent: [Sent] = []
    var streams: [UUID: AsyncThrowingStream<LiveEvent, Error>.Continuation] = [:]
  }
  private let state = Mutex(State())
  private let demo = DemoBackend(wordDelay: 0)
  /// What answers its sections' requests (nil: none of them).
  private let sections: (any SectionsBackend)?
  init(sections: (any SectionsBackend)? = nil) { self.sections = sections }
  /// Who GET /api/v1/me says this is (nil: it fails), and how often it was asked (ToolAccountTests).
  let who = Mutex<AccountIdentity?>(nil)
  let meAsked = Mutex(0)

  var sent: [Sent] { state.withLock { $0.sent } }
  var results: [Sent] { sent.filter { $0.type == "mcp.result" } }
  var offers: [Sent] { sent.filter { $0.type == "mcp.tools" } }
  var socket: UUID? { state.withLock { $0.connection } }

  /// A new socket in place of the last one.
  @discardableResult func connect() -> UUID {
    let id = UUID()
    state.withLock { $0.connection = id }
    return id
  }

  /// The socket ends (the store hears of it later, or not yet).
  func drop() { state.withLock { $0.connection = nil } }

  func events() -> AsyncThrowingStream<LiveEvent, Error> {
    AsyncThrowingStream { cont in
      let id = connect()
      state.withLock { $0.streams[id] = cont }
    }
  }

  func say(_ ev: LiveEvent) { state.withLock { s in s.connection.flatMap { s.streams[$0] } }?.yield(ev) }

  /// The socket's stream ends: the socket is gone first, then the store's loop sees the end.
  func endStream() {
    let cont = state.withLock { s -> AsyncThrowingStream<LiveEvent, Error>.Continuation? in
      defer { s.connection = nil }
      return s.connection.flatMap { s.streams.removeValue(forKey: $0) }
    }
    cont?.finish(throwing: URLError(.networkConnectionLost))
  }

  private func record(_ message: [String: Any], on id: UUID) {
    let m = Sent(on: id, type: message["type"] as? String ?? "", callId: message["callId"] as? String, isError: message["isError"] as? Bool)
    state.withLock { $0.sent.append(m) }
  }

  var liveConnection: UUID? { socket }

  func sendLive(_ message: [String: Any], on connection: UUID) -> Bool {
    guard socket == connection else { return false }
    record(message, on: connection)
    return true
  }

  func sectionsData(_ method: String, _ path: String, query: [URLQueryItem], body: Data?) async throws -> Data {
    guard let sections else { throw GatewayError(status: 501, message: "Not available") }
    return try await sections.sectionsData(method, path, query: query, body: body)
  }

  private static let no = GatewayError(status: 500, message: "no")
  func login(username: String, password: String, totp: String, deviceName: String) async throws -> Session { throw Self.no }
  func chats() async throws -> [Chat] { [] }
  func folders() async throws -> FolderView { try await demo.folders() }
  func createFolder(title: String, emoji: String, chatIds: [Int64]) async throws -> Folder { throw Self.no }
  func updateFolder(id: Int64, title: String?, emoji: String?) async throws -> Folder { throw Self.no }
  func deleteFolder(id: Int64) async throws { throw Self.no }
  func reorderFolders(ids: [Int64]) async throws -> FolderView { throw Self.no }
  func addChat(_ chatId: Int64, toFolder folderId: Int64) async throws -> Folder { throw Self.no }
  func removeChat(_ chatId: Int64, fromFolder folderId: Int64) async throws -> Folder { throw Self.no }
  func decideSuggestion(id: Int64, accept: Bool) async throws -> FolderView { throw Self.no }
  func messages(chatId: Int64, before: Int64?, limit: Int) async throws -> (messages: [Message], hasMore: Bool) { ([], false) }
  func messages(chatId: Int64, after: Int64, limit: Int) async throws -> (messages: [Message], hasMore: Bool) { ([], false) }
  func send(chatId: Int64, clientId: String, text: String, fileIds: [String], replyTo: ReplyTo?, prompt: String?) async throws -> Message { throw Self.no }
  func createChat(title: String?) async throws -> Chat { throw Self.no }
  func updateChat(chatId: Int64, patch: ChatPatch) async throws -> Chat { throw Self.no }
  func deleteChat(chatId: Int64) async throws { throw Self.no }
  func search(query: String, chatId: Int64?, limit: Int) async throws -> [Message] { [] }
  func deleteMessages(chatId: Int64, ids: [Int64]) async throws -> [Int64] { throw Self.no }
  func markRead(chatId: Int64, messageId: Int64) async throws {}
  func upload(fileURL: URL, mimeType: String) async throws -> SuslikKit.Attachment { throw Self.no }
  func fileData(fileId: String) async throws -> Data { Data() }
  func answerCard(chatId: Int64, cardId: String, clientId: String, reply: CardReply, card: Card) async throws -> (card: Card, message: Message) { throw Self.no }
  func setFavourite(chatId: Int64, messageId: Int64, on: Bool) async throws -> Message { throw Self.no }
  func favourites(limit: Int) async throws -> [Favourite] { [] }
  func files(kind: FileKind, query: String, chatId: Int64?, before: String?, limit: Int) async throws -> (files: [FileItem], next: String?) { ([], nil) }
  func mergeChats(_ chatIds: [Int64], clientKey: String) async throws -> Chat { throw Self.no }
  func dossier(pid: String) async throws -> PersonDossier { try await demo.dossier(pid: pid) }
  func meeting(id: String) async throws -> MeetingDetail { try await demo.meeting(id: id) }
}

extension ToolLine: IdentityBackend {
  func me() async throws -> AccountIdentity {
    meAsked.withLock { $0 += 1 }
    guard let w = who.withLock({ $0 }) else { throw GatewayError(status: 0, message: "offline") }
    return w
  }
}

/// The host, the bridge and the stores, wired as the app wires them (Sources/Suslik/LocalTools.swift).
@MainActor final class ToolRig {
  let plan = ToolPlan()
  let host = LocalToolsHost(folder: nil)
  let log: CallLog
  let bridge: LocalToolsBridge
  private let folder: URL

  init() {
    folder = FileManager.default.temporaryDirectory.appendingPathComponent("tool-connection-\(UUID().uuidString)", isDirectory: true)
    bridge = LocalToolsBridge(host: host, logRoot: folder)
    log = bridge.log(for: Self.account)
    host.makeTransport = { [plan] _, _, _ in PlannedTool(plan) }
    host.backoff = [600]
    host.add(LocalServerConfig(id: "fake", name: "Fake", url: "http://127.0.0.1:1/mcp", enabled: false), account: Self.account)
  }

  deinit { try? FileManager.default.removeItem(at: folder) }

  /// The stores' account (invented: server srv-tools, user 1).
  static let account = "srv-tools/1"

  static func store(_ line: ToolLine) -> Store {
    Store(session: Session(server: "https://tools.example.test", token: "t", ownerName: "A", botName: "B", serverId: "srv-tools", userId: 1),
          backend: line, outbox: Outbox(url: nil))
  }

  func attach(_ store: Store) { bridge.attach(store, mayClaim: true) }

  func detach() { bridge.detach() }

  /// [ev] as [store]'s loop hands it on, from the socket [id].
  func say(_ ev: LiveEvent, from store: Store, on id: UUID?) { store.onLocalTools?(ev, store, id) }

  func call(_ id: String, server: String = "fake", from store: Store, on socket: UUID?) {
    say(.mcpCall(LocalToolCall(callId: id, server: server, tool: "act", arguments: .object([:]))), from: store, on: socket)
  }

  func run() async throws {
    host.start("fake")
    try await untilOrStop("running") { host.runtime["fake"]?.status == .running }
  }

  func logged(_ n: Int) async throws { try await untilOrStop("\(n) lines in the call log") { log.entries().count >= n } }
}

// MARK: results and cancels

@MainActor @Suite struct ToolResultTests {
  /// A call still running when its socket is replaced: its answer goes nowhere (the server failed the call already),
  /// and is logged as ever.
  @Test(arguments: [true, false]) func aResultStaysOffALaterSocket(told: Bool) async throws {
    let rig = ToolRig(), line = ToolLine(), gate = Gate()
    let store = ToolRig.store(line)
    rig.attach(store)
    let first = line.connect()
    rig.say(.mcpHello, from: store, on: first)
    try await rig.run()
    rig.plan.holdCalls(gate)
    rig.call("c1", from: store, on: first)
    try await untilOrStop("the tool asked") { gate.waiting == 1 }
    line.drop()
    if told { rig.say(.status(connected: false), from: store, on: first) }
    let second = line.connect()
    rig.say(.mcpHello, from: store, on: second)
    gate.open()
    try await rig.logged(1)
    #expect(line.results.isEmpty, "the answer was for the first socket only")
    #expect(rig.log.entries().map(\.ok) == [true], "what ran is logged")
  }

  @Test func aResultStaysOffAnotherStoresSocket() async throws {
    let rig = ToolRig(), lineA = ToolLine(), lineB = ToolLine(), gate = Gate()
    let a = ToolRig.store(lineA), b = ToolRig.store(lineB)
    rig.attach(a)
    let socketA = lineA.connect()
    rig.say(.mcpHello, from: a, on: socketA)
    try await rig.run()
    rig.plan.holdCalls(gate)
    rig.call("c1", from: a, on: socketA)
    try await untilOrStop("the tool asked") { gate.waiting == 1 }
    rig.detach()
    rig.attach(b)
    rig.say(.mcpHello, from: b, on: lineB.connect())
    gate.open()
    try await rig.logged(1)
    #expect(lineB.results.isEmpty)
    #expect(lineA.results.isEmpty, "its store is no longer the one in use")
  }

  /// The socket goes while a picture is made smaller, after the tool has answered.
  @Test func aResultHeldByItsPicturesStaysOffALaterSocket() async throws {
    let rig = ToolRig(), line = ToolLine(), gate = Gate()
    rig.bridge.resize = { content, _, _ in await gate.wait(); return content }
    let store = ToolRig.store(line)
    rig.attach(store)
    let first = line.connect()
    rig.say(.mcpHello, from: store, on: first)
    try await rig.run()
    rig.call("c1", from: store, on: first)
    try await untilOrStop("the pictures") { gate.waiting == 1 }
    rig.say(.mcpHello, from: store, on: line.connect())
    gate.open()
    try await rig.logged(1)
    #expect(line.results.isEmpty)
  }

  /// Two sockets use one call id: both calls run, and a cancel on one leaves the other alone.
  @Test func aCallIdBelongsToItsSocket() async throws {
    let rig = ToolRig(), line = ToolLine(), gate = Gate()
    let store = ToolRig.store(line)
    rig.attach(store)
    let first = line.connect()
    rig.say(.mcpHello, from: store, on: first)
    try await rig.run()
    rig.plan.holdCalls(gate)
    rig.call("same", from: store, on: first)
    try await untilOrStop("the first call") { gate.waiting == 1 }
    let second = line.connect()
    rig.say(.mcpHello, from: store, on: second)
    rig.say(.mcpCancel("same"), from: store, on: second)
    rig.call("same", from: store, on: second)
    #expect(await until("the second call") { gate.waiting == 2 }, "the second call runs")
    gate.open()
    #expect(await until("both lines in the call log") { rig.log.entries().count == 2 }, "the first was not cancelled (a cancelled call is not logged)")
    #expect(line.results.map(\.on) == [second], "the first is only unanswered")
  }

  /// A call id in use on an earlier socket does not keep a new socket's call out.
  @Test func anIdInUseOnAnEarlierSocketIsFreeOnANewOne() async throws {
    let rig = ToolRig(), line = ToolLine(), gate = Gate()
    defer { gate.open() }
    let store = ToolRig.store(line)
    rig.attach(store)
    let first = line.connect()
    rig.say(.mcpHello, from: store, on: first)
    try await rig.run()
    rig.plan.holdCalls(gate)
    rig.call("same", from: store, on: first)
    try await untilOrStop("the first call") { gate.waiting == 1 }
    let second = line.connect()
    rig.say(.mcpHello, from: store, on: second)
    rig.call("same", from: store, on: second)
    #expect(await until("the second call") { gate.waiting == 2 })
  }

  @Test func aCancelFromAnotherStoreLeavesTheCallAlone() async throws {
    let rig = ToolRig(), lineA = ToolLine(), lineB = ToolLine(), gate = Gate(), after = Gate()
    let a = ToolRig.store(lineA), b = ToolRig.store(lineB)
    rig.attach(a)
    let socketA = lineA.connect()
    rig.say(.mcpHello, from: a, on: socketA)
    try await rig.run()
    rig.plan.holdCalls(gate)
    rig.call("same", from: a, on: socketA)
    try await untilOrStop("the first call") { gate.waiting == 1 }
    rig.attach(b)
    let socketB = lineB.connect()
    rig.say(.mcpHello, from: b, on: socketB)
    rig.say(.mcpCancel("same"), from: b, on: socketB)
    gate.open()
    rig.plan.holdCalls(after)
    rig.call("next", from: b, on: socketB)
    try await untilOrStop("the next call") { after.waiting == 1 }
    after.open()
    try await untilOrStop("the next call answered") { lineB.results.count == 1 }
    #expect(await until("both lines in the call log") { rig.log.entries().count == 2 }, "the call that was not cancelled is logged too")
  }

  /// A store that was replaced but still runs (two sign-ins at once) starts nothing more and takes over nothing.
  @Test func aReplacedStoreIsNotListenedTo() async throws {
    let rig = ToolRig(), lineA = ToolLine(), lineB = ToolLine()
    let a = ToolRig.store(lineA), b = ToolRig.store(lineB)
    rig.attach(a)
    let socketA = lineA.connect()
    rig.say(.mcpHello, from: a, on: socketA)
    try await rig.run()
    rig.attach(b)
    let socketB = lineB.connect()
    rig.say(.mcpHello, from: b, on: socketB)
    rig.say(.mcpHello, from: a, on: socketA)
    rig.call("late", from: a, on: socketA)
    rig.say(.status(connected: false), from: a, on: socketA)
    let offers = lineB.offers.count
    rig.host.onToolsChanged?()
    #expect(lineB.offers.count == offers + 1, "the store in use still offers its tools")
    rig.call("now", from: b, on: socketB)
    try await untilOrStop("the call answered") { lineB.results.contains { $0.callId == "now" } }
    #expect(rig.plan.acts == 1, "only the call of the store in use ran")
    #expect(lineB.results.map(\.callId) == ["now"])
    #expect(lineA.results.isEmpty)
  }
}

// MARK: the connection's link

@MainActor @Suite struct ToolLinkTests {
  /// Every new link starts with its offers off, also when a call makes it in place of one that had its hello.
  @Test func offersWaitForTheirOwnConnectionsHello() async throws {
    let rig = ToolRig(), line = ToolLine()
    try await rig.run()
    let store = ToolRig.store(line)
    rig.attach(store)
    let first = line.connect()
    rig.say(.mcpHello, from: store, on: first)
    let second = line.connect()
    rig.call("c1", from: store, on: second)
    #expect(rig.bridge.linked == second)
    #expect(!rig.bridge.connected)
    rig.host.onToolsChanged?()
    try await untilOrStop("the answer") { line.results.count == 1 }
    #expect(line.offers.map(\.on) == [first])
    rig.say(.mcpHello, from: store, on: second)
    #expect(rig.bridge.linked == second)
    #expect(line.offers.map(\.on) == [first, second])
  }

  @Test func aCancelMakesNoLink() {
    let rig = ToolRig(), line = ToolLine()
    let store = ToolRig.store(line)
    rig.attach(store)
    rig.say(.mcpCancel("c1"), from: store, on: line.connect())
    #expect(rig.bridge.linked == nil)
  }

  /// The end of another connection, or of one that never had an id, is not the end of this one.
  @Test func onlyItsOwnEndClearsTheLink() {
    let rig = ToolRig(), line = ToolLine()
    let store = ToolRig.store(line)
    rig.attach(store)
    let socket = line.connect()
    rig.say(.mcpHello, from: store, on: socket)
    rig.say(.status(connected: false), from: store, on: nil)
    rig.say(.status(connected: false), from: store, on: UUID())
    #expect(rig.bridge.linked == socket)
    #expect(rig.bridge.connected)
    line.drop()
    #expect(!rig.bridge.connected, "the link is there, its socket is not")
    rig.say(.status(connected: false), from: store, on: socket)
    #expect(rig.bridge.linked == nil)
  }

  /// What an ended socket still had on its way is not taken for the open one's: its call does not run, and belongs to
  /// no account's log.
  @Test(arguments: [true, false]) func aCallFromAnEndedSocketIsNotRun(hasId: Bool) async throws {
    let rig = ToolRig(), line = ToolLine()
    try await rig.run()
    let store = ToolRig.store(line)
    rig.attach(store)
    let first = line.connect()
    let second = line.connect()
    rig.say(.mcpHello, from: store, on: second)
    let offers = line.offers
    rig.say(.mcpHello, from: store, on: hasId ? first : nil)
    rig.call("late", from: store, on: hasId ? first : nil)
    await never("the late call ran, was answered or logged", within: .milliseconds(300)) {
      rig.plan.acts > 0 || !line.results.isEmpty || !rig.log.entries().isEmpty
    }
    #expect(rig.bridge.linked == second)
    #expect(line.offers == offers)
  }

  /// Attaching lets go of the store before: its events are not asked for any more, and are refused if they come.
  @Test func attachingLetsGoOfTheStoreBefore() async throws {
    let rig = ToolRig(), lineA = ToolLine(), lineB = ToolLine()
    try await rig.run()
    let a = ToolRig.store(lineA), b = ToolRig.store(lineB)
    rig.attach(a)
    let socketA = lineA.connect()
    rig.say(.mcpHello, from: a, on: socketA)
    let kept = try #require(a.onLocalTools)
    rig.attach(b)
    #expect(a.onLocalTools == nil)
    #expect(rig.bridge.linked == nil)
    let socketB = lineB.connect()
    rig.say(.mcpHello, from: b, on: socketB)
    let call = LiveEvent.mcpCall(LocalToolCall(callId: "late", server: "fake", tool: "act", arguments: .object([:])))
    for ev in [.mcpHello, call, .status(connected: false)] as [LiveEvent] {
      kept(ev, a, socketA)
      kept(ev, a, socketB)
      rig.bridge.event(ev, from: a, on: socketA)
      rig.bridge.event(ev, from: a, on: socketB)
    }
    #expect(rig.bridge.linked == socketB)
    #expect(rig.bridge.connected)
    rig.detach()
    #expect(b.onLocalTools == nil)
    #expect(rig.bridge.linked == nil)
    rig.bridge.event(.mcpHello, from: a, on: socketA)
    #expect(rig.bridge.linked == nil)
    await never("a call run", within: .milliseconds(300)) { rig.plan.acts > 0 }
  }
}

/// The store's loop hands on each event, and the stream's end, with the connection the stream began with.
@MainActor @Suite struct ToolStoreStreamTests {
  struct Heard: Equatable { var event: LiveEvent; var connection: UUID? }

  @Test func everyEventAndTheEndComeWithTheirConnection() async throws {
    let line = ToolLine()
    let store = ToolRig.store(line)
    var heard: [Heard] = []
    var own = true
    store.onLocalTools = { ev, from, connection in
      own = own && from === store
      heard.append(Heard(event: ev, connection: connection))
    }
    store.start()
    defer { store.stop(); store.onLocalTools = nil }
    try await untilOrStop("the stream") { line.socket != nil }
    let first = try #require(line.socket)
    line.say(.mcpHello)
    try await untilOrStop("the hello") { heard.count == 1 }
    // Both are there before the loop gets to run: the call is read after its socket has gone.
    line.say(.mcpCancel("c1"))
    line.endStream()
    #expect(line.liveConnection == nil)
    try await untilOrStop("the end") { heard.count >= 3 }
    #expect(Array(heard.prefix(3)) == [Heard(event: .mcpHello, connection: first), Heard(event: .mcpCancel("c1"), connection: first),
                                       Heard(event: .status(connected: false), connection: first)])
    try await untilOrStop("the next stream") { line.socket != nil }
    let second = try #require(line.socket)
    #expect(second != first)
    line.say(.mcpHello)
    try await untilOrStop("its hello") { heard.last?.event == .mcpHello && heard.count > 3 }
    #expect(heard.last?.connection == second)
    #expect(own)
  }

  /// A loop that is stopped says its own connection ended.
  @Test func aStoppedLoopEndsItsOwnConnection() async throws {
    let line = ToolLine()
    let store = ToolRig.store(line)
    var heard: [Heard] = []
    store.onLocalTools = { heard.append(Heard(event: $0, connection: $2)) }
    store.start()
    try await untilOrStop("the stream") { line.socket != nil }
    let socket = line.socket
    line.say(.mcpHello)
    try await untilOrStop("the hello") { !heard.isEmpty }
    store.stop()
    try await untilOrStop("the end") { heard.last?.event == .status(connected: false) }
    #expect(heard.last?.connection == socket)
    store.onLocalTools = nil
  }
}

/// The gateway client's own socket, asked as the app asks it: as a Backend.
@Suite(.serialized) struct ToolSocketTests {
  /// A socket just resumed may still say it is suspended: its stream has its connection all the same.
  @Test func aSocketHasItsConnectionUntilItEnds() {
    #expect(GatewayClient.mayBeOpen(.running))
    #expect(GatewayClient.mayBeOpen(.suspended))
    #expect(!GatewayClient.mayBeOpen(.canceling))
    #expect(!GatewayClient.mayBeOpen(.completed))
  }

  @Test func onlyTheOpenConnectionIsSentOn() async throws {
    let server = try LiveHeartbeatTests.Server(answersPings: true)
    let port = try await server.start()
    defer { server.stop() }
    let backend: any Backend = GatewayClient(server: "http://127.0.0.1:\(port)", token: "t")
    #expect(backend.liveConnection == nil)
    let events = backend.events()
    let connection = try #require(backend.liveConnection)
    let hello = Mutex(false)
    let reader = Task { do { for try await ev in events { if case .hello = ev { hello.withLock { $0 = true } } } } catch {} }
    try await untilOrStop("the hello") { hello.withLock { $0 } }
    #expect(backend.liveConnection == connection)
    #expect(backend.sendLive(["type": "x"], on: connection))
    #expect(!backend.sendLive(["type": "x"], on: UUID()))
    reader.cancel()
    _ = await reader.value
    await until("the connection gone") { backend.liveConnection == nil }
    #expect(!backend.sendLive(["type": "x"], on: connection))
  }

  /// A socket that fails before its first event leaves no connection behind.
  @Test func aSocketThatFailsAtOnceIsLetGo() async throws {
    let backend: any Backend = GatewayClient(server: "http://127.0.0.1:1", token: "t")
    let events = backend.events()
    let connection = backend.liveConnection
    await #expect(throws: (any Error).self) { for try await _ in events {} }
    await until("the connection gone") { backend.liveConnection == nil }
    if let connection { #expect(!backend.sendLive(["type": "x"], on: connection)) }
  }
}

// MARK: what a call may start

@MainActor @Suite struct ToolCallTests {
  /// Stopped by hand, or started by hand only and not started yet: a call says so and starts nothing.
  @Test(arguments: [true, false]) func aCallStartsNoStoppedTool(wasRunning: Bool) async throws {
    let rig = ToolRig(), line = ToolLine()
    let store = ToolRig.store(line)
    rig.attach(store)
    let socket = line.connect()
    rig.say(.mcpHello, from: store, on: socket)
    if wasRunning {
      try await rig.run()
      rig.host.stop("fake")
    }
    let starts = rig.plan.starts
    rig.call("c1", from: store, on: socket)
    try await untilOrStop("an answer") { line.results.count == 1 }
    try await rig.logged(1)
    #expect(rig.plan.starts == starts)
    #expect(rig.plan.acts == 0)
    #expect(line.results.map(\.isError) == [true])
    #expect(rig.log.entries().map(\.ok) == [false])
  }

  enum Refused: CaseIterable { case off, missing, removed }

  /// A refused call is answered at once, once, and logged once: the server is not left waiting.
  @Test(arguments: Refused.allCases) func aRefusedCallIsAnsweredOnce(refused: Refused) async throws {
    let rig = ToolRig(), line = ToolLine()
    try await rig.run()
    let store = ToolRig.store(line)
    rig.attach(store)
    let socket = line.connect()
    rig.say(.mcpHello, from: store, on: socket)
    switch refused {
    case .off: rig.host.setOff(true)
    case .missing: break
    case .removed: rig.host.remove("fake")
    }
    rig.call("c1", server: refused == .missing ? "none" : "fake", from: store, on: socket)
    try await untilOrStop("an answer") { !line.results.isEmpty }
    try await rig.logged(1)
    #expect(line.results == [.init(on: socket, type: "mcp.result", callId: "c1", isError: true)])
    #expect(rig.log.entries().map(\.ok) == [false])
    #expect(rig.plan.acts == 0)
  }

  /// Stop, then Start again, while a call waits for the first start: the call was before the Stop, so it does not run.
  /// [early]: the Stop comes before the call's own task has begun.
  @Test(arguments: [true, false]) func aCallFromBeforeAStopDoesNotRun(early: Bool) async throws {
    let rig = ToolRig(), line = ToolLine(), gate = Gate()
    let store = ToolRig.store(line)
    rig.attach(store)
    let socket = line.connect()
    rig.say(.mcpHello, from: store, on: socket)
    rig.plan.holdFirstRun(gate)
    rig.host.start("fake")
    try await untilOrStop("the first start") { gate.waiting == 1 }
    rig.call("c1", from: store, on: socket)
    if !early { for _ in 0..<20 { await Task.yield() } }
    rig.host.stop("fake")
    try await rig.run()
    gate.open()
    try await untilOrStop("an answer") { line.results.count == 1 }
    try await rig.logged(1)
    #expect(rig.plan.acts == 0)
    #expect(line.results.map(\.isError) == [true])
    #expect(rig.log.entries().map(\.ok) == [false])
  }

  /// The socket ends while a call waits for the tool to start, before or after the store has said so.
  @Test(arguments: [true, false]) func aWaitingCallEndsWithItsSocket(told: Bool) async throws {
    let rig = ToolRig(), line = ToolLine(), gate = Gate()
    let store = ToolRig.store(line)
    rig.attach(store)
    let socket = line.connect()
    rig.say(.mcpHello, from: store, on: socket)
    rig.plan.holdFirstRun(gate)
    rig.host.start("fake")
    try await untilOrStop("the start") { gate.waiting == 1 }
    rig.call("c1", from: store, on: socket)
    for _ in 0..<20 { await Task.yield() }
    line.drop()
    if told { rig.say(.status(connected: false), from: store, on: socket) }
    gate.open()
    try await rig.logged(1)
    #expect(rig.plan.acts == 0)
    #expect(line.results.isEmpty)
    #expect(rig.log.entries().map(\.ok) == [false])
  }

  enum Ending: CaseIterable { case socket, toldSocket, stop, cancel }

  /// Firefox in his own profile: whatever ends the call while Firefox is asked about, it is not opened for that call.
  @Test(arguments: Ending.allCases) func firefoxIsNotOpenedForACallThatEnded(ending: Ending) async throws {
    let rig = ToolRig(), line = ToolLine(), gate = Gate()
    let firefox = HeldFirefox(asked: gate)
    let (store, socket) = try await Self.withFirefox(rig, line, firefox) { _, _ in false }
    rig.call("c1", server: "firefox", from: store, on: socket)
    try await untilOrStop("Firefox asked about") { gate.waiting == 1 }
    Self.end(ending, rig, line, store, socket)
    gate.open()
    // A cancelled call leaves no line: Firefox gets the time to be opened instead.
    if ending == .cancel { await never("Firefox opened", within: .milliseconds(300)) { firefox.opened.withLock { $0 } > 0 } }
    else { try await rig.logged(1) }
    #expect(firefox.opened.withLock { $0 } == 0)
    #expect(rig.plan.acts == 0)
  }

  /// The same while a Firefox that listens is looked for: the tool is not asked.
  @Test(arguments: Ending.allCases) func theToolIsNotAskedAfterFirefoxForACallThatEnded(ending: Ending) async throws {
    let rig = ToolRig(), line = ToolLine(), gate = Gate()
    let (store, socket) = try await Self.withFirefox(rig, line, HeldFirefox()) { _, _ in await gate.wait(); return true }
    rig.call("c1", server: "firefox", from: store, on: socket)
    try await untilOrStop("Firefox looked for") { gate.waiting == 1 }
    Self.end(ending, rig, line, store, socket)
    gate.open()
    if ending == .cancel { await never("the tool asked", within: .milliseconds(300)) { rig.plan.acts > 0 } }
    else { try await rig.logged(1) }
    #expect(rig.plan.acts == 0)
  }

  private static func withFirefox(_ rig: ToolRig, _ line: ToolLine, _ firefox: HeldFirefox,
                                  listening: @escaping (Int, Double) async -> Bool) async throws -> (Store, UUID) {
    rig.host.firefoxControl = firefox
    rig.host.firefoxApp = { "/Applications/Firefox.app" }
    rig.host.firefoxWait = 0.5
    rig.host.firefoxListening = listening
    // Reached over its address, so no program is looked for; its profile makes the calls ask about Firefox.
    rig.host.add(LocalServerConfig(id: "firefox", name: "Firefox", url: "http://127.0.0.1:1/mcp", enabled: false,
                                   firefox: FirefoxSettings(profilePath: "/no-such-profile", profileName: "default-release")), account: ToolRig.account)
    rig.host.start("firefox")
    try await untilOrStop("running") { rig.host.runtime["firefox"]?.status == .running }
    let store = ToolRig.store(line)
    rig.attach(store)
    let socket = line.connect()
    rig.say(.mcpHello, from: store, on: socket)
    return (store, socket)
  }

  private static func end(_ ending: Ending, _ rig: ToolRig, _ line: ToolLine, _ store: Store, _ socket: UUID) {
    switch ending {
    case .socket: line.drop()
    case .toldSocket: line.drop(); rig.say(.status(connected: false), from: store, on: socket)
    case .stop: rig.host.stop("firefox")
    case .cancel: rig.say(.mcpCancel("c1"), from: store, on: socket)
    }
  }

  // What stays as it was.

  /// Hello offers the running tools, and again when it comes again; a call is answered on its socket and logged.
  @Test func helloOffersTheToolsAndACallIsAnswered() async throws {
    let rig = ToolRig(), line = ToolLine()
    try await rig.run()
    let store = ToolRig.store(line)
    rig.attach(store)
    let socket = line.connect()
    #expect(line.offers.isEmpty)
    rig.say(.mcpHello, from: store, on: socket)
    rig.say(.mcpHello, from: store, on: socket)
    #expect(line.offers.map(\.on) == [socket, socket])
    rig.call("c1", from: store, on: socket)
    try await untilOrStop("the answer") { line.results.count == 1 }
    try await rig.logged(1)
    #expect(line.results == [.init(on: socket, type: "mcp.result", callId: "c1", isError: false)])
    #expect(rig.log.entries().map(\.ok) == [true])
  }

  /// A server that never says hello gets no offers, and its calls run as before. A hello after a call leaves the call.
  @Test(arguments: [false, true]) func aCallWithoutHelloRuns(helloLater: Bool) async throws {
    let rig = ToolRig(), line = ToolLine(), gate = Gate()
    try await rig.run()
    rig.plan.holdCalls(gate)
    let store = ToolRig.store(line)
    rig.attach(store)
    let socket = line.connect()
    rig.call("c1", from: store, on: socket)
    try await untilOrStop("the tool asked") { gate.waiting == 1 }
    rig.host.onToolsChanged?()
    #expect(line.offers.isEmpty)
    if helloLater { rig.say(.mcpHello, from: store, on: socket) }
    gate.open()
    try await untilOrStop("the answer") { line.results.count == 1 }
    #expect(line.results == [.init(on: socket, type: "mcp.result", callId: "c1", isError: false)])
    #expect(line.offers.count == (helloLater ? 1 : 0))
    #expect(rig.plan.acts == 1)
  }

  /// A crashed tool is started for a call, without waiting for its own restart.
  @Test func aCallStartsACrashedTool() async throws {
    let rig = ToolRig(), line = ToolLine()
    try await rig.run()
    let store = ToolRig.store(line)
    rig.attach(store)
    let socket = line.connect()
    rig.say(.mcpHello, from: store, on: socket)
    rig.plan.crash()
    try await untilOrStop("crashed") { if case .crashed = rig.host.runtime["fake"]?.status { true } else { false } }
    rig.call("c1", from: store, on: socket)
    try await untilOrStop("the answer") { line.results.count == 1 }
    #expect(line.results.map(\.isError) == [false])
    #expect(rig.plan.starts == 2)
  }

  /// Restart (and an edit, which restarts) is no Stop: a call waiting for the tool gets the new run.
  @Test(arguments: [true, false]) func aCallWaitsThroughARestart(edit: Bool) async throws {
    let rig = ToolRig(), line = ToolLine(), gate = Gate()
    let store = ToolRig.store(line)
    rig.attach(store)
    let socket = line.connect()
    rig.say(.mcpHello, from: store, on: socket)
    rig.plan.holdFirstRun(gate)
    rig.host.start("fake")
    try await untilOrStop("the first start") { gate.waiting == 1 }
    rig.call("c1", from: store, on: socket)
    for _ in 0..<20 { await Task.yield() }
    if edit {
      var c = try #require(rig.host.config("fake"))
      c.name = "Renamed"
      rig.host.update(c)
    } else {
      rig.host.restart("fake")
    }
    try await untilOrStop("the answer") { line.results.count == 1 }
    gate.open()
    #expect(line.results.map(\.isError) == [false])
    #expect(rig.plan.acts == 1)
  }

  /// A cancelled call is neither answered nor logged.
  @Test func aCancelledCallIsNotAnswered() async throws {
    let rig = ToolRig(), line = ToolLine(), gate = Gate()
    try await rig.run()
    rig.plan.holdCalls(gate)
    let store = ToolRig.store(line)
    rig.attach(store)
    let socket = line.connect()
    rig.say(.mcpHello, from: store, on: socket)
    rig.call("c1", from: store, on: socket)
    try await untilOrStop("the tool asked") { gate.waiting == 1 }
    rig.say(.mcpCancel("c1"), from: store, on: socket)
    gate.open()
    rig.call("c2", from: store, on: socket)
    try await untilOrStop("the next answer") { line.results.count == 1 }
    try await rig.logged(1)
    #expect(line.results.map(\.callId) == ["c2"])
    #expect(rig.log.entries().count == 1)
  }
}

// MARK: Stop and start

@MainActor @Suite struct ToolStopTests {
  /// Stop right after Start, before the start's own task has run: nothing is reached. A start after that works.
  @Test func stopBeatsAStartStillOnItsWay() async throws {
    let rig = ToolRig()
    rig.host.start("fake")
    rig.host.stop("fake")
    await never("a start after Stop", within: .milliseconds(300)) { rig.plan.starts > 0 || !rig.plan.methods.isEmpty }
    #expect(rig.host.runtime["fake"]?.status == .stopped)
    let before = rig.plan.starts
    try await rig.run()
    #expect(rig.plan.starts == before + 1)
  }

  @Test func aClosedClientStartsNothing() async throws {
    let plan = ToolPlan()
    let client = MCPClient(transport: PlannedTool(plan))
    client.close()
    await #expect(throws: MCPError.self) { try await client.connect(timeout: 5) }
    #expect(plan.starts == 0)
    #expect(plan.methods.isEmpty)
  }
}

@Suite struct ToolProcessStopTests {
  /// No process has this id (macOS's are at most 99999), so nothing here can be one.
  static let nobody: pid_t = 99_999_999
  static let launch = StdioTransport.Launch(executable: "/no-such-program", arguments: [], environment: [:])

  @Test func aClosedProgramIsNotStarted() {
    let spawns = Mutex(0), closes = Mutex(0)
    let t = StdioTransport(Self.launch, graceSeconds: 0, system: .init(spawn: { _, _ in spawns.withLock { $0 += 1 }; return (ENOENT, 0) }, kill: { _, _ in }))
    t.close()
    #expect(throws: MCPError.self) { try t.start(onMessage: { _ in }, onClose: { _ in closes.withLock { $0 += 1 } }) }
    #expect(spawns.withLock { $0 } == 0)
    #expect(closes.withLock { $0 } == 0, "a start that did not happen is no end")
  }

  /// Stop while the program is being started: it waits for the program's id and stops that program.
  @Test func stopDuringTheStartStopsThatProgram() async throws {
    let signals = Mutex<[Int32]>([])
    let made = Mutex<StdioTransport?>(nil)
    let closed = Mutex(false)
    let t = StdioTransport(Self.launch, graceSeconds: 600, system: .init(spawn: { _, _ in
      let done = DispatchSemaphore(value: 0)
      let transport = made.withLock { $0 }
      DispatchQueue.global().async {
        transport?.close()
        closed.withLock { $0 = true }
        done.signal()
      }
      // Time for a Stop that does not wait to be done first; one that waits is done after the start.
      _ = done.wait(timeout: .now() + 0.5)
      return (0, Self.nobody)
    }, kill: { pid, signal in if pid == -Self.nobody { signals.withLock { $0.append(signal) } } }))
    made.withLock { $0 = t }
    try t.start(onMessage: { _ in }, onClose: { _ in })
    try await untilOrStop("the Stop done") { closed.withLock { $0 } }
    #expect(signals.withLock { $0 } == [SIGTERM])
    made.withLock { $0 = nil }
  }

  /// Closing twice sends what it always did: both signals, each time.
  @Test func closingTwiceSignalsTwice() async throws {
    let signals = Mutex<[Int32]>([])
    let t = StdioTransport(Self.launch, graceSeconds: 0.05, system: .init(spawn: { _, _ in (0, Self.nobody) },
                                                                         kill: { _, signal in signals.withLock { $0.append(signal) } }))
    try t.start(onMessage: { _ in }, onClose: { _ in })
    t.close()
    t.close()
    try await untilOrStop("the last signal") { signals.withLock { $0 }.count >= 4 }
    let seen = signals.withLock { $0 }
    #expect(seen.filter { $0 == SIGTERM }.count == 2)
    #expect(seen.filter { $0 == SIGKILL }.count == 2)
  }
}

/// A web tool, played inside URLSession. Its POSTs are answered (with a session id) at once or when released; its GET
/// stream stays open.
final class PlayedWebTool: URLProtocol, @unchecked Sendable {
  private struct State { var path = ""; var seen: [String] = []; var ended: [String] = []; var hold = false; var held: [PlayedWebTool] = [] }
  private static let state = Mutex(State())
  static var seen: [String] { state.withLock { $0.seen } }
  /// Requests URLSession is done with (an open GET: cancelled).
  static var ended: [String] { state.withLock { $0.ended } }
  static func reset(hold: Bool = false) { state.withLock { $0 = State(path: "/\(UUID().uuidString)", hold: hold) } }
  /// This test's own address: a late request of an earlier test is not counted.
  static var url: URL { URL(string: "http://127.0.0.1:1" + state.withLock { $0.path })! }
  static func release() {
    let held = state.withLock { s -> [PlayedWebTool] in
      s.hold = false
      defer { s.held = [] }
      return s.held
    }
    for r in held { r.answer() }
  }

  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    let method = request.httpMethod ?? ""
    let path = request.url?.path
    let now = Self.state.withLock { s -> Bool in
      guard path == s.path else { return method != "GET" }
      s.seen.append(method)
      if method == "POST", s.hold { s.held.append(self); return false }
      return method != "GET"
    }
    if now { answer() }
  }

  override func stopLoading() {
    let method = request.httpMethod ?? ""
    let path = request.url?.path
    Self.state.withLock { s in if path == s.path { s.ended.append(method) } }
  }

  private func answer() {
    let resp = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
                               headerFields: ["Content-Type": "application/json", "Mcp-Session-Id": "s1"])!
    client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: Data("{}".utf8))
    client?.urlProtocolDidFinishLoading(self)
  }
}

@Suite(.serialized) struct ToolWebStopTests {
  static let message = JSONValue.object(["jsonrpc": .string("2.0"), "method": .string("x")])

  static func tool(beforeListen: @escaping @Sendable () async -> Void = {}) throws -> HTTPTransport {
    let t = HTTPTransport(url: PlayedWebTool.url, protocols: [PlayedWebTool.self], beforeListen: beforeListen)
    try t.start(onMessage: { _ in }, onClose: { _ in })
    return t
  }

  @Test func aClosedToolIsSentNothing() async throws {
    PlayedWebTool.reset()
    let t = try Self.tool()
    t.close()
    try? await t.send(Self.message)
    #expect(PlayedWebTool.seen.isEmpty)
  }

  /// Stop while the first answer is on its way: the request was first, and nothing follows it.
  @Test func noStreamOpensAfterStop() async throws {
    PlayedWebTool.reset(hold: true)
    let t = try Self.tool()
    let first = Task { try? await t.send(Self.message) }
    try await untilOrStop("the first request") { PlayedWebTool.seen == ["POST"] }
    t.close()
    PlayedWebTool.release()
    await first.value
    await never("another request", within: .milliseconds(300)) { PlayedWebTool.seen != ["POST"] }
  }

  /// Stop when the stream's task is there and its request is not: no request.
  @Test func aStreamNotYetAskedForIsNotOpenedAfterStop() async throws {
    PlayedWebTool.reset()
    let gate = Gate()
    let t = try Self.tool { await gate.wait() }
    try await t.send(Self.message)
    try await untilOrStop("the stream's task") { gate.waiting == 1 }
    t.close()
    gate.open()
    await never("the stream's request", within: .milliseconds(300)) { PlayedWebTool.seen.contains("GET") }
  }

  @Test func anOpenStreamEndsWithStop() async throws {
    PlayedWebTool.reset()
    let t = try Self.tool()
    try await t.send(Self.message)
    try await untilOrStop("the stream") { PlayedWebTool.seen.contains("GET") }
    t.close()
    try await untilOrStop("the stream ended") { PlayedWebTool.ended.contains("GET") }
  }

  /// Closing twice ends the session twice, as it always did.
  @Test func closingTwiceSendsTwoDeletes() async throws {
    PlayedWebTool.reset()
    let t = try Self.tool()
    try await t.send(Self.message)
    t.close()
    t.close()
    try await untilOrStop("both requests") { PlayedWebTool.seen.filter { $0 == "DELETE" }.count == 2 }
    #expect(PlayedWebTool.seen.filter { $0 == "POST" }.count == 1)
  }
}
