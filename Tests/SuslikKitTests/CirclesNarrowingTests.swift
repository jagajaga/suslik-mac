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

@MainActor @Suite(.serialized, .timeLimit(.minutes(1))) struct CirclesNarrowingTests {
  static let host = DemoCircles.host

  /// The owner's app on [server] with its files in [dir], online and up to date, then its direct path as given.
  static func model(_ server: CirclesServer, _ direct: DirectLog, dir: URL? = nil) async -> CirclesModel {
    let m = CirclesModel(backend: server, device: ApproverDevice(service: "test", demo: true), files: dir, local: LocalWords(lang: "en"))
    m.direct = direct.post
    await m.loadState()
    await m.loadAsks()
    return m
  }
  static func stop(_ m: CirclesModel) -> CirclesModel.NarrowLine? { m.narrowLines.first(where: \.stop) }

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
    let waiting = first.circles.word("narrow.waiting")
    #expect(first.circles.narrowLines.map(\.detail) == [waiting] && !first.circles.narrowLines[0].confirmed)
    // the app closes
    first.stop()
    // the direct path has failed often enough to wait an hour: opening the app shortens that
    while (first.circles.narrowings.items.first?.next ?? .distantFuture) < Date().addingTimeInterval(1800) {
      await first.circles.narrowings.drain(direct.post, now: Date().addingTimeInterval(3600))
      try await Task.sleep(for: .milliseconds(10))  // a try of its own may be under way
    }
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
    // and so does the network coming back: without it the next try would be in an hour
    #expect(await CirclesSigningTests.until {
      if (again.circles.narrowings.items.first?.next ?? .distantFuture) > Date().addingTimeInterval(1800) { return true }
      Task { await again.circles.narrowings.drain(direct.post, now: Date().addingTimeInterval(3600)) }
      return false
    })
    // the network is back: the live stream connects, and nothing else happens
    server.down(false)
    direct.answer(.confirmed)
    line.say(.hello(connected: true))
    let both = [first.circles.word("narrow.server"), first.circles.word("narrow.page")].joined(separator: "\n")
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

  /// The asker page took it and the server refused it: one line says both, never as done, also after a restart, until he
  /// dismisses it.
  @Test func aStopTheServerRefusedIsNotShownAsDone() async throws {
    let dir = CirclesSigningTests.folder()
    defer { try? FileManager.default.removeItem(at: dir) }
    let server = CirclesServer(lang: "ru"), direct = DirectLog(.later), m = await Self.model(server, direct, dir: dir)
    server.refuseWrites(GatewayError(status: 403, message: "No.", body: Data(#"{"error":"No.","code":"x"}"#.utf8)))
    await m.stopAll()
    #expect(Self.stop(m)?.detail == m.word("narrow.waiting") && Self.stop(m)?.refused == false, "neither path has it")
    direct.answer(.confirmed)
    m.sendWaiting(again: true)
    #expect(await CirclesSigningTests.until { Self.stop(m)?.detail == "Страница для спрашивающих получила, но сервер отклонил" }, "\(m.narrowLines)")
    #expect(Self.stop(m)?.confirmed == false && Self.stop(m)?.refused == true)
    m.narrowings.close()
    let kept = Narrowings(url: dir.appendingPathComponent("circles-direct.json"))
    #expect(kept.items.map(\.serverRefused) == [true], "\(kept.items)")
    kept.dismiss(kept.items[0].id)
    #expect(kept.items.isEmpty)
  }

  // MARK: lifted

  nonisolated static let no = GatewayError(status: 403, message: "No.", body: Data(#"{"error":"No.","code":"x"}"#.utf8))

  /// The stops an envelope lifts, and the versions its leaves name.
  private static func lifts(_ body: Value?) -> (stops: [String], versions: [Int64]) {
    let leaves = (body?["leaves"]?.array ?? []).compactMap { $0["leaf"] }
    #expect(leaves.allSatisfy { $0["op"]?.string == "lift.stop" && $0["chain"]?.string == "release" && $0["obj"]?.string == "stop" })
    return (leaves.compactMap { $0["body"]?["stop"]?.string }, leaves.compactMap { $0["base_version"]?.int })
  }

  /// Two stops stand, his own and another device's: while they do, no answer leaves this device, and one tap with one
  /// confirmation lifts both. Cancelled or refused, everything stays stopped.
  @Test func oneTapLiftsEveryStop() async throws {
    let server = CirclesServer(lang: "en"), m = await Self.model(server, DirectLog()), other = await Self.model(server, DirectLog())
    #expect(!m.stopped)
    await m.stopAll()
    await other.loadLogs()
    await other.stopAll()
    await m.loadLogs()
    let standing = m.ledger.standingStops
    #expect(m.stopped && standing.count == 2 && Set(standing).count == 2)
    let card = try #require(m.readyCards.first), before = server.writes.count
    await m.send(card)
    #expect(server.writes.count == before && m.notice?.text == m.word("stop.detail") && m.queue.isEmpty && !m.decidedHere.contains(card.ask), "nothing signed, nothing sent")
    let asked = Mutex(0)
    m.device.demoPrompt = { @Sendable _ in throw ApproverDevice.Failure.cancelled }
    await m.liftStops()
    #expect(m.stopped && server.writes.count == before, "cancelled")
    m.device.demoPrompt = { @Sendable _ in asked.withLock { $0 += 1 } }
    server.refuseNext([Self.no])
    await m.liftStops()
    #expect(m.stopped && m.ledger.standingStops == standing && m.notice?.text == "No.", "refused")
    asked.withLock { $0 = 0 }
    await m.liftStops()
    let sent = Self.lifts(server.bodies("api/v1/circles/changes").last)
    #expect(sent.stops == standing && sent.versions == [2, 3] && asked.withLock { $0 } == 1, "\(sent)")
    #expect(!m.stopped && m.ledger.standingStops.isEmpty && m.narrowLines.isEmpty, "\(m.narrowLines)")
    await m.send(card)
    #expect(m.cards.first { $0.ask == card.ask }?.hasAnswer == true, "and answers go again")
  }

  /// Sent at once or not at all: with the server down, a lift is not kept in the outbox to go later (it would open what
  /// he thinks is stopped), and everything stays stopped.
  @Test func aLiftNeverWaitsInTheOutbox() async throws {
    let server = CirclesServer(lang: "en"), m = await Self.model(server, DirectLog())
    await m.stopAll()
    #expect(await CirclesSigningTests.until { Self.stop(m)?.confirmed == true && m.queue.isEmpty })
    await m.loadLogs()
    let standing = m.ledger.standingStops
    #expect(m.stopped && standing.count == 1)
    server.down()
    await m.liftStops()
    let tried = server.writes.count   // the one try, which the server never took
    #expect(m.stopped && m.queue.isEmpty && m.queue.pending.isEmpty, "nothing waits to go")
    server.down(false)
    await m.queue.flush(server)
    await m.loadLogs()
    #expect(m.stopped && m.ledger.standingStops == standing && server.writes.count == tried, "and nothing went later")
  }

  /// Two taps are one row: it says what he pressed until a path has it, then how things stand. "Discard" and "Done" mean
  /// both.
  @Test func twoStopsAreOneRow() async throws {
    let server = CirclesServer(lang: "en"), m = await Self.model(server, DirectLog(.later))
    server.down()
    await m.stopAll()
    await m.stopAll()
    #expect(await CirclesSigningTests.until { m.narrowings.items.count == 2 && m.queue.pending.count == 2 })
    let waits = try #require(Self.stop(m))
    #expect(m.narrowLines.count == 1 && waits.title == m.word("stopAll") && waits.detail == m.word("narrow.waiting") && !m.stopped)
    m.discard(waits)
    #expect(m.narrowLines.isEmpty && m.queue.isEmpty && m.narrowings.items.isEmpty)
    server.down(false)
    await m.stopAll()
    await m.stopAll()
    #expect(await CirclesSigningTests.until { Self.stop(m)?.confirmed == true && m.queue.isEmpty })
    let on = try #require(Self.stop(m))
    #expect(m.narrowLines.count == 1 && on.title == "All answers are stopped" && on.detail == m.word("narrow.server") && m.stopped)
    m.dismiss(on)
    #expect(m.narrowLines.isEmpty && m.stopped, "the card that lifts them stays")
  }

  /// One lifted by another app leaves the other standing.
  @Test func theOlderStopStillHolds() async throws {
    let server = CirclesServer(lang: "en"), m = await Self.model(server, DirectLog())
    await m.stopAll()
    await m.stopAll()
    let standing = m.ledger.standingStops, newest = try #require(standing.last)
    #expect(standing.count == 2)
    await m.signedWrite(op: "lift.stop", leaves: [m.leaf("release", "lift.stop", "stop", ["stop": .text(newest)])], path: "api/v1/circles/changes", target: "stop", reason: "")
    #expect(m.ledger.standingStops == [standing[0]] && m.stopped)
  }

  /// The asker page took the stop and the server refused it: no record of it is on the chain, and the page holds it all
  /// the same. It is lifted by its leaf, also after a restart.
  @Test func aStopOnlyTheAskerPageHasIsLifted() async throws {
    let dir = CirclesSigningTests.folder()
    defer { try? FileManager.default.removeItem(at: dir) }
    let server = CirclesServer(lang: "en"), direct = DirectLog(), first = await Self.model(server, direct, dir: dir)
    server.refuseWrites(Self.no)
    await first.stopAll()
    #expect(await CirclesSigningTests.until { Self.stop(first)?.refused == true })
    let wire = try #require(direct.posts.first { $0.op == "stop.all" }?.wire)
    let leaf = try #require(try Envelope.Signed(wire: Value.parse(json: wire)).leaves.first?.leaf)
    #expect(first.stopped && !first.ledger.stopAll)
    first.narrowings.dismiss(try #require(Self.stop(first)?.id))
    first.queue.close()
    first.narrowings.close()
    server.refuseWrites(nil)
    let m = await Self.model(server, DirectLog(), dir: dir)
    #expect(m.stopped, "kept, though he dismissed its row")
    await m.liftStops()
    #expect(Self.lifts(server.bodies("api/v1/circles/changes").last).stops == [Bytes.hex(try Envelope.leafHash(leaf))])
    #expect(!m.stopped)
  }

  /// A stop the server does not have yet is not lifted: it would stop everything again once it arrives. Once there it is
  /// one stop, named by its record alone.
  @Test func aStopOnItsWayIsNotLifted() async throws {
    let server = CirclesServer(lang: "en"), m = await Self.model(server, DirectLog())
    server.down()
    await m.stopAll()
    #expect(await CirclesSigningTests.until { !m.narrowings.stops.isEmpty })
    server.down(false)
    let before = server.writes.count
    #expect(m.stopsToLift.isEmpty)
    await m.liftStops()
    #expect(server.writes.count == before)
    await m.queue.flush(server)
    await m.loadLogs()
    #expect(m.stopsToLift == m.ledger.standingStops && m.stopsToLift.count == 1)
    // nor is a lift of anything that isn't a stop ever signed
    await #expect(throws: ApproverDevice.Failure.unshown("grant.unshown")) {
      _ = try await m.sign(op: "lift.stop", leaves: [m.leaf("release", "lift.stop", "stop", ["stop": .text(String(repeating: "0", count: 64))])], reason: "")
    }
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

  /// A write the server does not answer holds a narrowing back for `passAfter` at most: then it is sent beside it. The
  /// hanging one is not sent again meanwhile, and what is no narrowing waits behind it.
  @Test func aNarrowingPassesAWriteThatHangs() async throws {
    let server = CirclesServer(lang: "en"), m = await Self.model(server, DirectLog(.later)), start = server.writes.count
    #expect(m.queue.passAfter == .seconds(8))
    m.queue.passAfter = .milliseconds(100)
    server.hang(at: "api/v1/asks/decisions")
    let cards = m.readyCards
    let first = Task { await m.send(cards[0]) }
    #expect(await CirclesSigningTests.until { server.writes.count == start + 1 })
    let second = Task { await m.send(cards[1]) }
    let stop = Task { await m.stopAll() }
    #expect(await CirclesSigningTests.until { Self.stop(m)?.detail == m.word("narrow.server") }, "\(m.narrowLines)")
    #expect(server.writes.dropFirst(start).map(\.path) == ["api/v1/asks/decisions", "api/v1/circles/changes"])
    server.hang(at: nil)
    for t in [first, second, stop] { await t.value }
    #expect(m.queue.isEmpty)
    #expect(server.writes.dropFirst(start).map(\.path).filter { $0 == "api/v1/asks/decisions" }.count == 2, "each decision once")
  }

  /// A narrowing the server does not answer is not sent again by the one that passes it: each goes once.
  @Test func aHangingNarrowingIsNotSentAgainByTheOneThatPassesIt() async throws {
    let server = CirclesServer(lang: "en"), m = await Self.model(server, DirectLog(.later))
    await m.setAuto("tc_WORKAAAA", "availability", on: true)
    m.queue.passAfter = .milliseconds(100)
    let start = server.writes.count
    server.hang(at: Self.auto)
    let off = Task { await m.setAuto("tc_WORKAAAA", "availability", on: false) }
    #expect(await CirclesSigningTests.until { server.writes.count == start + 1 })
    let stop = Task { await m.stopAll() }
    #expect(await CirclesSigningTests.until { server.writes.dropFirst(start).contains { $0.path == "api/v1/circles/changes" } }, "the stop passes")
    #expect(server.writes.dropFirst(start).filter { $0.path == Self.auto }.count == 1, "\(server.writes.dropFirst(start).map(\.path))")
    server.hang(at: nil)
    await off.value
    await stop.value
    #expect(await CirclesSigningTests.until { m.queue.isEmpty })
    #expect(server.writes.dropFirst(start).filter { $0.path == Self.auto }.count == 1, "the off went once")
  }

  /// Switched on, then off before its answer: the "on" may have arrived, so a row says he took it back, until the server
  /// answers the "off" or the "on" itself, also after a restart. One that certainly never arrived leaves no row.
  @Test func anOnThatMayHaveArrivedIsSaidToBeTakenBack() async throws {
    let lost = GatewayError(status: 0, message: "lost", urlCode: .networkConnectionLost), off = GatewayError(status: 0, message: "offline", urlCode: .notConnectedToInternet)
    for (first, shown) in [(lost, true), (GatewayError.timedOut(after: 30), true), (GatewayError(status: 503, message: "x"), true),
                           (off, false), (GatewayError(status: 401, message: "x"), false), (GatewayError(status: 429, message: "x"), false)] {
      let dir = CirclesSigningTests.folder()
      defer { try? FileManager.default.removeItem(at: dir) }
      let server = CirclesServer(lang: "en"), m = await Self.model(server, DirectLog(.later), dir: dir)
      server.refuseNext([first, off])
      await m.setAuto("tc_WORKAAAA", "availability", on: true)
      await m.setAuto("tc_WORKAAAA", "availability", on: false)
      #expect(m.waitingLines.filter(\.takenBack).map(\.detail) == (shown ? ["Taken back. It may have reached your server first."] : []), "\(first)")
      let reopened = SignedQueue(url: dir.appendingPathComponent("circles-queue.json"))
      #expect(reopened.takenBack.count == (shown ? 1 : 0), "kept on disk")
      #expect(reopened.pending.map(\.kind) == [.narrow], "after a restart only the off waits: what he took back is never sent again")
      #expect(m.queue.pending.map(\.kind) == [.narrow], "never sent again")
      await m.queue.flush(server)
      #expect(m.queue.takenBack.isEmpty && m.queue.isEmpty, "the server answered the off")
    }
  }

  /// Taken back while it is still out: its late answer ends the row; taken, the log shows it.
  @Test func aLateAnswerEndsTheTakenBackRow() async throws {
    let server = CirclesServer(lang: "en"), m = await Self.model(server, DirectLog(.later)), start = server.writes.count
    server.hang(at: Self.auto)
    let on = Task { await m.setAuto("tc_WORKAAAA", "availability", on: true) }
    #expect(await CirclesSigningTests.until { server.writes.count == start + 1 })
    let off = Task { await m.setAuto("tc_WORKAAAA", "availability", on: false) }
    #expect(await CirclesSigningTests.until { m.waitingLines.contains(where: \.takenBack) }, "\(m.waitingLines)")
    server.hang(at: nil)
    await on.value
    await off.value
    #expect(await CirclesSigningTests.until { m.queue.takenBack.isEmpty && m.queue.isEmpty })
    await m.loadLogs()
    #expect(!m.ledger.autoOn("tc_WORKAAAA", "availability"), "his last word")
  }

  /// Signed again after `stale`: a host that took the first envelope is not asked to hold a second one.
  @Test func anAskerPageThatHasItGetsNoSecondOne() {
    let n = Narrowings(url: nil)
    n.learn("ask.example.net")
    var it = narrowing()
    it.took = ["ask.example.net"]
    it.direct = true
    n.add(it)
    n.resigned("n1", as: "n2", wire: Data("again".utf8))
    #expect(n.items.map(\.id) == ["n2"] && n.items[0].took == ["ask.example.net"] && n.items[0].gateway == .waiting)
  }

  // MARK: switched off over a state it did not see

  nonisolated static let stale = GatewayError(status: 409, message: "Read the logs again.", body: Data(#"{"error":"Read the logs again.","code":"stale"}"#.utf8))
  static let auto = "api/v1/trust-circles/tc_WORKAAAA/auto"

  /// Switched on by another of his devices, then off here: the off names the version before the on, and the server refuses it. It is
  /// signed again once over the log's own version, under the same confirmation; a second refusal stays on the screen.
  @Test func aSwitchOffTheServerCallsStaleIsSignedAgainOnce() async throws {
    for twice in [false, true] {
      let server = CirclesServer(lang: "en"), m = await Self.model(server, DirectLog(.later)), other = await Self.model(server, DirectLog(.later))
      await other.setAuto("tc_WORKAAAA", "availability", on: true)
      let asked = Mutex(0)
      m.device.demoPrompt = { @Sendable _ in asked.withLock { $0 += 1 } }
      // once: the demo server's own refusal, as desk-core makes it
      if twice { server.refuseNext([Self.stale, Self.stale]) }
      await m.setAuto("tc_WORKAAAA", "availability", on: false)
      #expect(await CirclesSigningTests.until { server.bodies(Self.auto).count == 3 && (twice ? m.notice?.text == "Read the logs again." : m.narrowLines.first?.confirmed == true) },
              "\(server.bodies(Self.auto).count) \(m.narrowLines) \(m.notice?.text ?? "")")
      let leaves = server.bodies(Self.auto).compactMap { $0["leaves"]?.array?.first?["leaf"] }
      #expect(leaves.map { $0["base_version"]?.int } == [0, 0, 1] && leaves.map { $0["body"]?["on"]?.bool } == [true, false, false])
      #expect(asked.withLock { $0 } == 1, "one confirmation")
      await m.loadLogs()
      #expect(m.ledger.autoOn("tc_WORKAAAA", "availability") == twice)
      #expect(m.narrowLines.first?.confirmed == !twice && m.queue.isEmpty)
    }
  }

  /// Signed again once only: refused as stale a second time because another device changed it again meanwhile, the
  /// off stays refused and is not signed a third time over the newer state.
  @Test func aSecondStaleRefusalIsNotSignedAgain() async throws {
    let server = CirclesServer(lang: "en"), m = await Self.model(server, DirectLog(.later)), other = await Self.model(server, DirectLog(.later))
    await other.setAuto("tc_WORKAAAA", "availability", on: true)
    let seen = Mutex(0), auto = Self.auto
    // m's second off arrives just after the other device switched it off and on again
    server.onWrite { path in
      guard path == auto, seen.withLock({ $0 += 1; return $0 }) == 2 else { return }
      await other.setAuto("tc_WORKAAAA", "availability", on: false)
      await other.setAuto("tc_WORKAAAA", "availability", on: true)
    }
    await m.setAuto("tc_WORKAAAA", "availability", on: false)
    #expect(await CirclesSigningTests.until { m.notice?.bad == true && m.queue.isEmpty }, "\(m.narrowLines) \(m.notice?.text ?? "")")
    server.onWrite(nil)
    let offs = server.bodies(Self.auto).compactMap { $0["leaves"]?.array?.first?["leaf"]?["body"]?["on"]?.bool }
    #expect(offs == [true, false, false, false, true], "m's two offs and the other's off and on, no third of m's: \(offs)")
    await m.loadLogs()
    #expect(m.ledger.autoOn("tc_WORKAAAA", "availability"), "the other device's last word stands")
  }

  /// Refused as stale because the server has this very "off" already: done, and nothing is signed. With nothing newer in
  /// the log, another signature would only be refused again: none is made.
  @Test func aStaleOffIsNotSignedInVain() async throws {
    let server = CirclesServer(lang: "en"), m = await Self.model(server, DirectLog(.later))
    server.loseAnswers(1)
    await m.setAuto("tc_WORKAAAA", "availability", on: false)
    #expect(m.queue.pending.count == 1)
    server.refuseNext([Self.stale])
    await m.queue.flush(server)
    #expect(await CirclesSigningTests.until { m.narrowLines.first?.confirmed == true }, "\(m.narrowLines)")
    #expect(server.bodies(Self.auto).count == 2)

    let other = CirclesServer(lang: "en"), n = await Self.model(other, DirectLog(.later))
    other.refuseNext([Self.stale])
    await n.setAuto("tc_WORKAAAA", "availability", on: false)
    #expect(await CirclesSigningTests.until { n.notice?.text == "Read the logs again." })
    #expect(other.bodies(Self.auto).count == 1 && n.narrowLines.first?.confirmed == false)
  }

  /// Only what means the same over any state is signed again: never an "on", a lifted suspension or a policy.
  @Test func onlyWhatClosesIsSignedAgainOverANewerState() {
    func one(_ op: String, _ body: Value) -> Bool { CirclesModel.restates([Envelope.changeLeaf(chain: "release", op: op, obj: "x", baseVersion: 0, body: body)]) }
    #expect(one("stop.all", [:]) && one("asker.revoke", ["asker": "as_A"]) && one("auto_switch.set", ["on": false]) && one("asker.suspend", ["on": true]))
    #expect(!one("auto_switch.set", ["on": true]) && !one("asker.suspend", ["on": false]) && !one("policy.set", [:]) && !one("policy.widen", ["void": true]))
    #expect(!CirclesModel.restates([]))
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
    #expect(try last != old && (Value.parse(json: last))["sig"] == sent["sig"], "the very envelope the gateway took")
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
