import CirclesCore
import Foundation
import Synchronization
import Testing
@testable import SuslikKit

// feature: asks.decide
// feature: asks.list
// A card left open: its flag statement holds for two hours, and after that the card is a little old, not a forged one.
// Every name is invented.

@MainActor @Suite(.serialized) struct AskExpiryTests {
  nonisolated static let dana = "ak_DEMO0AAAAAAAAAAA", hour: Int64 = 3_600_000

  /// [server]'s asks with the demo's card [ask] signed again after [change] had its way with its object.
  private func resign(_ server: CirclesServer, _ ask: String = AskExpiryTests.dana, _ change: @escaping @Sendable (DemoCircles, Value) -> Value) async {
    let demo = await server.demo.account.circles
    server.tamper { d in
      guard let v = try? Value.parse(json: d), let cards = v["cards"]?.array else { return d }
      return v.setting("cards", .array(cards.map { c in
        guard let o = c["card"]?["obj"], o["ask"]?.string == ask else { return c }
        let o2 = change(demo, o)
        return c.setting("card", demo.signed("desk-core", "card", o2)).setting("card_sha256", .text((try? Bytes.dhash(o2)) ?? ""))
      })).jsonData
    }
  }

  /// At two hours, at three, and the next morning: nothing about the card failed, it is ready no more, it is in no
  /// "Send N ready", and its answer as drafted can't be sent until the days are checked again. His own words can.
  @Test func anOldFlagHoldsTheCardBackAndNothingMore() async throws {
    for late in [2 * Self.hour, 3 * Self.hour, 14 * Self.hour] {
      let server = CirclesServer(), m = await circlesModel(server)
      let until = try #require(m.cards.first { $0.ask == Self.dana }?.flagUntil), start = until - 2 * Self.hour
      m.now = { until - 1 }
      m.recheck()
      #expect(m.readyCards.contains { $0.ask == Self.dana } && m.nextExpiry == until)
      m.now = { start + late }
      m.recheck()
      let c = try #require(m.cards.first { $0.ask == Self.dana })
      #expect(c.check == .ok && c.flag == nil && !c.draftMayGo && !c.ready && c.readyCode == "stale", "\(late): \(c.check) \(c.readyCode)")
      #expect(m.readyCards.isEmpty && m.nextExpiry == nil && m.cards.allSatisfy { $0.verified })
      #expect(m.readyLine(c) == m.word("days.checkedAgain") && !m.readyLine(c).isEmpty)
      let sofa = try #require(m.cards.first { $0.someDrafts })
      #expect(sofa.proposal(.partial) != nil && !sofa.draftMayGo && m.proposal(sofa, .partial) == nil && m.proposal(sofa, .refusal) != nil)
      try await Self.onlyHisOwnWordsGo(m, server, c)
    }
  }

  /// A statement that isn't the day signer's, is about another person, or says nothing, is a failed check at any hour.
  @Test func aWrongFlagStillFails() async throws {
    let cases: [(String, @Sendable (DemoCircles, Value) -> Value)] = [
      ("another signer", { $0.signed("desk-export", "flags", $1) }),
      ("another person", { $0.signed("day-signer", "flags", $1.setting("person", "pe_MARCOAAA")) }),
      ("no word", { $0.signed("day-signer", "flags", $1.setting("flag", .null)) }),
      ("no end", { $0.signed("day-signer", "flags", $1.setting("not_after", .null)) }),
    ]
    for (what, change) in cases {
      let server = CirclesServer()
      await resign(server) { demo, o in o.setting("flag", change(demo, o["flag"]!["obj"]!)) }
      let m = await circlesModel(server)
      let c = try #require(m.cards.first { $0.ask == Self.dana })
      #expect(c.check == .failed("flag signature") && !c.ready, "\(what)")
      m.now = { Int64(Date().timeIntervalSince1970 * 1000) + 3 * Self.hour }
      m.recheck()
      #expect(m.cards.first { $0.ask == Self.dana }?.check == .failed("flag signature"), "\(what), later")
    }
    // the same card signed again unchanged is fine: it is the statement that failed
    let server = CirclesServer()
    await resign(server) { _, o in o }
    let m = await circlesModel(server)
    #expect(m.cards.first { $0.ask == Self.dana }?.ready == true)
  }

  /// A warning that ran out is being checked again like any other: the draft waits for the next statement.
  @Test func anOldWarningIsCheckedAgain() async throws {
    let server = CirclesServer()
    await resign(server) { demo, o in o.setting("flag", demo.signed("day-signer", "flags", o["flag"]!["obj"]!.setting("flag", true))) }
    let m = await circlesModel(server)
    m.now = { Int64(Date().timeIntervalSince1970 * 1000) + 3 * Self.hour }
    m.recheck()
    let c = try #require(m.cards.first { $0.ask == Self.dana })
    #expect(c.verified && c.readyCode == "stale" && c.flag == nil && c.saidRisks.isEmpty)
    try await Self.onlyHisOwnWordsGo(m, server, c)
  }

  /// The answer as drafted is offered by nothing on [c] and signed by nothing; his own words and the polite no go, and
  /// say nothing about a warning.
  static func onlyHisOwnWordsGo(_ m: CirclesModel, _ server: CirclesServer, _ c: AskCard) async throws {
    let before = server.writes.count
    await m.send(c)
    #expect(m.proposal(c, .partial) == nil && m.proposal(c, .refusal) != nil)
    #expect(server.writes.count == before, "the draft went out with its days unchecked")
    for d in [AskCard.Decision.drafted, .sentence("See you.")] {
      #expect(throws: (any Error).self) { try c.decisionLeaves(d, headsApprovers: "h") }
    }
    for d in [AskCard.Decision.owner("Tuesday suits me."), .proposal(try #require(c.proposal(.refusal)))] {
      let sender = try #require(try c.decisionLeaves(d, headsApprovers: "h").first { $0["t"]?.string == "decision.sender" })
      #expect(sender["flagged"] == nil, "\(d)")
    }
  }

  /// One calendar that can't be read warns on every card at once: nothing can go together, and each card says why it
  /// waits. With one answer ready, or with nothing drafted, nothing is warned together.
  @Test func withEveryDraftWarnedTheDigestSaysWhy() async throws {
    let server = CirclesServer(), demo = await server.demo.account.circles
    let warn = { (all: Bool, flag: Value) -> @Sendable (Data) -> Data in
      { d in
        guard let v = try? Value.parse(json: d), let cards = v["cards"]?.array else { return d }
        return v.setting("cards", .array(cards.map { c in
          guard let o = c["card"]?["obj"], let f = o["flag"]?["obj"], all || o["ask"]?.string == Self.dana else { return c }
          let o2 = o.setting("flag", demo.signed("day-signer", "flags", f.setting("flag", flag)))
          return c.setting("card", demo.signed("desk-core", "card", o2)).setting("card_sha256", .text((try? Bytes.dhash(o2)) ?? ""))
        })).jsonData
      }
    }
    let m = await circlesModel(server)
    #expect(!m.nothingGoesTogether && m.readyCards.count == 2)
    server.tamper(warn(false, true))
    await m.loadAsks()
    #expect(!m.nothingGoesTogether && m.readyCards.count == 1, "one can still go")
    server.tamper(warn(true, true))
    await m.loadAsks()
    #expect(m.readyCards.isEmpty && m.nothingGoesTogether && !m.word("ready.none").isEmpty)
    // the tab has no "Send N ready" any more (design 07): each warned card says why it waits, on its own card
    let warned = m.waitingCards.filter { $0.verified && $0.hasAllDrafts && $0.blocking }
    #expect(!warned.isEmpty && warned.allSatisfy { !m.readyLine($0).isEmpty && !["ready", "needs_answer"].contains(DigestGroups.group($0.readyCode)) })
    // each of them sent by itself: none left to say it about
    for c in m.waitingCards where c.blocking && c.hasAllDrafts { await m.send(c) }
    #expect(!m.nothingGoesTogether)
    let src = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("Sources/SuslikUI/AsksViews.swift"), encoding: .utf8)
    // ... where the card draws its ready line for every group but the two a written answer leaves out
    #expect(src.contains(#"private static let writtenSaysNothing: Set<String> = ["ready", "needs_answer"]"#) && src.contains("Text(model.readyLine(card))"))
    #expect(!src.contains("sendReady"), "a batch Send back: say again why nothing goes together")
  }

  /// A question the model could not read yet, or never will: the card says so in his words, never that the asker wanted no
  /// AI, and his own answer and the polite no stay. A hold still comes before it.
  @Test(arguments: ["unread", "unreadable", "hold", "over_budget"]) func aQuestionNobodyReadSaysWhy(why: String) async throws {
    let server = CirclesServer()
    await resign(server) { _, o in
      o.setting("parse", .null).setting("parts", []).setting("body", .null).setting("flag", .null).setting("risk", []).setting("ready_reason", .text(why))
    }
    let m = await circlesModel(server), c = try #require(m.cards.first { $0.ask == Self.dana })
    #expect(c.check == .ok && c.body == nil && c.parts.isEmpty && c.readyCode == why && !c.ready && !c.noAI, "\(c.check) \(c.readyCode)")
    #expect(m.readyLine(c) == m.local("ready.\(why)") && m.readyLine(c) != m.local("ready.no_draft") && !m.readyLine(c).isEmpty)
    #expect(DigestGroups.group(c.readyCode) == (["hold", "over_budget"].contains(why) ? "held" : "needs_answer"))
    #expect(c.onHold == (why == "hold"), "Release hold is offered, with no part to say it")
    #expect(c.draftMayGo && m.proposal(c, .refusal) != nil && m.proposal(c, .partial) == nil)
    #expect(try c.decisionLeaves(.owner("I'll call you."), check: String(repeating: "0", count: 64), headsApprovers: "").count == 2)
    #expect(!m.readyCards.contains { $0.ask == c.ask } && m.waitingCards.contains { $0.ask == c.ask })
  }

  /// The statement alone says whether the answer would show a run of hidden busy days: the card's own `risk` is
  /// followed neither when it says so and the statement doesn't, nor the other way round.
  @Test(arguments: [true, false]) func theStatementAndNotTheCardSaysTheWarning(warned: Bool) async throws {
    let server = CirclesServer()
    await resign(server) { demo, o in
      o.setting("flag", demo.signed("day-signer", "flags", o["flag"]!["obj"]!.setting("flag", .bool(warned))))
        .setting("risk", warned ? [] : [["code": "blocking_run", "dates": ["2027-01-12", "2027-01-13"], "blocking": true]])
    }
    let m = await circlesModel(server), c = try #require(m.cards.first { $0.ask == Self.dana })
    #expect(c.verified && c.flag == warned && c.blocking == warned && c.draftMayGo)
    #expect(c.saidRisks.map(\.code) == (warned ? ["blocking_run"] : []))
    // the line's days are the statement's, not the ones the card names
    let days = try #require(c.obj["flag"]?["obj"])
    #expect(!warned || c.saidRisks.first?.dates == [days["from"]!.string!, days["to"]!.string!])
    #expect(c.ready == !warned && m.readyCards.contains { $0.ask == Self.dana } == !warned && (!warned || c.readyCode == "blocking"))
    await m.send(c)
    let sent = try Envelope.Signed(wire: try #require(server.body("api/v1/asks/decisions")))
    #expect(sent.env["op"]?.string == "asks.decide1" && sent.leaves.contains { $0.leaf["flagged"]?.bool == true } == warned)
    // an answer that tells none of the days says nothing about them
    let own = try c.decisionLeaves(.owner("Tuesday suits me."), headsApprovers: "h")
    #expect(!own.contains { $0["flagged"] != nil })
  }

  /// The statement must cover every day the drafted parts tell, where he is among them; a longer one does too. None
  /// there, or one that leaves a day out: the draft is still being checked, and nothing failed.
  @Test func everyToldDayIsCovered() async throws {
    let days = { (from: String, to: String) -> @Sendable (DemoCircles, Value) -> Value in
      { $0.signed("day-signer", "flags", $1.setting("from", .text(from)).setting("to", .text(to))) }
    }
    let cases: [(String, Bool, @Sendable (DemoCircles, Value) -> Value)] = [
      ("the very days", true, days("2027-01-12", "2027-01-13")), ("more days", true, days("2027-01-10", "2027-01-20")),
      ("not the last", false, days("2027-01-12", "2027-01-12")), ("not the first", false, days("2027-01-13", "2027-01-20")), ("none", false, { _, _ in .null }),
    ]
    for intent in ["availability", "plans", "meeting_request", "whereabouts"] {
      for (what, covers, change) in cases {
        let server = CirclesServer()
        await resign(server) { demo, o in
          o.setting("flag", change(demo, o["flag"]!["obj"]!)).setting("parts", .array(o["parts"]!.array!.map { $0.setting("intent", .text(intent)) }))
        }
        let m = await circlesModel(server), c = try #require(m.cards.first { $0.ask == Self.dana })
        #expect(c.check == .ok && c.tellsDays && c.draftMayGo == covers, "\(intent), \(what): \(c.check)")
        guard !covers else { continue }
        #expect(c.readyCode == "checking" && m.readyLine(c) == m.word("days.checking") && !m.readyLine(c).isEmpty)
        try await Self.onlyHisOwnWordsGo(m, server, c)
      }
    }
    // an answer that tells no days needs no statement
    let server = CirclesServer()
    await resign(server) { _, o in
      o.setting("flag", .null).setting("parts", .array(o["parts"]!.array!.map { $0.setting("intent", "status").setting("precision", "quotable") }))
    }
    let m = await circlesModel(server), c = try #require(m.cards.first { $0.ask == Self.dana })
    #expect(!c.tellsDays && c.draftMayGo && c.readyCode == "quote")
  }

  /// The "Send N ready" sheet open past the two hours: nothing is signed, the screen says why, and every card is still there.
  @Test func anOpenSheetSignsNothingThatRanOut() async throws {
    let server = CirclesServer(), m = await circlesModel(server), shown = m.readyCards
    let until = try #require(m.nextExpiry)
    #expect(shown.count == 2)
    m.now = { until }
    #expect(await m.sendReady(shown) == false)
    #expect(server.writes.isEmpty && m.notice?.text == m.word("days.checkedAgain") && m.notice?.bad == true)
    #expect(m.readyCards.isEmpty && m.openCards.count == 6)
    // a card that still says the same, yet is no longer ready (put on hold meanwhile): not signed either
    let server2 = CirclesServer(), m2 = await circlesModel(server2), shown2 = m2.readyCards
    let shownDana = try #require(shown2.first { $0.ask == Self.dana })
    await resign(server2) { _, o in o.setting("ready_reason", "hold") }
    await m2.loadAsks()
    let heldDana = try #require(m2.cards.first { $0.ask == Self.dana })
    #expect(!heldDana.ready && heldDana.saysTheSame(as: shownDana))
    #expect(await m2.sendReady(shown2) == false && server2.writes.isEmpty)
  }

  /// The desk signs a card again when its days were checked once more: with the same answer it goes, as it is now. With
  /// another one, or gone, nothing is signed, and the screen says the ask changed.
  @Test(arguments: ["signed again", "another answer", "gone"]) func anOpenSheetSendsWhatHeRead(what: String) async throws {
    let server = CirclesServer(lang: "en"), m = await circlesModel(server), shown = m.readyCards
    #expect(shown.contains { $0.ask == Self.dana } && shown.count == 2)
    if what == "gone" {
      server.tamper { d in
        guard let v = try? Value.parse(json: d), let cards = v["cards"]?.array else { return d }
        return v.setting("cards", .array(cards.filter { $0["card"]?["obj"]?["ask"]?.string != Self.dana })).jsonData
      }
    } else {
      await resign(server) { _, o in
        what == "signed again" ? o.setting("seq", 99) : o.setting("body", o["body"]!.setting("text", "Busy all week.").setting("preview", "Busy all week."))
      }
    }
    await m.loadAsks()
    let now = m.cards.first { $0.ask == Self.dana }
    #expect(now?.cardSHA256 != shown.first { $0.ask == Self.dana }?.cardSHA256)
    let went = await m.sendReady(shown)
    if what == "signed again" {
      let leaves = try Envelope.Signed(wire: try #require(server.body("api/v1/asks/decisions"))).leaves.map(\.leaf)
      #expect(went && leaves.count == 4 && leaves.contains { $0["card_sha256"]?.string == now?.cardSHA256 })
    } else {
      #expect(!went && server.writes.isEmpty && m.notice?.text == m.word("result.changed") && m.notice?.bad == true, "\(m.notice?.text ?? "nothing said")")
    }
  }

  /// The same words from somebody else, or to another place, are another answer: what he read named one person.
  @Test func anotherPersonsCardDoesNotSayTheSame() async throws {
    let m = await circlesModel(CirclesServer(lang: "en")), c = try #require(m.cards.first { $0.ask == Self.dana })
    // with no ledger every one fails its check alike, so only the words and the people are compared
    let none = AskCard.Context(ledger: CirclesLedger(), credPubs: [:], host: nil, today: "2026-12-17", now: 0)
    func card(_ o: Value) -> AskCard { AskCard(item: c.item.setting("card", ["obj": o]), context: none) }
    let read = card(c.obj)
    #expect(card(c.obj.setting("seq", 99)).saysTheSame(as: read) && read.askSHA256 == c.askSHA256)
    for (field, other) in [("asker", "as_OTHERAAA"), ("person", "pe_MARCOAAA"), ("channel", "mail")] {
      let o = card(c.obj.setting(field, .text(other)))
      #expect(o.check == read.check && !o.saysTheSame(as: read), "\(field)")
    }
  }

  /// The Asks place, left open: the card is looked at again by itself when its two hours end, starting with the soonest.
  @Test func anOpenCardIsCheckedAgainWhenItRunsOut() async throws {
    let server = CirclesServer(), m = await circlesModel(server), until = try #require(m.nextExpiry)
    let earlier = until - 600_000
    await resign(server) { demo, o in o.setting("flag", demo.signed("day-signer", "flags", o["flag"]!["obj"]!.setting("not_after", .int(earlier)))) }
    await m.loadAsks()
    #expect(m.nextExpiry == earlier, "the soonest expiry, not the latest")
    let began = ContinuousClock.now
    m.now = { until - 60 + Int64((ContinuousClock.now - began) / .milliseconds(1)) }
    #expect(!m.readyCards.isEmpty)
    await m.recheckAtExpiry()
    #expect(m.readyCards.isEmpty && m.nextExpiry == nil)
    let src = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("Sources/SuslikUI/AsksViews.swift"), encoding: .utf8)
    #expect(src.contains(".task(id: model.nextExpiry) { await model.recheckAtExpiry() }"))
  }

  /// desk-core sends no receipt yet: "First question" is said only where its own signed risk says so, and a card without
  /// either is checked on its own, never ready.
  @Test func withoutAReceiptFirstIsSaidOnlyWhenItIs() async throws {
    let server = CirclesServer()
    server.tamper { d in
      guard let v = try? Value.parse(json: d), let cards = v["cards"]?.array else { return d }
      return v.setting("cards", .array(cards.map { $0.setting("receipt", .null) })).jsonData
    }
    let m = await circlesModel(server)
    #expect(m.readyCards.isEmpty)
    #expect(m.cards.first { $0.ask == Self.dana }?.readyCode == "blocking")
    let demo = await server.demo.account.circles
    server.tamper { d in
      guard let v = try? Value.parse(json: d), let cards = v["cards"]?.array else { return d }
      return v.setting("cards", .array(cards.map { c in
        let o = c["card"]!["obj"]!.setting("risk", [["code": "first_ask", "dates": [], "blocking": false]])
        return c.setting("receipt", .null).setting("card", demo.signed("desk-core", "card", o)).setting("card_sha256", .text(try! Bytes.dhash(o)))
      })).jsonData
    }
    await m.loadAsks()
    #expect(m.readyCards.isEmpty)
    #expect(m.cards.first { $0.ask == Self.dana }?.readyCode == "first_ask")
  }

  /// A sentence that fits by itself and not under the drafted answer is said to be too long before it is checked.
  @Test func aSentenceThatMakesTheAnswerTooLong() async throws {
    let m = await circlesModel(), c = try #require(m.cards.first { $0.ask == Self.dana }), body = try #require(c.body)
    let room = 2000 - body.unicodeScalars.count - 2
    #expect(!c.tooLong(with: String(repeating: "a", count: room)) && c.tooLong(with: String(repeating: "a", count: room + 1)))
  }

  /// A held answer whose reason is only a count, and one whose reason this device can't open: the first is said, the
  /// second too, and can't be confirmed here.
  @Test func aHeldAnswerWithNoReasonCannotBeSent() async throws {
    let m = await circlesModel()
    var v = CirclesModel.Verdict(cls: "held", sha: String(repeating: "0", count: 64))
    #expect(!v.saysWhy && m.confirmHeld(v) == nil)
    v.hidden = 1
    #expect(v.saysWhy && m.confirmHeld(v) != nil)
    for k in ["held.unlabelled", "held.unreadable"] { #expect(!m.word(k).isEmpty) }
    // the demo's own: an answer about something that has no label yet
    let sofa = try #require(m.openCards.first { $0.parts.first?.intent == "other" })
    let text = try #require(await m.checkOwnerBody(sofa, text: "Sorry, we're at the lake house that weekend.", lang: "en").checking)
    let held = try #require(await m.verdict(sofa, body: text))
    #expect(held.held && held.hidden == 1 && held.names.isEmpty && held.contours.isEmpty && held.saysWhy)
    let src = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("Sources/SuslikUI/AsksViews.swift"), encoding: .utf8)
    #expect(src.contains("var canAct: Bool { model.canApprove && verdict.saysWhy }"))
    #expect(src.contains(#"verdict.saysWhy ? "held.unlabelled" : "held.unreadable""#))
  }
}
