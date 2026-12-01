import Foundation
import Synchronization
import Testing
@testable import SuslikKit

/// A live call survives the gateway going away (a deploy in the middle of a call cut it and its
/// transcript was lost) and sockets that die without a word: every segment is on disk until the gateway has it, the
/// client finds a dead socket by itself, comes back to the same session and sends what is missing, and the end goes only
/// once the gateway has the whole call, retried until it answers. feature: live.session
@Suite(.serialized) struct LiveDurabilityTests {
  /// A scripted gateway that can restart, go silent, hang a connect, refuse a segment once, forget segments, and end
  /// sessions behind the app's back; it checks `count` at the end as the real one does.
  final class Gw: LiveTransport, @unchecked Sendable {
    struct Session { var state = "open"; var stored = Set<Int>() }
    struct State {
      /// A gateway from before `count`: it refuses the field the way its frame check does (no id, the type in the message).
      var old = false
      /// Ends go unanswered (the gateway went away while saving).
      var holdEnds = false
      var up = true
      var hangConnects = false
      var sessions: [String: Session] = [:]
      var refuseOnce = Set<Int>()
      var acks = true
      var connects = 0
      var starts = 0
      var frames: [String] = []
    }
    let st = Mutex(State())
    let conns = Mutex<[Conn]>([])

    final class Conn: LiveConnection, @unchecked Sendable {
      let gw: Gw
      let (inbox, cont) = AsyncStream.makeStream(of: String.self)
      let dead = Mutex(false)
      /// A socket the gateway no longer has, still open on this side: sends vanish, pings never come back.
      let silent = Mutex(false)
      init(_ gw: Gw) { self.gw = gw }
      func send(_ text: String) async throws {
        if dead.withLock({ $0 }) { throw URLError(.networkConnectionLost) }
        if silent.withLock({ $0 }) { return }
        gw.st.withLock { $0.frames.append(text) }
        gw.reply(text, self)
      }
      func receive() async throws -> String {
        for await s in inbox { return s }
        throw URLError(.networkConnectionLost)
      }
      func ping() async throws {
        if dead.withLock({ $0 }) { throw URLError(.networkConnectionLost) }
        if silent.withLock({ $0 }) { try await Task.sleep(for: .seconds(3600)) }
      }
      func close() { dead.withLock { $0 = true }; cont.finish() }
      func say(_ s: String) { if !silent.withLock({ $0 }) { cont.yield(s) } }
    }

    func connect() async throws -> LiveConnection {
      let (up, hang) = st.withLock { $0.connects += 1; return ($0.up, $0.hangConnects) }
      if hang { try await Task.sleep(for: .seconds(3600)) }
      guard up else { throw URLError(.cannotConnectToHost) }
      let c = Conn(self)
      conns.withLock { $0.append(c) }
      return c
    }

    /// The gateway process goes away: its sockets close; it stays down until `up`.
    func goDown() { st.withLock { $0.up = false }; for c in conns.withLock({ $0 }) { c.close() } }
    func comeUp() { st.withLock { $0.up = true } }
    /// The open sockets go silent (the gateway is gone behind a proxy that keeps the connection open).
    func goSilent() { for c in conns.withLock({ $0 }) { c.silent.withLock { $0 = true } } }

    func view(_ id: String, _ s: Session) -> String {
      #"{"id":"\#(id)","startedAt":"2030-01-01T12:00:00.000Z","state":"\#(s.state)","lang":"en","people":[],"lastSeq":\#(s.stored.max() ?? 0),"stored":\#(s.stored.count),"meeting":null}"#
    }

    func reply(_ text: String, _ c: Conn) {
      let o = (try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]) ?? [:]
      let id = o["id"] as? String ?? ""
      let sid = o["session"] as? String ?? ""
      switch o["type"] as? String {
      case "live.start":
        let new = st.withLock { $0.starts += 1; let n = "S\($0.starts)"; $0.sessions[n] = Session(); return n }
        c.say(#"{"type":"live.started","id":"\#(id)","session":\#(view(new, Session()))}"#)
      case "live.resume":
        if let s = st.withLock({ $0.sessions[sid] }) { c.say(#"{"type":"live.started","id":"\#(id)","session":\#(view(sid, s))}"#) }
        else { c.say(#"{"type":"live.error","id":"\#(id)","of":"live.resume","status":404,"error":"No such live session"}"#) }
      case "live.segment":
        let seq = o["seq"] as? Int ?? 0
        let r: String? = st.withLock { g in
          guard g.sessions[sid]?.state == "open" else { return #"{"type":"live.error","of":"live.segment","seq":\#(seq),"status":409,"error":"This live session has ended"}"# }
          if g.refuseOnce.remove(seq) != nil { return #"{"type":"live.error","of":"live.segment","seq":\#(seq),"status":429,"error":"Too many segments","retryAfterMs":100}"# }
          g.sessions[sid]?.stored.insert(seq)
          return g.acks ? #"{"type":"live.ack","seq":\#(seq),"seqs":[\#(seq)]}"# : nil
        }
        if let r { c.say(r) }
      case "live.end":
        let discard = o["discard"] as? Bool ?? false
        let count = o["count"] as? Int
        if st.withLock({ $0.holdEnds }) { return }
        if count != nil, st.withLock({ $0.old }) { c.say(#"{"type":"live.error","status":400,"error":"live.end: unknown field count"}"#); return }
        let r: [String] = st.withLock { g in
          guard var s = g.sessions[sid] else { return [#"{"type":"live.error","id":"\#(id)","of":"live.end","status":404,"error":"No such live session"}"#] }
          if s.state == "saved" || s.state == "discarded" { return [#"{"type":"live.ended","id":"\#(id)","state":"\#(s.state)","session":\#(view(sid, s))}"#] }
          if !discard, let count, s.stored.count < count {
            return [#"{"type":"live.error","id":"\#(id)","of":"live.end","status":409,"error":"Missing segments","stored":\#(s.stored.count)}"#]
          }
          s.state = discard ? "discarded" : "saved"
          g.sessions[sid] = s
          return [#"{"type":"live.ended","id":"\#(id)","state":"saving","session":\#(view(sid, Session(state: "saving", stored: s.stored)))}"#,
                  #"{"type":"live.ended","id":"\#(id)","state":"\#(s.state)","session":\#(view(sid, s))}"#]
        }
        for x in r { c.say(x) }
      default: break
      }
    }

    func stored(_ sid: String) -> Set<Int> { st.withLock { $0.sessions[sid]?.stored ?? [] } }
    func state(_ sid: String) -> String? { st.withLock { $0.sessions[sid]?.state } }
    func ends() -> [[String: Any]] {
      st.withLock { $0.frames }.compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }.filter { $0["type"] as? String == "live.end" }
    }
  }

  static func seg(_ n: Int) -> LiveSegment { LiveSegment(seq: n, speaker: n % 2 == 0 ? .me : .them, t0: Double(n) * 4, t1: Double(n) * 4 + 3, text: "line \(n) of the call", lang: "en") }

  static func tmp() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("live-journal-\(UUID().uuidString)", isDirectory: true)
  }

  /// A client with short timings: pings every 50 ms, dead after 150 ms, unacked resent after 300 ms.
  static func client(_ gw: Gw, dir: URL? = nil) async -> LiveClient {
    let c = LiveClient(transport: gw, journalDir: dir)
    await c.setBackoff([0.02, 0.05])
    await c.setTimings(pingEvery: 0.05, pongTimeout: 0.15, ioTimeout: 0.3, resendAfter: 0.3)
    return c
  }

  /// The end, in a task that says when it is over (the tests wait for that, not for the clock).
  static func ending(_ client: LiveClient, timeout: Double) -> (Task<LiveSessionInfo?, Error>, Over) {
    let over = Over()
    let t = Task { defer { over.set() }; return try await client.end(discard: false, timeout: timeout) }
    return (t, over)
  }
  final class Over: Sendable {
    private let m = Mutex(false)
    var done: Bool { m.withLock { $0 } }
    func set() { m.withLock { $0 = true } }
  }

  @Test func aGatewayRestartMidCallLosesNoSegment() async throws {
    let gw = Gw()
    let dir = Self.tmp()
    let client = await Self.client(gw, dir: dir)
    let s = try await client.start(lang: "en", app: "Zoom", event: nil)
    for i in 1...5 { await client.send(Self.seg(i)) }
    await until("acked") { await client.unacked.isEmpty }
    gw.goDown()
    // Said while the gateway is away: on disk and waiting.
    for i in 6...10 { await client.send(Self.seg(i)) }
    await until("noticed") { await !client.connected }
    #expect(await client.unacked.map(\.seq) == Array(6...10))
    #expect(LiveJournal.pending(in: dir).count == 1)
    gw.comeUp()
    await until("back and caught up") { let up = await client.connected; let left = await client.unacked; return up && left.isEmpty }
    #expect(gw.stored(s.id) == Set(1...10))
    let ended = try await client.end(discard: false)
    #expect(ended?.state == "saved")
    #expect(gw.ends().last?["count"] as? Int == 10)
    #expect(LiveJournal.pending(in: dir).isEmpty, "the journal goes once the gateway has saved the call")
    await client.close()
  }

  @Test func aSocketThatGoesSilentIsDroppedAndReplaced() async throws {
    let gw = Gw()
    let client = await Self.client(gw)
    let s = try await client.start(lang: "en", app: nil, event: nil)
    await client.send(Self.seg(1))
    await until("acked") { await client.unacked.isEmpty }
    // The gateway is gone, the socket is not: no error, no close, no pong (2026-11-18).
    gw.goSilent()
    await client.send(Self.seg(2))
    await client.send(Self.seg(3))
    await until("a new socket") { gw.conns.withLock { $0.count } >= 2 }
    await until("caught up") { await client.unacked.isEmpty }
    #expect(gw.stored(s.id) == [1, 2, 3])
    #expect(gw.st.withLock { $0.frames }.contains { $0.contains(#""type":"live.resume""#) })
    await client.close()
  }

  @Test func aConnectThatHangsIsGivenUpAndTriedAgain() async throws {
    let gw = Gw()
    let client = await Self.client(gw)
    let s = try await client.start(lang: "en", app: nil, event: nil)
    gw.st.withLock { $0.hangConnects = true }
    gw.goDown()
    gw.comeUp()
    await client.send(Self.seg(1))
    await until("tried more than once") { gw.st.withLock { $0.connects } >= 3 }
    gw.st.withLock { $0.hangConnects = false }
    await until("caught up") { let up = await client.connected; let left = await client.unacked; return up && left.isEmpty }
    #expect(gw.stored(s.id) == [1])
    await client.close()
  }

  @Test func stopWhileTheGatewayIsAwayKeepsTheTranscriptAndSavesItWhenItIsBack() async throws {
    let gw = Gw()
    let dir = Self.tmp()
    let client = await Self.client(gw, dir: dir)
    let s = try await client.start(lang: "en", app: "Meet", event: LiveEventInfo(title: "Pilot"))
    for i in 1...3 { await client.send(Self.seg(i)) }
    await until("acked") { await client.unacked.isEmpty }
    gw.goDown()
    await client.send(Self.seg(4))
    let ending = Task { try await client.end(discard: false) }
    let file = try #require(LiveJournal.pending(in: dir).first)
    await until("the end in the journal") { (try? String(contentsOf: file, encoding: .utf8))?.contains(#""k":"end""#) == true }
    await never("an end sent while a segment is missing there", within: .milliseconds(800)) { !gw.ends().isEmpty }
    let j = try LiveJournal.open(file)
    #expect(j.segments.map(\.seq) == [1, 2, 3, 4])
    #expect(j.ended && !j.discard && j.session == s.id)
    j.release()
    gw.comeUp()
    let ended = try await ending.value
    #expect(ended?.state == "saved")
    #expect(gw.stored(s.id) == [1, 2, 3, 4])
    #expect(LiveJournal.pending(in: dir).isEmpty)
    await client.close()
  }

  @Test func aGatewayMissingSegmentsAtTheEndGetsTheWholeCallAgain() async throws {
    let gw = Gw()
    let client = await Self.client(gw)
    let s = try await client.start(lang: "en", app: nil, event: nil)
    for i in 1...4 { await client.send(Self.seg(i)) }
    await until("acked") { await client.unacked.isEmpty }
    // Acknowledged, then lost (a database restored from a backup, a bug): the count catches it.
    gw.st.withLock { $0.sessions[s.id]?.stored.subtract([2, 3]) }
    let ended = try await client.end(discard: false)
    #expect(ended?.state == "saved")
    #expect(gw.stored(s.id) == [1, 2, 3, 4])
    #expect(gw.ends().count == 2)
    await client.close()
  }

  @Test func aSessionTheGatewayEndedMeanwhileGetsTheWholeCallInANewOne() async throws {
    let gw = Gw()
    let client = await Self.client(gw)
    let first = try await client.start(lang: "en", app: "Zoom", event: nil)
    for i in 1...2 { await client.send(Self.seg(i)) }
    await until("acked") { await client.unacked.isEmpty }
    gw.goDown()
    // Its idle sweep saved what it had while this Mac was away.
    gw.st.withLock { $0.sessions[first.id]?.state = "saved" }
    await client.send(Self.seg(3))
    gw.comeUp()
    await until("moved on") { let id = await client.session?.id; let left = await client.unacked; return id != first.id && left.isEmpty }
    let second = try #require(await client.session?.id)
    #expect(gw.stored(second) == [1, 2, 3], "the new meeting has the whole call")
    let ended = try await client.end(discard: false)
    #expect(ended?.id == second && ended?.state == "saved")
    await client.close()
  }

  @Test func aRecoveredCallDoesNotOpenANewSessionWhileAnotherCallIsLive() async throws {
    let gw = Gw()
    let dir = Self.tmp()
    let client = await Self.client(gw, dir: dir)
    let first = try await client.start(lang: "en", app: nil, event: nil)
    await client.send(Self.seg(1))
    await until("acked") { await client.unacked.isEmpty }
    gw.st.withLock { $0.acks = false }
    await client.send(Self.seg(2))
    await client.close()  // the app quits mid-call
    gw.st.withLock { $0.sessions[first.id]?.state = "discarded"; $0.acks = true }
    let live = Mutex(true)
    let recovery = LiveRecovery()
    await recovery.run(dir: dir, transport: gw, mayStartSession: { live.withLock { $0 } == false })
    await never("a start while a call is live", within: .milliseconds(1500)) { gw.st.withLock { $0.starts } != 1 }
    live.withLock { $0 = false }
    await recovery.settle(timeout: 120)
    #expect(gw.st.withLock { $0.starts } == 2)
    #expect(gw.stored("S2") == [1, 2])
    #expect(gw.state("S2") == "saved")
    #expect(LiveJournal.pending(in: dir).isEmpty)
  }

  @Test func aSegmentTheGatewayRefusedIsSentAgain() async throws {
    let gw = Gw()
    gw.st.withLock { $0.refuseOnce = [2] }
    let client = await Self.client(gw)
    let s = try await client.start(lang: "en", app: nil, event: nil)
    for i in 1...3 { await client.send(Self.seg(i)) }
    await until("all acked") { await client.unacked.isEmpty }
    #expect(gw.stored(s.id) == [1, 2, 3])
    await client.close()
  }

  @Test func aCallCutOffByAQuitIsFinishedByTheNextRun() async throws {
    let gw = Gw()
    let dir = Self.tmp()
    let client = await Self.client(gw, dir: dir)
    let s = try await client.start(lang: "ru", app: "Telegram", event: nil)
    for i in 1...2 { await client.send(Self.seg(i)) }
    await until("acked") { await client.unacked.isEmpty }
    gw.st.withLock { $0.acks = false }
    gw.goDown()
    await client.send(Self.seg(3))
    await client.close()  // quit: never stopped
    #expect(LiveJournal.pending(in: dir).count == 1)
    gw.comeUp()
    gw.st.withLock { $0.acks = true }
    let recovery = LiveRecovery()
    await recovery.run(dir: dir, transport: gw, mayStartSession: { true })
    await recovery.settle(timeout: 120)
    #expect(gw.stored(s.id) == [1, 2, 3])
    #expect(gw.state(s.id) == "saved")
    #expect(gw.ends().last?["count"] as? Int == 3)
    #expect(LiveJournal.pending(in: dir).isEmpty)
  }

  @Test func theEndWaitsUntilEverySegmentIsAcknowledged() async throws {
    let gw = Gw()
    let client = await Self.client(gw)
    let s = try await client.start(lang: "en", app: nil, event: nil)
    gw.st.withLock { $0.acks = false }
    for i in 1...3 { await client.send(Self.seg(i)) }
    let ending = Task { try await client.end(discard: false) }
    await never("an end while stored but not acknowledged (not known to be safe yet)", within: .milliseconds(600)) { !gw.ends().isEmpty }
    gw.st.withLock { $0.acks = true }
    let ended = try await ending.value
    #expect(ended?.state == "saved")
    #expect(gw.stored(s.id) == [1, 2, 3])
    await client.close()
  }

  @Test func aSessionTheGatewayForgotAtTheEndGetsTheWholeCallInANewOne() async throws {
    let gw = Gw()
    let client = await Self.client(gw)
    let first = try await client.start(lang: "en", app: nil, event: nil)
    for i in 1...3 { await client.send(Self.seg(i)) }
    await until("acked") { await client.unacked.isEmpty }
    _ = gw.st.withLock { $0.sessions.removeValue(forKey: first.id) }
    let ended = try await client.end(discard: false, timeout: 10)
    #expect(ended?.state == "saved")
    #expect(ended?.id == "S2")
    #expect(gw.stored("S2") == [1, 2, 3])
    await client.close()
  }

  @Test func aSocketLostWhileTheEndWaitsIsTriedAgainAtOnce() async throws {
    let gw = Gw()
    let client = await Self.client(gw)
    let s = try await client.start(lang: "en", app: nil, event: nil)
    for i in 1...3 { await client.send(Self.seg(i)) }
    await until("acked") { await client.unacked.isEmpty }
    gw.st.withLock { $0.holdEnds = true }
    // The end's own timeout is an hour: an end over within the wait was tried again at once, not after it.
    let (ending, over) = Self.ending(client, timeout: 3600)
    await until("end sent") { !gw.ends().isEmpty }
    gw.goDown()
    gw.st.withLock { $0.holdEnds = false }
    gw.comeUp()
    guard await until("the end tried again at once, not after its own timeout", { over.done }) else {
      ending.cancel(); await client.close(); return
    }
    let ended = try await ending.value
    #expect(ended?.state == "saved")
    #expect(gw.state(s.id) == "saved")
    await client.close()
  }

  @Test func aGatewayFromBeforeCountStillGetsTheEnd() async throws {
    let gw = Gw()
    gw.st.withLock { $0.old = true }
    let client = await Self.client(gw)
    let s = try await client.start(lang: "en", app: nil, event: nil)
    for i in 1...3 { await client.send(Self.seg(i)) }
    let (ending, over) = Self.ending(client, timeout: 3600)
    guard await until("the end answered, not after a timeout (an hour)", { over.done }) else {
      ending.cancel(); await client.close(); return
    }
    let ended = try await ending.value
    #expect(ended?.state == "saved")
    #expect(gw.ends().map { $0["count"] as? Int } == [3, nil])
    #expect(gw.stored(s.id) == [1, 2, 3])
    await client.close()
  }

  @Test func discardForgetsTheCallHereAndThere() async throws {
    let gw = Gw()
    let dir = Self.tmp()
    let client = await Self.client(gw, dir: dir)
    let s = try await client.start(lang: "en", app: nil, event: nil)
    await client.send(Self.seg(1))
    let ended = try await client.end(discard: true)
    #expect(ended?.state == "discarded")
    #expect(gw.ends().last?["count"] == nil)
    #expect(gw.state(s.id) == "discarded")
    #expect(LiveJournal.pending(in: dir).isEmpty)
    await client.close()
  }

  @Test func signedOutStopsTryingAndKeepsTheTranscript() async throws {
    struct Refused: LiveTransport {
      final class C: LiveConnection, @unchecked Sendable {
        let (inbox, cont) = AsyncStream.makeStream(of: String.self)
        func send(_ text: String) async throws {
          let id = (try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])?["id"] as? String ?? ""
          cont.yield(#"{"type":"live.error","id":"\#(id)","of":"live.resume","status":401,"error":"Sign in again"}"#)
        }
        func receive() async throws -> String { for await s in inbox { return s }; throw URLError(.cancelled) }
        func close() { cont.finish() }
      }
      func connect() async throws -> LiveConnection { C() }
    }
    let gw = Gw()
    let dir = Self.tmp()
    let first = await Self.client(gw, dir: dir)
    _ = try await first.start(lang: "en", app: nil, event: nil)
    gw.st.withLock { $0.acks = false }
    await first.send(Self.seg(1))
    await first.close()
    let j = try LiveJournal.open(try #require(LiveJournal.pending(in: dir).first))
    let again = LiveClient(transport: Refused(), restoring: j)
    await again.setBackoff([0.01])
    await #expect(throws: LiveClientError.self) { _ = try await again.recover() }
    await again.close()
    #expect(LiveJournal.pending(in: dir).count == 1, "kept for when he signs in again")
  }

  /// Transcript only on disk: the journal's lines are text and numbers with known keys, the file is private.
  @Test func theJournalHoldsTheTranscriptOnly() throws {
    let allowed: Set<String> = ["k", "session", "lang", "app", "event", "mode", "at", "seg", "discard"]
    #expect(Set(Mirror(reflecting: LiveJournal.Entry(k: "x")).children.compactMap(\.label)) == allowed)
    #expect(Set(Mirror(reflecting: Self.seg(1)).children.compactMap(\.label)) == ["seq", "speaker", "t0", "t1", "text", "lang"])
    let dir = Self.tmp()
    let j = try LiveJournal.create(in: dir, lang: "en", app: "Zoom", event: LiveEventInfo(title: "Pilot", attendees: [LiveAttendee(name: "Ann")]))
    j.setSession("S")
    j.append(Self.seg(1))
    j.append(Self.seg(1))
    j.append(Self.seg(2))
    j.markEnded(discard: false)
    j.release()
    let text = try String(contentsOf: j.url, encoding: .utf8)
    let lines = text.split(separator: "\n")
    #expect(lines.count == 5, "a segment once: \(text)")
    for l in lines {
      let o = try #require(try JSONSerialization.jsonObject(with: Data(l.utf8)) as? [String: Any])
      #expect(Set(o.keys).isSubset(of: allowed), "\(o.keys)")
      #expect(l.range(of: #"audio|pcm|wav|sample|opus|blob|bytes|buffer"#, options: [.regularExpression, .caseInsensitive]) == nil)
    }
    let perms = try FileManager.default.attributesOfItem(atPath: j.url.path)[.posixPermissions] as? Int
    #expect(perms == 0o600)
    // A line cut short by a crash is skipped; the rest reads back.
    try (text + #"{"k":"seg","seg":{"seq":3,"spea"#).write(to: j.url, atomically: true, encoding: .utf8)
    let back = try LiveJournal.open(j.url)
    #expect(back.segments.map(\.seq) == [1, 2] && back.session == "S" && back.ended && back.app == "Zoom" && back.event?.title == "Pilot")
    back.remove()
    #expect(!FileManager.default.fileExists(atPath: j.url.path))
  }
}
