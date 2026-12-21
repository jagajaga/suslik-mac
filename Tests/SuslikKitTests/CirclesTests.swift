@testable import CirclesCore
import Foundation
import Synchronization
import Testing
@testable import SuslikKit

// feature: asks.list
// feature: asks.decide
// feature: asks.dismiss
// feature: asks.digest
// feature: circles.edit
// feature: askers.confirm
// feature: askers.revoke
// Circles (CirclesModel against the demo's desk-core, which signs as the real components do): cards verified here,
// ready worked out here, one signature per batch, a forged card refused, a decision queued offline under one key, the
// circles editor's Save as one envelope, commit-then-reveal confirmation, and a revoke. Every name is invented.

/// The demo's circles routes behind a switch, recording each request and its Idempotency-Key.
final class CirclesServer: SectionsBackend, @unchecked Sendable {
  struct Asked: Equatable { var method: String; var path: String; var key: String? }
  let demo: DemoBackend
  /// [lang]: the circles owner's language (desk-core's owner_lang), the device's by default.
  /// [namesSigned]: whether the contours and their names were signed before (nil: the demo's own start).
  /// [recoverable]: the demo's recovery code opens its blob (deriving it takes a second).
  /// [needsSigned]: whether his name and his home zone were signed before.
  init(lang: String? = nil, namesSigned: Bool? = nil, recoverable: Bool = false, needsSigned: Bool = true, behind: Bool = false) {
    demo = DemoBackend(wordDelay: 0, circlesLang: lang, recoverable: recoverable, contourNamesSigned: namesSigned, circlesNeedsSigned: needsSigned, circlesBehind: behind)
  }
  private let state = Mutex<(down: Bool, asked: [Asked], body: [String: Data], all: [(String, Data)], tamper: (@Sendable (Data) -> Data)?)>((false, [], [:], [], nil))

  var asked: [Asked] { state.withLock { $0.asked } }
  var writes: [Asked] { asked.filter { $0.method != "GET" } }
  func down(_ on: Bool = true) { state.withLock { $0.down = on } }
  /// The server refusing every write with [e] (nil: taking them again).
  func refuseWrites(_ e: GatewayError?) { refusal.withLock { $0 = e } }
  private let refusal = Mutex<GatewayError?>(nil)
  /// The server refusing the next writes with [es], one each, in order, then taking them as before.
  func refuseNext(_ es: [GatewayError]) { upcoming.withLock { $0 = es } }
  private let upcoming = Mutex<[GatewayError]>([])
  /// The next [n] writes are taken and their answers lost on the way back.
  func loseAnswers(_ n: Int) { lost.withLock { $0 = n } }
  private let lost = Mutex(0)
  /// A gateway that takes writes and never answers them, until [on] is false.
  func hang(_ on: Bool = true) { hung.withLock { $0 = on } }
  private let hung = Mutex(false)
  /// The same for the writes to one path.
  func hang(at path: String?) { hungPath.withLock { $0 = path } }
  private let hungPath = Mutex<String?>(nil)
  /// The answer to [path] waits until another, or none, is held.
  func hold(_ path: String?) { held.withLock { $0 = path } }
  private let held = Mutex<String?>(nil)
  /// A gateway that says "done" to a write and passes nothing on.
  func swallow(_ on: Bool = true) { swallows.withLock { $0 = on } }
  private let swallows = Mutex(false)
  /// A gateway that changes the asks answer on its way to the app.
  func tamper(_ f: (@Sendable (Data) -> Data)?) { state.withLock { $0.tamper = f } }
  /// A gateway that changes the answer to a GET of [path] on its way to the app (nil: as it came).
  func change(_ path: String, _ f: (@Sendable (Value) -> Value)?) { changes.withLock { $0[path] = f } }
  private let changes = Mutex<[String: @Sendable (Value) -> Value]>([:])
  /// The gateway is up and its front desk isn't running: every call of circles is refused, as circles-proxy.js words it.
  func deskDown(_ on: Bool = true) { desk.withLock { $0 = on } }
  private let desk = Mutex(false)
  static let deskLine = "The front desk is not reachable"
  /// A server made anew: no set-up yet, so every page of circles is refused (409 `no_genesis`).
  func unset(_ on: Bool = true) { bare.withLock { $0 = on } }
  private let bare = Mutex(false)
  /// The list of asks is made, and its answer takes long, until [on] is false.
  func holdList(_ on: Bool = true) { listHeld.withLock { $0 = on } }
  private let listHeld = Mutex(false)
  /// Called with each write's path as it arrives, before the server takes it: another device acting meanwhile.
  func onWrite(_ f: (@Sendable (String) async -> Void)?) { writeHook.withLock { $0 = f } }
  private let writeHook = Mutex<(@Sendable (String) async -> Void)?>(nil)
  /// What the server answers to a write, changed on its way back ([path], its answer).
  func reply(_ f: (@Sendable (String, Value) -> Value)?) { replies.withLock { $0 = f } }
  private let replies = Mutex<(@Sendable (String, Value) -> Value)?>(nil)
  func body(_ path: String) -> Value? { state.withLock { $0.body[path] }.flatMap { try? Value.parse(json: $0) } }
  func bodyData(_ path: String) -> Data? { state.withLock { $0.body[path] } }
  /// Every body posted to [path], in order.
  func bodies(_ path: String) -> [Value] { state.withLock { $0.all.filter { $0.0 == path }.compactMap { try? Value.parse(json: $0.1) } } }

  func sectionsData(_ method: String, _ path: String, query: [URLQueryItem], body: Data?) async throws -> Data {
    let key = Idempotency.key
    let (down, tamper) = state.withLock { s -> (Bool, (@Sendable (Data) -> Data)?) in
      s.asked.append(Asked(method: method, path: path, key: method == "GET" ? nil : key))
      if let body { s.body[path] = body; s.all.append((path, body)) }
      return (s.down, s.tamper)
    }
    if down { throw GatewayError(status: 0, message: "offline", urlCode: .notConnectedToInternet) }
    if bare.withLock({ $0 }) {
      guard path == "api/v1/circles/state" else {
        throw GatewayError(status: 409, message: "circles is not set up", body: Value.object(["error": "circles is not set up", "code": "no_genesis"]).jsonData)
      }
      var v = try Value.parse(json: try await demo.sectionsData(method, path, query: query, body: body)).object ?? [:]
      (v["genesis"], v["fingerprint"]) = ("none", .null)
      return Value.object(v).jsonData
    }
    if desk.withLock({ $0 }) {
      throw GatewayError(status: 503, message: Self.deskLine, body: Value.object(["error": .text(Self.deskLine), "code": "desk_down"]).jsonData)
    }
    if method != "GET", let e = upcoming.withLock({ $0.isEmpty ? nil : $0.removeFirst() }) { throw e }
    if method != "GET", let e = refusal.withLock({ $0 }) { throw e }
    while method != "GET", hung.withLock({ $0 }) || hungPath.withLock({ $0 }) == path { try await Task.sleep(for: .milliseconds(10)) }
    while held.withLock({ $0 }) == path { try await Task.sleep(for: .milliseconds(10)) }
    if method != "GET", let f = writeHook.withLock({ $0 }) { await f(path) }
    if method != "GET", swallows.withLock({ $0 }) { return Data(#"{"applied":{}}"#.utf8) }
    let d = try await demo.sectionsData(method, path, query: query, body: body)
    if method != "GET", lost.withLock({ n in defer { n = max(0, n - 1) }; return n > 0 }) { throw GatewayError(status: 0, message: "lost", urlCode: .networkConnectionLost) }
    if method != "GET", let f = replies.withLock({ $0 }), let v = try? Value.parse(json: d) { return f(path, v).jsonData }
    var out = path == "api/v1/asks" ? tamper?(d) ?? d : d
    if method == "GET", let f = changes.withLock({ $0[path] }), let v = try? Value.parse(json: out) { out = f(v).jsonData }
    while path == "api/v1/asks", listHeld.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(5)) }
    return out
  }
}

extension CirclesServer: DemoCirclesGenesis {
  func circlesFingerprint() async -> String? { await demo.circlesFingerprint() }
}

@MainActor
func circlesModel(_ server: CirclesServer = CirclesServer()) async -> CirclesModel {
  let m = CirclesModel(backend: server, device: ApproverDevice(service: "test", demo: true))
  await m.loadState()
  await m.loadAsks()
  return m
}

@MainActor @Suite(.serialized) struct CirclesTests {
  /// The day signer's reasons (server A2): a part his own days can't answer says why, in the server's words, and the card
  /// has no draft and no Send; the polite no stays. A reason this app has no words for says what he can do instead.
  @Test func aReasonFromHisDaysLeavesNoDraft() async throws {
    let server = CirclesServer(), plain = await circlesModel(server), demo = await server.demo.account.circles
    let reasons = ["night", "two_days", "other_day", "away"]
    server.tamper { d in
      guard let v = try? Value.parse(json: d), let cards = v["cards"]?.array else { return d }
      return v.setting("cards", .array(cards.enumerated().map { i, c in
        guard let o = c["card"]?["obj"], let parts = o["parts"]?.array, !parts.isEmpty else { return c }
        let o2 = o.setting("parts", .array(parts.map { $0.setting("status", "no_draft").setting("reason", .text(reasons[i % 4])) })).setting("body", .null)
        return c.setting("card", demo.signed("desk-core", "card", o2)).setting("card_sha256", .text((try? Bytes.dhash(o2)) ?? ""))
      })).jsonData
    }
    let m = await circlesModel(server), held = m.cards.filter { !$0.parts.isEmpty }
    #expect(held.count >= 4 && Set(held.flatMap { $0.parts.compactMap(\.reason) }) == Set(reasons))
    for c in held {
      #expect(c.verified && c.body == nil && !c.ready && !c.hasAllDrafts && c.readyCode != "ready", "\(c.ask) \(c.check)")
      let was = try #require(plain.cards.first { $0.ask == c.ask })
      #expect((m.proposal(c, .refusal) != nil) == (plain.proposal(was, .refusal) != nil), "the polite no stays")
      for r in c.parts.compactMap(\.reason) {
        let said = m.local.reason(r, person: "Dana")
        #expect(!said.isEmpty && said == (m.local.has("reason.\(r)") ? m.local("reason.\(r)", ["person": "Dana"]) : m.local.ready("no_draft", person: "Dana")))
      }
    }
    #expect(m.readyCards.isEmpty)
    let before = server.writes.count
    for c in held { await m.send(c) }
    #expect(server.writes.count == before, "nothing is signed without a draft")
  }

  /// Each part an answer leaves out names its asked days, in desk-core's date words: on the card under one group per
  /// intent, "<days>: <why>"; on the Send sheet one line a part, "<days>: <intent>" over "Left out". Exactly the part's
  /// range, never days worked out, and never a ranged line without its days.
  @Test func aLeftOutLineNamesItsAskedDays() async throws {
    let m = await circlesModel(CirclesServer(lang: "en")), ru = await circlesModel(CirclesServer(lang: "ru"))
    func part(_ n: Int, _ from: String?, _ to: String?, _ reason: String, intent: String = "availability") -> AskCard.Part {
      AskCard.Part(n: n, intent: intent, from: from, to: to, slotStart: nil, slotMinutes: nil, precision: "free_busy_day", draft: false, reason: reason)
    }
    let u = When.unbreakable
    #expect(m.askedDays("2027-01-02", "2027-01-02") == u("Sat 2 Jan") && m.askedDays("2027-01-02", "2027-01-04") == "\(u("Sat 2 Jan"))–\(u("Mon 4 Jan"))")
    #expect(ru.askedDays("2027-01-02", nil) == u("сб, 2 янв") && ru.askedDays("2027-01-03", "2027-01-04") == "\(u("вс, 3 янв")) – \(u("пн, 4 янв"))")
    #expect(m.askedDays(nil, nil) == nil && m.askedDays("2027-02-30", nil) == nil && m.askedDays("2027-1-2x", nil) == nil)
    let parts = [part(0, "2027-01-02", "2027-01-02", "night"), part(1, "2027-01-02", "2027-01-04", "two_days"),
                 part(2, nil, nil, "other", intent: "recommendation"), part(3, "2027-01-09", "2027-01-09", "away"), part(4, "2027-01-10", "2027-01-10", "hold")]
    let why = { (r: String) in m.local.reason(r, person: "Tomas") }, free = m.local.intent("availability"), tip = m.local.intent("recommendation")
    let groups = m.leftOutGroups(parts, person: "Tomas")
    #expect(groups.map(\.intent) == [free, tip], "one group per intent")
    #expect(groups.first?.lines == ["\(u("Sat 2 Jan")): \(why("night"))", "\(u("Sat 2 Jan"))–\(u("Mon 4 Jan")): \(why("two_days"))",
                                    "\(u("Sat 9 Jan")): \(why("away"))", "\(u("Sun 10 Jan")): \(why("hold"))"])
    #expect(groups.last?.lines == [why("other")], "a part that asks no days says why alone")
    #expect(m.leftOutGroups(parts, hold: true, person: "Tomas").first?.lines.count == 3, "a held card says its hold once, not on the part")
    let lines = m.leftOutLines(parts)
    #expect(lines.map(\.title) == ["\(u("Sat 2 Jan")): \(free)", "\(u("Sat 2 Jan"))–\(u("Mon 4 Jan")): \(free)", tip, "\(u("Sat 9 Jan")): \(free)", "\(u("Sun 10 Jan")): \(free)"])
    #expect(lines.allSatisfy { $0.detail == "Left out" } && ru.leftOutLines([parts[0]]).first?.detail == "Не войдёт в ответ")
    // every card's ranged parts, as the card and the sheet draw them, begin with their own days
    for c in m.cards {
      let card = m.leftOutGroups(c.parts, person: "Tomas").flatMap(\.lines), sheet = m.leftOutLines(c.parts).map(\.title)
      for p in c.parts where p.from != nil {
        let days = try #require(m.askedDays(p.from, p.to))
        #expect(card.contains { $0.hasPrefix("\(days): ") } && sheet.contains { $0.hasPrefix("\(days): ") }, "\(c.ask) part \(p.n)")
      }
    }
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let view = try String(contentsOf: root.appendingPathComponent("Sources/SuslikUI/AsksViews.swift"), encoding: .utf8)
    #expect(view.contains("PartsLeftOut(model: model, parts: face.leftOut, hold: card.readyCode == \"hold\"") && view.contains("model.leftOutLines(proposal.leftOut)"))
    #expect(view.contains("model.leftOutGroups(parts, hold: hold, person: person)") && !view.contains("local.intent(part.intent)"), "both draw the model's lines")
  }

  /// The signed parse also says when the ask was made (`asked_at`); one signed before that does not. Both are read alike.
  @Test func aParseWithItsTimeReadsLikeOneWithout() async throws {
    let server = CirclesServer(), plain = await circlesModel(server), demo = await server.demo.account.circles
    server.tamper { d in
      guard let v = try? Value.parse(json: d), let cards = v["cards"]?.array else { return d }
      return v.setting("cards", .array(cards.map { c in
        guard let o = c["card"]?["obj"], let p = o["parse"]?["obj"] else { return c }
        let o2 = o.setting("parse", demo.signed("desk-llm-proxy", "parse", p.setting("asked_at", 1_800_000_000_000)))
        return c.setting("card", demo.signed("desk-core", "card", o2)).setting("card_sha256", .text((try? Bytes.dhash(o2)) ?? ""))
      })).jsonData
    }
    let timed = await circlesModel(server)
    #expect(timed.cards.map(\.cardSHA256) != plain.cards.map(\.cardSHA256), "the parses did get the field")
    #expect(timed.cards.filter { !$0.verified }.isEmpty, "\(timed.cards.map(\.check))")
    #expect(timed.cards.map(\.readyCode) == plain.cards.map(\.readyCode) && timed.cards.map(\.translations) == plain.cards.map(\.translations))
  }

  @Test func cardsAreVerifiedAndReadyIsWorkedOutHere() async throws {
    let m = await circlesModel()
    #expect(m.available == true)
    #expect(m.ledger.failure == nil)
    #expect(m.cards.count == 6)
    #expect(m.cards.filter { !$0.verified }.isEmpty, "\(m.cards.map(\.check))")
    #expect(m.personName("pe_DANAAAAA") == "Dana Whitfield")
    #expect(m.circleName("tc_WORKAAAA") == "Work")
    let ready = m.readyCards.map(\.person)
    #expect(ready == ["pe_DANAAAAA", "pe_MARCOAAA"])
    let priya = try #require(m.cards.first { $0.person == "pe_PRIYAAAA" })
    #expect(!priya.ready && !priya.deviceConfirmed)
    #expect(m.cards.first { $0.parts.first?.intent == "other" }?.readyCode == "no_draft")
    #expect(m.canApprove)
    #expect(m.banner == nil)
  }

  /// An answer taken back, or refused on its way because the card had changed: desk-core opens the ask again and still
  /// sends the old decision beside it. The card is one to answer as any other; only an answer on its way isn't.
  @Test(arguments: [("undone", "Taken back", true), ("changed", "", true), ("refused", "Not sent", true), ("queued", "Will send soon", false),
                    ("undoing", "Taking it back", false), ("suspended", "Held", false), ("sent", "Sent", false)])
  func aCardThatCameBackIsAnsweredAnew(state: String, line: String, open: Bool) async throws {
    let server = CirclesServer(), dana = "ak_DEMO0AAAAAAAAAAA"
    server.tamper { d in
      guard let v = try? Value.parse(json: d), let cards = v["cards"]?.array else { return d }
      let old: Value = ["state": .text(state), "slot_at": .int(1_795_620_000_000), "line": .text(line)]
      return v.setting("cards", .array(cards.map { $0["card"]?["obj"]?["ask"]?.string == dana ? $0.setting("decided", old) : $0 })).jsonData
    }
    let m = await circlesModel(server)
    let c = try #require(m.cards.first { $0.ask == dana })
    #expect(c.hasAnswer == !open && c.ready && c.decided?["state"]?.string == state)
    #expect(m.waitingCards.contains { $0.ask == dana } == open && m.readyCards.contains { $0.ask == dana } == open)
    #expect(m.asksTally.waiting == (open ? 6 : 5))
    // sent again as any card
    guard open else { return }
    server.tamper(nil)
    #expect(await m.sendReady([c]))
    #expect(server.body("api/v1/asks/decisions") != nil)
  }

  /// A card desk-core holds for want of a first-answer proof (no_approval) is held here too, under its own line: the
  /// app can't see the proof, so it takes the reason as given; it only ever holds a card back.
  @Test func aCardWithNoApprovalIsHeldUnderItsOwnLine() async throws {
    let m = await circlesModel()
    let sam = try #require(m.cards.first { $0.person == "pe_SAMOAAAA" })
    #expect(sam.verified && sam.hasAllDrafts && sam.deviceConfirmed && sam.answeredBefore && sam.flag == false, "ready but for the proof")
    #expect(sam.readyCode == "no_approval" && !sam.ready)
    #expect(!m.readyCards.contains { $0.person == "pe_SAMOAAAA" })
    let line = m.readyLine(sam)
    // desk-core's own line (the card's header names him: since e7800330 the line does not)
    #expect(line == m.local("ready.no_approval") && !line.isEmpty)
    #expect(line != m.local("reason.other", ["person": "Sam Okafor"]))
  }

  /// A suspended asker's card is held under its own line, worked out here from the verified askers chain; "Lift
  /// suspension" signs asker.suspend {asker, on: false} to the changes route, the fold reads it lifted, and the card
  /// desk-core drafts again is ready.
  @Test func aSuspendedAskersCardIsHeldAndTheLiftIsSigned() async throws {
    let server = CirclesServer()
    let m = await circlesModel(server)
    let noor = try #require(m.cards.first { $0.person == "pe_NOORAAAA" })
    #expect(noor.verified && noor.deviceConfirmed && m.ledger.askerSuspended(noor.asker))
    #expect(noor.readyCode == "suspended" && !noor.ready)
    #expect(m.readyLine(noor) == m.local("ready.suspended", ["person": "Noor Haddad"]) && m.readyLine(noor) != m.local("reason.other", ["person": "Noor Haddad"]))
    await m.liftSuspension(noor)
    let s = try Envelope.Signed(wire: try #require(server.body("api/v1/circles/changes")))
    #expect(s.leaves.count == 1)
    let leaf = try #require(s.leaves.first?.leaf)
    #expect(leaf["chain"]?.string == "askers" && leaf["op"]?.string == "asker.suspend" && leaf["obj"]?.string == noor.asker)
    #expect(leaf["body"] == ["asker": .text(noor.asker), "on": false])
    #expect(!m.ledger.askerSuspended(noor.asker))
    // desk-core drafts the held card again (§8.4), and here it is ready: nothing stays stuck after a lift
    let again = try #require(m.cards.first { $0.person == "pe_NOORAAAA" })
    #expect(again.readyCode == "ready" && again.ready && again.body != nil)
  }

  /// The app works a suspension out itself: one signed on the chain holds a card desk-core has not re-read yet.
  @Test func aSuspensionOnTheChainHoldsACardTheServerHasNotHeld() async throws {
    let m = await circlesModel()
    let sam = try #require(m.cards.first { $0.person == "pe_SAMOAAAA" })
    #expect(sam.readyCode == "no_approval")
    let l = Envelope.changeLeaf(chain: "askers", op: "asker.suspend", obj: sam.asker, baseVersion: m.ledger.version("askers", sam.asker),
                                body: ["asker": .text(sam.asker), "on": true])
    _ = await m.signedWrite(op: "asker.suspend", leaves: [l], path: "api/v1/circles/changes", target: sam.asker, reason: "test")
    await m.loadState()
    await m.loadAsks()
    let held = try #require(m.cards.first { $0.person == "pe_SAMOAAAA" })
    #expect(held.readyCode == "suspended" && !held.ready)
  }

  /// The askers chain's fold, step by step, is the one every reader has (frontdesk/vectors/askers-fold.json), the invite
  /// token aside: a reader that opens no link keeps none.
  @Test func theAskersFoldIsEveryReadersFold() throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let v = try Value.parse(json: Data(contentsOf: root.appendingPathComponent("Tests/CirclesCoreTests/Vectors/askers-fold.json")))
    let graw = try Bytes.unhex(try #require(v["genesis_hex"]?.string)), genesis = Bytes.b64u(graw), pin = try Genesis.fingerprint(graw)
    let steps = try #require(v["steps"]?.array)
    #expect(steps.count >= 30)
    var recs: [Value] = []
    let name: [CirclesLedger.DeviceState: String] = [.pending: "pending", .nonceSent: "nonce_sent", .confirmed: "confirmed", .revoked: "revoked"]
    for (i, step) in steps.enumerated() {
      recs.append(.text(Bytes.b64u(try Bytes.unhex(try #require(step["record_hex"]?.string)))))
      var l = CirclesLedger()
      l.take(["genesis": .text(genesis), "from": ["askers": 1], "records": ["askers": .array(recs)]], pinned: pin)
      #expect(l.failure == nil, "step \(i): \(l.failure ?? "")")
      var have: [String: Value] = [:]
      for (id, a) in l.askerFold {
        have[id] = ["person": a.person.map(Value.text) ?? .null, "revoked": .bool(a.revoked), "suspended": .bool(a.suspended),
                    "creds": .object(a.creds.mapValues { .text(name[$0]!) })]
      }
      // this app opens no invite link, so it keeps no token: said here, not skipped (the vector's own rule); every
      // asker still carries one, null for a peer
      var want = try #require(step["askers"]?.object)
      for (id, a) in want {
        var o = try #require(a.object)
        #expect(o.removeValue(forKey: "token_sha256") != nil, "step \(i): \(id) has no token_sha256")
        want[id] = .object(o)
      }
      #expect(Value.object(have) == .object(want), "step \(i) (\(step["op"]?.string ?? "")): \(step["what"]?.string ?? "")")
    }
  }

  /// Today's automatic answers: the ones that came back to him sit under their own counted label, after the sent ones.
  @Test func theFellBackAnswersHaveTheirOwnLabel() async throws {
    let m = await circlesModel()
    let s = try #require(m.autoSummary)
    #expect(s.fellBack.map(\.person) == ["pe_PRIYAAAA", "pe_SAMOAAAA"])
    #expect(m.fellBackLabel(s) == DemoCircles.word("summary.fell_back", n: 2) && !m.fellBackLabel(s).isEmpty)
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let src = try String(contentsOf: root.appendingPathComponent("Sources/SuslikUI/AsksViews.swift"), encoding: .utf8)
    let label = try #require(src.range(of: "Text(model.fellBackLabel(s))"))
    let lines = try #require(src.range(of: "ForEach(Array(s.fellBack.enumerated())"))
    let sent = try #require(src.range(of: "ForEach(Array(s.sent.enumerated())"))
    #expect(sent.upperBound < label.lowerBound && label.upperBound < lines.lowerBound, "the label sits between the sent and the fell-back lines")
  }

  /// Each sent automatic answer may carry `preview`, the owner's-language render: shown under what went, with the held
  /// card's label, only when it differs; a part without it shows the body alone.
  @Test func aSentAnswersOwnLanguageLineShowsOnlyWhenItDiffers() throws {
    let seed = ApproverDevice.demoAuditSeed
    func sealed(_ sent: [Value]) throws -> Value {
      let part: Value = ["v": 1, "k": "auto_summary", "day": "2027-01-11", "sent": .array(sent), "fell_back": []]
      return .text(try Seal.seal(to: Seal.publicKey(seed: seed), purpose: "digest", DCBOR.encode(part)))
    }
    let v: Value = ["day": "2027-01-11", "sent": 3, "fell_back": 0, "sealed": .array([
      try sealed([["ask": "ak_1", "person": "pe_1", "intent": "whereabouts", "body": "In Spain.", "preview": "В Испании."],
                  ["ask": "ak_2", "person": "pe_2", "intent": "whereabouts", "body": "In Spain.", "preview": "In Spain."]]),
      try sealed([["ask": "ak_3", "person": "pe_3", "intent": "whereabouts", "body": "In Spain."]]),
    ])]
    let s = try #require(AutoSummary.open(v, auditSeeds: [seed]))
    #expect(s.sent.map(\.preview) == ["В Испании.", "In Spain.", nil])
    #expect(s.sent.map(\.ownLanguage) == ["В Испании.", nil, nil])
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let src = try String(contentsOf: root.appendingPathComponent("Sources/SuslikUI/AsksViews.swift"), encoding: .utf8)
    let sent = try #require(src.range(of: "ForEach(Array(s.sent.enumerated())"))
    let own = try #require(src.range(of: "if let p = x.ownLanguage {"))
    let label = try #require(src.range(of: "Text(model.fellBackLabel(s))"))
    #expect(sent.upperBound < own.lowerBound && own.upperBound < label.lowerBound, "under each sent answer, before the fell-back ones")
  }

  /// The {placeholders} a word declares: the ones its English source uses.
  static func placeholders(_ word: String?) -> Set<String> { Set((word ?? "").matches(of: /\{([a-z_]+)\}/).map { String($0.1) }) }

  /// Whether a line shows Latin once his data and the placeholders its word declares are taken out (a declared
  /// placeholder is filled where the word is shown; any other {…} is shown as it is).
  static func leftInEnglish(_ line: String, declared: Set<String>, data: [String]) -> Bool {
    let rest = data.reduce(line) { $0.replacingOccurrences(of: $1, with: " ") }
    return declared.reduce(rest) { $0.replacingOccurrences(of: "{\($1)}", with: " ") }.contains(/[A-Za-z]{2,}/)
  }

  /// desk-core's 422 `clock` (signed too far from its clock), with its time and its words.
  static func clockRefusal(_ serverTime: Int64, _ words: String = "This device's clock is wrong. Set its time automatically, then try again.") -> GatewayError {
    GatewayError(status: 422, message: words, body: Data(#"{"error": "\#(words)", "code": "clock", "server_time": \#(serverTime)}"#.utf8))
  }

  /// desk-core's 409 `heads` (signed against heads that are not the chains' current ones), naming the heads it holds.
  static func headsRefusal(_ heads: [String: String], _ words: String = "The chains moved on. Try again.") -> GatewayError {
    GatewayError(status: 409, message: words, body: Value.object(["error": .text(words), "code": "heads", "heads": .object(heads.mapValues { .text($0) })]).jsonData)
  }

  static var realNow: Int64 { Int64(Date().timeIntervalSince1970 * 1000) }

  /// The phone the demo enrolled, to remove: an approver change, sent at once.
  static func phone(_ m: CirclesModel) async throws -> String {
    await m.loadSettings()
    return try #require(m.ledger.state?.approvers.keys.first { m.ledger.approverName($0) == "Alex's iPhone" })
  }

  /// An approver change sent at once and refused with `clock` is signed once more from the server's time (its env.ts
  /// is the server_time) and sent again under its own key; taken, no refusal shows.
  @Test func anApproverChangeOffTheServersClockIsSignedOnceMoreFromItsTime() async throws {
    let server = CirclesServer()
    let m = await circlesModel(server)
    let phone = try await Self.phone(m)
    let serverTime = Self.realNow
    m.now = { serverTime + 17 * 60_000 }
    server.refuseNext([Self.clockRefusal(serverTime)])
    await m.removeApprover(phone)
    let sent = server.bodies("api/v1/approvers/\(phone)")
    #expect(sent.map { $0["env"]?["ts"]?.int } == [serverTime + 17 * 60_000, serverTime])
    let keys = server.writes.filter { $0.path == "api/v1/approvers/\(phone)" }.map(\.key)
    #expect(keys.count == 2 && keys[0] != keys[1], "a body signed again is a new write")
    #expect(m.notice?.bad != true)
  }

  /// One retry, never two: refused with `clock` again, nothing more is sent and the server's own words show.
  @Test func aSecondClockRefusalShowsTheServersWordsAndSendsNoMore() async throws {
    let server = CirclesServer()
    let m = await circlesModel(server)
    let phone = try await Self.phone(m)
    let words = "This device's clock is wrong. Set its time automatically, then try again."
    server.refuseNext([Self.clockRefusal(Self.realNow - 20 * 60_000, words), Self.clockRefusal(Self.realNow - 40 * 60_000, words)])
    await m.removeApprover(phone)
    #expect(server.bodies("api/v1/approvers/\(phone)").count == 2)
    #expect(m.notice?.text == words && m.notice?.bad == true)
  }

  /// A server that names a time more than an hour from this device's gets nothing signed for it.
  @Test func aFarServerTimeIsNotSigned() async throws {
    for far in [-1, 1] as [Int64] {
      let server = CirclesServer(), m = await circlesModel(server), phone = try await Self.phone(m)
      server.refuseNext([Self.clockRefusal(Self.realNow + far * (CirclesModel.maxClockOffset + 60_000), "The clock is wrong.")])
      await m.removeApprover(phone)
      #expect(server.bodies("api/v1/approvers/\(phone)").count == 1 && m.notice?.text == "The clock is wrong.")
    }
  }

  /// A write changed in the outbox's file is never signed again in the owner's name: its leaves are not under this
  /// device's signature any more.
  @Test func aChangedOutboxIsNotSignedAgain() async throws {
    let server = CirclesServer(), m = await circlesModel(server), circle = try #require(m.ledger.circleIDs.first)
    server.down()
    await m.setAuto(circle, "availability", on: false)
    let w = try #require(m.queue.pending.first)
    #expect(m.signedHere(w))
    var changed = w
    changed.body = Data(String(decoding: w.body, as: UTF8.self).replacingOccurrences(of: "\"on\":false", with: "\"on\":true").utf8)
    #expect(changed.body != w.body && !m.signedHere(changed))
    server.down(false)
    let sent = server.writes.count
    await m.resend(changed, .heads("Moved on.", heads: m.ledger.heads), words: "Moved on.")
    #expect(server.writes.count == sent && m.notice?.text == "Moved on.")
  }

  /// A change from the outbox, signed when it was made, is never signed again from the server's time: refused with
  /// `clock`, it is sent once and the server's words show.
  @Test func anOutboxChangeOffTheServersClockIsNotSignedAgain() async throws {
    let server = CirclesServer()
    let m = await circlesModel(server)
    let words = "This device's clock is wrong. Set its time automatically, then try again."
    server.refuseNext([Self.clockRefusal(Self.realNow - 20 * 60_000, words)])
    await m.setOwnerName("Alexa", lang: "en")
    await until("the server's words") { m.notice?.text == words && m.queue.isEmpty }
    await never("signed again", within: .milliseconds(300)) { server.bodies("api/v1/circles/changes").count > 1 }
    #expect(server.bodies("api/v1/circles/changes").count == 1 && m.queue.isEmpty)
    #expect(m.notice?.text == words && m.notice?.bad == true)
  }

  /// `ts_order` (signed before the chain's newest approver change) is not retried: the server's words show.
  @Test func aChangeBeforeTheChainsNewestShowsTheServersWords() async throws {
    let server = CirclesServer()
    let m = await circlesModel(server)
    let phone = try await Self.phone(m)
    let words = "This device's clock is behind. Set its time automatically, then try again."
    server.refuseNext([GatewayError(status: 422, message: words, body: Data(#"{"error": "\#(words)", "code": "ts_order", "server_time": 1, "last_ts": 2}"#.utf8))])
    await m.removeApprover(phone)
    #expect(server.bodies("api/v1/approvers/\(phone)").count == 1)
    #expect(m.notice?.text == words && m.notice?.bad == true)
  }

  /// Refused with `heads`, a change sent at once is signed again at the chains' heads, read and verified again, and
  /// sent once more, but only when they are the heads the server named; any others, it is not signed at all.
  @Test func aChangeAtOldHeadsIsSignedAgainAtTheVerifiedOnes() async throws {
    for verified in [true, false] {
      let server = CirclesServer()
      let m = await circlesModel(server)
      let phone = try await Self.phone(m)
      let heads = m.ledger.heads
      #expect(!heads.isEmpty)
      let words = "The chains moved on. Try again."
      // heads this device cannot verify are never signed against
      server.refuseNext([Self.headsRefusal(verified ? heads : heads.mapValues { _ in String(repeating: "f", count: 64) }, words)])
      await m.removeApprover(phone)
      let sent = server.bodies("api/v1/approvers/\(phone)")
      if verified {
        #expect(sent.count == 2 && m.notice?.bad != true)
        #expect(sent.last?["env"]?["heads"] == .object(heads.mapValues { .text($0) }))
        #expect(sent.first?["env"]?["ctr"] != sent.last?["env"]?["ctr"], "signed again, not sent again")
      } else {
        #expect(sent.count == 1 && m.notice?.text == words && m.notice?.bad == true)
      }
    }
  }

  /// A decision queued offline, refused with `heads` when it goes out (a restore moved the chains past its heads), is
  /// signed again at the chains' heads and sent once under a new key; refused again, the server's words show.
  @Test func anOfflineDecisionAtOldHeadsIsSignedAgainOnce() async throws {
    for twice in [false, true] {
      let server = CirclesServer()
      let m = await circlesModel(server)
      let card = try #require(m.readyCards.first)
      server.down()
      await m.send(card)
      #expect(m.queue.pending.count == 1)
      server.down(false)
      let words = "The chains moved on. Try again."
      server.refuseNext(Array(repeating: Self.headsRefusal(m.ledger.heads, words), count: twice ? 2 : 1))
      await m.queue.flush(server)
      // the answer to the one it signed again has come, not only been asked for
      let posted = { server.asked.filter { $0.path == "api/v1/asks/decisions" }.map(\.key) }
      await until("the second answer") {
        posted().count >= 3 && m.queue.isEmpty && !m.decidedHere.contains(card.ask) && (!twice || m.notice?.text == words)
      }
      await never("signed a third time", within: .milliseconds(300)) { posted().count > 3 }
      let keys = posted()
      #expect(keys.count == 3 && keys[0] == keys[1] && keys[2] != keys[1], "twice \(twice)")
      #expect(m.queue.isEmpty && !m.decidedHere.contains(card.ask))
      if twice { #expect(m.notice?.text == words && m.notice?.bad == true) } else { #expect(m.notice?.bad != true) }
    }
  }

  /// Signed again after the app was opened anew, the system asks for what it is: sending his answer, or the row the
  /// narrowing has, never "Save".
  @Test func whatIsSignedAgainSaysWhatItIs() async throws {
    for stops in [false, true] {
      let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString), device = ApproverDevice(service: "test", demo: true)
      defer { try? FileManager.default.removeItem(at: dir) }
      let server = CirclesServer(lang: "en")
      func open() async -> CirclesModel {
        let m = CirclesModel(backend: server, device: device, files: dir)
        await m.loadState()
        await m.loadAsks()
        return m
      }
      let first = await open(), card = try #require(first.readyCards.first)
      server.down()
      if stops { await first.stopAll() } else { await first.send(card) }
      #expect(first.queue.pending.count == 1)
      server.down(false)
      let m = await open(), asked = DirectLog()
      device.demoPrompt = { reason in _ = await asked.post(reason, Data()) }
      server.refuseNext([Self.headsRefusal(m.ledger.heads)])
      await m.queue.flush(server)
      await until("sent again") { m.queue.isEmpty && !asked.posts.isEmpty }
      device.demoPrompt = nil
      #expect(asked.posts.map(\.host) == [m.word(stops ? "stopAll" : "send")], "stops \(stops)")
    }
  }

  /// A device a waiting recovery revocation names is suspended until its effective_at: the approving-devices row says
  /// until when, and the device signs only stop.all, asker.revoke and asker.suspend; every other approve action is
  /// hidden (canApprove), and a write it is not allowed is refused here, unsigned, not sent to fail.
  @Test func aSuspendedDeviceSignsOnlyWhatItMay() async throws {
    let server = CirclesServer()
    let m = await circlesModel(server)
    let key = try #require(m.device.keyID)
    #expect(m.canApprove && !m.suspended)
    let at: Int64 = 1_800_000_000_000
    await server.demo.setApprovers([["key": .text(key), "state": "suspended", "provisional_until": .null]],
                                   revocations: [["seq": 7, "key": .text(key), "effective_at": .int(at)]])
    await m.loadSettings()
    #expect(m.suspended && !m.canApprove && m.banner == "banner.suspended")
    #expect(CirclesModel.suspendedOps == ["stop.all", "asker.revoke", "asker.suspend"])
    #expect(["stop.all", "asker.revoke", "asker.suspend"].allSatisfy(m.canSign) && !m.canSign("owner.name") && !m.canSign("asks.decide1"))
    #expect(m.approverStanding(key) == CirclesModel.ApproverStanding(state: "suspended", until: at))
    let line = try #require(m.approverLine(key))
    #expect(line.contains(When.dayAndTime(Date(timeIntervalSince1970: Double(at) / 1000), now: Date(timeIntervalSince1970: Double(m.now()) / 1000))))
    let before = server.writes.count
    await m.setOwnerName("Alex", lang: "en")
    #expect(server.writes.count == before && m.notice?.text == m.local("banner.suspended"), "refused here, never signed and sent")
    // the screens ask the model which actions to offer
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let views = try String(contentsOf: root.appendingPathComponent("Sources/SuslikUI/CirclesViews.swift"), encoding: .utf8)
      + String(contentsOf: root.appendingPathComponent("Sources/SuslikUI/AsksViews.swift"), encoding: .utf8)
    for op in ["stop.all", "asker.revoke", "asker.suspend"] { #expect(views.contains("model.canSign(\"\(op)\")"), "\(op) offered by canSign") }
  }

  /// What the verified chains say of a device comes before the server's word: with the chains of approvers-fold.json, a
  /// device the recovery key is revoking is suspended until its 72 hours are over and stays in the list, one added with
  /// the recovery key is provisional, and once the wait is over the revoked one is gone, whatever the server calls them.
  @Test func theChainsSayWhoIsSuspendedAndProvisional() async throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let v = try Value.parse(json: Data(contentsOf: root.appendingPathComponent("Tests/CirclesCoreTests/Vectors/approvers-fold.json")))
    let names = try #require(v["names"]?.object).compactMapValues(\.string)
    let pin = try Genesis.fingerprint(try Bytes.unhex(try #require(v["genesis_hex"]?.string)))
    let steps = try #require(v["steps"]?.array).prefix(25), last = try #require(steps.last?["now_ms"]?.int)
    var records: [String: Value] = [:]
    for s in steps where s["verdict"]?.string == "accepted" {
      let chain = try #require(s["chain"]?.string), raw = try Bytes.unhex(try #require(s["record_hex"]?.string))
      records[chain] = .array((records[chain]?.array ?? []) + [.text(Bytes.b64u(raw))])
    }
    let server = CirclesServer()
    let m = await circlesModel(server)
    let mac = try #require(names["mac"]), found4 = try #require(names["found4"])
    await server.demo.setApprovers([mac, found4].map { ["key": .text($0), "state": "active", "provisional_until": .null] })
    await m.loadSettings()
    func take(at now: Int64) throws {
      var l = CirclesLedger()
      l.take(["genesis": .text(Bytes.b64u(try Bytes.unhex(try #require(v["genesis_hex"]?.string)))), "from": [:], "records": .object(records)], pinned: pin, now: now)
      #expect(l.failure == nil, "\(l.failure ?? "")")
      m.ledger = l
      m.now = { now }
    }
    try take(at: last)
    let due = try #require(steps.last?["state"]?["pending_revocations"]?.array?.first { $0["target"]?.string == "mac" }?["effective_ms"]?.int)
    #expect(m.approverStanding(mac) == CirclesModel.ApproverStanding(state: "suspended", until: due))
    #expect(m.approverStanding(found4) == CirclesModel.ApproverStanding(state: "provisional", until: last + 72 * 3_600_000))
    #expect(m.approverKeys.contains(mac), "still an approving device, shown as suspended")
    try take(at: due)
    #expect(m.approverStanding(mac)?.state == "active" && !m.approverKeys.contains(mac), "revoked at its due time")
  }

  /// A device the chains suspend signs only what narrows, though the server calls it active.
  @Test func aDeviceTheChainsSuspendOnlyNarrows() async throws {
    let m = await circlesModel(CirclesServer())
    let key = try #require(m.device.keyID)
    #expect(m.canApprove && !m.suspended)
    m.ledger.state?.revocations.append(Chains.Revocation(seq: 0, target: key, by: "recovery", effectiveMs: m.now() + 3_600_000))
    #expect(m.suspended && !m.canApprove && m.banner == "banner.suspended")
    #expect(["stop.all", "asker.revoke", "asker.suspend"].allSatisfy(m.canSign) && !m.canSign("owner.name") && !m.canSign("asks.decide1"))
  }

  /// A device added with the recovery code is provisional until provisional_until: its row says until when, and it
  /// still approves.
  @Test func aProvisionalDeviceSaysUntilWhen() async throws {
    let server = CirclesServer()
    let m = await circlesModel(server)
    let key = try #require(m.device.keyID)
    let until: Int64 = 1_800_100_000_000
    await server.demo.setApprovers([["key": .text(key), "state": "provisional", "provisional_until": .int(until)]])
    await m.loadSettings()
    #expect(m.canApprove && !m.suspended && m.banner == "banner.provisional")
    #expect(m.approverStanding(key)?.until == until && m.approverLine(key)?.isEmpty == false)
    // active or unknown: no second line
    await server.demo.setApprovers([["key": .text(key), "state": "active", "provisional_until": .null]])
    await m.loadSettings()
    #expect(m.approverLine(key) == nil && m.banner == nil)
  }

  /// An approver change is signed as it is sent and never kept signed in the outbox: offline, removing a device or
  /// cancelling a rotation is refused with the needs-a-connection words and nothing is queued, while a circles change
  /// still waits in the queue.
  @Test func approverChangesAreNeverQueuedOffline() async throws {
    let server = CirclesServer()
    let m = await circlesModel(server)
    await m.loadSettings()
    let phone = try #require(m.ledger.state?.approvers.keys.first { m.ledger.approverName($0) == "Alex's iPhone" })
    server.down()
    await m.removeApprover(phone)
    #expect(m.queue.pending.isEmpty && m.notice?.text == m.needsServer && m.notice?.bad == true)
    await m.cancelRotation(seq: 1)
    #expect(m.queue.pending.isEmpty)
    for (op, chain) in [("approver.add", "approvers"), ("approver.revoke", "approvers"), ("recovery.rotate", "approvers"),
                        ("recovery.cancel", "approvers"), ("component.add", "components"), ("owner.name", "release")] {
      let leaf = Envelope.changeLeaf(chain: chain, op: op, obj: "x", baseVersion: 0, body: [:])
      #expect(CirclesModel.sentAtOnce(op: op, leaves: [leaf]) == (op != "owner.name"), "\(op)")
    }
    #expect(CirclesModel.sentAtOnce(op: "asks.decide", leaves: [Envelope.changeLeaf(chain: "approvers", op: "x", obj: "x", baseVersion: 0, body: [:])]))
    // accepting a restore's heads is signed as it is sent, too
    #expect(CirclesModel.sentAtOnce(op: "heads.accept", leaves: []))
    #expect(CirclesModel.sentAtOnce(op: "x", leaves: [Envelope.changeLeaf(chain: "release", op: "heads.accept", obj: "x", baseVersion: 0, body: [:])]))
    // a circles change offline still waits to be sent
    await m.setOwnerName("Alexa", lang: "en")
    #expect(m.queue.pending.count == 1)
  }

  /// An approver change an older build left signed in the outbox never goes out: on relaunch it is dropped (the file
  /// too), said in the needs-a-connection words once they come, and the other queued changes stay.
  @Test func aRelaunchDropsAnApproverChangeLeftInTheOutbox() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("circles-relaunch-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: dir) }
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    func write(_ op: String, _ chain: String, path: String) -> SignedWrite {
      SignedWrite(kind: .change, method: "POST", path: path, body: ["env": ["op": .text(op)], "leaves": [["leaf": Envelope.changeLeaf(chain: chain, op: op, obj: "x", baseVersion: 0, body: [:])]]], target: "x")
    }
    let revoke = write("approver.revoke", "approvers", path: "api/v1/approvers/k1"), cancel = write("recovery.cancel", "approvers", path: "api/v1/approvers/recovery/cancel")
    let name = write("owner.name", "release", path: "api/v1/circles/changes")
    let url = dir.appendingPathComponent("circles-queue.json")
    try JSONEncoder().encode([revoke, name, cancel]).write(to: url)
    let server = CirclesServer()
    let m = CirclesModel(backend: server, device: ApproverDevice(service: "test", demo: true), files: dir)
    #expect(m.queue.pending.map(\.id) == [name.id] && m.queue.droppedApprover.map(\.id) == [revoke.id, cancel.id])
    #expect(try JSONDecoder().decode([SignedWrite].self, from: Data(contentsOf: url)).map(\.id) == [name.id], "gone from the file too")
    await m.loadState()
    #expect(m.notice?.text == m.needsServer && m.notice?.bad == true && !m.needsServer.isEmpty)
    #expect(server.writes.allSatisfy { !$0.path.hasPrefix("api/v1/approvers") }, "never sent")
  }

  /// A device's row is marked as Android marks it: amber while it is provisional, until its provisional_until, red
  /// while suspended, unmarked otherwise; the row's tint reads that mark.
  @Test func aProvisionalRowIsAmberUntilItsDateAndASuspendedOneRed() async throws {
    let server = CirclesServer()
    let m = await circlesModel(server)
    let key = try #require(m.device.keyID)
    await server.demo.setApprovers([["key": .text(key), "state": "provisional", "provisional_until": .int(1_800_100_000_000)]])
    await m.loadSettings()
    let clock = m.now
    m.now = { 1_800_000_000_000 }
    #expect(m.approverMark(key) == "provisional")
    m.now = { 1_800_100_000_001 }
    #expect(m.approverMark(key) == nil, "amber only until provisional_until")
    m.now = clock
    await server.demo.setApprovers([["key": .text(key), "state": "suspended"]], revocations: [["key": .text(key), "effective_at": .int(1_800_200_000_000)]])
    await m.loadSettings()
    #expect(m.approverMark(key) == "suspended" && !m.canApprove)
    await server.demo.setApprovers([["key": .text(key), "state": "active"]])
    await m.loadSettings()
    #expect(m.approverMark(key) == nil)
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let views = try String(contentsOf: root.appendingPathComponent("Sources/SuslikUI/CirclesViews.swift"), encoding: .utf8)
    #expect(views.contains(#"tint: mark == "suspended" ? MemoryRow.red : mark == "provisional""#), "the row's tint reads the mark")
  }

  /// Only the digest question kinds a server builds show: a signed, sealed trip, new-event or unknown-kind question
  /// from the day signer opens, and still shows nothing (no card, no Yes/No to tap).
  @Test func onlyTheKindsAServerBuildsShow() async throws {
    let server = CirclesServer()
    await server.demo.addUnbuiltDigestKinds(["trip", "event", "weather"])
    let m = await circlesModel(server)
    let raw = (m.digest?["questions"]?.array ?? []).compactMap { $0["item"]?["obj"]?["kind"]?.string }
    #expect(raw.sorted() == ["calendar", "event", "seen", "trip", "weather"], "the digest carries all five, signed")
    #expect(m.digestQuestions.map(\.kind) == ["calendar", "seen"])
    #expect(m.refusedQuestions == 0, "a kind not known here is no failed check")
    #expect(CirclesModel.digestKinds == ["calendar", "seen", "lapsed"])
  }

  /// The guard's own controls: only a declared placeholder is let through; Latin in braces it does not declare, or
  /// a declared one's name in a word that does not declare it, is English left on screen.
  @Test func theRuGuardLetsThroughOnlyDeclaredPlaceholders() {
    #expect(!Self.leftInEnglish("{person} это увидит", declared: ["person"], data: []))
    #expect(Self.leftInEnglish("Привет {Hello}", declared: [], data: []))
    #expect(Self.leftInEnglish("Привет {hello}", declared: ["person"], data: []))
    #expect(Self.leftInEnglish("{person} это увидит", declared: [], data: []))
    #expect(!Self.leftInEnglish("Dana Whitfield увидит", declared: [], data: ["Dana Whitfield"]))
    #expect(Self.placeholders("{person} will see “No answer” {date}") == ["person", "date"])
  }

  /// In a Russian owner's world nothing on circles' Asks screen is left in English: every line the model gives it (its
  /// name, the row, the digest and its questions, today's automatic answers, each card's lines and circle, the words
  /// its buttons read) has no Latin word once his data is taken out: people's names, the asker's own words, the answers
  /// going to an English asker, and his calendar's account. The allow-list comes from that data, not from a list of
  /// words. Its scope is circles' Asks screen (and, below, circles' own names in the app's chrome), not the whole app.
  @Test func aRussianOwnersAsksScreenHasNoEnglishLeftOver() async throws {
    let server = CirclesServer(lang: "ru")
    let m = CirclesModel(backend: server, device: ApproverDevice(service: "test", demo: true), local: LocalWords(lang: "ru"))
    await m.loadState()
    await m.loadAsks()
    #expect(m.cards.count == 6)
    // his data, as it is: names, the askers' own words, what goes to them, his calendar's account
    var data: [String] = ["Alex", "family@alex-example.net"]
    for c in m.cards {
      data += [m.personName(c.person), c.question]
      data += [c.body, c.previous?["question"]?.string, c.previous?["body"]?.string].compactMap { $0 }
    }
    let summary = try #require(m.autoSummary)
    data += summary.sent.map(\.body) + summary.sent.map { m.personName($0.person) } + summary.fellBack.map { m.personName($0.person) }
    // what the screen shows, as the views put it together
    var shown: [String] = [m.asksTitle ?? "", m.circlesTitle ?? "", m.asksRowLine, m.digest?["title"]?.string ?? "", m.digest?["text"]?.string ?? ""]
    shown += (m.digest?["lines"]?.array ?? []).compactMap { $0["text"]?.string }
    shown += [m.word("summary.line", n: summary.sentCount), m.fellBackLabel(summary)]
    shown += summary.sent.compactMap(\.ownLanguage)  // what went, in his language, when it is shown
    shown += summary.sent.map { m.local.intent($0.intent) } + summary.fellBack.map { m.local.reason($0.reason, person: m.personName($0.person)) }
    for q in m.digestQuestions {
      shown += [q.text, q.detail ?? "", q.name ?? ""] + q.answers.map { m.answerLabel($0) } + q.entries.flatMap { [$0.label, $0.date, $0.time, $0.title ?? ""] }
    }
    for c in m.cards {
      let who = m.personName(c.person)
      shown += [m.readyLine(c), m.circleName(c.circle) ?? "", m.rememberLine(c) ?? "", c.learned?["line"]?.string ?? ""]
      shown += m.leftOutGroups(c.parts, person: who).flatMap { [$0.intent] + $0.lines }
      shown += c.risks.compactMap { m.local.risk($0.code, ["person": who, "from": "", "to": ""], n: $0.dates.count) }
      if let p = c.preview, p != c.body { shown.append(p) }  // the owner's-language preview, when it is shown
    }
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let src = try String(contentsOf: root.appendingPathComponent("Sources/SuslikUI/AsksViews.swift"), encoding: .utf8)
    let counted = Set(src.matches(of: /model\.word\("([A-Za-z_.]+)", n:/).map { String($0.1) })
    let plain = Set(src.matches(of: /model\.word\("([A-Za-z_.]+)"\)/).map { String($0.1) })
    #expect(plain.count > 20 && !counted.isEmpty, "the screen's words were found")
    // each word with the placeholders it declares: the ones its English source has, filled where it is shown
    let en = DemoCircles.words("en"), enLocal = LocalWords(lang: "en")
    let words: [(String, Set<String>)] = plain.map { (m.word($0), Self.placeholders(en[$0]?.string ?? CirclesModel.pendingWords[$0]?["en"])) }
      + counted.map { (m.word($0, n: 2), Self.placeholders(en["\($0)#other"]?.string)) }
    #expect(!words.contains { $0.0.isEmpty }, "every word on the screen is in the ru pack")
    let local = Set(src.matches(of: /\bw\("([a-z_.]+)"/).map { String($0.1) }).map { (m.local($0), Self.placeholders(enLocal($0))) }
    let names = data.filter { !$0.isEmpty }.sorted { $0.count > $1.count }
    let english = (shown.map { ($0, Set<String>()) } + words + local).filter { Self.leftInEnglish($0.0, declared: $0.1, data: names) }.map(\.0)
    #expect(english.isEmpty, "left in English: \(english)")
    #expect(shown.contains { $0.contains("Работа") }, "his circles are named in his language")
    #expect(!m.digestQuestions.isEmpty && m.digestQuestions.allSatisfy { !$0.text.contains(/[A-Za-z]{2,}/) }, "the day signer asks in his language")
  }

  /// Circles' own names in the app's chrome (the Mac's sidebar entry and column title, the phone's menu row and screen
  /// title, Settings ▸ Circles on both) are desk-core's words in the owner's language: the model gives them, and no
  /// place names Asks or Circles in the app's own English except as the stand-in before any words came.
  @Test func circlesNamesInTheChromeAreTheOwnersLanguage() async throws {
    let m = CirclesModel(backend: CirclesServer(lang: "ru"), device: ApproverDevice(service: "test", demo: true), local: LocalWords(lang: "ru"))
    #expect(m.asksTitle == nil && m.circlesTitle == nil, "before any words, the app's own name stands in")
    await m.loadState()
    #expect(m.asksTitle == "Вопросы" && m.circlesTitle == "Круги")
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    var named: [String] = []
    for dir in ["Sources/Suslik", "Sources/SuslikUI", "iOS/App"] {
      let files = FileManager.default.enumerator(at: root.appendingPathComponent(dir), includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []
      // Graphs' "Circles" are the graph's own (the people around someone), not trust circles
      for f in files where f.pathExtension == "swift" && !f.lastPathComponent.hasPrefix("Graph") {
        for (i, l) in try String(contentsOf: f, encoding: .utf8).components(separatedBy: "\n").enumerated()
        where (l.contains("\"Asks\"") || l.contains("\"Circles\"")) && !l.trimmingCharacters(in: .whitespaces).hasPrefix("//") {
          // the enum's own name, read only as the stand-in, or a stand-in after the owner's-language name
          let standIn = l.contains("Title ?? ") || l.contains("case .asks: String(localized: \"Asks\")")
          if !standIn { named.append("\(f.lastPathComponent):\(i + 1): \(l.trimmingCharacters(in: .whitespaces))") }
        }
      }
    }
    #expect(named.isEmpty, "named in the app's English, not the owner's language: \(named)")
    for (file, read) in [("Sources/Suslik/Sections/SectionsColumns.swift", "circles.asksTitle"), ("Sources/Suslik/RootView.swift", "circles.asksTitle"),
                         ("iOS/App/PhoneRoot.swift", "circles.asksTitle"), ("iOS/App/CirclesScreens.swift", "model.asksTitle"),
                         ("Sources/Suslik/SettingsView.swift", "circles.circlesTitle"), ("iOS/App/SettingsScreen.swift", "circles.circlesTitle")] {
      let src = try String(contentsOf: root.appendingPathComponent(file), encoding: .utf8)
      #expect(src.contains(read), "\(file) names circles by \(read)")
    }
  }

  /// desk-core's reasons, in its order (§8.4): its holds before anything, no_approval only over what the app found
  /// ready, and none of them ever readies a card.
  @Test func theServersReasonsOnlyHoldACardBack() {
    for own in ["ready", "no_draft", "first_ask", "blocking", "owner_only"] {
      for hold in ["hold", "over_budget", "suspended"] { #expect(AskCard.held(own, by: hold) == hold) }
      #expect(AskCard.held(own, by: "ready") == own)
      #expect(AskCard.held(own, by: "made_up") == own)
      #expect(AskCard.held(own, by: nil) == own)
    }
    for own in ["ready", "today", "quote"] { #expect(AskCard.held(own, by: "no_approval") == "no_approval") }
    for own in ["no_draft", "unconfirmed", "first_ask", "blocking", "owner_only"] { #expect(AskCard.held(own, by: "no_approval") == own) }
    for why in ["unread", "unreadable"] {
      #expect(AskCard.held("no_draft", by: why) == why)
      for own in ["ready", "blocking", "unconfirmed", "owner_only", "suspended"] { #expect(AskCard.held(own, by: why) == own) }
    }
  }

  /// A gateway that rewords a card (its body) cannot pass it off: the card fails, offers nothing, and is never ready.
  @Test func aForgedCardIsRefused() async throws {
    let server = CirclesServer()
    server.tamper { d in Data(String(decoding: d, as: UTF8.self).replacingOccurrences(of: "evening mostly free", with: "evening free").utf8) }
    let m = await circlesModel(server)
    let dana = try #require(m.cards.first { $0.question.contains("Tuesday 12") })
    #expect(dana.check != .ok)
    #expect(!dana.ready)
    #expect(!m.readyCards.contains { $0.ask == dana.ask })
    // a reworded question fails the asker's assertion too
    server.tamper { d in Data(String(decoding: d, as: UTF8.self).replacingOccurrences(of: "move a sofa", with: "lend money").utf8) }
    await m.loadAsks()
    #expect(m.cards.first { $0.question.contains("lend money") }?.verified == false)
  }

  /// "Send N ready": one envelope, one signature, both decisions; the leaves are the protocol's and verify.
  @Test func oneSignaturePerBatch() async throws {
    let server = CirclesServer()
    let m = await circlesModel(server)
    await m.sendReady(m.readyCards)
    let body = try #require(server.body("api/v1/asks/decisions"))
    let signed = try Envelope.Signed(wire: body)
    #expect(signed.env["op"]?.string == "asks.decide")
    #expect(signed.leaves.count == 4)
    #expect(signed.leaves.allSatisfy { CirclesModel.batchable([$0.leaf]) }, "a batch carries no change leaf and no owner body")
    let pub = try #require(m.device.pub)
    for l in signed.leaves {
      #expect(Envelope.verifyLeaf(env: signed.env, leaf: l.leaf, index: l.index, path: l.path, sig: signed.sig, pub: pub))
    }
    let sender = try #require(signed.leaves.first { $0.leaf["t"]?.string == "decision.sender" }?.leaf)
    let card = try #require(m.cards.first { $0.ask == sender["ask"]?.string })
    #expect(sender["body_sha256"]?.string == (try AskCard.textSHA(card.body!)))
    #expect(sender["card_sha256"]?.string == card.cardSHA256)
    #expect(server.writes.filter { $0.path == "api/v1/asks/decisions" }.count == 1)
  }

  /// Offline, a decision is signed at once and waits under its key; the same key goes out when the server is back.
  @Test func anOfflineDecisionWaitsUnderOneKey() async throws {
    let server = CirclesServer()
    let m = await circlesModel(server)
    let card = try #require(m.readyCards.first)
    server.down()
    await m.send(card)
    #expect(m.queue.pending.count == 1)
    #expect(m.decidedHere.contains(card.ask))
    #expect(m.notice?.text == m.word("willSendOnline"))
    server.down(false)
    await m.queue.flush(server)
    #expect(m.queue.isEmpty)
    let keys = server.asked.filter { $0.path == "api/v1/asks/decisions" }.map(\.key)
    #expect(keys.count == 2 && keys[0] == keys[1] && keys[0] != nil)
  }

  /// A circle's Save is one envelope: its name in `changes`, its policy and members in `release`; the chains the
  /// app replays afterwards show them. Someone of another circle comes in a move of their own (CirclesMembersTests).
  @Test func theCirclesEditorSavesOneEnvelope() async throws {
    let server = CirclesServer()
    let m = await circlesModel(server)
    let p = CirclesLedger.Policy(Ticks.Choice(levels: ["availability": 1]))
    let id = try #require(await m.createCircle(name: "Climbing club", urgent: false, policy: p, members: []))
    await m.saveCircle(id, name: "Climbing club", urgent: nil, policy: nil, members: ["pe_MARCOAAA"])
    let signed = try Envelope.Signed(wire: try #require(server.body("api/v1/trust-circles")))
    #expect(Set(signed.leaves.compactMap { $0.leaf["op"]?.string }) == ["circle.name", "policy.set2"])
    #expect(m.circleName(id) == "Climbing club")
    #expect(m.ledger.policy(id)?.ticks.levels["availability"] == 1 && m.ledger.policy(id)?.intents["availability"] == "free_busy_day")
    // one circle per person: Marco left Work when he joined
    #expect(m.ledger.circle(of: "pe_MARCOAAA") == id)
    #expect(!m.ledger.members("tc_WORKAAAA").contains("pe_MARCOAAA"))
  }

  /// Commit before reveal: the credential hash is signed before the nonce, and only the right code confirms.
  @Test func confirmingADeviceNeedsTheRightCode() async throws {
    let server = CirclesServer()
    let m = await circlesModel(server)
    let dev = try #require(m.askersAnswer?["people"]?.array?.first { $0["id"]?.string == "pe_PRIYAAAA" }?["devices"]?.array?.first)
    let h = try #require(dev["cred_sha256"]?.string), pub = try #require(dev["cred_pub"]?.string)
    await m.sendNonce(asker: "as_PRIYAAAA", credSHA256: h)
    let nonce = try #require(m.ledger.nonce("as_PRIYAAAA", cred: h))
    let code = try Asker.confirmationCode(credPub: pub, askerID: "as_PRIYAAAA", nonce: nonce)
    let wrong = String(format: "%06d", (Int(code)! + 1) % 1_000_000)
    #expect(await m.confirmDevice(asker: "as_PRIYAAAA", credSHA256: h, credPub: pub, typed: wrong) == false)
    #expect(m.ledger.devices("as_PRIYAAAA")[h] == .nonceSent)
    #expect(await m.confirmDevice(asker: "as_PRIYAAAA", credSHA256: h, credPub: pub, typed: code))
    #expect(m.ledger.devices("as_PRIYAAAA")[h] == .confirmed)
  }

  @Test func revokingAnAskerIsSignedAndRecorded() async throws {
    let server = CirclesServer()
    let m = await circlesModel(server)
    await m.revoke(asker: "as_MARCOAAA")
    #expect(server.writes.contains { $0.method == "DELETE" && $0.path == "api/v1/askers/as_MARCOAAA" })
    #expect(m.ledger.askerRevoked("as_MARCOAAA"))
    #expect(m.ledger.devices("as_MARCOAAA").values.allSatisfy { $0 == .revoked })
  }

  /// The digest's sealed calendar question: checked against the day signer's genesis key, opened with the audit key,
  /// and answered by signing exactly the change inside it.
  @Test func digestQuestionsAreOpenedAndAnswered() async throws {
    let server = CirclesServer()
    let m = await circlesModel(server)
    let q = try #require(m.digestQuestions.first), raw = try #require(m.digest?["questions"]?.array?.first)
    #expect(q.answers.map(\.id) == ["mine", "shared", "not_mine"])
    await m.answer(q, q.answers[1])
    let signed = try Envelope.Signed(wire: try #require(server.body("api/v1/circles/changes")))
    #expect(signed.leaves.first?.leaf["body"]?["class"]?.string == "shared")
    // replayed by the relay, the question he answered is not shown again
    #expect(DigestQuestion.open(raw, components: m.ledger.pinnedComponents, auditSeeds: [ApproverDevice.demoAuditSeed], answered: m.digestMemory.answered) == .answered)
    #expect(m.digestQuestions.map(\.kind) == ["seen"])
  }

  /// The chains are replayed from the pinned genesis: another genesis is refused and nothing from it is trusted.
  @Test func anotherGenesisIsRefused() async throws {
    let m = await circlesModel()
    var l = CirclesLedger()
    let logs = try Value.parse(json: try await CirclesServer().demo.sectionsData("GET", "api/v1/logs", query: [], body: nil))
    l.take(logs, pinned: m.ledger.state!.fingerprint)
    #expect(l.state == nil && l.failure != nil)
  }

  // feature: contours.edit
  // feature: contours.quote
  /// Memory ▸ Contours tells circles: reading the list signs nothing (the first one waits for "Confirm all names"), a flag
  /// switched signs the new list, and a fact marked quotable signs `quote.mark` to the
  /// circles whose policy allows its contours, bound to the hash of the text he saw.
  @Test func contourChangesAreSigned() async throws {
    let server = CirclesServer()
    let m = await circlesModel(server)
    let c = ContoursModel(backend: server)
    c.signing = m
    func signed(_ op: String) throws -> [Envelope.Signed] {
      try server.bodies("api/v1/circles/changes").map { try Envelope.Signed(wire: $0) }.filter { $0.env["op"]?.string == op }
    }
    await c.load()
    await m.contoursChanged(try #require(c.shown?.contours))
    #expect(server.writes.isEmpty)
    let work = try #require(c.contour("ct_wk6t3jcz"))
    await c.setFlag(work, "never_out", on: true)
    let second = try #require(try signed("contours.set").last?.leaves.first?.leaf["body"]?["contours"]?.array)
    #expect(try signed("contours.set").count == 1)
    #expect(second.count == c.shown?.contours.count)
    #expect(second.first { $0["id"]?.string == "ct_hq4m7xke" }?["never_out"]?.bool == true)
    #expect(second.first { $0["id"]?.string == "ct_wk6t3jcz" }?["never_out"]?.bool == true)
    // a quotable fact of "Tastes and plans", which Close friends may hear about
    let item = ContourItems.Item(ref: "edge:4f1c2a90-1d2e-4c3b-9a01-6b7c8d9e0f11", kind: "edge", sha256: "", text: "Alex likes long train trips",
                                 source: "Notes", at: nil, contours: [.init(id: "ct_ts5v4nby", name: "Tastes and plans", conf: nil, by: "owner")],
                                 why: "", whyText: "", notes: [], quote: nil)
    await c.answer(item, .quote)
    let mark = try #require(try signed("quote.mark").first?.leaves.first?.leaf["body"])
    #expect(mark["key"]?.string == item.ref)
    #expect(mark["sha256"]?.string == Bytes.hex(Bytes.sha256(Data(item.text.utf8))))
    #expect(mark["receivers"]?["circles"]?.array == [.text("tc_CLOSEAAA")])
  }

  // feature: asks.decide
  /// "Add to calendar" reads the slot as a card carries it, with its offset or in UTC.
  @Test func aSlotStartIsRead() {
    #expect(CalendarAdd.start("2026-12-18T19:00:00+01:00") == Date(timeIntervalSince1970: 1_797_616_800))
    #expect(CalendarAdd.start("2026-12-18T18:00:00Z") == Date(timeIntervalSince1970: 1_797_616_800))
    #expect(CalendarAdd.start("2026-12-18T18:00:00.000Z") == Date(timeIntervalSince1970: 1_797_616_800))
    #expect(CalendarAdd.start("Friday evening") == nil)
  }

  // feature: askers.reinvite
  /// "Re-invite everyone": one envelope, a new invite leaf per person, a link for each kept on this device only.
  @Test func reinvitingEveryoneIsOneEnvelope() async throws {
    let server = CirclesServer()
    let m = await circlesModel(server)
    await m.loadAskers()
    let people = ["pe_DANAAAAA", "pe_MARCOAAA", "pe_PRIYAAAA", "pe_SAMOAAAA", "pe_NOORAAAA"]
    let had = Dictionary(uniqueKeysWithValues: people.map { ($0, m.ledger.askers(of: $0)) })
    await m.reinviteAll()
    let s = try Envelope.Signed(wire: try #require(server.body("api/v1/askers/reinvite-all")))
    #expect(s.leaves.count == 5)
    #expect(Set(s.leaves.compactMap { $0.leaf["body"]?["person"]?.string }) == ["pe_DANAAAAA", "pe_MARCOAAA", "pe_PRIYAAAA", "pe_SAMOAAAA", "pe_NOORAAAA"])
    #expect(s.leaves.allSatisfy { $0.leaf["obj"]?.string == $0.leaf["body"]?["asker"]?.string })
    // each person's own asker from before, its token replaced: no second asker for anyone
    #expect(s.leaves.allSatisfy { l in had[l.leaf["body"]?["person"]?.string ?? ""]?.last == l.leaf["body"]?["asker"]?.string })
    #expect(people.allSatisfy { m.ledger.askers(of: $0) == had[$0] }, "no one gained a second asker")
    #expect(m.invites.count == 5)
    // the token is in the link and nowhere in what was sent
    let sent = String(decoding: try #require(server.bodyData("api/v1/askers/reinvite-all")), as: UTF8.self)
    for link in m.invites.values {
      let token = try #require(URLComponents(string: link.absoluteString.replacingOccurrences(of: "/#", with: "/?"))?.queryItems?.first { $0.name == "t" }?.value)
      #expect(!sent.contains(token))
    }
  }

  // MARK: one card, a batch, and a held verdict (spec §8.3, frontdesk/PROTOCOL.md)

  /// One card is `asks.decide1`, even with Remember's change leaf; a batch of one is too.
  @Test func oneCardIsDecide1() async throws {
    let server = CirclesServer()
    let m = await circlesModel(server)
    let marco = try #require(m.readyCards.first { $0.person == "pe_MARCOAAA" })
    await m.send(marco)
    let one = try Envelope.Signed(wire: try #require(server.body("api/v1/asks/decisions")))
    #expect(one.env["op"]?.string == "asks.decide1")
    let dana = try #require(m.readyCards.first { $0.person == "pe_DANAAAAA" })
    await m.sendReady([dana])
    #expect(try Envelope.Signed(wire: try #require(server.body("api/v1/asks/decisions"))).env["op"]?.string == "asks.decide1")
    #expect(Envelope.label(op: "asks.decide1") == Envelope.labelDecide)
  }

  /// The app's decision leaves are the protocol's, byte for byte: each decision in envelope.json built again from its
  /// own values (salts and all) gives the same dCBOR and the same leaf hash, and the page leaf has exactly its keys.
  @Test func theDecisionLeavesAreEnvelopeJSONsBytes() throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    let v = try Value.parse(json: try Data(contentsOf: root.appendingPathComponent("CirclesCoreTests/Vectors/envelope.json")))
    var built = 0
    for c in v["cases"]?.array ?? [] {
      let leaves = c["leaves"]?.array ?? []
      for l in leaves where l["leaf"]?["t"]?.string == "decision.sender" {
        let sender = try #require(l["leaf"])
        let pageLeaf = try #require(leaves.first { Bytes.hex(try! Envelope.leafHash($0["leaf"]!)) == sender["page_leaf"]?.string })
        let page = try #require(pageLeaf["leaf"])
        #expect(Set(page.object?.keys.map { $0 } ?? []) == ["t", "salt", "ask", "ask_sha256", "body_sha256", "to", "heads_approvers"])
        let pair = try AskCard.decisionPair(
          ask: sender["ask"]!.string!, askSHA256: sender["ask_sha256"]!.string!, kind: sender["kind"]!.string!, cardSHA256: sender["card_sha256"]!.string!,
          to: sender["to"]!, bodySHA256: sender["body_sha256"]!.string!, previewSHA256: sender["preview_sha256"]!.string!,
          headsApprovers: page["heads_approvers"]!.string!, body: sender["body"]?["text"]?.string, check: sender["check"]?.string,
          second: sender["second"]?.bool ?? false, parts: sender["parts"]?.array, flagged: sender["flagged"]?.bool ?? false,
          widen: sender["widen"]?.string, salts: (page["salt"]!.string!, sender["salt"]!.string!))
        #expect(try DCBOR.encode(pair[0]) == DCBOR.encode(page), "\(c["name"]!): the page leaf")
        #expect(try DCBOR.encode(pair[1]) == DCBOR.encode(sender), "\(c["name"]!): the sender leaf")
        #expect(Bytes.hex(try Envelope.leafHash(pair[0])) == pageLeaf["leaf_hash"]?.string)
        #expect(Bytes.hex(try Envelope.leafHash(pair[1])) == l["leaf_hash"]?.string)
        built += 1
      }
    }
    #expect(built == 3)
  }

  /// A card's own decision names its ask on the page leaf too (desk-core and the senders refuse a page leaf without it).
  @Test func aCardsPageLeafNamesItsAsk() async throws {
    let server = CirclesServer()
    let m = await circlesModel(server)
    let c = try #require(m.readyCards.first)
    let leaves = try #require(m.decisionLeaves(c, remember: false))
    let page = try #require(leaves.first { $0["t"]?.string == "decision.page" })
    #expect(page["ask"]?.string == c.ask)
    #expect(page.object?.count == 7)
  }

  /// A change leaf or an owner body keeps a card out of a batch.
  @Test func aBatchTakesTemplateDecisionsOnly() throws {
    let change = Envelope.changeLeaf(chain: "release", op: "policy.widen", obj: "widen:pe_X:availability", baseVersion: 0, body: [:])
    let owner: Value = ["t": "decision.sender", "kind": "owner", "body": ["text": "Mine."], "second": true]
    let template: Value = ["t": "decision.sender", "kind": "template"]
    let page: Value = ["t": "decision.page"]
    #expect(CirclesModel.batchable([page, template]))
    #expect(!CirclesModel.batchable([page, template, change]))
    #expect(!CirclesModel.batchable([page, owner]))
  }

  /// A held verdict: Send alone signs nothing; only the confirmation screen's "Send anyway" (confirmHeld) signs, and
  /// then with `second: true`, as one card; a verdict that did not hold has no confirmation to give.
  @Test func aHeldAnswerNeedsItsOwnConfirmation() async throws {
    let server = CirclesServer()
    let m = await circlesModel(server)
    let sofa = try #require(m.openCards.first { $0.parts.first?.intent == "other" })
    let body = try #require(await m.checkOwnerBody(sofa, text: "Sorry, I'm at the clinic with Marco Rossi that morning.", lang: "en").checking)
    let v = try #require(await m.verdict(sofa, body: body))
    #expect(v.held && v.names == ["Marco Rossi"] && v.contours == ["ct_hq4m7xke"])
    // one tap: nothing signed, nothing posted
    await m.sendOwner(sofa, body: body, verdict: v)
    #expect(server.writes.filter { $0.path == "api/v1/asks/decisions" }.isEmpty)
    // a confirmation of another verdict does not do either
    var other = CirclesModel.Verdict(cls: "held", sha: String(repeating: "0", count: 64))
    other.names = ["Marco Rossi"]
    await m.sendOwner(sofa, body: body, verdict: v, confirmation: m.confirmHeld(other))
    #expect(server.writes.filter { $0.path == "api/v1/asks/decisions" }.isEmpty)
    // its own confirmation: signed alone, second: true
    await m.sendOwner(sofa, body: body, verdict: v, confirmation: m.confirmHeld(v))
    let signed = try Envelope.Signed(wire: try #require(server.body("api/v1/asks/decisions")))
    #expect(signed.env["op"]?.string == "asks.decide1")
    let sender = try #require(signed.leaves.first { $0.leaf["t"]?.string == "decision.sender" }?.leaf)
    #expect(sender["second"]?.bool == true && sender["kind"]?.string == "owner" && sender["check"]?.string == v.sha)
    #expect(m.confirmHeld(CirclesModel.Verdict(cls: "proceed", sha: v.sha)) == nil)
  }

  /// Only the held confirmation screen confirms: confirmHeld appears in HeldConfirmScreen and nowhere else on screen.
  @Test func onlyTheConfirmationScreenConfirmsAHeldAnswer() throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    var callers: [String] = []
    for dir in ["Sources/SuslikUI", "Sources/Suslik", "iOS/App"] {
      for case let f as URL in FileManager.default.enumerator(at: root.appendingPathComponent(dir), includingPropertiesForKeys: nil)! where f.pathExtension == "swift" {
        var inSheet = false
        for line in try String(contentsOf: f, encoding: .utf8).split(separator: "\n", omittingEmptySubsequences: false) {
          if line.hasPrefix("struct ") || line.hasPrefix("public struct ") || line.hasPrefix("private struct ") { inSheet = line.contains("struct HeldConfirmScreen") }
          if line.contains("confirmHeld(") && !inSheet { callers.append("\(f.lastPathComponent): \(line.trimmingCharacters(in: .whitespaces))") }
        }
      }
    }
    #expect(callers.isEmpty, "\(callers)")
  }

  // MARK: Remember (server review #139): what is shown is what is signed, about this card's person and ask, once

  @Test func rememberIsShownFromTheLeafItSigns() async throws {
    let m = await circlesModel()
    let c = try #require(m.openCards.first { $0.widen != nil && $0.hasAllDrafts })
    let w = try #require(c.widen)
    let leaf = try #require(m.rememberLeaf(c))
    let b = try #require(leaf["body"])
    #expect(b["person"]?.string == c.person && b["from_ask"]?.string == c.ask)
    let line = try #require(m.rememberLine(c))
    // desk-core's widen.intent over the signed body's intent and precision (the card's header names the person)
    #expect(line == m.local("widen.intent", ["intent": m.local.intent(b["intent"]?.string ?? ""), "precision": m.local.precision(b["precision"]?.string ?? ""),
                                              "was": m.local.precision(w["was"]?.string ?? "none")]))
    #expect(line.contains(m.local.intent(b["intent"]?.string ?? "")))
    // a different widening for the same person and ask: the line says that one, not the card's
    var other = w.object ?? [:]
    other["intent"] = "whereabouts"; other["precision"] = "country"
    let shown = try #require(m.rememberLine(c, widen: .object(other)))
    #expect(shown.contains(m.local.intent("whereabouts")) && shown != line)
  }

  @Test func rememberAboutAnotherPersonOrAskIsNeverSigned() async throws {
    let m = await circlesModel()
    let c = try #require(m.openCards.first { $0.widen != nil && $0.hasAllDrafts })
    var w = try #require(c.widen?.object)
    #expect(m.decisionLeaves(c, remember: true) != nil)
    w["person"] = "pe_SOMEONEE"
    #expect(m.decisionLeaves(c, remember: true, widen: .object(w)) == nil)
    #expect(m.rememberLine(c, widen: .object(w)) == nil)
    w["person"] = .text(c.person); w["from_ask"] = "ak_ANOTHER0"
    #expect(m.decisionLeaves(c, remember: true, widen: .object(w)) == nil)
    #expect(m.rememberLine(c, widen: .object(w)) == nil)
  }

  /// A counted word reads its plural form in the language the served words name; words naming none this app knows
  /// read #other, said once in the log, and never stop the screen.
  @Test func countedWordsReadTheirFormAndOtherInALanguageNotKnownHere() async throws {
    let m = await circlesModel()
    #expect(m.word("summary.line", n: 1) == "1 answer went automatically" && m.word("summary.line", n: 2) == "2 answers went automatically")
    #expect(!m.saidUnknownLanguage)
    m.learn(["words": ["lang": "xx", "summary.line#one": "{n} one", "summary.line#other": "{n} other"]])
    #expect(m.word("summary.line", n: 1) == "1 other" && m.word("summary.line", n: 5) == "5 other")
    #expect(m.saidUnknownLanguage)
  }

  // MARK: the invite link's name (PROTOCOL, the invite link, field n): unsigned, editable on the link's own card

  /// The name starts as his display name for askers (the signed owner.name), and an edit reaches the link: a new
  /// `n`, base64url of the cleaned name, after the signed fields, which stay as they were.
  /// A re-invite names the asker the person has, with a fresh token and expiry: desk-core replaces that asker's token,
  /// so the old link stops working and their devices and any suspension stay. Only a first invite mints an asker id,
  /// and the page keeps the newest link alone.
  @Test func twoInvitesForOnePersonCarryOneAskerID() async throws {
    let server = CirclesServer()
    let m = await circlesModel(server)
    await m.loadAskers()
    let person = "pe_PRIYAAAA"
    let had = try #require(m.ledger.askers(of: person).last)
    let first = try #require(await m.invite(person)), second = try #require(await m.invite(person))
    let sent = try server.bodies("api/v1/askers/invites").map { try Envelope.Signed(wire: $0).leaves[0].leaf }
    #expect(sent.count == 2 && sent.allSatisfy { $0["body"]?["asker"]?.string == had && $0["obj"]?.string == had })
    #expect(sent[0]["body"]?["token_sha256"] != sent[1]["body"]?["token_sha256"], "a fresh token each time")
    #expect(sent.allSatisfy { ($0["body"]?["expires_at"]?.int ?? 0) > m.now() }, "a fresh expiry each time")
    #expect(first != second && m.invites[had] == second && m.ledger.askers(of: person) == [had], "the newest link, one asker")
    #expect(m.inviteWord(person) == m.word("asker.reinvite"))
    // only the very first invite mints one
    let new = try #require(await m.newPerson(name: "Lena Brandt", circle: nil))
    #expect(m.ledger.askers(of: new).isEmpty && m.inviteWord(new) == m.word("invite"))
    _ = try #require(await m.invite(new))
    let minted = try #require(m.ledger.askers(of: new).first)
    #expect(minted != had && minted.hasPrefix("as_") && m.inviteWord(new) == m.word("asker.reinvite"))
  }

  /// A peer asker (federation) is no invite's: a person bound only through one gets "invite" and a freshly minted link
  /// asker on the first invite, never the peer's id, and the second invite reuses that link asker.
  @Test func aPeerAskerIsNeverAnInvitesAsker() async throws {
    let server = CirclesServer()
    let m = await circlesModel(server)
    await server.demo.addPeerPerson("pe_ORLAAAAA", name: "Orla Kent", peer: "as_PEERORLA")
    await m.loadLogs()
    #expect(m.ledger.askers(of: "pe_ORLAAAAA") == ["as_PEERORLA"], "bound through the peer alone")
    #expect(m.inviteWord("pe_ORLAAAAA") == m.word("invite"))
    func sentAsker() throws -> String? { try server.bodies("api/v1/askers/invites").last.flatMap { try Envelope.Signed(wire: $0).leaves.first?.leaf["body"]?["asker"]?.string } }
    _ = try #require(await m.invite("pe_ORLAAAAA"))
    let first = try #require(try sentAsker())
    #expect(first != "as_PEERORLA" && first.hasPrefix("as_"), "a freshly minted link asker, never the peer's")
    #expect(m.inviteWord("pe_ORLAAAAA") == m.word("asker.reinvite"))
    _ = try #require(await m.invite("pe_ORLAAAAA"))
    #expect(try sentAsker() == first, "the second invite reuses the link asker")
  }

  /// The circles screens have one action menu (MoreMenu): a screen that builds its own "⋯" fails here. A question card
  /// has none (design 07, Android's #65): its actions are its buttons, the ones it needs, in a row that wraps.
  @Test func theCirclesScreensHaveOneActionMenu() throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    for file in ["Sources/SuslikUI/AsksViews.swift", "Sources/SuslikUI/CirclesViews.swift", "iOS/App/CirclesScreens.swift"] {
      let src = try String(contentsOf: root.appendingPathComponent(file), encoding: .utf8)
      #expect(!src.contains("ellipsis"), "\(file) builds its own action menu: use MoreMenu")
      #expect(!src.contains(".menuIndicator(.hidden)"), "\(file) builds its own action menu: use MoreMenu")
    }
    let asks = try String(contentsOf: root.appendingPathComponent("Sources/SuslikUI/AsksViews.swift"), encoding: .utf8)
    #expect(!asks.contains("MoreMenu(") && !asks.contains("Menu {"), "a question card's actions hidden in a menu")
    #expect(asks.contains("FlowRow {") && asks.contains("layoutProbe(\"\\(card.ask) send\")"), "the card's actions are its buttons")
  }

  /// desk-core refuses an invite that would give a person a second link asker (422 person_has_asker): its own words
  /// show, and nothing is kept.
  @Test func aSecondAskerRefusedShowsTheServersWords() async throws {
    let server = CirclesServer()
    let m = await circlesModel(server)
    await m.loadAskers()
    let words = "Priya Nair already has an invite link: re-invite them instead"
    server.refuseWrites(GatewayError(status: 422, message: words, body: Data(#"{"error": "\#(words)", "code": "person_has_asker"}"#.utf8)))
    let before = m.invites
    #expect(await m.invite("pe_PRIYAAAA") == nil)
    #expect(m.notice?.text == words && m.notice?.bad == true && m.invites == before)
  }

  @Test func theInviteLinkCarriesHisNameAndAnEditReachesIt() async throws {
    let m = await circlesModel()
    #expect(m.inviteName == m.ledger.ownerName && !m.inviteName.isEmpty)
    let signed = try #require(CirclesModel.inviteLink(host: "ask.example.net", asker: "as_TEST0001", token: Data(repeating: 7, count: 16), fingerprint: "4f2a91c0"))
    let named = CirclesModel.named(signed, m.inviteName)
    #expect(named.absoluteString == signed.absoluteString + "&n=" + Bytes.b64u(Data(m.inviteName.utf8)))
    let edited = CirclesModel.named(named, "  Sam\u{202E}my ")
    #expect(edited.absoluteString == signed.absoluteString + "&n=" + Bytes.b64u(Data("Sammy".utf8)))
    #expect(edited.fragment?.components(separatedBy: "n=").count == 2, "one n, the edit's")
    // nothing left after the clean: the field is left out, the signed fields stay
    #expect(CirclesModel.named(named, "\u{200E} \u{7}").absoluteString == signed.absoluteString)
  }

  /// The card shows the link with his name, its QR too: what he shares is what he sees.
  @Test func theInviteCardShowsAndSharesTheNamedLink() throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let src = try String(contentsOf: root.appendingPathComponent("Sources/SuslikUI/CirclesViews.swift"), encoding: .utf8)
    let card = try #require(src.range(of: "let link = CirclesModel.named(signed, inviteName ?? model.inviteName)").map { String(src[$0.upperBound...].prefix(1200)) })
    #expect(card.contains("PairQR(text: link.absoluteString") && card.contains("Text(link.absoluteString)") && card.contains("Platform.copy(link.absoluteString)"))
    #expect(!card.contains("signed.absoluteString"))
  }

  /// One fingerprint: the committed genesis's (its time inside C), pinned by the replay, carried by an invite link's
  /// `f`, and what the screens show in short; never the hash of the genesis file.
  @Test func theLinkPinsTheFingerprintTheReplayPinned() async throws {
    let m = await circlesModel()
    let st = try #require(m.ledger.state)
    let graw = try DCBOR.encode(st.genesis)
    #expect(st.fingerprint == (try Genesis.fingerprint(graw)) && st.fingerprint != Bytes.hex(Bytes.sha256(graw)))
    let link = try #require(await m.invite("pe_DANAAAAA"))
    let f = link.fragment?.split(separator: "&").first { $0.hasPrefix("f=") }.map { String($0.dropFirst(2)) }
    #expect(f == st.fingerprint)
  }

  @Test func rememberSignsExactlyOneWideningAndNoneWithout() async throws {
    let m = await circlesModel()
    let c = try #require(m.openCards.first { $0.widen != nil && $0.hasAllDrafts })
    let with = try #require(m.decisionLeaves(c, remember: true))
    let widens = CirclesModel.widenLeaves(with)
    #expect(widens.count == 1)
    // the sender leaf names that very leaf
    let hash = try Bytes.hex(Envelope.leafHash(try #require(widens.first)))
    #expect(with.contains { $0["t"]?.string == "decision.sender" && $0["widen"]?.string == hash })
    let without = try #require(m.decisionLeaves(c, remember: false))
    #expect(CirclesModel.widenLeaves(without).isEmpty)
  }
}
