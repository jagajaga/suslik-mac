import Foundation
import Testing
@testable import SuslikKit

// feature: memory.sources
// The Memory source queue (MemorySourceQueue.swift; the design note, Revision 2) against a fake
// server that keeps answers by Idempotency-Key the way the gateway does (suslik idempotency.js: 24 hours from the key's
// first arrival, 5xx and 429 not kept, a restart frees running keys). Every test counts runs (what the server did), not
// keys or requests. Invented sources and times (UTC).

/// A test clock, shared by the server and the cache.
final class TestClock: @unchecked Sendable {
  private let lock = NSLock()
  private var t = Date(timeIntervalSince1970: 1_796_000_000)   // 2026-11-30, UTC
  var now: Date { lock.withLock { t } }
  func advance(hours h: Double) { lock.withLock { t = t.addingTimeInterval(h * 3600) } }
}

/// The server: two sources, the gateway's kept answers, and what ran.
final class KeyedServer: SectionsBackend, @unchecked Sendable {
  struct Kept { var method: String; var path: String; var status: Int; var body: Data; var at: Date; var running: Bool }
  enum Fault {
    /// It runs; the answer never reaches the Mac (no answer in time).
    case loseAnswer
    /// It starts, and is still running when the Mac gives up; `land()` finishes it.
    case stall
    /// It runs (or not), and answers this status.
    case status(Int, runs: Bool)
    /// It runs; the answer has no source in it (a read-back that failed).
    case noSource
    /// It waits for `open()` before it runs and answers (a slow server, the Mac still waiting).
    case gate
  }

  let clock: TestClock
  /// sources.js keeps an action's key with its request and refuses it again (newer servers).
  let actKeepsKeys: Bool
  private let lock = NSLock()
  private var kept: [String: Kept] = [:]
  private var settings: [String: [String: Any]] = ["gmail": ["memory": true, "priority": "normal", "backup": true],
                                                    "telegram": ["memory": true, "since": NSNull(), "priority": "normal", "backup": true]]
  private var actions: [String: [String: [String: Any]]] = [:]
  private var _runs: [String] = []
  private var _keys: [String] = []
  private var _faults: [Fault] = []
  private var downCode: URLError.Code?
  private var stalled: (() -> Void)?
  private var gateOpen = false
  private var requests = 0

  init(clock: TestClock, actKeepsKeys: Bool = false) { self.clock = clock; self.actKeepsKeys = actKeepsKeys }

  /// What ran, in order: "PUT gmail priority=high", "POST gmail backup-now".
  var runs: [String] { lock.withLock { _runs } }
  /// The key of every write that reached it.
  var keys: [String] { lock.withLock { _keys } }
  var arrived: Int { lock.withLock { _keys.count } }
  func fault(_ f: Fault...) { lock.withLock { _faults += f } }
  /// Unreachable, the way a URLSession fails ([code]); nil: reachable.
  func down(_ code: URLError.Code? = .notConnectedToInternet) { lock.withLock { downCode = code } }
  func up() { down(nil) }
  /// The gateway's table is gone (a lost database): every key is new to it.
  func forgetKeys() { lock.withLock { kept = [:] } }
  /// The gateway restarted: keys still running are free again.
  func restart() { lock.withLock { kept = kept.filter { !$0.value.running } } }
  /// A stalled request finishes now.
  func land() { let f = lock.withLock { () -> (() -> Void)? in let s = stalled; stalled = nil; return s }; f?() }
  func open() { lock.withLock { gateOpen = true } }
  /// Another device changes a setting.
  func setElsewhere(_ id: String, _ key: String, _ value: Any) { lock.withLock { settings[id]?[key] = value } }
  func setting(_ id: String, _ key: String) -> Any? { lock.withLock { settings[id]?[key] } }
  /// The request id of [id]'s [action] and the key it was asked with.
  func action(_ id: String, _ action: String) -> [String: Any]? { lock.withLock { actions[id]?[action] } }

  func sectionsData(_ method: String, _ path: String, query: [URLQueryItem], body: Data?) async throws -> Data {
    let key = Idempotency.key
    if let code = lock.withLock({ downCode }) { throw GatewayError(status: 0, message: "offline", urlCode: code) }
    let parts = path.split(separator: "/").map(String.init)   // api v1 memory sources [id] [action]
    if method == "GET" {
      return lock.withLock { parts.count == 4 ? list() : source(parts[4]) }
    }
    let id = parts[4]
    // the gateway (idempotency.js)
    var fault: Fault?
    let early: (Int, Data, Bool)? = lock.withLock {
      requests += 1
      if let key { _keys.append(key) }
      if let key, let k = kept[key], k.at > clock.now.addingTimeInterval(-24 * 3600) {
        if k.method != method || k.path != path { return (422, Data(#"{"error":"idempotency_key_reused"}"#.utf8), false) }
        if k.running { return (409, Data(#"{"error":"idempotency_in_progress"}"#.utf8), false) }
        return (k.status, k.body, true)
      }
      if let key { kept[key] = Kept(method: method, path: path, status: 0, body: Data(), at: clock.now, running: true) }
      fault = _faults.isEmpty ? nil : _faults.removeFirst()
      return nil
    }
    if let (status, data, replayed) = early {
      if replayed { Idempotency.answer?.markReplayed() }
      guard (200..<300).contains(status) else { throw Self.error(status, data) }
      return data
    }
    if case .gate = fault {
      while !lock.withLock({ gateOpen }) { try await Task.sleep(for: .milliseconds(5)) }
    }
    let work = { [self] () -> (Int, Data) in
      lock.withLock {
        let (status, data) = run(method, id, parts.count > 5 ? parts[5] : nil, body, key: key, fault: fault)
        if let key {
          if case .status(_, false) = fault { kept[key] = nil }      // answered before the gateway claimed the key
          else if status >= 500 || status == 429 { kept[key] = nil }
          else { kept[key] = Kept(method: method, path: path, status: status, body: data, at: kept[key]?.at ?? clock.now, running: false) }
        }
        return (status, data)
      }
    }
    switch fault {
    case .stall:
      lock.withLock { stalled = { _ = work() } }
      throw GatewayError.timedOut(after: 30)
    case .loseAnswer:
      _ = work()
      throw GatewayError.timedOut(after: 30)
    default:
      let (status, data) = work()
      guard (200..<300).contains(status) else { throw Self.error(status, data) }
      return data
    }
  }

  static func error(_ status: Int, _ data: Data) -> GatewayError {
    let msg = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? String
    return GatewayError(status: status, message: msg ?? "HTTP \(status)", body: data)
  }

  /// Under the lock: the route (sources.js), as the server does it.
  private func run(_ method: String, _ id: String, _ action: String?, _ body: Data?, key: String?, fault: Fault?) -> (Int, Data) {
    if case .status(let s, let runs) = fault, !runs { return (s, Data(#"{"error":"down"}"#.utf8)) }
    guard settings[id] != nil else { return (404, Data(#"{"error":"No such source"}"#.utf8)) }
    var answerStatus = 200
    if case .status(let s, _) = fault { answerStatus = s }
    if method == "PUT" {
      let b = (body.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]) ?? [:]
      for (k, v) in b { settings[id]?[k] = v }
      _runs.append("PUT \(id) " + b.keys.sorted().map { "\($0)=\(Self.word(b[$0]))" }.joined(separator: ","))
      if case .noSource = fault { return (200, Data(#"{"id":"\#(id)"}"#.utf8)) }
      return (answerStatus, answerStatus == 200 ? source(id) : Data(#"{"error":"read back failed"}"#.utf8))
    }
    guard let action else { return (404, Data()) }
    if actKeepsKeys, let key, let earlier = actions[id]?.values.first(where: { $0["key"] as? String == key }) {
      return (200, Self.json(["request": ["id": earlier["id"] ?? "", "state": earlier["state"] ?? "queued"], "source": Self.object(source(id))]))
    }
    if action == "backup-now", settings[id]?["backup"] as? Bool == false { return (409, Data(#"{"error":"The backup is paused: resume it first"}"#.utf8)) }
    if action == "feed-now", settings[id]?["memory"] as? Bool == false { return (409, Data(#"{"error":"Feeding into memory is off: turn it on first"}"#.utf8)) }
    let rid = "r\(_runs.count + 1)"
    var req: [String: Any] = ["id": rid, "state": "queued", "message": "", "at": clock.now.timeIntervalSince1970]
    if let key, actKeepsKeys { req["key"] = key }
    actions[id, default: [:]][action] = req
    _runs.append("POST \(id) \(action)")
    if case .noSource = fault { return (200, Self.json(["request": ["id": rid, "state": "queued"], "source": NSNull()])) }
    return (answerStatus, answerStatus == 200 ? Self.json(["request": ["id": rid, "state": "queued"], "source": Self.object(source(id))]) : Data(#"{"error":"x"}"#.utf8))
  }

  private static func word(_ v: Any?) -> String {
    if let b = v as? Bool { return b ? "on" : "off" }
    if v is NSNull || v == nil { return "null" }
    return "\(v!)"
  }
  private static func json(_ o: Any) -> Data { (try? JSONSerialization.data(withJSONObject: o)) ?? Data() }
  private static func object(_ d: Data) -> Any { (try? JSONSerialization.jsonObject(with: d)) ?? NSNull() }

  /// Under the lock: a source as GET answers it.
  private func source(_ id: String) -> Data {
    let s = settings[id] ?? [:]
    let o: [String: Any] = [
      "id": id, "label": id.capitalized, "kind": "graph", "status": "ok",
      "memory": ["on": s["memory"] ?? true, "since": s["since"] ?? NSNull(), "sinceOffered": id == "telegram", "priority": s["priority"] ?? "normal",
                 "canFeedNow": true, "canRemove": true],
      "backup": ["word": "backup", "on": s["backup"] ?? true, "canRunNow": true],
      "actions": actions[id] ?? [:],
    ]
    return Self.json(o)
  }

  private func list() -> Data {
    let all = ["gmail", "telegram"].map { Self.object(source($0)) }
    return Self.json(["sources": all, "updated": clock.now.timeIntervalSince1970])
  }
}

@MainActor @Suite struct MemorySourceQueueTests {
  struct Place {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("memory-queue-\(UUID().uuidString)", isDirectory: true)
    func file(_ account: String = "a") -> URL { root.appendingPathComponent(account, isDirectory: true).appendingPathComponent("memory-sources.json") }
    func remove() { try? FileManager.default.removeItem(at: root) }
  }

  /// A cache on [server] for account [account], read once (so it queues).
  static func cache(_ p: Place, _ server: KeyedServer, account: String = "a") async -> MemorySourceCache {
    let c = MemorySourceCache(url: p.file(account), account: account, backend: server, now: { server.clock.now })
    if c.server == nil { await c.refresh() }
    return c
  }

  static func editor(_ c: MemorySourceCache, _ server: KeyedServer, _ id: String = "gmail") throws -> MemorySourceEditor {
    MemorySourceEditor(source: try #require(c.list?[id]), backend: server, cache: c)
  }

  // MARK: the reproduction (design note, "Reproduce")

  /// Back Up Now whose answer comes after the Mac gave up: it ran once, and the retry gets the kept answer.
  @Test func aLostAnswerRunsOnce() async throws {
    let p = Place(), clock = TestClock()
    defer { p.remove() }
    let server = KeyedServer(clock: clock)
    let c = await Self.cache(p, server)
    let e = try Self.editor(c, server)
    server.fault(.loseAnswer)
    await e.act(.backupNow)
    #expect(server.runs == ["POST gmail backup-now"])
    #expect(e.isPending(.backupNow) && e.failure == nil, "no answer: it waits, the same key")
    await c.refresh()
    await c.refresh()
    #expect(server.runs == ["POST gmail backup-now"], "ran once: \(server.runs)")
    #expect(c.pending.isEmpty && Set(server.keys).count == 1 && server.keys.count == 2)
  }

  /// Remove (rule 7): clicked only online, then an item like the others: a lost answer is sent again under its key,
  /// with what he saw when he confirmed it.
  @Test func aRemoveWithALostAnswerRunsOnce() async throws {
    let p = Place(), clock = TestClock()
    defer { p.remove() }
    let server = KeyedServer(clock: clock)
    let c = await Self.cache(p, server)
    let e = try Self.editor(c, server, "telegram")
    server.fault(.loseAnswer)
    await e.act(.remove)
    #expect(e.isPending(.remove) && e.failure == nil && c.pending.first?.episodes != nil)
    await c.refresh()
    #expect(server.runs == ["POST telegram remove"] && c.pending.isEmpty && Set(server.keys).count == 1 && server.keys.count == 2)
  }

  // MARK: the answer table (rule 3)

  @Test func aConfirmedChangeIsDoneAndDrawn() async throws {
    let p = Place(), clock = TestClock()
    defer { p.remove() }
    let server = KeyedServer(clock: clock)
    let c = await Self.cache(p, server)
    let e = try Self.editor(c, server)
    await e.set(.priority(.high))
    #expect(c.pending.isEmpty && e.source.memory?.priority == .high && c.server?["gmail"]?.memory?.priority == .high)
    #expect(server.runs == ["PUT gmail priority=high"] && server.keys.count == 1)
  }

  /// 0, 401, 408, 429, 502-504 and 409 idempotency_in_progress: it waits, under the same key.
  @Test(arguments: [0, 401, 408, 429, 502, 503, 504, 409])
  func theseWaitUnderTheSameKey(_ status: Int) async throws {
    let p = Place(), clock = TestClock()
    defer { p.remove() }
    let server = KeyedServer(clock: clock)
    let c = await Self.cache(p, server)
    let e = try Self.editor(c, server)
    if status == 409 {
      server.fault(.stall)          // the first try is still running when the second comes
      await e.set(.priority(.low))
      await c.flush()
      #expect(server.keys.count == 2 && server.runs.isEmpty, "the second got 409 in progress")
      server.land()
    } else if status == 0 {
      server.down(.timedOut)
      await e.set(.priority(.low))
      server.up()
    } else {
      server.fault(.status(status, runs: false))
      await e.set(.priority(.low))
    }
    #expect(e.isPending(.priority) && e.failure == nil, "\(status): waits")
    await c.refresh()
    #expect(c.pending.isEmpty && server.setting("gmail", "priority") as? String == "low")
    #expect(Set(server.keys).count == 1, "one key on every try")
    #expect(server.runs == ["PUT gmail priority=low"])
  }

  /// 400, 403, 404, 422 and any other 409: dropped, with the server's words, and put back on screen.
  @Test(arguments: [400, 403, 404, 422])
  func refusalsAreDroppedWithTheServersWords(_ status: Int) async throws {
    let p = Place(), clock = TestClock()
    defer { p.remove() }
    let server = KeyedServer(clock: clock)
    let c = await Self.cache(p, server)
    let e = try Self.editor(c, server)
    server.fault(.status(status, runs: false))
    await e.set(.priority(.low))
    #expect(c.pending.isEmpty && e.failure == "down" && e.source.memory?.priority == .normal)
    server.setElsewhere("gmail", "backup", false)
    await c.refresh()
    await e.act(.backupNow)
    #expect(c.pending.isEmpty && e.failure == "The backup is paused: resume it first", "another 409 is a refusal")
  }

  /// 500, 501 and other 5xx: nothing is known, so a setting is held and an action may have started; neither is sent again.
  @Test(arguments: [500, 501, 507])
  func serverErrorsAreHeldNeverRefused(_ status: Int) async throws {
    let p = Place(), clock = TestClock()
    defer { p.remove() }
    let server = KeyedServer(clock: clock)
    let c = await Self.cache(p, server)
    let e = try Self.editor(c, server)
    server.fault(.status(status, runs: true), .status(status, runs: true))
    await e.set(.priority(.low))
    await e.act(.feedNow)
    #expect(c.pending.map(\.current) == [.held, .mayHaveStarted])
    #expect(e.unconfirmed(.priority) == "Not confirmed: Low. Choose it again to send it.")
    #expect(e.unconfirmed(.feedNow) == MemorySourcePending.mayHaveStartedLine && !e.isPending(.feedNow))
    #expect(e.failure == nil)
    let runs = server.runs
    await c.refresh(); await c.refresh()
    #expect(server.runs == runs, "never sent by itself")
    // The fresh list shows the setting's value: it clears. The action stays until its own run shows.
    #expect(c.pending.map(\.kind) == [.feedNow])
  }

  /// A 2xx that does not show the source: held, or may have started.
  @Test func anAnswerWithoutItsSourceIsNotConfirmation() async throws {
    let p = Place(), clock = TestClock()
    defer { p.remove() }
    let server = KeyedServer(clock: clock)
    let c = MemorySourceCache(url: p.file(), account: "a", backend: server, now: { clock.now })
    c.show(MemorySourceList(sources: [MemorySource(id: "gmail", label: "Gmail", memory: .init(on: true, priority: .normal),
                                                  backup: .init(on: true, canRunNow: true))]))
    final class Wrong: SectionsBackend, @unchecked Sendable {
      func sectionsData(_ method: String, _ path: String, query: [URLQueryItem], body: Data?) async throws -> Data {
        method == "PUT" ? Data(#"{"id":"telegram"}"#.utf8) : Data(#"{"source":null}"#.utf8)
      }
    }
    let w = MemorySourceCache(url: nil, account: "a", backend: Wrong())
    w.show(c.server)
    w.enqueue(MemorySourcePending(source: "gmail", change: .priority(.high)))
    w.enqueue(try #require(MemorySourcePending(source: "gmail", action: .backupNow)))
    await w.flush()
    #expect(w.pending.map(\.current) == [.held, .mayHaveStarted])
  }

  // MARK: one key per item (rule 1)

  /// The same key on every try, also after a restart: read back from the file.
  @Test func theSameKeyAfterARestart() async throws {
    let p = Place(), clock = TestClock()
    defer { p.remove() }
    let server = KeyedServer(clock: clock)
    let c = await Self.cache(p, server)
    let e = try Self.editor(c, server)
    server.fault(.loseAnswer)
    await e.act(.feedNow)
    let key = try #require(c.pending.first?.key)
    #expect(c.pending.first?.reachedAt != nil, "it may have reached the server")
    c.close()
    let again = await Self.cache(p, server)
    #expect(again.pending.first?.key == key)
    await again.refresh()
    #expect(server.keys == [key, key] && server.runs.count == 1 && again.pending.isEmpty)
  }

  /// A crash after reachedAt was saved and before the answer: the relaunch sends the same key, so it runs once.
  @Test func aCrashAfterTheSaveSendsOnce() async throws {
    let p = Place(), clock = TestClock()
    defer { p.remove() }
    let server = KeyedServer(clock: clock)
    let c = await Self.cache(p, server)
    server.fault(.gate)
    let e = try Self.editor(c, server)
    let first = Task { await e.act(.feedNow) }
    for _ in 0..<400 where server.arrived == 0 { try await Task.sleep(for: .milliseconds(5)) }
    // The Mac "crashes" here: the file has the item with its reachedAt; the request is on the server.
    let onDisk = try JSONDecoder().decode(MemorySourceCache.Saved.self, from: Data(contentsOf: p.file()))
    #expect(onDisk.pending.first?.reachedAt != nil)
    c.close()
    server.open()
    _ = await first.value
    let relaunched = await Self.cache(p, server)
    await relaunched.refresh()
    #expect(server.runs == ["POST gmail feed-now"] && Set(server.keys).count == 1)
  }

  /// The same crash, relaunched 30 hours later: its reachedAt was on disk, so it is not sent again; it may have started.
  @Test func aCrashThenALongWaitIsNotResent() async throws {
    let p = Place(), clock = TestClock()
    defer { p.remove() }
    let server = KeyedServer(clock: clock)
    let c = await Self.cache(p, server)
    server.fault(.gate)
    let e = try Self.editor(c, server)
    let first = Task { await e.act(.feedNow) }
    for _ in 0..<400 where server.arrived == 0 { try await Task.sleep(for: .milliseconds(5)) }
    c.close()
    server.open()
    _ = await first.value
    clock.advance(hours: 30)
    let relaunched = await Self.cache(p, server)
    await relaunched.refresh()
    #expect(server.runs == ["POST gmail feed-now"] && relaunched.pending.first?.current == .mayHaveStarted)
  }

  /// Signed out while a change is on its way: its late answer saves nothing, so the removed folder stays removed.
  @Test func aLateAnswerAfterSignOutWritesNothing() async throws {
    let p = Place(), clock = TestClock()
    defer { p.remove() }
    let server = KeyedServer(clock: clock)
    let c = await Self.cache(p, server)
    server.fault(.gate)
    let e = try Self.editor(c, server)
    let first = Task { await e.set(.priority(.low)) }
    for _ in 0..<400 where server.arrived == 0 { try await Task.sleep(for: .milliseconds(5)) }
    c.close()
    try FileManager.default.removeItem(at: p.file().deletingLastPathComponent())
    server.open()
    _ = await first.value
    #expect(!FileManager.default.fileExists(atPath: p.file().deletingLastPathComponent().path))
  }

  /// A choice replaced while another item is on its way is never sent: each item is looked up again before it goes.
  @Test func aReplacedChoiceIsNeverSentFromAnOldCopy() async throws {
    let p = Place(), clock = TestClock()
    defer { p.remove() }
    let server = KeyedServer(clock: clock)
    let c = await Self.cache(p, server)
    let e = try Self.editor(c, server)
    server.down()
    await e.act(.feedNow)
    await e.set(.priority(.low))
    #expect(c.pending.map(\.kind) == [.feedNow, .priority] && c.pending.allSatisfy { $0.reachedAt == nil })
    server.up()
    server.fault(.gate)
    let flush = Task { await c.flush() }
    for _ in 0..<400 where server.arrived == 0 { try await Task.sleep(for: .milliseconds(5)) }
    let newer = Task { await e.set(.priority(.high)) }
    try await Task.sleep(for: .milliseconds(50))
    server.open()
    _ = await flush.value; _ = await newer.value
    #expect(server.runs == ["POST gmail feed-now", "PUT gmail priority=high"], "\(server.runs)")
  }

  // MARK: offline and the gateway's 24 hours (rule 4, B1)

  /// Two days with no network: every try failed before it left the Mac, so it still goes, once.
  @Test func twoDaysOfflineThenSentOnce() async throws {
    let p = Place(), clock = TestClock()
    defer { p.remove() }
    let server = KeyedServer(clock: clock)
    let c = await Self.cache(p, server)
    let e = try Self.editor(c, server)
    server.down(.notConnectedToInternet)
    await e.set(.memory(false))
    for _ in 0..<48 { clock.advance(hours: 1); await c.refresh() }
    #expect(c.pending.first?.reachedAt == nil && e.isPending(.memory))
    server.up()
    await c.refresh()
    #expect(server.runs == ["PUT gmail memory=off"] && c.pending.isEmpty)
  }

  /// No answer in time (it may have run), then 30 hours offline: past the gateway's 24 hours, never sent again. An
  /// action may have started; a setting is held (another device put the old value back meanwhile).
  @Test(arguments: [true, false]) func timedOutThenALongTimeOfflineIsNeverResent(action: Bool) async throws {
    let p = Place(), clock = TestClock()
    defer { p.remove() }
    let server = KeyedServer(clock: clock)
    let c = await Self.cache(p, server)
    let e = try Self.editor(c, server)
    server.fault(.loseAnswer)
    if action { await e.act(.backupNow) } else { await e.set(.priority(.high)); server.setElsewhere("gmail", "priority", "normal") }
    server.down(.notConnectedToInternet)
    for _ in 0..<30 { clock.advance(hours: 1); await c.refresh() }
    server.up()
    await c.refresh(); await c.refresh()
    #expect(server.runs.count == 1, "ran once: \(server.runs)")
    #expect(c.pending.first?.current == (action ? .mayHaveStarted : .held) && c.pending.count == 1)
    if !action { #expect(e.unconfirmed(.priority) == "Not confirmed: High. Choose it again to send it.") }
  }

  /// An action asked for more than a day ago that never reached the server is dropped, with its line; a setting goes.
  @Test func anOldActionThatNeverWentIsDroppedWithItsLine() async throws {
    let p = Place(), clock = TestClock()
    defer { p.remove() }
    let server = KeyedServer(clock: clock)
    let c = await Self.cache(p, server)
    let e = try Self.editor(c, server)
    server.down(.cannotConnectToHost)
    await e.act(.backupNow)
    await e.set(.since("2019-03-01"))
    clock.advance(hours: 25)
    server.up()
    await c.refresh()
    #expect(server.runs == ["PUT gmail since=2019-03-01"], "\(server.runs) \(c.pending) \(c.refused)")
    #expect(c.refused["gmail"] == "Back Up Now wasn't sent: it was asked for more than a day ago." && c.pending.isEmpty)
  }

  // MARK: order (B2)

  /// A newer choice while the older one is still on its way: the older one is answered first, the server ends on the newer.
  @Test func aNewerChoiceWhileTheOlderIsInFlight() async throws {
    let p = Place(), clock = TestClock()
    defer { p.remove() }
    let server = KeyedServer(clock: clock)
    let c = await Self.cache(p, server)
    let e = try Self.editor(c, server)
    server.fault(.gate)
    let older = Task { await e.set(.priority(.low)) }
    for _ in 0..<400 where server.arrived == 0 { try await Task.sleep(for: .milliseconds(5)) }
    let newer = Task { await e.set(.priority(.high)) }
    try await Task.sleep(for: .milliseconds(100))
    #expect(server.arrived == 1, "the newer one waits for the older one's answer")
    server.open()
    _ = await older.value; _ = await newer.value
    #expect(server.runs == ["PUT gmail priority=low", "PUT gmail priority=high"])
    #expect(server.setting("gmail", "priority") as? String == "high" && c.pending.isEmpty)
  }

  /// The older one's answer was lost and it is still running on the server: it is sent again under its own key until it
  /// is answered, and only then does the newer go. A late older PUT never lands after the newer one.
  @Test func aReplacedChoiceThatMayStillRunIsSettledFirst() async throws {
    let p = Place(), clock = TestClock()
    defer { p.remove() }
    let server = KeyedServer(clock: clock)
    let c = await Self.cache(p, server)
    let e = try Self.editor(c, server)
    server.fault(.stall)
    await e.set(.priority(.low))
    await e.set(.priority(.high))
    #expect(server.runs.isEmpty && c.pending.count == 2 && e.isPending(.priority) && e.source.memory?.priority == .high)
    server.land()             // the older one finishes, late
    await c.refresh()
    #expect(server.runs == ["PUT gmail priority=low", "PUT gmail priority=high"], "\(server.runs)")
    #expect(server.setting("gmail", "priority") as? String == "high" && c.pending.isEmpty)
  }

  /// A replayed answer may be a day old: it is not drawn, the source is read again.
  @Test func aReplayIsNotApplied() async throws {
    let p = Place(), clock = TestClock()
    defer { p.remove() }
    let server = KeyedServer(clock: clock)
    let c = await Self.cache(p, server)
    let e = try Self.editor(c, server)
    server.fault(.loseAnswer)
    await e.set(.memory(false))
    clock.advance(hours: 2)
    // Another device turns it back on, and pauses the backup: the kept answer says neither.
    server.setElsewhere("gmail", "memory", true)
    server.setElsewhere("gmail", "backup", false)
    await c.refresh()
    #expect(server.runs == ["PUT gmail memory=off"] && c.pending.isEmpty && server.keys.count == 2)
    #expect(c.server?["gmail"]?.memory?.on == true && c.server?["gmail"]?.backup?.on == false, "the server's, not the replay's")
  }

  // MARK: changed elsewhere (rule 5)

  @Test func changedElsewhereIsHeldAndSaysSo() async throws {
    let p = Place(), clock = TestClock()
    defer { p.remove() }
    let server = KeyedServer(clock: clock)
    let c = await Self.cache(p, server)
    let e = try Self.editor(c, server)
    server.down()
    await e.set(.priority(.high))
    server.setElsewhere("gmail", "priority", "low")
    server.up()
    await c.refresh()
    #expect(server.runs.isEmpty && c.pending.first?.current == .held)
    #expect(e.unconfirmed(.priority) == "Changed elsewhere to Low. Your choice, High, wasn't sent. Choose it again to send it.")
    // Choosing again sends a new one, with a new key.
    await e.set(.priority(.high))
    #expect(server.runs == ["PUT gmail priority=high"] && c.pending.isEmpty)
  }

  /// Already the server's value: done without sending.
  @Test func theServerAlreadyHasItIsDone() async throws {
    let p = Place(), clock = TestClock()
    defer { p.remove() }
    let server = KeyedServer(clock: clock)
    let c = await Self.cache(p, server)
    let e = try Self.editor(c, server)
    server.down()
    await e.set(.backup(false))
    server.setElsewhere("gmail", "backup", false)
    server.up()
    await c.refresh()
    #expect(server.runs.isEmpty && c.pending.isEmpty)
  }

  // MARK: clearing (rule 6)

  /// May have started: cleared once the server's line of that action carries this item's key.
  @Test func mayHaveStartedClearsOnItsOwnKey() async throws {
    let p = Place(), clock = TestClock()
    defer { p.remove() }
    let server = KeyedServer(clock: clock, actKeepsKeys: true)
    let c = await Self.cache(p, server)
    let e = try Self.editor(c, server)
    server.fault(.status(500, runs: true))
    await e.act(.feedNow)
    #expect(c.pending.first?.current == .mayHaveStarted)
    // the server's line is this run's, with its key: cleared
    await c.refresh()
    #expect(c.pending.isEmpty)
    // A line of another device's run does not clear it.
    server.fault(.status(500, runs: false))
    await e.act(.feedNow)
    await c.refresh()
    #expect(c.pending.first?.current == .mayHaveStarted)
  }

  /// A newer server refuses an action's key it already ran, past the gateway's 24 hours or a restart: one run.
  @Test func theServerKeepsAnActionsKeyPastTheGateway() async throws {
    let p = Place(), clock = TestClock()
    defer { p.remove() }
    let server = KeyedServer(clock: clock, actKeepsKeys: true)
    let c = await Self.cache(p, server)
    let e = try Self.editor(c, server)
    server.fault(.loseAnswer)
    await e.act(.feedNow)
    server.forgetKeys()
    clock.advance(hours: 2)
    await c.refresh()
    #expect(server.runs == ["POST gmail feed-now"] && c.pending.isEmpty)
  }

  // MARK: storage

  /// Items left by the release before keys: held, never sent; one click sends a new one.
  @Test func itemsWithoutAKeyAreHeld() async throws {
    let p = Place(), clock = TestClock()
    defer { p.remove() }
    let server = KeyedServer(clock: clock)
    // The file as the release before keys wrote it: no key, no state.
    var setting = MemorySourcePending(source: "gmail", change: .priority(.high)), action = try #require(MemorySourcePending(source: "gmail", action: .feedNow))
    setting.key = nil; setting.state = nil; action.key = nil; action.state = nil
    let list = try MemorySourceList.parse(try await server.sectionsData("GET", "api/v1/memory/sources", query: [], body: nil))
    let old = try JSONEncoder().encode(MemorySourceCache.Saved(account: "a", savedAt: clock.now, list: list, pending: [setting, action]))
    #expect(!String(decoding: old, as: UTF8.self).contains("\"key\""))
    try FileManager.default.createDirectory(at: p.file().deletingLastPathComponent(), withIntermediateDirectories: true)
    try old.write(to: p.file())
    let c = MemorySourceCache(url: p.file(), account: "a", backend: server, now: { clock.now })
    #expect(c.pending.map(\.current) == [.held, .mayHaveStarted] && c.pending.allSatisfy { $0.key != nil })
    await c.refresh()
    #expect(server.runs.isEmpty && c.pending.map(\.kind) == [.priority, .feedNow])
    let e = try Self.editor(c, server)
    await e.act(.feedNow)
    #expect(server.runs == ["POST gmail feed-now"] && c.pending.map(\.kind) == [.priority])
  }

  /// The file every account shared moves in once when it is this account's; another's goes.
  @Test func theSharedFileMovesInOnce() throws {
    let p = Place()
    defer { p.remove() }
    let shared = p.root.appendingPathComponent("memory-sources.json")
    try FileManager.default.createDirectory(at: p.root, withIntermediateDirectories: true)
    try Data(#"{"account":"a","pending":[]}"#.utf8).write(to: shared)
    MemorySourceCache.adopt(shared: shared, into: p.file("b"), account: "b")
    #expect(!FileManager.default.fileExists(atPath: shared.path) && !FileManager.default.fileExists(atPath: p.file("b").path))
    try Data(#"{"account":"a","pending":[]}"#.utf8).write(to: shared)
    MemorySourceCache.adopt(shared: shared, into: p.file("a"), account: "a")
    #expect(!FileManager.default.fileExists(atPath: shared.path) && FileManager.default.fileExists(atPath: p.file("a").path))
  }

  /// Signed out: after close nothing is saved (the folder stays gone) and nothing is sent.
  @Test func nothingAfterClose() async throws {
    let p = Place(), clock = TestClock()
    defer { p.remove() }
    let server = KeyedServer(clock: clock)
    let c = await Self.cache(p, server)
    let e = try Self.editor(c, server)
    server.down()
    await e.set(.priority(.low))
    c.close()
    try FileManager.default.removeItem(at: p.file().deletingLastPathComponent())
    server.up()
    await c.refresh()
    await c.flush()
    c.update(try #require(c.server?["gmail"]))
    #expect(!c.enqueue(MemorySourcePending(source: "gmail", change: .priority(.high))))
    #expect(!FileManager.default.fileExists(atPath: p.file().deletingLastPathComponent().path))
    #expect(server.runs.isEmpty)
  }

  /// Two accounts with the same source ids, A → B → A: B's server never gets A's items; back on A they go to A's.
  @Test func eachAccountsItemsGoToItsOwnServer() async throws {
    let p = Place(), clock = TestClock()
    defer { p.remove() }
    let serverA = KeyedServer(clock: clock), serverB = KeyedServer(clock: clock)
    let a = await Self.cache(p, serverA, account: "a")
    serverA.down()
    let ea = try Self.editor(a, serverA)
    await ea.set(.priority(.low))
    a.close()                                   // signed out of A... (its folder kept: this test signs back in)
    let b = await Self.cache(p, serverB, account: "b")
    await b.refresh()
    #expect(serverB.arrived == 0 && b.pending.isEmpty)
    b.close()
    serverA.up()
    let a2 = await Self.cache(p, serverA, account: "a")
    await a2.refresh()
    #expect(serverA.runs == ["PUT gmail priority=low"] && serverB.runs.isEmpty)
  }

  /// No list (not the owner: 403; no sources: 501): nothing is queued.
  @Test func nothingIsQueuedWithoutTheList() async throws {
    final class Refuses: SectionsBackend, @unchecked Sendable {
      func sectionsData(_ method: String, _ path: String, query: [URLQueryItem], body: Data?) async throws -> Data {
        throw GatewayError(status: 403, message: "Only the owner can see or change his sources")
      }
    }
    let c = MemorySourceCache(url: nil, account: "t", backend: Refuses())
    await c.refresh()
    #expect(!c.queues && !c.enqueue(MemorySourcePending(source: "gmail", change: .priority(.high))) && c.pending.isEmpty)
  }

  /// Owner question defaults, each one named constant.
  @Test func theOwnerQuestionsDefaults() {
    #expect(!MemorySourceChoices.removeWaitsOffline && !MemorySourceChoices.latestChoiceWins && !MemorySourceChoices.sayUnsentAtSignOut)
  }
}

// MARK: through GatewayClient (the URL code, the key and the replay, as URLSession and the gateway say them)

/// The gateway's kept answers over NetStub: a write's first run is kept by its key and replayed with
/// `Idempotent-Replayed: true`; [slowFirst]: the first write answers only after the Mac's limit.
final class KeyedHTTP: @unchecked Sendable {
  private let lock = NSLock()
  private var kept: [String: Data] = [:]
  private var priority = "normal"
  private(set) var runsList: [String] = []
  var slowFirst = false
  var runs: [String] { lock.withLock { runsList } }

  func source() -> Data {
    Data(#"{"id":"gmail","label":"Gmail","kind":"graph","memory":{"on":true,"priority":"\#(priority)","canFeedNow":true},"backup":{"on":true,"canRunNow":true},"actions":{}}"#.utf8)
  }

  func answer(_ r: URLRequest) -> (Int, Data, [String: String]) {
    let json = ["Content-Type": "application/json"]
    if r.httpMethod == "GET" { return lock.withLock { (200, Data(#"{"sources":["#.utf8) + source() + Data("]}".utf8), json) } }
    let key = r.value(forHTTPHeaderField: "Idempotency-Key") ?? ""
    let (body, replay, slow): (Data, Bool, Bool) = lock.withLock {
      if let k = kept[key] { return (k, true, false) }
      let b = (try? JSONSerialization.jsonObject(with: r.httpBody ?? Data())) as? [String: Any] ?? [:]
      if r.httpMethod == "PUT", let p = b["priority"] as? String { priority = p; runsList.append("PUT priority=\(p)") }
      else { runsList.append("\(r.httpMethod ?? "") \(r.url?.lastPathComponent ?? "")") }
      let out = r.httpMethod == "PUT" ? source() : Data(#"{"request":{"id":"r1","state":"queued"},"source":"#.utf8) + source() + Data("}".utf8)
      if !key.isEmpty { kept[key] = out }
      let s = slowFirst; slowFirst = false
      return (out, false, s)
    }
    if slow { Thread.sleep(forTimeInterval: 1.6) }
    return (200, body, replay ? json.merging(["Idempotent-Replayed": "true"]) { a, _ in a } : json)
  }
}

extension OfflineNetworkTests {
  @MainActor @Suite struct MemorySourceQueueGatewayTests {
    static func file() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("memory-queue-gw-\(UUID().uuidString)/memory-sources.json") }

    /// No network: the error keeps URLSession's code, so the queue knows the change never left the Mac.
    @Test func noNetworkKeepsItsCode() async throws {
      NetStub.reset(.offline)
      let gw = NetStub.client()
      do { _ = try await gw.sectionsData("PUT", "api/v1/memory/sources/gmail", query: [], body: Data("{}".utf8)); Issue.record("offline") }
      catch let e as GatewayError { #expect(e.status == 0 && e.urlCode == .notConnectedToInternet && !e.timedOut) }
      NetStub.reset(.hang)
      do { _ = try await gw.sectionsData("PUT", "api/v1/memory/sources/gmail", query: [], body: Data("{}".utf8)); Issue.record("hang") }
      catch let e as GatewayError { #expect(e.timedOut && e.urlCode == .timedOut) }
    }

    /// The reproduction, end to end: Back Up Now answered after the Mac's write limit runs once, and the retry's kept
    /// answer is said to be a replay.
    @Test func aSlowAnswerRunsOnceThroughTheGateway() async throws {
      let server = KeyedHTTP()
      NetStub.reset(.serve { server.answer($0) })
      let url = Self.file()
      defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
      let gw = NetStub.client()
      let c = MemorySourceCache(url: url, account: "a", backend: gw)
      await c.refresh()
      server.slowFirst = true
      let e = MemorySourceEditor(source: try #require(c.list?["gmail"]), backend: gw, cache: c)
      await e.act(.backupNow)
      #expect(e.isPending(.backupNow) && c.pending.first?.reachedAt != nil)
      try await Task.sleep(for: .milliseconds(800))      // the slow first answer is over on the server's side
      await c.refresh()
      #expect(server.runs == ["POST backup-now"] && c.pending.isEmpty)
      let keys = NetStub.requests.filter { $0.httpMethod == "POST" }.compactMap { $0.value(forHTTPHeaderField: "Idempotency-Key") }
      #expect(keys.count == 2 && Set(keys).count == 1)
    }

    /// Two days with no network, through URLSession's own error: still sent, once (B1).
    @Test func twoDaysOfflineThroughTheGateway() async throws {
      let server = KeyedHTTP()
      NetStub.reset(.serve { server.answer($0) })
      let url = Self.file()
      defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
      let clock = TestClock()
      let gw = NetStub.client()
      let c = MemorySourceCache(url: url, account: "a", backend: gw, now: { clock.now })
      await c.refresh()
      NetStub.set(.offline)
      let e = MemorySourceEditor(source: try #require(c.list?["gmail"]), backend: gw, cache: c)
      await e.set(.priority(.low))
      for _ in 0..<4 { clock.advance(hours: 12); await c.refresh() }
      NetStub.set(.serve { server.answer($0) })
      await c.refresh()
      #expect(server.runs == ["PUT priority=low"] && c.pending.isEmpty)
    }

    /// A replay is marked through the task-local, and only for a keyed change.
    @Test func aReplayIsSaid() async throws {
      NetStub.reset(.serve { _ in (200, Data("{}".utf8), ["Idempotent-Replayed": "true"]) })
      let gw = NetStub.client()
      let told = Idempotency.Answer(), unkeyed = Idempotency.Answer()
      _ = try await Idempotency.$key.withValue("k1") {
        try await Idempotency.$answer.withValue(told) { try await gw.sectionsData("PUT", "api/v1/memory/sources/gmail", query: [], body: Data("{}".utf8)) }
      }
      _ = try await Idempotency.$answer.withValue(unkeyed) { try await gw.sectionsData("PUT", "api/v1/memory/sources/gmail", query: [], body: Data("{}".utf8)) }
      #expect(told.replayed && !unkeyed.replayed)
    }
  }
}

/// Every write to a Memory source goes under an Idempotency-Key (design note, "Guard"): the queue's one send, and the
/// sheet's own calls where there is no queue. A new call without one fails here.
@Suite struct MemorySourceKeyGuardTests {
  static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

  @Test func everySourceWriteHasAKey() throws {
    var calls: [String] = []
    for dir in ["Sources", "iOS"] {
      guard let e = FileManager.default.enumerator(at: Self.root.appendingPathComponent(dir), includingPropertiesForKeys: nil) else { continue }
      for case let f as URL in e where f.pathExtension == "swift" {
        let lines = try String(contentsOf: f, encoding: .utf8).components(separatedBy: "\n")
        for (n, line) in lines.enumerated() {
          let code = line.components(separatedBy: "//").first ?? ""
          let write = (code.contains("setMemorySource(") || code.contains("memorySourceAction(")) && !code.contains("func ")
          let raw = code.contains("sectionsData(method, path") && f.lastPathComponent == "MemorySourceQueue.swift"
          guard write || raw else { continue }
          let around = lines[max(0, n - 1)...n].joined()
          calls.append("\(f.lastPathComponent):\(n + 1)")
          #expect(around.contains("Idempotency.$key.withValue("), "\(f.lastPathComponent):\(n + 1) writes a source without a key")
        }
      }
    }
    #expect(calls.count == 3, "the writes found: \(calls)")
  }
}
