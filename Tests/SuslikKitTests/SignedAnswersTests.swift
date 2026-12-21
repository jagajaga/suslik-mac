import CirclesCore
import Foundation
import Synchronization
import Testing

@testable import SuslikKit

/// A waiting or sent card shows what was signed, never the draft it was signed over (AnswerFace).
@MainActor @Suite(.serialized) struct SignedAnswersTests {
  /// The demo's asks with what it lacks: a warning on every card, the slot of a meeting (on a card with parts left out,
  /// in a part that is), and what the server says of each answered ask: when it goes out, or another state.
  final class Answers: Sendable {
    private let of = Mutex<[String: Value]>([:])
    private let demo = Mutex<DemoCircles?>(nil)
    private let redrafted = Mutex<Set<String>>([])
    /// The server drafts [ask] again: a card with another hash.
    func redraft(_ ask: String) { redrafted.withLock { _ = $0.insert(ask) } }
    func sign(as d: DemoCircles) { demo.withLock { $0 = d } }
    private func more(_ c: Value) -> Value {
      guard let demo = demo.withLock({ $0 }), let o = c["card"]?["obj"], var parts = o["parts"]?.array, !parts.isEmpty else { return c }
      let i = parts.firstIndex { $0["status"]?.string != "draft" } ?? 0
      parts[i] = parts[i].setting("intent", "meeting_request").setting("slot", ["start": "2027-01-12T18:00", "minutes": 60])
      let o2 = o.setting("parts", .array(parts)).setting("risk", redrafted.withLock { $0.contains(o["ask"]?.string ?? "") } ? [] : [["code": "first_ask", "dates": [], "blocking": false]])
      return c.setting("card", demo.signed("desk-core", "card", o2)).setting("card_sha256", .text((try? Bytes.dhash(o2)) ?? ""))
    }
    func set(_ ask: String, _ d: Value) { of.withLock { $0[ask] = d } }
    func set(_ ask: String, _ state: String, at: Int64?) {
      set(ask, ["state": .text(state), "slot_at": at.map { .int($0) } ?? .null, "line": "Will send at {time}"])
    }
    func over(_ d: Data) -> Data {
      guard let v = try? Value.parse(json: d), let cards = v["cards"]?.array else { return d }
      let all = of.withLock { $0 }
      let out = v.setting("cards", .array(cards.map(more).map { c in all[c["card"]?["obj"]?["ask"]?.string ?? ""].map { c.setting("decided", $0) } ?? c }))
      return out.jsonData
    }
  }

  let server = CirclesServer(), answers = Answers(), device = ApproverDevice(service: "test", demo: true)
  let dir = FileManager.default.temporaryDirectory.appendingPathComponent("signed-answers-\(UUID().uuidString)")

  /// The app started: again, with the same device and files, after the first time.
  private func start(files: Bool = true) async -> CirclesModel {
    let answers = answers
    answers.sign(as: await server.demo.account.circles)
    server.tamper { answers.over($0) }
    let m = CirclesModel(backend: server, device: device, files: files ? dir : nil)
    await m.loadState()
    await m.loadAsks()
    return m
  }

  private func card(_ m: CirclesModel, _ ask: String) throws -> AskCard { try #require(m.cards.first { $0.ask == ask }) }

  /// The card with something of every kind to leave behind: a left-out part, a draft.
  private func some(_ m: CirclesModel) throws -> AskCard { try #require(m.waitingCards.first { $0.someDrafts }) }

  private func own(_ m: CirclesModel, _ c: AskCard, _ text: String, sentence: Bool = false) async throws {
    let body = try #require(await m.checkOwnerBody(c, text: text, lang: "en").checking)
    let v = try #require(await m.verdict(c, body: body))
    #expect(await m.sendOwner(c, body: body, verdict: v, sentence: sentence))
  }

  private func nothingOfTheDraft(_ f: AnswerFace, _ why: Comment) {
    #expect(f.leftOut.isEmpty && f.risks.isEmpty && f.learned == nil && f.slot == nil, why)
  }

  // feature: asks.decide
  @Test func aCardThatWaitsForHimShowsItsDraft() async throws {
    let m = await start()
    for c in m.waitingCards {
      let f = m.face(c)
      #expect(f.text == c.body && f.preview == c.preview && !f.elsewhere)
      #expect(f.leftOut.map(\.n) == c.parts.filter { !$0.draft }.map(\.n) && f.risks.count == c.risks.count && f.learned == c.learned)
    }
    #expect(m.waitingCards.contains { m.face($0).slot != nil } && m.waitingCards.contains { !m.face($0).risks.isEmpty })
    #expect(m.waitingCards.contains { m.face($0).learned != nil } && m.waitingCards.contains { !m.face($0).leftOut.isEmpty })
  }

  // feature: asks.decide
  @Test func afterAPoliteNoOnlyTheNoIsShown() async throws {
    let m = await start()
    // a card from a phone not confirmed has no polite no (ConfirmNumberTests): it waits for the confirm
    let unconfirmed = m.waitingCards.filter(\.awaitsConfirm)
    #expect(unconfirmed.count == 1 && unconfirmed.allSatisfy { m.proposal($0, .refusal) == nil })
    for c in m.waitingCards where !c.awaitsConfirm {
      let no = try #require(m.proposal(c, .refusal))
      #expect(await m.send(no, of: c))
      let f = m.face(try card(m, c.ask))
      #expect(f.text == no.text && f.preview == no.preview && f.text != c.body && !f.elsewhere)
      nothingOfTheDraft(f, "\(c.ask)")
    }
    #expect(m.waitingCards.map(\.ask) == unconfirmed.map(\.ask) && m.cards.count == 6)
  }

  // feature: asks.decide
  @Test func afterHisOwnWordsOnlyTheyAreShown() async throws {
    let m = await start()
    for c in m.waitingCards where !c.awaitsConfirm {
      try await own(m, c, "Not this week.")
      let f = m.face(try card(m, c.ask))
      #expect(f.text == "Not this week." && f.preview == "Not this week.")
      nothingOfTheDraft(f, "\(c.ask)")
    }
  }

  // feature: asks.decide
  @Test func thePartSentIsShownWithWhatItLeftOut() async throws {
    let m = await start(), c = try some(m), part = try #require(m.proposal(c, .partial))
    #expect(await m.send(part, of: c))
    let f = m.face(try card(m, c.ask))
    #expect(f.text == part.text && f.preview == part.preview)
    #expect(!f.leftOut.isEmpty && f.leftOut.allSatisfy { !$0.draft } && f.risks.count == c.risks.count)
    #expect(f.slot == nil, "the meeting is in a part that was left out")
  }

  // feature: asks.decide
  @Test func theDraftSentIsShownWithHisSentence() async throws {
    let m = await start(), ready = m.readyCards
    #expect(await m.sendReady(Array(ready.dropFirst())))
    await m.send(ready[0])
    for c in ready {
      let f = m.face(try card(m, c.ask))
      #expect(f.text == c.body && f.preview == c.preview && f.risks.count == c.risks.count && f.learned == c.learned)
      #expect(f.slot?.n == 0, "the meeting he accepted goes to his calendar")
    }
    let m2 = CirclesServer(), other = await circlesModel(m2), c = try #require(other.readyCards.first)
    try await own(other, c, "Call me on Monday.", sentence: true)
    let f = other.face(try #require(other.cards.first { $0.ask == c.ask }))
    #expect(f.text == c.body! + "\n\nCall me on Monday." && f.preview == c.preview! + "\n\nCall me on Monday.")
  }

  /// The text is kept by the device: a new start and a fresh answer from the server show it still.
  // feature: asks.decide
  @Test func theTextOutlivesARestart() async throws {
    defer { try? FileManager.default.removeItem(at: dir) }
    let m = await start(), c = try some(m), no = try #require(m.proposal(c, .refusal))
    #expect(await m.send(no, of: c))
    answers.set(c.ask, "sent", at: 5_000)
    let again = await start()
    let f = again.face(try card(again, c.ask))
    #expect(f.text == no.text && !f.elsewhere)
    nothingOfTheDraft(f, "after a restart")
    // out of every backup, and gone with its ask, a day after it
    let file = try #require(again.signedAnswersFile)
    #expect(try file.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
    again.now = { c.expiresAt + 86_400_001 }
    again.forgetSigned([])
    #expect(again.signedAnswers.isEmpty && !FileManager.default.fileExists(atPath: file.path))
    // signed out, nothing is written any more
    again.now = m.now
    again.queue.close()
    try FileManager.default.removeItem(at: dir)
    _ = await again.keeping([(c, .proposal(no))]) { .queued }
    #expect(again.signedAnswers[c.ask]?.text == no.text && !FileManager.default.fileExists(atPath: dir.path))
  }

  /// A device that signed nothing says so in one line, and shows nothing of the draft.
  // feature: asks.decide
  @Test func anotherDevicesAnswerIsNeverTheDraft() async throws {
    let m = await start()
    for state in ["queued", "undoing", "suspended", "sent"] {
      for c in m.cards { answers.set(c.ask, state, at: nil) }
      await m.loadAsks()
      for c in m.cards {
        let f = m.face(c)
        #expect(f.elsewhere && f.text == nil && f.preview == nil, "\(state)")
        nothingOfTheDraft(f, "\(state)")
      }
    }
    #expect(m.word("answer.notHere") == "Answered. The text isn't on this {device}.")
    #expect(await circlesModel(CirclesServer(lang: "ru")).word("answer.notHere") == "Ответ дан. Текста нет на этом {device}.")
  }

  // feature: asks.undo
  @Test func afterUndoTheDraftIsADraftAgain() async throws {
    let m = await start(), c = try some(m)
    #expect(await m.send(try #require(m.proposal(c, .refusal)), of: c))
    await m.undo(try card(m, c.ask))
    let back = try card(m, c.ask), f = m.face(back)
    #expect(m.waitingCards.contains { $0.ask == c.ask })
    #expect(f.text == c.body && !f.elsewhere && !f.leftOut.isEmpty)
    // answered again: the new text, not the no
    try await own(m, back, "Not this week.")
    #expect(m.face(try card(m, c.ask)).text == "Not this week.")
  }

  /// Signed here, never taken and not waiting any more: the answer the server has is another one.
  // feature: asks.decide
  @Test func aTextTheServerNeverTookIsNotItsAnswer() async throws {
    let m = await start(), c = try some(m), no = try #require(m.proposal(c, .refusal))
    _ = await m.keeping([(c, .proposal(no))]) { .queued }
    let kept = try #require(m.signedAnswers[c.ask])
    #expect(!kept.taken && !m.decidedHere.contains(c.ask))
    answers.set(c.ask, "queued", at: nil)
    await m.loadAsks()
    #expect(m.face(try card(m, c.ask)) == AnswerFace(elsewhere: true))
  }

  /// The server drafted the ask again since: with no time to know it by, the answer it has now may be to the new card.
  // feature: asks.decide
  @Test func anAnswerToAnotherCardIsNotThisOne() async throws {
    let m = await start(), c = try some(m), no = try #require(m.proposal(c, .refusal))
    #expect(await m.send(no, of: c))
    answers.set(c.ask, "queued", at: nil)
    await m.loadAsks()
    #expect(m.face(try card(m, c.ask)).text == no.text)
    answers.redraft(c.ask)
    await m.loadAsks()
    let now = try card(m, c.ask)
    #expect(now.verified && now.cardSHA256 != c.cardSHA256)
    #expect(m.face(now) == AnswerFace(elsewhere: true))
  }

  /// Undone and answered again on another device, and the cards come before the chains that say so: the other answer's
  /// time is never taken for this one's.
  // feature: asks.undo
  @Test func aTimeThatComesBeforeTheUndoIsNotThisAnswers() async throws {
    let m = await start(), c = try some(m)
    #expect(await m.send(try #require(m.proposal(c, .refusal)), of: c))
    #expect(m.signedAnswers[c.ask]?.taken == true)
    let other = await start(files: false)
    await other.undo(try card(other, c.ask))
    answers.set(c.ask, "queued", at: 2_000)
    server.hold("api/v1/logs")
    let load = Task { await m.loadAsks() }
    await until("the cards have come, the chains not") { m.cards.contains { $0.ask == c.ask && $0.decided?["slot_at"]?.int == 2_000 } }
    server.hold(nil)
    await load.value
    for _ in 0..<2 {
      #expect(m.face(try card(m, c.ask)) == AnswerFace(elsewhere: true))
      await m.loadAsks()
    }
  }

  /// Undone, then answered on another device: this one's text is not the answer any more. The other answer's time is not
  /// taken for this one's either.
  // feature: asks.undo
  @Test func anAnswerGivenElsewhereAfterUndoIsNotThisDevices() async throws {
    let m = await start(), c = try some(m)
    answers.set(c.ask, "queued", at: 1_000)
    #expect(await m.send(try #require(m.proposal(c, .refusal)), of: c))
    await m.loadAsks()
    await m.undo(try card(m, c.ask))
    answers.set(c.ask, "queued", at: 2_000)
    for _ in 0..<3 {
      await m.loadAsks()
      let f = m.face(try card(m, c.ask))
      #expect(f.elsewhere && f.text == nil)
      nothingOfTheDraft(f, "answered elsewhere")
    }
  }

  /// An undo that came too late: the answer went out as signed, at the time it was to.
  // feature: asks.undo
  @Test func anUndoTooLateLeavesTheTextThatWentOut() async throws {
    let m = await start(), c = try some(m), no = try #require(m.proposal(c, .refusal))
    answers.set(c.ask, "queued", at: 1_000)
    #expect(await m.send(no, of: c))
    await m.loadAsks()
    answers.set(c.ask, "sent", at: 1_000)
    await m.undo(try card(m, c.ask))
    #expect(m.face(try card(m, c.ask)).text == no.text)
  }

  // feature: asks.decide
  @Test func anAnswerWaitingForTheServerIsShownAsSigned() async throws {
    defer { try? FileManager.default.removeItem(at: dir) }
    let m = await start(), c = try some(m), no = try #require(m.proposal(c, .refusal))
    server.down()
    #expect(await m.send(no, of: c))
    let waits = try card(m, c.ask)
    #expect(m.decidedHere.contains(c.ask) && m.answered(waits))
    #expect(m.notice?.offline == true, "the line that says it waits for the server is the one with the cloud")
    #expect(m.face(try card(m, c.ask)).text == no.text)
    let again = CirclesModel(backend: server, device: device, files: dir)
    #expect(again.decidedHere.contains(c.ask) && again.signedAnswers[c.ask]?.text == no.text)
  }

  /// What was not signed, or what the server refused, is not kept: the card is a draft again.
  // feature: asks.decide
  @Test func whatWasNotTakenIsNotKept() async throws {
    let m = await start(), c = try some(m), no = try #require(m.proposal(c, .refusal))
    server.refuseWrites(GatewayError(status: 422, message: "No.", body: Data(#"{"error":"No.","code":"x"}"#.utf8)))
    #expect(await m.send(no, of: c) == false)
    #expect(m.signedAnswers.isEmpty && m.face(c).text == c.body)
    server.refuseWrites(nil)
    m.device.demoPrompt = { @Sendable _ in throw ApproverDevice.Failure.cancelled }
    #expect(await m.send(no, of: c) == false)
    #expect(m.signedAnswers.isEmpty)
    #expect(m.notice.map { !$0.bad && !$0.offline } == true, "a cancelled signature is no offline line")
    m.device.demoPrompt = { _ in }
    // taken as a write, the answer itself refused
    #expect(await m.send(no, of: c))
    m.signedTaken([c.ask], [["ask": .text(c.ask), "state": "refused", "line": "No."]])
    #expect(m.signedAnswers[c.ask] == nil)
  }

  /// Signed offline and refused once it got there: the card is a draft again, and the text is gone.
  // feature: asks.decide
  @Test func anAnswerRefusedLaterIsNotKept() async throws {
    let m = await start(), c = try some(m), no = try #require(m.proposal(c, .refusal))
    server.down()
    #expect(await m.send(no, of: c))
    #expect(m.decidedHere.contains(c.ask) && m.signedAnswers[c.ask] != nil)
    server.refuseWrites(GatewayError(status: 422, message: "No.", body: Data(#"{"error":"No.","code":"x"}"#.utf8)))
    server.down(false)
    await m.queue.flush(server)
    #expect(!m.decidedHere.contains(c.ask) && m.signedAnswers.isEmpty)
    #expect(m.face(try card(m, c.ask)).text == c.body)
  }

  /// Refused at heads a restore moved past, it is signed again and sent once: it is this device's answer still.
  // feature: asks.decide
  @Test func anAnswerSignedAgainIsShownStill() async throws {
    let m = await start(), c = try some(m), no = try #require(m.proposal(c, .refusal))
    server.refuseNext([CirclesTests.headsRefusal(m.ledger.heads, "Try again.")])
    await m.send(no, of: c)
    await until("the one signed again has gone") { m.signedAnswers[c.ask]?.taken == true && !m.decidedHere.contains(c.ask) }
    await m.loadAsks()
    let f = m.face(try card(m, c.ask))
    #expect(f.text == no.text && !f.elsewhere)
    nothingOfTheDraft(f, "signed again")
  }

  /// The screen reads the answer from the face alone, and offers nothing of the draft on an answered card.
  // feature: asks.decide
  @Test func theCardReadsItsAnswerFromTheFace() throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let views = try String(contentsOf: root.appendingPathComponent("Sources/SuslikUI/AsksViews.swift"), encoding: .utf8)
    let from = try #require(views.range(of: "struct AskCardView: View {")), rest = views[from.upperBound...]
    let view = String(rest[..<(try #require(rest.range(of: "\nstruct "))).lowerBound])
    for s in ["model.face(card)", "face.text", "face.elsewhere", "face.leftOut", "face.risks", "model.learnedLine(card)", "model.face(card).slot"] { #expect(view.contains(s), "\(s)") }
    // the learned line from the face too (CirclesModel.learnedLine), only under the template
    #expect(try String(contentsOf: root.appendingPathComponent("Sources/SuslikKit/Circles/AskSuggestion.swift"), encoding: .utf8)
      .contains("ServerLine.filled(face(c).learned"))
    for s in ["card.risks", "card.learned", "card.preview", "card.parts.filter", "card.parts.first"] { #expect(!view.contains(s), "\(s)") }
    // Send is `can` and more: only a card that is not answered, and only what the card shows (AskCard.cardSend)
    #expect(view.contains("let send = can ? card.cardSend : nil"))
    for line in view.split(separator: "\n") where line.contains("card.body") || line.contains("card.hasAllDrafts") || line.contains("card.cardSend") {
      #expect(line.contains("if can, ") || line.contains(", can, ") || line.contains("can ? ") || line.contains("!card.hasAnswer"), "\(line)")
    }
  }

  /// On an answered card: Take back while it can be, as a button; no "Later", and no ⋯ at all (design 07).
  // feature: asks.undo
  @Test func anAnsweredCardOffersUndoAndNothingElseOfAnOpenOne() throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let views = try String(contentsOf: root.appendingPathComponent("Sources/SuslikUI/AsksViews.swift"), encoding: .utf8)
    let from = try #require(views.range(of: "struct AskCardView: View {")), rest = views[from.upperBound...]
    let view = String(rest[..<(try #require(rest.range(of: "\nstruct "))).lowerBound])
    let undo = try #require(view.range(of: "if undo {\n"))
    #expect(view[undo.upperBound...].prefix(300).contains("model.undo(card)") && view[undo.upperBound...].prefix(300).contains("\"takeBack\""))
    #expect(view.components(separatedBy: "model.undo(card)").count == 2, "Take back once")
    #expect(view.contains("if !decided || undo || hold || suspended {"))
    for gone in ["MoreMenu(", "\"later\"", "\"addSentence\""] { #expect(!view.contains(gone), "\(gone)") }
  }
}
