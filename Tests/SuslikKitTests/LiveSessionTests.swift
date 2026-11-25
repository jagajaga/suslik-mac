import Foundation
import Synchronization
import Testing
@testable import SuslikKit

/// The session protocol with the gateway: the exact frames, the answers, and what happens across a reconnect.
@Suite(.serialized) struct LiveSessionTests {
  @Test func framesAreTheDocumentedJSON() {
    #expect(LiveOutFrame.start(id: "s1", lang: "auto", app: "Zoom", event: nil).json() == #"{"app":"Zoom","id":"s1","lang":"auto","type":"live.start"}"#)
    let seg = LiveSegment(seq: 3, speaker: .them, t0: 12.3456, t1: 15.0, text: "Payment upfront.", lang: "en")
    #expect(LiveOutFrame.segment(session: "S", seg).json() == #"{"lang":"en","seq":3,"session":"S","speaker":"them","t0":12.35,"t1":15,"text":"Payment upfront.","type":"live.segment"}"#)
    #expect(LiveOutFrame.ask(id: "q1", session: "S", question: "Сколько?", voice: true).json() == #"{"id":"q1","question":"Сколько?","session":"S","type":"live.ask","via":"voice"}"#)
    #expect(LiveOutFrame.end(id: "e1", session: "S", discard: false).json() == #"{"discard":false,"id":"e1","session":"S","type":"live.end"}"#)
    #expect(LiveOutFrame.end(id: "e2", session: "S", discard: false, count: 40).json() == #"{"count":40,"discard":false,"id":"e2","session":"S","type":"live.end"}"#)
    let ev = LiveEventInfo(title: "Pilot", attendees: [LiveAttendee(name: "Ann", email: "ann@example.com")])
    #expect(LiveOutFrame.start(id: "s", lang: "ru", app: nil, event: ev).json() == #"{"event":{"attendees":[{"email":"ann@example.com","name":"Ann"}],"title":"Pilot"},"id":"s","lang":"ru","type":"live.start"}"#)
    // The gateway's limits are kept on this side too.
    let long = LiveOutFrame.segment(session: "S", LiveSegment(seq: 1, speaker: .me, t0: 1, t1: 0.5, text: String(repeating: "a", count: 3000))).json()
    #expect(long.contains(#""t1":1,"#))
    #expect(long.count < 2200)
  }

  /// feature: live.quick. A quick action is a live.ask with its action; the question is the label the card shows.
  @Test func quickActionsAreAsksWithTheirAction() throws {
    #expect(LiveQuickAction.allCases.map(\.rawValue) == ["questions", "catchup", "summary", "actions"])
    #expect(LiveOutFrame.quick(id: "q2", session: "S", action: .catchup, question: "Catch up (last 1 min)").json()
            == #"{"action":"catchup","id":"q2","question":"Catch up (last 1 min)","session":"S","type":"live.ask","via":"typed"}"#)
    for a in LiveQuickAction.allCases {
      let o = try #require(try JSONSerialization.jsonObject(with: Data(LiveOutFrame.quick(id: "q", session: "S", action: a, question: "Задачи").json().utf8)) as? [String: Any])
      #expect(o["type"] as? String == "live.ask" && o["action"] as? String == a.rawValue && o["question"] as? String == "Задачи" && o["via"] as? String == "typed")
      #expect(Set(o.keys) == ["type", "id", "session", "action", "question", "via"])
    }
    // The gateway's limit on a question holds for a label too.
    #expect(LiveOutFrame.quick(id: "q", session: "S", action: .summary, question: String(repeating: "a", count: 1500)).json().count < 1200)
  }

  @Test func aQuickActionGoesOutOnTheSessionAndIsAnswered() async throws {
    let gw = FakeGateway()
    let client = LiveClient(transport: gw)
    _ = try await client.start(lang: "auto", app: nil, event: nil)
    let qid = try await client.ask(.summary, label: "Итоги на сейчас")
    var answered = false
    for await f in client.frames { if case .answer(qid, "done", _, _, _) = f { answered = true; break } }
    #expect(answered)
    let sent = try #require(gw.sent.withLock { $0 }.last { $0.contains(#""type":"live.ask""#) })
    #expect(sent == #"{"action":"summary","id":"\#(qid)","question":"Итоги на сейчас","session":"S","type":"live.ask","via":"typed"}"#)
    await client.close()
  }

  @Test func incomingFramesDecode() {
    let started = LiveInFrame.decode(#"{"type":"live.started","id":"s1","session":{"id":"S","startedAt":"2026-11-20T10:00:00.000Z","state":"open","lang":"auto","app":"zoom","event":null,"people":[],"lastSeq":0,"meeting":null}}"#)
    guard case .started("s1", let s)? = started else { Issue.record("not started: \(String(describing: started))"); return }
    #expect(s.id == "S" && s.lastSeq == 0 && s.meeting == nil)
    #expect(LiveInFrame.decode(#"{"type":"live.ack","seq":7,"seqs":[5,7]}"#) == .ack(seqs: [5, 7]))
    #expect(LiveInFrame.decode(#"{"type":"live.answer","id":"q1","state":"done","text":"40k [00:05]","quotes":[{"t":5,"speaker":"them","text":"40 thousand"}]}"#)
            == .answer(id: "q1", state: "done", text: "40k [00:05]", quotes: [LiveQuote(t: 5, speaker: .them, text: "40 thousand")], error: nil))
    #expect(LiveInFrame.decode(#"{"type":"live.error","id":"q3","of":"live.ask","status":429,"error":"Too many questions","retryAfterMs":4000}"#)
            == .error(id: "q3", of: "live.ask", status: 429, message: "Too many questions", retryAfterMs: 4000))
    let ctx = LiveInFrame.decode(#"{"type":"live.context","session":"S","event":{"title":"Sync"},"people":[{"name":"Ann","personId":"p_1","brief":"dm ×3"}]}"#)
    #expect(ctx == .context(session: "S", event: LiveEventInfo(title: "Sync"), people: [LivePerson(name: "Ann", personId: "p_1", brief: "dm ×3")]))
    #expect(LiveInFrame.decode(#"{"type":"live.something"}"#) == .unknown("live.something"))
    #expect(LiveInFrame.decode("not json") == nil)
  }

  /// A scripted gateway: answers start/resume/end, acks segments, records every frame it got.
  final class FakeGateway: LiveTransport, @unchecked Sendable {
    let sent = Mutex<[String]>([])
    let conns = Mutex<[Conn]>([])
    let ackSegments = Mutex(true)
    let stored = Mutex<Set<Int>>([])

    final class Conn: LiveConnection, @unchecked Sendable {
      let owner: FakeGateway
      let inbox: AsyncStream<String>
      let cont: AsyncStream<String>.Continuation
      let dead = Mutex(false)
      init(owner: FakeGateway) { self.owner = owner; (inbox, cont) = AsyncStream.makeStream(of: String.self) }
      func send(_ text: String) async throws {
        if dead.withLock({ $0 }) { throw URLError(.networkConnectionLost) }
        owner.sent.withLock { $0.append(text) }
        owner.reply(to: text, on: self)
      }
      func receive() async throws -> String {
        for await s in inbox { return s }
        throw URLError(.networkConnectionLost)
      }
      func close() { drop() }
      func drop() { dead.withLock { $0 = true }; cont.finish() }
    }

    func connect() async throws -> LiveConnection {
      let c = Conn(owner: self)
      conns.withLock { $0.append(c) }
      return c
    }

    func session(_ lastSeq: Int, state: String = "open", meeting: String = "null") -> String {
      #"{"id":"S","startedAt":"2026-11-20T10:00:00.000Z","state":"\#(state)","lang":"auto","people":[],"lastSeq":\#(lastSeq),"meeting":\#(meeting)}"#
    }

    func reply(to text: String, on c: Conn) {
      let o = (try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]) ?? [:]
      let id = o["id"] as? String ?? ""
      switch o["type"] as? String {
      case "live.start": c.cont.yield(#"{"type":"live.started","id":"\#(id)","session":\#(session(0))}"#)
      case "live.resume":
        let last = stored.withLock { $0.max() ?? 0 }
        c.cont.yield(#"{"type":"live.started","id":"\#(id)","session":\#(session(last))}"#)
      case "live.segment":
        let seq = o["seq"] as? Int ?? 0
        stored.withLock { _ = $0.insert(seq) }
        if ackSegments.withLock({ $0 }) { c.cont.yield(#"{"type":"live.ack","seq":\#(seq),"seqs":[\#(seq)]}"#) }
      case "live.end":
        c.cont.yield(#"{"type":"live.ended","id":"\#(id)","state":"saving","session":\#(session(0, state: "saving"))}"#)
        c.cont.yield(#"{"type":"live.ended","id":"\#(id)","state":"saved","session":\#(session(0, state: "saved", meeting: #"{"id":"M1","title":"Pilot","link":"suslik://meeting/M1"}"#))}"#)
      case "live.ask":
        c.cont.yield(#"{"type":"live.answer","id":"\#(id)","state":"done","text":"ok","quotes":[]}"#)
      default: break
      }
    }

    func segmentsSent() -> [Int] {
      sent.withLock { $0 }.compactMap { t -> Int? in
        guard t.contains(#""type":"live.segment""#), let o = try? JSONSerialization.jsonObject(with: Data(t.utf8)) as? [String: Any] else { return nil }
        return o["seq"] as? Int
      }
    }
  }

  func seg(_ n: Int) -> LiveSegment { LiveSegment(seq: n, speaker: n % 2 == 0 ? .me : .them, t0: Double(n), t1: Double(n) + 1, text: "line \(n)") }

  func eventually(_ what: String, _ check: () async -> Bool) async {
    for _ in 0..<200 { if await check() { return }; try? await Task.sleep(for: .milliseconds(10)) }
    Issue.record("never: \(what)")
  }

  @Test func startSendAckAskEnd() async throws {
    let gw = FakeGateway()
    let client = LiveClient(transport: gw)
    let s = try await client.start(lang: "auto", app: "Zoom", event: nil)
    #expect(s.id == "S")
    for i in 1...3 { await client.send(seg(i)) }
    await eventually("all acked") { await client.unacked.isEmpty }
    let qid = try await client.ask("How much?", voice: false)
    var answer: LiveInFrame?
    for await f in client.frames { if case .answer(qid, "done", _, _, _) = f { answer = f; break } }
    #expect(answer != nil)
    let ended = try await client.end(discard: false)
    #expect(ended?.state == "saved")
    #expect(ended?.meeting?.link == "suslik://meeting/M1")
    await client.close()
    #expect(gw.segmentsSent() == [1, 2, 3])
  }

  @Test func afterADroppedConnectionItResumesAndResendsOnlyWhatIsMissing() async throws {
    let gw = FakeGateway()
    let client = LiveClient(transport: gw)
    await client.setBackoff([0.01])
    _ = try await client.start(lang: "en", app: nil, event: nil)
    await client.send(seg(1))
    await client.send(seg(2))
    await eventually("acked") { await client.unacked.isEmpty }
    // The network goes while segment 3 is said (its send fails); 4 comes after the socket is back.
    gw.conns.withLock { $0 }.last?.drop()
    await client.send(seg(3))
    await eventually("reconnected") {
      let up = await client.connected
      return gw.conns.withLock { $0.count } == 2 && up
    }
    await client.send(seg(4))
    await eventually("acked again") { await client.unacked.isEmpty }
    let sent = gw.segmentsSent()
    #expect(sent.filter { $0 == 1 }.count == 1)  // acknowledged before the drop: never sent again
    #expect(sent.contains(3) && sent.contains(4), "sent: \(gw.sent.withLock { $0 })")
    #expect(gw.stored.withLock { $0 } == [1, 2, 3, 4])
    #expect(gw.sent.withLock { $0 }.contains { $0.contains(#""type":"live.resume""#) })
    await client.close()
  }

  @Test func anErrorFrameFailsTheRequestItAnswers() async throws {
    struct Refusing: LiveTransport {
      final class C: LiveConnection, @unchecked Sendable {
        let (inbox, cont) = AsyncStream.makeStream(of: String.self)
        func send(_ text: String) async throws {
          cont.yield(#"{"type":"live.error","id":"s1","of":"live.start","status":429,"error":"At most 30 live sessions a day"}"#)
        }
        func receive() async throws -> String { for await s in inbox { return s }; throw URLError(.cancelled) }
        func close() { cont.finish() }
      }
      func connect() async throws -> LiveConnection { C() }
    }
    let client = LiveClient(transport: Refusing())
    await #expect(throws: LiveClientError(status: 429, message: "At most 30 live sessions a day")) {
      _ = try await client.start(lang: "auto", app: nil, event: nil)
    }
    await client.close()
  }
}
