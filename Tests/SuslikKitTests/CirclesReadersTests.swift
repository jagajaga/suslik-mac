import CirclesCore
import Foundation
import Synchronization
import Testing
@testable import SuslikKit

// feature: logs.verify
// The parts of the server that read his signed changes, and what the screens say of one that is behind; and the first
// set-up on a device whose clock is off. Every name is invented.

@MainActor @Suite(.serialized) struct CirclesReadersTests {
  /// Everything level: nothing is said, and there is nothing to look at again.
  @Test func levelReadersAreQuiet() async throws {
    let m = await circlesModel()
    #expect(m.state?["readers"]?.array?.count == 4)
    #expect(m.lateReaders.isEmpty && m.readersDue == nil)
  }

  /// The demo's two: the asker page's mark lacks a change, the calendar signer waits for his signature; the answer that
  /// waits for the asker page says so.
  @Test func aReaderBehindAndOneThatWaitsAreSaid() async throws {
    let m = await circlesModel(CirclesServer(lang: "en", behind: true))
    #expect(m.lateReaders.map(\.id) == ["desk-gate", "day-signer"] && m.lateReaders[0].why == .behind)
    #expect(m.lateLine(m.lateReaders[0]).title == "Your change has not reached the asker page")
    let waits = m.lateLine(m.lateReaders[1])
    // there is nothing to sign it with here: the banner says what it means for him, never that a signature is waited for
    let since = try #require(m.state?["readers"]?.array?.first { $0["reader"]?.string == "day-signer" }?["since"]?.int)
    #expect(waits.title == "The calendar check" && waits.text == "Waiting since \(m.moment(since)). Answers that need it stay here until it goes on. Nothing is lost.")
    #expect(!m.lateReaders.contains { (m.lateLine($0).text ?? "").contains("signature") })
    #expect(m.lateLine(LateReader(id: "day-signer", name: "the calendar check", why: .waits(since: nil))).text == m.word("reader.waits"), "no time given, none said")
    let marco = try #require(m.cards.first { $0.person == "pe_MARCOAAA" })
    #expect(marco.answerWaits && marco.decided.flatMap { AskCard.decidedLine($0) } == "Waiting for the answer page")
  }

  /// A change takes a reader a moment: it is behind only once its own time is over, the next mark ends that, and an old
  /// change sent late counts from when it was sent.
  @Test func aChangeHasItsTimeToArrive() async throws {
    let server = CirclesServer(), m = await circlesModel(server)
    let old = try #require(m.readerMarks["desk-gate"])
    let clock = Mutex(m.now())
    m.now = { clock.withLock { $0 } }
    await m.stopAll()
    let sent = m.changeTakenAt
    #expect(sent > 0 && m.lateReaders.isEmpty && m.readersDue == nil, "the demo's readers read it at once")
    m.keepMarks([old])
    #expect(m.lateReaders.isEmpty && m.readersDue == sent + 60_000)
    clock.withLock { $0 = sent + 59_999 }
    m.lookAtReaders()
    #expect(m.lateReaders.isEmpty)
    clock.withLock { $0 = sent + 60_000 }
    m.lookAtReaders()
    #expect(m.lateReaders == [LateReader(id: "desk-gate", name: m.lateReaders.first?.name ?? "", why: .behind)] && m.readersDue == sent + 90_000)
    // an old change taken later counts from when the server took it, not from when it was signed
    m.changeTakenAt = sent + 120_000
    clock.withLock { $0 = sent + 120_000 }
    m.keepMarks([old])
    #expect(m.lateReaders.isEmpty && m.readersDue == sent + 180_000)
    await m.loadLogs()
    #expect(m.lateReaders.isEmpty && m.readersDue == nil, "the logs brought its newest mark")
  }

  /// Only a mark that verifies, with the heads the chains had there, shows that something was read; a mark that names
  /// fewer chains is judged on those; one ahead of this device is no one's fault.
  @Test func aMarkProvesOnlyWhatItSigns() async throws {
    let server = CirclesServer(), m = await circlesModel(server), demo = await server.demo.account.circles
    let good = try #require(m.readerMarks["desk-gate"]), o = try #require(good["obj"])
    func mark(_ change: (Value) -> Value) -> Value { demo.signed("desk-gate", "mark", change(o)) }
    #expect(m.behind(good, by: "desk-gate") == nil)
    #expect(m.behind(good.setting("sig", .text(String(repeating: "A", count: 86))), by: "desk-gate") != nil, "another signature")
    #expect(m.behind(demo.signed("desk-export", "mark", o), by: "desk-gate") != nil, "another reader's")
    let heads = try #require(o["heads"]?.object), seqs = try #require(o["seqs"]?.object)
    #expect(m.behind(mark { $0.setting("heads", .object(heads.merging(["release": .text(String(repeating: "0", count: 64))]) { $1 })) }, by: "desk-gate") != nil, "other heads")
    #expect(m.behind(mark { $0.setting("seqs", .object(seqs.filter { $0.key != "changes" })).setting("heads", .object(heads.filter { $0.key != "changes" })) }, by: "desk-gate") == nil)
    #expect(m.behind(mark { $0.setting("seqs", .object(seqs.mapValues { .int(($0.int ?? 0) + 1) })) }, by: "desk-gate") == nil, "ahead")
  }

  /// A reader with no mark, or one whose mark never gets old, is no alarm; one that never started is said with
  /// desk-core's own words.
  @Test func whatIsNoAlarmAndWhatIs() async throws {
    let server = CirclesServer(lang: "en", behind: true), m = await circlesModel(server)
    let old = try #require(m.readerMarks["desk-gate"])
    func say(_ r: Value) { m.state = m.state!.setting("readers", [r]); m.readerMarks = ["desk-gate": old]; m.lookAtReaders() }
    say(["reader": "desk-gate", "name": "the answer page", "state": "ok", "late_after_s": .null])
    #expect(m.lateReaders.isEmpty && m.readersDue == nil)
    say(["reader": "draft-check", "name": "the check of your own words", "state": "ok", "late_after_s": 60])
    #expect(m.lateReaders.isEmpty, "no mark yet")
    say(["reader": "keyring", "name": "the key store", "state": "not_started", "why": "It hasn't read your signed changes yet."])
    #expect(m.lateReaders == [LateReader(id: "keyring", name: "the key store", why: .said("It hasn't read your signed changes yet."))])
  }

  /// A reader that looks again by itself is said as no fault, and the state is read again after it did; a scheduled job is
  /// said only when it failed, is late or never ran, and never twice beside its reader.
  @Test func oneThatLooksAgainIsNoFault() async throws {
    let m = await circlesModel(CirclesServer(lang: "en")), at = m.now() + 90_000
    let state = try #require(m.state)
    m.state = (state.setting("readers", [["reader": "day-signer", "name": "the calendar check", "state": "again", "since": .null, "again_at": .int(at),
                                          "why": "It looks again in a moment."]]).setting("jobs", []))
    m.lookAtReaders()
    #expect(m.lateReaders == [LateReader(id: "day-signer", name: "the calendar check", why: .again("It looks again in a moment."))])
    #expect(m.lateReaders.allSatisfy { !$0.isFault } && m.readersDue == at + 5_000)
    let line = m.lateLine(m.lateReaders[0])
    #expect(line.title == "The calendar check" && line.text == "It looks again in a moment.")
    func job(_ id: String, _ state: String) -> Value { ["job": .text(id), "name": .text("the \(id) job"), "state": .text(state), "line": .text("\(state).")] }
    let jobs: [Value] = [job("a", "ok"), job("b", "idle"), job("c", "waiting"), job("d", "failed"), job("e", "late"), job("f", "never"), job("g", "new"), job("day-signer", "failed")]
    m.state = state.setting("readers", [["reader": "day-signer", "name": "the calendar check", "state": "refused", "why": "It refuses them."]]).setting("jobs", .array(jobs))
    m.lookAtReaders()
    #expect(m.lateReaders.map(\.id) == ["day-signer", "d", "e", "f", "g"] && m.lateReaders.allSatisfy(\.isFault))
    #expect(m.lateLine(m.lateReaders[1]).text == "failed.")
  }

  /// A code this app doesn't know yet: the line says what he can do, never an empty one, nor that Suslik can't answer such
  /// questions; and his own answer and the polite no stay.
  @Test func anUnknownCodeLeavesHimHisOwnAnswer() async throws {
    for lang in ["en", "ru"] {
      let w = LocalWords(lang: lang)
      #expect(w.reason("from_tomorrow", person: "Dana") == w("ready.no_draft") && w.ready("from_tomorrow", person: "Dana") == w("ready.no_draft") && !w("ready.no_draft").isEmpty)
      #expect(w.reason("other", person: "Dana") == w("reason.other") && w.reason("other", person: "Dana") != w("ready.no_draft"))
    }
    let server = CirclesServer(lang: "en"), demo = await server.demo.account.circles, dana = "ak_DEMO0AAAAAAAAAAA"
    server.tamper { d in
      guard let v = try? Value.parse(json: d), let cards = v["cards"]?.array else { return d }
      return v.setting("cards", .array(cards.map { c in
        guard let o = c["card"]?["obj"], o["ask"]?.string == dana, let parts = o["parts"]?.array else { return c }
        let none = parts.map { $0.setting("status", "no_draft").setting("reason", "from_tomorrow").setting("rows", []).setting("quotes", []) }
        let o2 = o.setting("parts", .array(none)).setting("body", .null).setting("ready", false).setting("ready_reason", "from_tomorrow")
        return c.setting("card", demo.signed("desk-core", "card", o2)).setting("card_sha256", .text((try? Bytes.dhash(o2)) ?? ""))
      })).jsonData
    }
    let m = await circlesModel(server), c = try #require(m.cards.first { $0.ask == dana })
    #expect(c.verified && !c.ready && m.waitingCards.contains { $0.ask == dana } && !m.readyLine(c).isEmpty, "\(c.check)")
    let own = OwnAnswer(m, card: c, sentence: false)
    own.every = .milliseconds(1)
    own.text = "Tuesday suits me."
    _ = await own.act()
    #expect(own.canAct && own.verdict?.cls == "proceed")
    #expect(await own.act(), "\(own.notSent ?? "")")
  }

  /// What an undecided card waits for: the reader desk-core names, or his name, for as long as the chains here lack it.
  @Test func aCardSaysWhatItWaitsFor() async throws {
    let server = CirclesServer(lang: "en", needsSigned: false)
    func add(_ extra: [String: Value]) {
      server.tamper { d in
        guard let v = try? Value.parse(json: d), let cards = v["cards"]?.array else { return d }
        return v.setting("cards", .array(cards.map { c in extra.reduce(c) { $0.setting($1.key, $1.value) } })).jsonData
      }
    }
    add(["unset": ["owner_name"], "waits_for": [], "waits_line": "Not set: no answer is drafted until you give one"])
    let m = await circlesModel(server), c = try #require(m.cards.first)
    #expect(c.verified && m.waitsLine(c) == "\(m.word("displayName")). Not set: no answer is drafted until you give one")
    #expect(await m.setAnswerNeeds(name: "Alex"))
    #expect(m.waitsLine(c) == nil, "signed since")
    add(["unset": [], "waits_for": ["day-signer"], "waits_line": "Waiting for the calendar check"])
    await m.loadAsks()
    let sent = try #require(m.cards.first)
    #expect(m.waitsLine(sent) == "Waiting for the calendar check")
    add(["unset": [], "waits_for": [], "waits_line": .null])
    await m.loadAsks()
    let after = try #require(m.cards.first)
    #expect(m.waitsLine(after) == nil)
  }

  /// "Urgent" is signed in one change with the circle's name: with no name to show, the row is off and says what comes first.
  @Test func urgentWaitsForTheCirclesName() throws {
    let src = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("Sources/SuslikUI/CirclesViews.swift"), encoding: .utf8)
    #expect(src.contains(#"Toggle(model.word("urgent"), isOn: $draft.urgent).disabled(nameless)"#) && src.contains(#"Text(model.word("circle.nameFirst"))"#))
  }

  // MARK: the first set-up, on a device whose clock is off

  /// A server whose clock is not this device's: it refuses [refusals] bundles with its own time, then takes one.
  final class ClockServer: SectionsBackend, @unchecked Sendable {
    let demo = DemoCircles(lang: "en"), secret = Data(repeating: 7, count: 16), time: Int64 = 1_800_000_000_000
    private let state: Mutex<(left: Int, bundles: [Value])>
    init(refusals: Int) { state = Mutex((refusals, [])) }
    var bundles: [Value] { state.withLock { $0.bundles } }
    func sectionsData(_ method: String, _ path: String, query: [URLQueryItem], body: Data?) async throws -> Data {
      guard path == "api/v1/circles/genesis" else { throw GatewayError(status: 404, message: "Not found") }
      guard method == "POST", let b = body.flatMap({ try? Value.parse(json: $0) }) else {
        let pubs = demo.keys.mapValues { Value.text(Keys.pub($0.publicKey)) }
        return Value.object(["form": 2, "components": .object(pubs), "tofu_secret": .text(Bytes.b64u(secret)), "session": "s"]).jsonData
      }
      let refuse = state.withLock { s in
        s.bundles.append(b["bundle"] ?? .null)
        defer { s.left = max(0, s.left - 1) }
        return s.left > 0
      }
      guard refuse else { return Data(#"{"state":"done"}"#.utf8) }
      let no: Value = ["error": "The clock is off", "code": "clock", "server_time": .int(time)]
      throw GatewayError(status: 422, message: "The clock is off", body: no.jsonData)
    }
  }

  private func setUp(_ server: ClockServer) async throws -> GenesisFlow.Step {
    let flow = GenesisFlow(model: CirclesModel(backend: server, device: ApproverDevice(service: "clock", demo: true)))
    await flow.trustOnFirstUse()
    guard case .recovery(let code) = flow.step else { throw ProtoError("\(flow.step)") }
    flow.wroteItDown()
    #expect(await flow.typedBack(code))
    return flow.step
  }

  /// Refused for the clock, the bundle is made once more at the server's time, with the same code and keys, and sent again.
  @Test func aWrongClockIsPutRightOnce() async throws {
    let server = ClockServer(refusals: 1)
    guard case .done(let fp) = try await setUp(server) else { Issue.record("not done"); return }
    let b = server.bundles
    #expect(b.count == 2 && b[0]["ts"]?.int != server.time && b[1]["ts"]?.int == server.time)
    #expect(try fp == Genesis.fingerprint(DCBOR.encode(b[1])) && Genesis.macOK(server.secret, b[1]), "what it pins is what the server took")
    for k in ["approvers", "audit_pub", "recovery_pub", "components"] { #expect(b[0][k] != nil && b[0][k] == b[1][k], "\(k)") }
  }

  /// Refused twice, the server's words are shown and nothing more is sent.
  @Test func aSecondRefusalIsShown() async throws {
    let server = ClockServer(refusals: 2)
    guard case .failed(let why) = try await setUp(server) else { Issue.record("not refused"); return }
    #expect(server.bundles.count == 2 && why.contains("The clock is off"))
  }
}
