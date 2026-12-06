import Foundation
import Synchronization
import Testing
@testable import SuslikKit

// feature: local_mcp.host
// Local tools per account: a tool is offered to, called by, and
// listed for only the account that added it; an account is a user of one server (`server.id` + `user.id`). All data
// is invented: servers srv-a and srv-b at a.example and b.example, users 1 and 2, tools firefox and notes. The tools
// are played (PlannedTool); logs and tool files are in the test's own folder.

/// The host and the bridge as the app wires them, with the tools played and every message sent kept.
@MainActor final class AccountRig {
  static let a = "srv-a/1"
  static let b = "srv-b/1"
  let plan = ToolPlan()
  let folder: URL
  let host: LocalToolsHost
  let bridge: LocalToolsBridge
  private(set) var sent: [[String: Any]] = []

  init(saving: Bool = false) {
    folder = FileManager.default.temporaryDirectory.appendingPathComponent("tool-accounts-\(UUID().uuidString)", isDirectory: true)
    host = LocalToolsHost(folder: saving ? folder : nil)
    bridge = LocalToolsBridge(host: host, logRoot: folder)
    host.makeTransport = { [plan] _, _, _ in PlannedTool(plan) }
    host.backoff = [600]
    bridge.onSent = { [weak self] in self?.sent.append($0) }
  }

  deinit { try? FileManager.default.removeItem(at: folder) }

  /// A session of user [userId] on the server [serverId] at [server] (ids nil: not known yet).
  static func store(_ line: ToolLine, server: String = "https://a.example", serverId: String? = "srv-a", userId: Int64? = 1) -> Store {
    Store(session: Session(server: server, token: "t-\(UUID().uuidString.prefix(6))", ownerName: "Owner", botName: "Bot", serverId: serverId, userId: userId),
          backend: line, outbox: Outbox(url: nil))
  }

  /// A played tool reached over a local address (no program looked for), started by hand.
  func add(_ id: String, for account: String?) {
    host.add(LocalServerConfig(id: id, name: id.capitalized, url: "http://127.0.0.1:1/mcp", enabled: false), account: account)
  }

  /// A tool saved before accounts (no owner), as an older app left it.
  func addUnowned(_ id: String) {
    host.add(LocalServerConfig(id: id, name: id.capitalized, url: "http://127.0.0.1:1/mcp", enabled: false), account: nil)
  }

  func run(_ ids: String...) async throws {
    for id in ids { host.start(id) }
    try await untilOrStop("running") { ids.allSatisfy { host.runtime[$0]?.status == .running } }
  }

  func attach(_ store: Store, mayClaim: Bool = true) { bridge.attach(store, mayClaim: mayClaim) }
  func say(_ ev: LiveEvent, from store: Store, on id: UUID?) { store.onLocalTools?(ev, store, id) }
  func call(_ id: String, server: String, from store: Store, on socket: UUID?) {
    say(.mcpCall(LocalToolCall(callId: id, server: server, tool: "act", arguments: .object([:]), chatTitle: "Invented chat")), from: store, on: socket)
  }

  /// The tool ids of every `mcp.tools` sent, in order.
  var offers: [[String]] {
    sent.filter { $0["type"] as? String == "mcp.tools" }.map { (($0["servers"] as? [[String: Any]]) ?? []).compactMap { $0["id"] as? String } }
  }

  /// The text of the answer to [callId], if one was sent.
  func answer(_ callId: String) -> (text: String, isError: Bool)? {
    guard let m = sent.first(where: { $0["type"] as? String == "mcp.result" && $0["callId"] as? String == callId }) else { return nil }
    let text = ((m["content"] as? [[String: Any]]) ?? []).compactMap { $0["text"] as? String }.joined()
    return (text, m["isError"] as? Bool ?? false)
  }

  func log(_ account: String) -> [CallLog.Entry] { bridge.log(for: account).entries() }
}

// MARK: the key

@Suite struct ToolAccountKeyTests {
  /// 8: the address an older server is known by: scheme added, host lowercased, trailing slash gone; another port is
  /// another account.
  @Test func anAddressKeyIsNormalizedAndItsHostLowercased() {
    #expect(ToolAccount.address("A.example/") == "https://a.example")
    #expect(ToolAccount.key(serverId: nil, userId: 1, address: "A.example/") == ToolAccount.key(serverId: nil, userId: 1, address: "https://a.example"))
    #expect(ToolAccount.key(serverId: nil, userId: 1, address: "https://a.example") == "https://a.example/1")
    #expect(ToolAccount.key(serverId: nil, userId: 1, address: "https://a.example:8443") != ToolAccount.key(serverId: nil, userId: 1, address: "https://a.example"))
    #expect(ToolAccount.key(serverId: nil, userId: 1, address: "not an address") == nil)
  }

  /// 11, 12: the server's id and the user's, not the address: two users of one server differ, a new server at the
  /// same address differs, one server under two addresses is one.
  @Test func theKeyIsTheServersIdAndTheUsers() {
    let one = ToolAccount.key(serverId: "srv-s1", userId: 1, address: "https://a.example")
    #expect(one == "srv-s1/1")
    #expect(ToolAccount.key(serverId: "srv-s1", userId: 2, address: "https://a.example") != one)
    #expect(ToolAccount.key(serverId: "srv-new", userId: 1, address: "https://a.example") != one)
    #expect(ToolAccount.key(serverId: "srv-s1", userId: 1, address: "http://10.0.0.5:8080") == one)
    #expect(ToolAccount.key(serverId: " ", userId: 1, address: "https://a.example") == "https://a.example/1", "a blank id is no id")
  }

  @Test func meIsReadForItsIds() {
    #expect(AccountIdentity.parse(Data(#"{"user":{"id":2,"role":"owner"},"server":{"id":"0a1b"},"owner":{"name":"X"}}"#.utf8))
            == AccountIdentity(serverId: "0a1b", userId: 2))
    #expect(AccountIdentity.parse(Data(#"{"user":{"id":1}}"#.utf8)) == AccountIdentity(serverId: nil, userId: 1), "an older server")
    #expect(AccountIdentity.parse(Data(#"{"owner":{"name":"X"}}"#.utf8)) == nil)
    let s = Session(server: "https://a.example", token: "t", ownerName: "", botName: "", serverId: "srv-a", userId: 1)
    #expect(s.toolAccount == "srv-a/1")
    #expect(Session(server: "https://a.example", token: "t", ownerName: "", botName: "").toolAccount == nil)
  }

  /// The ids are kept with the saved session (and only that session's), and read back.
  @Test func theIdsAreKeptWithTheSession() throws {
    let d = try #require(UserDefaults(suiteName: "tool-accounts-\(UUID().uuidString)"))
    let s = Session(server: "https://a.example", token: "t", ownerName: "Owner", botName: "Bot")
    d.set(SessionStore.meta(s), forKey: SessionStore.metaKey)
    SessionStore.saveIdentity(AccountIdentity(serverId: "srv-other", userId: 9), server: "https://b.example", in: d)
    #expect((d.dictionary(forKey: SessionStore.metaKey) as? [String: String])?["serverId"] == nil, "another server's answer")
    SessionStore.saveIdentity(AccountIdentity(serverId: "srv-a", userId: 1), server: "https://a.example", in: d)
    let meta = try #require(d.dictionary(forKey: SessionStore.metaKey) as? [String: String])
    let back = try #require(SessionStore.session(meta: meta, token: "t"))
    #expect(back.serverId == "srv-a" && back.userId == 1 && back.ownerName == "Owner")
    #expect(back.toolAccount == "srv-a/1")
  }
}

// MARK: offer and call

@MainActor @Suite(.serialized) struct ToolAccountOfferTests {
  /// 1: a hello on a.example's connection offers only a.example's tools; after a re-attach to b.example, only b's.
  @Test func aHelloOffersOnlyThatAccountsTools() async throws {
    let rig = AccountRig(), lineA = ToolLine(), lineB = ToolLine()
    rig.add("firefox", for: AccountRig.a)
    rig.add("notes", for: AccountRig.b)
    try await rig.run("firefox", "notes")
    let a = AccountRig.store(lineA)
    rig.attach(a)
    rig.say(.mcpHello, from: a, on: lineA.connect())
    #expect(rig.offers.last == ["firefox"])
    rig.bridge.detach()
    let b = AccountRig.store(lineB, server: "https://b.example", serverId: "srv-b")
    rig.attach(b)
    rig.say(.mcpHello, from: b, on: lineB.connect())
    #expect(rig.offers.last == ["notes"])
    #expect(lineB.offers.count == 1 && lineA.offers.count == 1)
  }

  /// 2: b.example calls a.example's tool: the missing-tool answer, the tool is never asked, and the line is in b's
  /// log only.
  @Test func anotherAccountsToolIsNotCalled() async throws {
    let rig = AccountRig(), line = ToolLine()
    rig.add("firefox", for: AccountRig.a)
    try await rig.run("firefox")
    let b = AccountRig.store(line, server: "https://b.example", serverId: "srv-b")
    rig.attach(b)
    let socket = line.connect()
    rig.say(.mcpHello, from: b, on: socket)
    rig.call("c1", server: "firefox", from: b, on: socket)
    try await untilOrStop("the answer") { rig.answer("c1") != nil }
    try await untilOrStop("b's log") { rig.log(AccountRig.b).count == 1 }
    #expect(rig.answer("c1")?.text == "No local server firefox on the owner's Mac.")
    #expect(rig.answer("c1")?.isError == true)
    #expect(rig.plan.acts == 0 && rig.plan.methods.filter { $0 == "tools/call" }.isEmpty)
    #expect(rig.log(AccountRig.b).map(\.ok) == [false])
    #expect(rig.log(AccountRig.a).isEmpty)
  }

  /// 3: Move while a call waits for its tool to start: refused at the next check, the tool never asked.
  @Test func aToolMovedDuringACallIsNotAsked() async throws {
    let rig = AccountRig(), line = ToolLine(), gate = Gate()
    rig.add("firefox", for: AccountRig.a)
    let a = AccountRig.store(line)
    rig.attach(a)
    let socket = line.connect()
    rig.say(.mcpHello, from: a, on: socket)
    rig.plan.holdFirstRun(gate)
    rig.host.start("firefox")
    try await untilOrStop("the start") { gate.waiting == 1 }
    rig.call("c1", server: "firefox", from: a, on: socket)
    for _ in 0..<20 { await Task.yield() }
    rig.host.move(["firefox"], to: AccountRig.b)
    gate.open()
    try await untilOrStop("the answer") { rig.answer("c1") != nil }
    #expect(rig.answer("c1")?.isError == true)
    #expect(rig.answer("c1")?.text == "The call ended before the tool was asked.")
    #expect(rig.plan.acts == 0)
    #expect(rig.log(AccountRig.a).map(\.ok) == [false], "logged where it came from")
  }

  /// 19: after Move, the gateway's list drops the tool at once.
  @Test func moveTellsTheGatewayAtOnce() async throws {
    let rig = AccountRig(), line = ToolLine()
    rig.add("firefox", for: AccountRig.a)
    rig.add("notes", for: AccountRig.a)
    try await rig.run("firefox", "notes")
    let a = AccountRig.store(line)
    rig.attach(a)
    rig.say(.mcpHello, from: a, on: line.connect())
    #expect(rig.offers.last == ["firefox", "notes"])
    rig.host.move(["firefox"], to: AccountRig.b)
    #expect(rig.offers.last == ["notes"])
    #expect(rig.host.config("firefox")?.account == AccountRig.b)
  }

  /// 5: no session at launch: the running tools are nobody's to offer or list until an account attaches.
  @Test func nothingIsOfferedBeforeTheFirstAttach() async throws {
    let rig = AccountRig(), line = ToolLine()
    rig.add("firefox", for: AccountRig.a)
    try await rig.run("firefox")
    #expect(rig.host.account == nil)
    #expect(rig.host.servers(of: rig.host.account).isEmpty)
    #expect(rig.host.offered(for: nil).isEmpty)
    #expect(rig.sent.isEmpty)
    let a = AccountRig.store(line)
    rig.attach(a)
    rig.say(.mcpHello, from: a, on: line.connect())
    #expect(rig.offers == [["firefox"]])
    #expect(rig.host.servers(of: rig.host.account).map(\.id) == ["firefox"])
  }

  /// 11: two users of one server: user 2 is offered, and lists, none of user 1's tools, and has a log of its own.
  @Test func twoUsersOfOneServerDoNotShare() async throws {
    let rig = AccountRig(), line = ToolLine()
    let one = try #require(ToolAccount.key(serverId: "srv-s1", userId: 1, address: "https://a.example"))
    rig.add("firefox", for: one)
    try await rig.run("firefox")
    let two = AccountRig.store(line, serverId: "srv-s1", userId: 2)
    rig.attach(two)
    let socket = line.connect()
    rig.say(.mcpHello, from: two, on: socket)
    #expect(rig.offers == [[]])
    #expect(rig.host.servers(of: rig.host.account).isEmpty)
    #expect(rig.host.config("firefox", of: rig.host.account) == nil)
    rig.call("c1", server: "firefox", from: two, on: socket)
    try await untilOrStop("user 2's log") { rig.log("srv-s1/2").count == 1 }
    #expect(rig.log(one).isEmpty)
    #expect(rig.bridge.log(for: one).url != rig.bridge.log(for: "srv-s1/2").url)
  }

  /// 12: a new server at the same address inherits nothing; the same server under another address has its tools.
  @Test func theServersIdDecidesNotItsAddress() async throws {
    let rig = AccountRig(), line = ToolLine(), other = ToolLine()
    rig.add("firefox", for: AccountRig.a)
    try await rig.run("firefox")
    let reinstalled = AccountRig.store(line, serverId: "srv-reinstalled")
    rig.attach(reinstalled)
    rig.say(.mcpHello, from: reinstalled, on: line.connect())
    #expect(rig.offers.last == [])
    let byIP = AccountRig.store(other, server: "http://10.0.0.5:8080", serverId: "srv-a")
    rig.attach(byIP)
    rig.say(.mcpHello, from: byIP, on: other.connect())
    #expect(rig.offers.last == ["firefox"])
  }

  /// 13: while GET /api/v1/me fails, nothing is offered, listed or claimed; a later hello asks again, and once it
  /// answers the account gets its tools (and the ids are handed on to be kept).
  @Test func nothingBeforeTheKeyIsKnown() async throws {
    let rig = AccountRig(), line = ToolLine()
    rig.add("firefox", for: AccountRig.a)
    rig.addUnowned("notes")
    var identified: [AccountIdentity] = []
    rig.bridge.onIdentified = { id, _ in identified.append(id) }
    let a = AccountRig.store(line, serverId: nil, userId: nil)
    rig.attach(a)
    let socket = line.connect()
    try await untilOrStop("asked") { line.meAsked.withLock { $0 } == 1 }
    for _ in 0..<20 { await Task.yield() }
    rig.say(.mcpHello, from: a, on: socket)
    try await untilOrStop("asked again") { line.meAsked.withLock { $0 } == 2 }
    for _ in 0..<20 { await Task.yield() }
    // The tools start after the hello: each start would tell the server, but there is no account to tell it for.
    try await rig.run("firefox", "notes")
    #expect(rig.offers.isEmpty)
    #expect(rig.host.account == nil && rig.host.servers(of: rig.host.account).isEmpty)
    #expect(rig.host.config("notes")?.account == nil, "nothing claimed")
    rig.call("c1", server: "firefox", from: a, on: socket)
    try await untilOrStop("refused") { rig.answer("c1") != nil }
    #expect(rig.answer("c1")?.isError == true && rig.plan.acts == 0)
    line.who.withLock { $0 = AccountIdentity(serverId: "srv-a", userId: 1) }
    rig.say(.mcpHello, from: a, on: socket)
    try await untilOrStop("offered") { rig.offers.last == ["firefox", "notes"] }
    #expect(rig.host.account == AccountRig.a)
    #expect(identified == [AccountIdentity(serverId: "srv-a", userId: 1)])
  }

  /// 17: a call in flight when another account signs in is logged in the account it came from only.
  @Test func aCallInFlightIsLoggedWhereItCameFrom() async throws {
    let rig = AccountRig(), lineA = ToolLine(), lineB = ToolLine(), gate = Gate()
    rig.add("firefox", for: AccountRig.a)
    try await rig.run("firefox")
    let a = AccountRig.store(lineA)
    rig.attach(a)
    let socket = lineA.connect()
    rig.say(.mcpHello, from: a, on: socket)
    rig.plan.holdCalls(gate)
    rig.call("c1", server: "firefox", from: a, on: socket)
    try await untilOrStop("the tool asked") { gate.waiting == 1 }
    rig.bridge.detach()
    let b = AccountRig.store(lineB, server: "https://b.example", serverId: "srv-b")
    rig.attach(b)
    rig.say(.mcpHello, from: b, on: lineB.connect())
    gate.open()
    try await untilOrStop("a's log") { rig.log(AccountRig.a).count == 1 }
    #expect(rig.log(AccountRig.b).isEmpty)
    #expect(rig.log(AccountRig.a).first?.chat == "Invented chat")
  }
}

// MARK: old tools

@MainActor @Suite(.serialized) struct ToolAccountClaimTests {
  /// 14: the demo's hello and a sign-in that gets no hello (not the server's owner) claim nothing; the owner's first
  /// hello claims every tool without one, saved at once, and the notice is for that account.
  @Test func onlyAnOwnersHelloClaims() async throws {
    let rig = AccountRig(saving: true), demoLine = ToolLine(), other = ToolLine(), owner = ToolLine()
    rig.addUnowned("firefox")
    rig.addUnowned("notes")
    let demo = AccountRig.store(demoLine, server: "demo", serverId: "srv-demo")
    rig.attach(demo, mayClaim: false)
    rig.say(.mcpHello, from: demo, on: demoLine.connect())
    #expect(rig.host.servers.allSatisfy { $0.account == nil }, "the demo claims nothing")
    let nonOwner = AccountRig.store(other, server: "https://b.example", serverId: "srv-b", userId: 2)
    rig.attach(nonOwner)
    _ = other.connect()
    for _ in 0..<20 { await Task.yield() }
    #expect(rig.host.servers.allSatisfy { $0.account == nil }, "no hello, no claim")
    #expect(rig.host.claimNotice == nil)
    let a = AccountRig.store(owner)
    rig.attach(a)
    rig.say(.mcpHello, from: a, on: owner.connect())
    #expect(rig.host.servers.map(\.account) == [AccountRig.a, AccountRig.a])
    #expect(rig.host.claimNotice == AccountRig.a)
    let saved = LocalToolsHost(folder: rig.folder)
    #expect(saved.servers.map(\.account) == [AccountRig.a, AccountRig.a], "saved at once")
    #expect(saved.claimNotice == AccountRig.a)
  }

  /// 4, 6: an older app's save drops the owners; the next owner's hello claims them for the attached account, and a
  /// later account's hello claims nothing more. Owned tools are never claimed.
  @Test func anOlderAppsSaveIsClaimedAgainByTheAttachedAccount() async throws {
    let rig = AccountRig(saving: true)
    rig.add("firefox", for: AccountRig.a)
    rig.add("notes", for: AccountRig.b)
    // The older app's encoder: no `account`.
    let file = rig.folder.appendingPathComponent("servers.json")
    var json = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
    json["servers"] = (json["servers"] as? [[String: Any]])?.map { s in s.filter { $0.key != "account" } }
    try JSONSerialization.data(withJSONObject: json).write(to: file)
    let host = LocalToolsHost(folder: rig.folder)
    #expect(host.servers.allSatisfy { $0.account == nil })
    let bridge = LocalToolsBridge(host: host, logRoot: rig.folder)
    let lineB = ToolLine(), lineA = ToolLine()
    let b = AccountRig.store(lineB, server: "https://b.example", serverId: "srv-b")
    bridge.attach(b, mayClaim: true)
    b.onLocalTools?(.mcpHello, b, lineB.connect())
    #expect(host.servers.map(\.account) == [AccountRig.b, AccountRig.b])
    let a = AccountRig.store(lineA)
    bridge.attach(a, mayClaim: true)
    a.onLocalTools?(.mcpHello, a, lineA.connect())
    #expect(host.servers.map(\.account) == [AccountRig.b, AccountRig.b], "nothing claimed again")
    #expect(LocalToolsHost(folder: rig.folder).servers.map(\.account) == [AccountRig.b, AccountRig.b])
  }

  /// The old shared log is not moved into the claiming account's (it may hold other servers' chats).
  @Test func theOldSharedLogStaysWhereItIs() async throws {
    let rig = AccountRig(saving: true), line = ToolLine()
    rig.addUnowned("notes")
    let old = CallLog(url: rig.folder.appendingPathComponent("calls.jsonl"))
    old.append(CallLog.Entry(at: Date(timeIntervalSince1970: 1_800_000_000), chat: "Another server's chat", server: "notes", tool: "act",
                             arguments: "", ok: true, ms: 1, result: ""))
    let a = AccountRig.store(line)
    rig.attach(a)
    rig.say(.mcpHello, from: a, on: line.connect())
    #expect(rig.host.config("notes")?.account == AccountRig.a)
    #expect(rig.log(AccountRig.a).isEmpty)
    #expect(old.entries().count == 1)
    rig.bridge.removeSharedOldLog()
    #expect(old.entries().isEmpty, "ToolOwnerChoices.deleteSharedOldLog's way")
  }

  /// Owner question 1's other answer: tools without an owner stay every account's, and nothing claims them.
  @Test func unclaimedToolsCanBeEveryones() async throws {
    let rig = AccountRig(), line = ToolLine()
    rig.host.claimOldTools = false
    rig.addUnowned("notes")
    try await rig.run("notes")
    let b = AccountRig.store(line, server: "https://b.example", serverId: "srv-b")
    rig.attach(b)
    rig.say(.mcpHello, from: b, on: line.connect())
    #expect(rig.offers.last == ["notes"])
    #expect(rig.host.config("notes")?.account == nil)
    #expect(rig.host.offered(for: AccountRig.a).map(\.config.id) == ["notes"])
  }
}

// MARK: editing

@MainActor @Suite(.serialized) struct ToolAccountEditTests {
  /// 7: a tool removed by one account and added again by another, under the same id, is the second one's.
  @Test func aReusedIdIsTheAddersAccounts() {
    let rig = AccountRig()
    rig.add("notes", for: AccountRig.a)
    rig.host.remove("notes")
    rig.add("notes", for: AccountRig.b)
    #expect(rig.host.config("notes")?.account == AccountRig.b)
    #expect(rig.host.servers(of: AccountRig.a).isEmpty)
  }

  /// 9: a tool is added for the account its sheet was opened for, whoever is signed in when it is saved; an edit
  /// keeps its owner.
  @Test func addSavesTheAccountItWasOpenedFor() {
    let rig = AccountRig()
    rig.host.setAccount(AccountRig.b)
    rig.host.add(LocalServerConfig(id: "notes", name: "Notes", command: "uvx"), account: AccountRig.a)
    #expect(rig.host.config("notes")?.account == AccountRig.a)
    var c = rig.host.config("notes")!
    c.account = AccountRig.b
    c.name = "Renamed"
    rig.host.update(c)
    #expect(rig.host.config("notes")?.account == AccountRig.a && rig.host.config("notes")?.name == "Renamed")
  }

  /// 16: a selection kept from another account finds nothing.
  @Test func anotherAccountsToolIsNotFoundForThisOne() {
    let rig = AccountRig()
    rig.add("firefox", for: AccountRig.a)
    #expect(rig.host.config("firefox", of: AccountRig.b) == nil)
    #expect(rig.host.config("firefox", of: nil) == nil)
    #expect(rig.host.config("firefox", of: AccountRig.a)?.id == "firefox")
    #expect(rig.host.others(than: AccountRig.b).map(\.id) == ["firefox"])
  }

  /// 18: Import as b.example of a server a.example has: added for b (with an id of its own), not "already added".
  @Test func importComparesThisAccountsToolsOnly() {
    let rig = AccountRig()
    rig.host.add(LocalServerConfig(id: "filesystem", name: "filesystem", command: "npx", args: ["a"]), account: AccountRig.a)
    let data = Data(#"{"mcpServers":{"filesystem":{"command":"npx","args":["a"]}}}"#.utf8)
    let o = rig.host.importClaude(data, account: AccountRig.b)
    #expect(o.skipped.isEmpty)
    #expect(o.added.map(\.id) == ["filesystem_2"])
    #expect(rig.host.servers(of: AccountRig.b).map(\.id) == ["filesystem_2"])
    #expect(rig.host.importClaude(data, account: AccountRig.b).skipped["filesystem"] == "already added", "its own is")
  }

  /// 15: each new separate Firefox gets a random folder of its own; Remove deletes it, so the next account's Firefox
  /// starts empty; a Firefox from before keeps "firefox-profile".
  @Test func aRemovedFirefoxsProfileGoesWithIt() throws {
    let rig = AccountRig(saving: true)
    let separate = FirefoxSettings(profilePath: nil, profileName: "Separate")
    rig.host.add(LocalServerConfig(id: "firefox", name: "Firefox", enabled: false, firefox: separate), account: AccountRig.a)
    let mine = try #require(rig.host.config("firefox"))
    let dirA = rig.host.separateProfileDir(for: mine)
    #expect(URL(fileURLWithPath: dirA).lastPathComponent.hasPrefix("firefox-profile-"))
    try FileManager.default.createDirectory(atPath: dirA, withIntermediateDirectories: true)
    try Data("a's cookies".utf8).write(to: URL(fileURLWithPath: dirA).appendingPathComponent("cookies.sqlite"))
    rig.host.remove("firefox")
    #expect(!FileManager.default.fileExists(atPath: dirA), "deleted with the tool")
    rig.host.add(LocalServerConfig(id: "firefox", name: "Firefox", enabled: false, firefox: separate), account: AccountRig.b)
    let theirs = try #require(rig.host.config("firefox"))
    let dirB = rig.host.separateProfileDir(for: theirs)
    #expect(dirB != dirA)
    #expect((try? FileManager.default.contentsOfDirectory(atPath: dirB))?.isEmpty ?? true)
    let old = LocalServerConfig(id: "firefox_old", name: "Firefox", firefox: separate)
    #expect(URL(fileURLWithPath: rig.host.separateProfileDir(for: old)).lastPathComponent == "firefox-profile")
    #expect(LocalToolsHost(folder: rig.folder).config("firefox")?.firefox?.profileFolder == theirs.firefox?.profileFolder, "saved")
  }

  /// Own-profile Firefox: Reopen and the pane's state take this account's tool, not another's.
  @Test func ownProfileFirefoxIsThisAccounts() async throws {
    let rig = AccountRig()
    let ff = FakeFirefox()
    ff.state.withLock { $0.running = true }
    rig.host.firefoxControl = ff
    rig.host.firefoxApp = { "/Applications/Firefox.app" }
    rig.host.firefoxWait = 0.2
    rig.host.add(LocalServerConfig(id: "firefox", name: "Firefox", enabled: false,
                                   firefox: FirefoxSettings(profilePath: "/no-such-folder/a-profile", profileName: "a", marionettePort: 1)), account: AccountRig.a)
    rig.host.setAccount(AccountRig.b)
    try await rig.host.reopenFirefox()
    #expect(ff.state.withLock { $0.quits } == 0 && ff.state.withLock { $0.opened }.isEmpty, "b has no Firefox of its own")
    rig.host.setAccount(AccountRig.a)
    try? await rig.host.reopenFirefox()
    #expect(ff.state.withLock { $0.opened }.first?.contains("/no-such-folder/a-profile") == true)
  }

  /// Owner question 4's other answer: another account's tools stop when this one signs in, and only this one's start.
  @Test func otherAccountsToolsCanStop() async throws {
    let rig = AccountRig()
    rig.host.runOtherAccountsTools = false
    rig.host.add(LocalServerConfig(id: "firefox", name: "Firefox", url: "http://127.0.0.1:1/mcp"), account: AccountRig.a)
    rig.host.add(LocalServerConfig(id: "notes", name: "Notes", url: "http://127.0.0.1:1/mcp"), account: AccountRig.b)
    #expect(!rig.host.isActive("firefox") && !rig.host.isActive("notes"), "nobody signed in: nobody's start")
    rig.host.setAccount(AccountRig.a)
    try await untilOrStop("a's running") { rig.host.runtime["firefox"]?.status == .running }
    #expect(!rig.host.isActive("notes"))
    rig.host.setAccount(AccountRig.b)
    try await untilOrStop("b's running") { rig.host.runtime["notes"]?.status == .running }
    #expect(!rig.host.isActive("firefox"))
  }
}

// MARK: logs and sign-out

@MainActor @Suite(.serialized) struct ToolAccountLogTests {
  /// Each account's log is in a folder of its own that only he can open; the file is his only too.
  @Test func anAccountsLogIsHisOnly() throws {
    let rig = AccountRig()
    let log = rig.bridge.log(for: AccountRig.a)
    log.append(CallLog.Entry(at: Date(timeIntervalSince1970: 1_800_000_000), chat: "Invented chat", server: "notes", tool: "act",
                             arguments: "", ok: true, ms: 1, result: ""))
    let file = try #require(log.url)
    let fm = FileManager.default
    #expect(try fm.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int == 0o600)
    #expect(try fm.attributesOfItem(atPath: file.deletingLastPathComponent().path)[.posixPermissions] as? Int == 0o700)
    #expect(!file.path.contains("srv-a"), "no id in the path")
    #expect(file.deletingLastPathComponent() == ToolAccount.folder(AccountRig.a, root: rig.folder))
  }

  /// Sign-out (owner question 3, proposed): the account's log goes, its tools stay for its next sign-in, and other
  /// accounts' logs stay. The other answer takes its tools too.
  @Test func signOutTakesTheLogAndLeavesTheTools() {
    let rig = AccountRig()
    rig.add("firefox", for: AccountRig.a)
    rig.add("notes", for: AccountRig.b)
    let entry = CallLog.Entry(at: Date(timeIntervalSince1970: 1_800_000_000), chat: "c", server: "x", tool: "act", arguments: "", ok: true, ms: 1, result: "")
    rig.bridge.log(for: AccountRig.a).append(entry)
    rig.bridge.log(for: AccountRig.b).append(entry)
    #expect(ToolOwnerChoices.signOutRemoves == [.callLog])
    rig.bridge.signedOut(AccountRig.a)
    #expect(rig.log(AccountRig.a).isEmpty)
    #expect(rig.log(AccountRig.b).count == 1)
    #expect(rig.host.servers.map(\.id) == ["firefox", "notes"])
    rig.bridge.signedOut(AccountRig.a, removing: [.callLog, .tools])
    #expect(rig.host.servers.map(\.id) == ["notes"])
  }
}
