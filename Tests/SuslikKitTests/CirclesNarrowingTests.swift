import CirclesCore
import Foundation
import Synchronization
import Testing
@testable import SuslikKit

// feature: circles.stop_all
// feature: askers.revoke
// A narrowing (Stop all, a revoke, a switch off) reaches the asker page whatever the gateway does (spec §8.2 "The
// narrowing path"): kept before either path is tried, sent on both, tried again until confirmed, and said to be sent only
// by the path that has it. Every name is invented.

@MainActor @Suite(.serialized) struct CirclesNarrowingTests {
  static let host = DemoCircles.host

  /// The owner's app on [server] with its files in [dir], online and up to date, then its direct path as given.
  static func model(_ server: CirclesServer, _ direct: DirectLog, dir: URL? = nil) async -> CirclesModel {
    let m = CirclesModel(backend: server, device: ApproverDevice(service: "test", demo: true), files: dir, local: LocalWords(lang: "en"))
    m.direct = direct.post
    await m.loadState()
    await m.loadAsks()
    return m
  }
  static func stop(_ m: CirclesModel) -> CirclesModel.NarrowLine? { m.narrowLines.first { $0.title == m.word("stopAll") } }

  // MARK: closed and opened again

  /// Stop all tapped offline, the app closed, opened again while still offline, then the network back: it goes out on both
  /// paths with no other tap, the app saying "Not sent yet" until a path has it and then which one. The store's own loops
  /// do it: this test sends nothing.
  @Test func aStopMadeOfflineGoesOutOnceTheNetworkIsBack() async throws {
    let dir = CirclesSigningTests.folder()
    defer { try? FileManager.default.removeItem(at: dir) }
    let server = CirclesServer(lang: "en"), direct = DirectLog(.later), line = ToolLine(sections: server)
    let device = ApproverDevice(service: "test", demo: true)
    device.pinnedFingerprint = await server.demo.circlesFingerprint()
    func open() -> Store {
      let s = Store(session: Session(server: "https://circles.example.test", token: "t", ownerName: "Alex", botName: "B", serverId: "srv-circles", userId: 1),
                    backend: line, outbox: Outbox(url: nil))
      s.useCircles(dir: dir, device: device, direct: direct.post)
      return s
    }
    let first = open()
    await first.circles.loadState()
    await first.circles.loadLogs()
    server.down()
    await first.circles.stopAll()
    let waiting = CirclesModel.pendingWords["narrow.waiting"]!["en"]!
    #expect(first.circles.narrowLines.map(\.detail) == [waiting] && !first.circles.narrowLines[0].confirmed)
    // the app closes
    first.stop()
    first.circles.queue.close()
    first.circles.narrowings.close()
    let tried = direct.posts.count
    // opened again, still offline: tried, and still said not to be sent
    let again = open()
    #expect(again.circles.narrowLines.map(\.detail) == [waiting], "kept, and shown from the first moment")
    again.start()
    defer { again.stop() }
    #expect(await CirclesSigningTests.until { direct.posts.count > tried }, "tried on the direct path at launch")
    #expect(again.circles.narrowLines.map(\.detail) == [waiting] && !again.circles.queue.isEmpty)
    // the network is back: the live stream connects, and nothing else happens
    server.down(false)
    direct.answer(.confirmed)
    line.say(.hello(connected: true))
    let both = [CirclesModel.pendingWords["narrow.server"]!["en"]!, CirclesModel.pendingWords["narrow.page"]!["en"]!].joined(separator: "\n")
    #expect(await CirclesSigningTests.until { again.circles.narrowLines.first?.detail == both }, "\(again.circles.narrowLines)")
    #expect(again.circles.queue.isEmpty && again.circles.narrowLines.first?.confirmed == true)
    await again.circles.loadLogs()
    #expect(again.circles.ledger.stopAll && again.circles.ledger.records("release", op: "stop.all").count == 1, "once on the chain")
    #expect(Set(direct.posts.filter { $0.op == "stop.all" }.map(\.wire)).count == 1, "the same signed envelope on each try")
  }

  /// Opened again with the network there: both paths are tried at once, before the live stream says anything.
  @Test func whatWaitsGoesOutAtLaunch() async throws {
    let dir = CirclesSigningTests.folder()
    defer { try? FileManager.default.removeItem(at: dir) }
    let server = CirclesServer(lang: "en"), direct = DirectLog(.later)
    let before = await Self.model(server, direct, dir: dir)
    server.down()
    await before.stopAll()
    let card = try #require(before.readyCards.first)
    await before.send(card)
    before.queue.close()
    before.narrowings.close()
    server.down(false)
    direct.answer(.confirmed)
    let device = ApproverDevice(service: "test", demo: true)
    device.pinnedFingerprint = await server.demo.circlesFingerprint()
    let s = Store(session: Session(server: "https://circles.example.test", token: "t", ownerName: "Alex", botName: "B", serverId: "srv-circles", userId: 1),
                  backend: ToolLine(sections: server), outbox: Outbox(url: nil))
    s.useCircles(dir: dir, device: device, direct: direct.post)
    #expect(s.circles.queue.pending.count == 2)
    s.start()
    defer { s.stop() }
    #expect(await CirclesSigningTests.until { s.circles.queue.isEmpty && s.circles.narrowLines.first?.confirmed == true })
    let out = server.writes.suffix(2).map(\.path)
    #expect(out == ["api/v1/circles/changes", "api/v1/asks/decisions"], "Stop all before the decision: \(out)")
  }

  /// A server that failed, or a proxy in front of it, refused nothing: Stop all, a decision and a change stay signed in the
  /// outbox, through a restart too, and the very same envelopes go out on the next try. Only a real refusal ends one.
  @Test(arguments: [408, 429, 500, 501, 502, 503, 504, 520, 524, 530]) func aServersFailureEndsNoSignedWrite(_ status: Int) async throws {
    let dir = CirclesSigningTests.folder()
    defer { try? FileManager.default.removeItem(at: dir) }
    let server = CirclesServer(lang: "en"), m = await Self.model(server, DirectLog(.later), dir: dir)
    server.refuseWrites(GatewayError(status: status, message: "Try later.", body: Data(#"{"error":"Try later.","code":"internal"}"#.utf8)))
    await m.stopAll()
    await m.send(try #require(m.readyCards.first))
    await m.setSetting("digest", ["09:00"])
    let kept = m.queue.pending
    #expect(kept.map(\.kind) == [.narrow, .decide, .change], "\(status): \(kept.map(\.path))")
    #expect(Self.stop(m)?.confirmed == false)
    m.queue.close()
    m.narrowings.close()
    server.refuseWrites(nil)
    let again = await Self.model(server, DirectLog(.later), dir: dir)
    #expect(again.queue.pending == kept)
    let before = server.writes.count
    await again.queue.flush(server)
    #expect(again.queue.isEmpty && server.writes.dropFirst(before).map(\.path) == kept.map(\.path), "\(status)")
    await again.loadLogs()
    #expect(again.ledger.stopAll)
  }

  @Test(arguments: [400, 403, 404, 409, 413, 422]) func aRefusalEndsASignedWrite(_ status: Int) async throws {
    let server = CirclesServer(lang: "en"), m = await Self.model(server, DirectLog(.later))
    server.refuseWrites(GatewayError(status: status, message: "No.", body: Data(#"{"error":"No.","code":"x"}"#.utf8)))
    await m.stopAll()
    #expect(m.queue.isEmpty && m.notice?.text == "No.", "\(status)")
  }

  // MARK: two paths, neither waiting for the other

  /// A gateway that never answers holds nothing back: the asker page has the stop, and the app says it is that one.
  @Test func aHangingGatewayDoesNotHoldAStopBack() async throws {
    let server = CirclesServer(lang: "en"), direct = DirectLog(), m = await Self.model(server, direct)
    server.hang()
    let tap = Task { await m.stopAll() }
    #expect(await CirclesSigningTests.until { Self.stop(m)?.detail == m.word("narrow.page") }, "\(m.narrowLines)")
    #expect(direct.ops() == ["stop.all"] && direct.posts.first?.host == Self.host)
    server.hang(false)
    await tap.value
    #expect(Self.stop(m)?.detail == m.word("narrow.server") + "\n" + m.word("narrow.page"))
  }

  /// Both outboxes hold it before the first post: the app closed in that moment still sends it.
  @Test func itIsKeptBeforeItIsSent() async throws {
    let dir = CirclesSigningTests.folder()
    defer { try? FileManager.default.removeItem(at: dir) }
    let server = CirclesServer(lang: "en"), direct = DirectLog(), m = await Self.model(server, direct, dir: dir)
    let kept = DirectLog()
    direct.onPost {
      for f in ["circles-direct.json", "circles-queue.json"] {
        let d = (try? Data(contentsOf: dir.appendingPathComponent(f))) ?? Data()
        // each file's own envelope is base64 in JSON: decode it as the app does
        let has = f == "circles-queue.json"
          ? ((try? JSONDecoder().decode([SignedWrite].self, from: d)) ?? []).contains { $0.kind == .narrow }
          : String(decoding: d, as: UTF8.self).contains("stop.all")
        if has { Task { _ = await kept.post(f, Data()) } }
      }
    }
    server.hang()
    let tap = Task { await m.stopAll() }
    #expect(await CirclesSigningTests.until { Set(kept.posts.map(\.host)) == ["circles-direct.json", "circles-queue.json"] }, "\(kept.posts.map(\.host))")
    server.hang(false)
    await tap.value
  }

  /// It passes what waits: a stop goes before a decision made earlier, and takes the place of a waiting change to the same
  /// thing, which sent after it would open again what it closed.
  @Test func aNarrowingPassesTheOutbox() async throws {
    let server = CirclesServer(lang: "en"), m = await Self.model(server, DirectLog())
    server.down()
    await m.send(try #require(m.readyCards.first))
    await m.setAuto("tc_WORKAAAA", "availability", on: true)
    await m.setAuto("tc_WORKAAAA", "availability", on: false)
    #expect(m.queue.pending.map(\.kind) == [.decide, .narrow], "switched on, then off: only the off is left")
    await m.stopAll()
    let before = server.writes.count
    server.down(false)
    await m.queue.flush(server)
    #expect(server.writes.dropFirst(before).map(\.path) == ["api/v1/trust-circles/tc_WORKAAAA/auto", "api/v1/circles/changes", "api/v1/asks/decisions"])
  }

  // MARK: which host counts, and the tries

  private func narrowing(_ id: String = "n1", op: String = "stop.all", at: Date = Date()) -> Narrowing {
    Narrowing(id: id, op: op, target: "stop", wire: Data("w".utf8), at: at, gateway: .waiting)
  }

  /// A host named later is asked too, but only the first one this device learned can say the asker page has it: a hijacked
  /// gateway that names its own host gets no "sent" out of it.
  @Test func onlyTheFirstHostCountsAsTheAskerPage() async throws {
    let n = Narrowings(url: nil), direct = DirectLog(.later)
    n.learn("ask.example.net")
    n.learn("evil.example.org")
    for bad in ["evil.example.org:8443", "https://x.example", "a b.example", "nodots", ""] { n.learn(bad) }
    #expect(n.hosts == ["ask.example.net", "evil.example.org"])
    n.add(narrowing())
    direct.answer(.confirmed, from: "evil.example.org")
    await n.drain(direct.post)
    #expect(Set(direct.posts.map(\.host)) == ["ask.example.net", "evil.example.org"] && n.items.first?.direct == false && n.items.first?.confirmed == false)
    direct.answer(.confirmed, from: "ask.example.net")
    await n.drain(direct.post, now: Date().addingTimeInterval(6))
    #expect(n.items.first?.direct == true && direct.posts.map(\.host).filter { $0 == "evil.example.org" }.count == 1, "the one that has it is not asked again")
    for i in 0..<9 { n.learn("h\(i).example.net") }
    #expect(n.hosts.count == Narrowings.maxHosts && n.hosts.first == "ask.example.net")
  }

  /// The placeholder a server names before its asker page has an address never takes the first place, so the real name
  /// counts once it comes; one an older build kept is dropped as the file is read.
  @Test func aPlaceholderHostIsNeverLearned() async throws {
    let n = Narrowings(url: nil)
    for h in ["asker.invalid", "Asker.INVALID", "asker.invalid."] { n.learn(h) }
    #expect(n.hosts.isEmpty)
    n.learn("invalid.example.net")
    #expect(n.hosts == ["invalid.example.net"], "only the last label says it")

    let url = FileManager.default.temporaryDirectory.appendingPathComponent("narrowings-\(UUID().uuidString).json"), direct = DirectLog(.confirmed)
    defer { try? FileManager.default.removeItem(at: url) }
    try Data(#"{"items":[],"hosts":["asker.invalid","ask.example.net"]}"#.utf8).write(to: url)
    let kept = Narrowings(url: url)
    #expect(kept.hosts == ["ask.example.net"])
    kept.add(narrowing())
    await kept.drain(direct.post)
    #expect(direct.posts.map(\.host) == ["ask.example.net"] && kept.items.first?.direct == true)
  }

  /// Tried again after 5 s, then twice as long each time, at most 5 minutes; at once when the network is back.
  @Test func itIsTriedAgainUntilConfirmed() async throws {
    let n = Narrowings(url: nil), direct = DirectLog(.later), t = Date()
    n.learn("ask.example.net")
    n.add(narrowing(at: t))
    var at = t, gaps: [Double] = []
    for _ in 0..<9 {
      await n.drain(direct.post, now: at)
      let next = try #require(n.items.first?.next)
      gaps.append(next.timeIntervalSince(at).rounded())
      let count = direct.posts.count
      await n.drain(direct.post, now: next.addingTimeInterval(-1))
      #expect(direct.posts.count == count, "not before its time")
      at = next
    }
    #expect(gaps == [5, 10, 20, 40, 80, 160, 300, 300, 300])
    direct.answer(.confirmed)
    n.tryNow()
    await n.drain(direct.post, now: at)
    #expect(n.items.first?.direct == true)
  }

  /// The network back while a try from before it still hangs: that try's failure earns no wait, the next goes out at once.
  @Test func aTryHangingWhenTheNetworkComesBackIsTriedAgainAtOnce() async throws {
    let n = Narrowings(url: nil), t = Date(), tries = Mutex(0)
    let (gate, open) = AsyncStream<Void>.makeStream()
    n.learn("ask.example.net")
    n.add(narrowing(at: t))
    let run = Task {
      await n.drain({ _, _ in
        let first = tries.withLock { $0 += 1; return $0 == 1 }
        guard first else { return .confirmed }
        for await _ in gate { break }
        return .later
      }, now: t)
    }
    #expect(await CirclesSigningTests.until { tries.withLock { $0 } == 1 })
    n.tryNow()
    open.yield()
    await run.value
    #expect(tries.withLock { $0 } == 2 && n.items.first?.direct == true, "\(n.items)")
  }

  /// An approver change is taken only within 30 s of its signing: unconfirmed, it is let go after that; a stop never is.
  @Test func onlyAnApproverChangeIsLetGo() async throws {
    let n = Narrowings(url: nil), direct = DirectLog(.later), t = Date()
    n.learn("ask.example.net")
    n.add(narrowing("a", op: "approver.revoke", at: t))
    n.add(narrowing("b", at: t))
    await n.drain(direct.post, now: t.addingTimeInterval(29))
    #expect(n.items.map(\.id) == ["a", "b"])
    await n.drain(direct.post, now: t.addingTimeInterval(31))
    #expect(n.items.map(\.id) == ["b"])
    await n.drain(direct.post, now: t.addingTimeInterval(90 * 86_400))
    #expect(n.items.map(\.id) == ["b"], "as long as it takes")
    n.gateway("b", .confirmed)
    await n.drain(direct.post, now: t.addingTimeInterval(91 * 86_400))
    #expect(n.items.isEmpty, "the gateway has it: not forever")
  }

  /// The asker page has an approver's removal from the chain and refuses its copy (`unknown_key`): once the server has it,
  /// the post is settled when its 30 s are over. No further try, also not when the network is back, and still confirmed.
  @Test func anApproverChangeTheServerHasIsNotPostedForEver() async throws {
    let n = Narrowings(url: nil), direct = DirectLog(.later), t = Date()
    n.learn("ask.example.net")
    n.add(narrowing("a", op: "approver.revoke", at: t))
    n.add(narrowing("b", at: t))
    n.gateway("a", .confirmed)
    n.gateway("b", .confirmed)
    await n.drain(direct.post, now: t.addingTimeInterval(29))
    #expect(direct.ops().count == 2, "within its 30 s it is tried")
    for s in [31.0, 600, 86_400] {
      n.tryNow()
      await n.drain(direct.post, now: t.addingTimeInterval(s))
    }
    #expect(direct.posts.count == 5, "only the stop is still tried")
    let a = try #require(n.items.first { $0.id == "a" })
    #expect(a.confirmed && !a.direct && a.gateway == .confirmed)
  }

  /// desk-gate's answer and nothing else confirms: 202 with a count above zero.
  @Test func onlyDeskGatesAnswerConfirms() {
    func says(_ status: Int, _ body: String) -> DirectAnswer { CirclesDirect.answer(status, Data(body.utf8)) }
    #expect(says(202, #"{"applied": 1}"#) == .confirmed)
    for (s, b) in [(200, #"{"applied": 1}"#), (202, #"{"applied": 0}"#), (202, "{}"), (202, "<html>Sign in</html>"), (204, ""), (422, #"{"applied": 1}"#)] {
      #expect(says(s, b) == .later, "\(s) \(b)")
    }
  }

  /// Without a known host the app says so, and the gateway's path still goes.
  @Test func withNoKnownHostItSaysSo() async throws {
    let server = CirclesServer(lang: "en"), direct = DirectLog()
    let m = CirclesModel(backend: server, device: ApproverDevice(service: "test", demo: true), local: LocalWords(lang: "en"))
    m.direct = direct.post
    await m.loadLogs()
    #expect(m.narrowings.hosts.isEmpty)
    server.down()
    await m.stopAll()
    #expect(m.narrowLines.map(\.detail) == [m.word("narrow.waiting") + "\n" + m.word("narrow.no_page")] && direct.posts.isEmpty)
  }

  /// Signed again (the chains moved on), the new envelope goes out on the direct path too: the old one could be refused
  /// there.
  @Test func aNarrowingSignedAgainGoesOnBothPaths() async throws {
    let server = CirclesServer(lang: "en"), direct = DirectLog(.later), m = await Self.model(server, direct)
    server.down()
    await m.stopAll()
    #expect(await CirclesSigningTests.until { !direct.posts.isEmpty })
    let old = try #require(direct.posts.last?.wire)
    server.down(false)
    server.refuseNext([CirclesTests.headsRefusal(m.ledger.heads)])
    direct.answer(.confirmed)
    await m.queue.flush(server)
    #expect(await CirclesSigningTests.until { m.narrowLines.first?.confirmed == true && m.queue.isEmpty && Self.stop(m)?.detail.contains(m.word("narrow.page")) == true })
    let last = try #require(direct.posts.last { $0.op == "stop.all" }?.wire), sent = try #require(server.bodies("api/v1/circles/changes").last)
    #expect(try last != old && (try Value.parse(json: last))["sig"] == sent["sig"], "the very envelope the gateway took")
  }

  // MARK: the floor (heads.min)

  /// After a change the server took, the floor goes out under the same confirmation, at heads that hold the change; a
  /// gateway that says "done" and leaves it out gets no signature over its older heads.
  @Test func theFloorIsRaisedOnlyOverHisOwnChange() async throws {
    let server = CirclesServer(lang: "en"), direct = DirectLog(), m = await Self.model(server, direct)
    let asked = DirectLog()
    m.device.demoPrompt = { reason in _ = await asked.post(reason, Data()) }
    await m.setOwnerName("Alexa", lang: "en")
    #expect(await CirclesSigningTests.until { direct.ops() == ["heads.min"] }, "\(direct.ops())")
    let body = try #require(try Envelope.Signed(wire: try Value.parse(json: direct.posts[0].wire)).leaves.first?.leaf["body"])
    #expect(body["heads"] == .object(m.ledger.heads.mapValues { .text($0) }) && body["seqs"]?["release"]?.int == Int64(m.ledger.records("release").count))
    #expect(asked.posts.count == 1, "one tap, one prompt")
    #expect(m.narrowLines.isEmpty, "the floor is no row of his")
    server.swallow()
    await m.setOwnerName("Alexandra", lang: "en")
    #expect(m.ledger.ownerName == "Alexa" && direct.ops() == ["heads.min"])
  }

  /// A change that went later, from the outbox, is followed by the floor too, under the confirmation still held; one left
  /// by an earlier run of the app has none, and he is not asked for one.
  @Test func theFloorFollowsAChangeSentLater() async throws {
    let dir = CirclesSigningTests.folder()
    defer { try? FileManager.default.removeItem(at: dir) }
    let server = CirclesServer(lang: "en"), direct = DirectLog(), m = await Self.model(server, direct, dir: dir)
    server.down()
    await m.setOwnerName("Alexa", lang: "en")
    #expect(direct.posts.isEmpty)
    server.down(false)
    await m.queue.flush(server)
    #expect(await CirclesSigningTests.until { direct.ops() == ["heads.min"] })
    server.down()
    await m.setOwnerName("Alexandra", lang: "en")
    m.queue.close()
    server.down(false)
    let asked = DirectLog(), later = await Self.model(server, direct, dir: dir)
    later.device.demoPrompt = { reason in _ = await asked.post(reason, Data()) }
    await later.queue.flush(server)
    #expect(await CirclesSigningTests.until { later.ledger.ownerName == "Alexandra" })
    #expect(asked.posts.isEmpty && direct.ops() == ["heads.min"])
  }
}
