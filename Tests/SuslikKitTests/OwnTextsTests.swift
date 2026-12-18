import CirclesCore
import Foundation
import Synchronization
import Testing
@testable import SuslikKit

// feature: asks.decide
// His own words on an ask: they outlive a card drawn again under them, a closed sheet, a closed app and an answer that
// came back, and nothing is signed over a card he has not read. Every name and text is invented.

@MainActor @Suite(.serialized) struct OwnTextsTests {
  nonisolated static let dana = "ak_DEMO0AAAAAAAAAAA", mine = "Tuesday suits me better."

  static func folder() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("own-texts-\(UUID().uuidString)") }
  static func file(_ dir: URL) -> URL { dir.appendingPathComponent("circles-texts.json") }

  private func model(_ server: CirclesServer, _ dir: URL? = nil) async -> CirclesModel {
    let m = CirclesModel(backend: server, device: ApproverDevice(service: "test", demo: true), files: dir, local: LocalWords(lang: "en"))
    await m.loadState()
    await m.loadAsks()
    return m
  }
  private func dana(_ m: CirclesModel) throws -> AskCard { try #require(m.cards.first { $0.ask == Self.dana }) }

  /// The asks from now on, an hour later: Dana's card signed again after [change], its decision [state] beside it.
  private func later(_ server: CirclesServer, decided state: String? = nil, gone: Bool = false, change: @escaping @Sendable (Value) -> Value = { $0 }) async {
    let demo = await server.demo.account.circles
    server.tamper { d in
      guard let v = try? Value.parse(json: d), let cards = v["cards"]?.array else { return d }
      return v.setting("updated", .int((v["updated"]?.int ?? 0) + 3600)).setting("cards", .array(cards.compactMap { c in
        guard let o = c["card"]?["obj"], o["ask"]?.string == Self.dana else { return c }
        if gone { return nil }
        let o2 = change(o)
        let decided: Value = state.map { ["state": .text($0), "slot_at": .null, "line": .text("The card had changed")] } ?? .null
        return c.setting("card", demo.signed("desk-core", "card", o2)).setting("card_sha256", .text((try? Bytes.dhash(o2)) ?? "")).setting("decided", decided)
      })).jsonData
    }
  }
  /// Dana's card with another drafted answer.
  nonisolated private static func redrawn(_ o: Value) -> Value {
    o.setting("body", o["body"]!.setting("text", "Free on Wednesday too.").setting("preview", "Free on Wednesday too."))
  }
  /// Dana's card with no drafted answer any more.
  nonisolated private static func undrafted(_ o: Value) -> Value {
    o.setting("body", .null).setting("flag", .null)
      .setting("parts", .array(o["parts"]!.array!.map { $0.setting("status", "manual").setting("reason", "other") }))
  }

  /// The sheet over Dana's card with [text] typed and checked: Send is next.
  private func typed(_ m: CirclesModel, _ text: String = OwnTextsTests.mine, sentence: Bool = false) async throws -> OwnAnswer {
    let a = OwnAnswer(m, card: try dana(m), sentence: sentence)
    a.every = .milliseconds(1)
    a.text = text
    #expect(await a.act() == false)
    #expect(a.checked == text && a.verdict?.cls == "proceed" && a.canAct, "\(a.notSent ?? "") \(a.verdict?.cls ?? "no verdict")")
    return a
  }

  // MARK: what became of an answer

  /// Only `queued` is on its way. Whatever else the server says about his answer in a 200, the sheet stays open with his
  /// text in it and says why; closed, the card says his text is still here, and Edit opens with it.
  @Test(arguments: ["changed", "expired", "closed", "refused", "held", "something.new"]) func anAnswerNotTakenKeepsHisText(state: String) async throws {
    let server = CirclesServer(lang: "en"), m = await model(server), a = try await typed(m)
    server.reply { path, v in
      path != "api/v1/asks/decisions" ? v : v.setting("results", [["ask": .text(Self.dana), "state": .text(state), "code": .null, "slot_at": .null, "line": "It did not go."]])
    }
    await later(server)
    #expect(await a.act() == false)
    #expect(a.text == Self.mine && a.notSent == "It did not go.", "\(a.notSent ?? "nothing said")")
    let c = try dana(m)
    #expect(m.texts.text(Self.dana, sentence: false)?.stage == .notSent && m.notSentLine(c) == m.word("own.notSent"))
    #expect(OwnAnswer(m, card: c, sentence: false).text == Self.mine)
    // writing on is an answer again, not one that failed
    OwnAnswer(m, card: c, sentence: false).text = Self.mine + " Or Friday."
    #expect(m.notSentLine(c) == nil && m.ownText(Self.dana, sentence: false) == Self.mine + " Or Friday.")
  }

  /// Taken, it is on its way: the sheet closes, nothing says it failed, and his text stays until the answer is sent.
  @Test func anAnswerOnItsWayKeepsHisTextUntilItIsSent() async throws {
    for end in ["sent", "gone"] {
      let server = CirclesServer(lang: "en"), m = await model(server), a = try await typed(m)
      #expect(await a.act())
      #expect(try m.notSentLine(dana(m)) == nil && m.texts.text(Self.dana, sentence: false)?.stage == .onItsWay)
      await later(server, decided: "queued")
      await m.loadAsks()
      #expect(try dana(m).hasAnswer && m.ownText(Self.dana, sentence: false) == Self.mine)
      if end == "sent" { await later(server, decided: "sent") } else { await later(server, gone: true) }
      await m.loadAsks()
      #expect(m.texts.texts.isEmpty, "\(end)")
    }
  }

  /// An ask missing from a list that never showed its answer waiting says nothing about it: his text stays.
  @Test func aListWithoutTheAskDropsNothingItNeverShowed() async throws {
    let server = CirclesServer(lang: "en"), m = await model(server)
    await later(server, gone: true)
    m.keepOwnText(Self.mine, ask: Self.dana, sentence: false)
    await m.loadAsks()
    #expect(m.ownText(Self.dana, sentence: false) == Self.mine)
    m.texts.mark(Self.dana, .onItsWay, asksAt: 0)
    await m.loadAsks()
    #expect(m.ownText(Self.dana, sentence: false) == Self.mine)
  }

  /// Taken and refused on its way later (the card had changed): the ask is open again, says that his answer didn't go
  /// and that his text is here, and Edit opens with it.
  @Test(arguments: ["changed", "refused"]) func anAnswerRefusedLaterComesBackWithHisText(state: String) async throws {
    let server = CirclesServer(lang: "en"), m = await model(server), a = try await typed(m)
    #expect(await a.act())
    await later(server, decided: state, change: Self.redrawn)
    await m.loadAsks()
    let c = try dana(m)
    #expect(!c.hasAnswer && m.waitingCards.contains { $0.ask == c.ask } && m.notSentLine(c) == m.word("own.notSent"))
    #expect(OwnAnswer(m, card: c, sentence: false).text == Self.mine)
  }

  /// The list that was on screen when the answer was taken says nothing about it yet.
  @Test func anOlderListSaysNothingAboutANewAnswer() async throws {
    let server = CirclesServer(lang: "en"), m = await model(server), a = try await typed(m)
    #expect(await a.act())
    server.tamper { d in
      guard let v = try? Value.parse(json: d), let cards = v["cards"]?.array else { return d }
      return v.setting("cards", .array(cards.map { $0.setting("decided", .null) })).jsonData
    }
    await m.loadAsks()
    #expect(try m.notSentLine(dana(m)) == nil && m.texts.text(Self.dana, sentence: false)?.stage == .onItsWay)
  }

  /// Taken back by himself: his text is there to write on, and nothing says it failed.
  @Test func anAnswerHeTookBackIsHisToWriteOn() async throws {
    let server = CirclesServer(lang: "en"), m = await model(server), a = try await typed(m)
    #expect(await a.act())
    await m.undo(try dana(m))
    let c = try dana(m)
    #expect(m.texts.text(Self.dana, sentence: false)?.stage == .writing && m.notSentLine(c) == nil)
    #expect(OwnAnswer(m, card: c, sentence: false).text == Self.mine)
  }

  /// Signed without a connection and refused once there is one: the ask says his answer didn't go, his text still there.
  @Test func anAnswerRefusedAfterWaitingOfflineKeepsHisText() async throws {
    let dir = Self.folder()
    defer { try? FileManager.default.removeItem(at: dir) }
    let server = CirclesServer(lang: "en"), m = await model(server, dir), a = try await typed(m)
    server.down()
    #expect(await a.act(), "it waits in the outbox")
    #expect(m.queue.pending.count == 1 && m.ownText(Self.dana, sentence: false) == Self.mine)
    server.down(false)
    server.refuseNext([GatewayError(status: 409, message: "The card changed.", body: Data(#"{"error":"The card changed.","code":"changed"}"#.utf8))])
    await m.queue.flush(server)
    await m.loadAsks()
    let c = try dana(m)
    #expect(m.queue.pending.isEmpty && m.notSentLine(c) == m.word("own.notSent") && m.notice?.bad == true)
    #expect(m.ownText(Self.dana, sentence: false) == Self.mine)
  }

  /// The chains moved on just as he sends: the answer is signed again and sent, and the sheet waits for that one. Only
  /// when it is refused too is his answer not sent, with his text kept.
  @Test func anAnswerSignedAgainIsTheAnswerHeHears() async throws {
    for twice in [false, true] {
      let dir = Self.folder()
      defer { try? FileManager.default.removeItem(at: dir) }
      let server = CirclesServer(lang: "en"), m = await model(server, dir), a = try await typed(m)
      server.refuseNext(Array(repeating: CirclesTests.headsRefusal(m.ledger.heads), count: twice ? 2 : 1))
      let went = await a.act()
      #expect(went == !twice && m.queue.isEmpty && !m.decidedHere.contains(Self.dana))
      #expect(server.asked.filter { $0.path == "api/v1/asks/decisions" }.count == 2, "signed again once")
      #expect(twice ? a.notSent != nil && m.ownText(Self.dana, sentence: false) == Self.mine : a.notSent == nil && m.notice?.bad != true)
    }
  }

  /// A list the server made before it took his answer arrives after it: it can't say that the answer came back.
  @Test func anOlderListSaysNothingOfHisAnswer() async throws {
    let server = CirclesServer(lang: "en"), m = await model(server), a = try await typed(m)
    server.down()
    #expect(await a.act())
    server.down(false)
    await later(server)
    server.holdList()
    let lists = { server.asked.filter { $0.path == "api/v1/asks" }.count }, before = lists()
    let load = Task { await m.loadAsks() }
    await until("the list is asked for") { lists() > before }
    await m.queue.flush(server)
    #expect(m.queue.isEmpty)
    server.holdList(false)
    await load.value
    #expect(m.texts.text(Self.dana, sentence: false)?.stage == .onItsWay)
    #expect(m.notSentLine(try dana(m)) == nil)
    // the next one can
    await m.loadAsks()
    #expect(m.texts.text(Self.dana, sentence: false)?.stage == .notSent)
  }

  // MARK: a card drawn again under the sheet

  /// The card says something new while he writes: one line says so, his text stays, and Send comes only after the new
  /// draft was before him and his text was checked against it.
  @Test func aChangedCardIsReadBeforeAnythingIsSent() async throws {
    let server = CirclesServer(lang: "en"), m = await model(server), a = try await typed(m)
    await later(server, change: Self.redrawn)
    await m.loadAsks()
    // the tap on the old Send, before the screen could show the new card
    #expect(await a.act() == false)
    #expect(server.bodies("api/v1/asks/decisions").isEmpty, "signed over a card he had not read")
    #expect(a.changed && a.changedLine == m.word("own.changed") && a.text == Self.mine && a.checked == nil && a.verdict == nil)
    #expect(a.card.body == "Free on Wednesday too.")
    // checked again, then sent, over the new card
    let checks = server.bodies("api/v1/asks/\(Self.dana)/check").count
    #expect(await a.act() == false)
    #expect(server.bodies("api/v1/asks/\(Self.dana)/check").count == checks + 1 && a.changedLine == nil && a.verdict != nil)
    #expect(await a.act())
    let sent = try Envelope.Signed(wire: try #require(server.body("api/v1/asks/decisions")))
    #expect(sent.leaves.contains { $0.leaf["card_sha256"]?.string == (try? dana(m).cardSHA256) && $0.leaf["body"]?["text"]?.string == Self.mine })
  }

  /// Drawn again with the same words (its two hours were up): nothing to read, and his checked text goes as it is.
  @Test func aCardDrawnAgainTheSameGoesOn() async throws {
    let server = CirclesServer(lang: "en"), m = await model(server), a = try await typed(m)
    await later(server) { $0.setting("received_at", .int(($0["received_at"]?.int ?? 0) + 1)) }
    await m.loadAsks()
    #expect(a.look() == false && !a.changed && a.checked == Self.mine && a.verdict != nil)
    #expect(await a.act())
  }

  /// "Add a sentence" over a card that lost its draft: the sentence is the whole answer now, and the sheet says so.
  @Test func aSentenceWithoutADraftIsTheWholeAnswer() async throws {
    let server = CirclesServer(lang: "en"), m = await model(server), a = try await typed(m, sentence: true)
    #expect(try a.shown?.text == (dana(m).body ?? "") + "\n\n" + Self.mine && a.asSentence)
    await later(server, change: Self.undrafted)
    await m.loadAsks()
    #expect(a.look())
    #expect(!a.asSentence && a.changedLine == m.word("own.noDraft") && a.text == Self.mine)
    #expect(await a.act() == false)
    #expect(a.shown?.text == Self.mine)
    #expect(await a.act())
    let sent = try Envelope.Signed(wire: try #require(server.body("api/v1/asks/decisions")))
    #expect(sent.leaves.contains { $0.leaf["kind"]?.string == "owner" })
  }

  /// A held answer's own screen, with the card changed under it: back to the sheet, nothing confirmed.
  @Test func aHeldAnswerOverAChangedCardIsNotConfirmed() async throws {
    let server = CirclesServer(lang: "en"), m = await model(server)
    let a = OwnAnswer(m, card: try dana(m), sentence: false)
    a.every = .milliseconds(1)
    a.text = "Sorry, we're at the lake house that weekend."
    _ = await a.act()
    let v = try #require(a.verdict)
    #expect(v.held)
    #expect(await a.act() == false)
    #expect(a.confirmingHeld)
    let yes = try #require(m.confirmHeld(v))
    await later(server, change: Self.redrawn)
    await m.loadAsks()
    #expect(await a.confirm(yes) == false)
    #expect(!a.confirmingHeld && a.changed && server.bodies("api/v1/asks/decisions").isEmpty)
  }

  // MARK: where it is kept, and when it goes

  /// Kept from the first letter: closed and opened again, sheet and app, it is there; in a file sealed as the outbox's
  /// is, out of every backup; an empty field keeps nothing.
  @Test func hisTextOutlivesTheAppAndStaysOutOfBackups() async throws {
    let dir = Self.folder()
    defer { try? FileManager.default.removeItem(at: dir) }
    let server = CirclesServer(lang: "en"), m = await model(server, dir)
    OwnAnswer(m, card: try dana(m), sentence: false).text = "Tue"
    let again = await model(server, dir), a = OwnAnswer(again, card: try dana(again), sentence: false)
    #expect(a.text == "Tue")
    let url = Self.file(dir)
    #expect(try url.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
    let src = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("Sources/SuslikKit/Circles/OwnTexts.swift"), encoding: .utf8)
    #expect(src.contains("options: [.atomic, KeptFile.protection]"), "sealed as the outbox is (KeptFileTests)")
    #expect(!src.contains("Logger") && !src.contains(".log.") && !src.contains("print("), "his text is never logged")
    a.text = " "
    #expect(!FileManager.default.fileExists(atPath: url.path))
    // the pictures' typed answer is nobody's: never kept
    OwnAnswer(again, card: try dana(again), sentence: false, keeps: false).text = "For the picture"
    #expect(again.texts.texts.isEmpty && !FileManager.default.fileExists(atPath: url.path))
  }

  /// Eight days after he wrote it no ask can use it any more.
  @Test func anOldTextGoes() throws {
    let dir = Self.folder(), day: Int64 = 86_400_000
    defer { try? FileManager.default.removeItem(at: dir) }
    OwnTexts(url: Self.file(dir), now: 0).keep(Self.mine, ask: Self.dana, sentence: false, now: 0)
    #expect(OwnTexts(url: Self.file(dir), now: 8 * day - 1).texts.map(\.text) == [Self.mine])
    #expect(OwnTexts(url: Self.file(dir), now: 8 * day).texts.isEmpty)
    #expect(!FileManager.default.fileExists(atPath: Self.file(dir).path))
  }

  /// He signs out: the file goes, and a field still open writes nothing back.
  @Test func signingOutTakesIt() async throws {
    let dir = Self.folder()
    defer { try? FileManager.default.removeItem(at: dir) }
    let m = await model(CirclesServer(lang: "en"), dir), a = OwnAnswer(m, card: try dana(m), sentence: false)
    a.text = Self.mine
    #expect(FileManager.default.fileExists(atPath: Self.file(dir).path))
    m.device.keepSetUp(.init(salt: Data(), recoveryPub: "", madeAt: m.now()))
    #expect(m.device.setUpDraft(now: m.now()) != nil)
    let c = try dana(m), signed = try #require(m.signedAnswersFile)
    _ = await m.keeping([(c, .drafted)]) { .queued }
    #expect(m.signedAnswers[c.ask]?.text == c.body && FileManager.default.fileExists(atPath: signed.path))
    m.signedOut()
    #expect(m.signedAnswers.isEmpty && !FileManager.default.fileExists(atPath: signed.path), "nor what he had signed")
    #expect(m.device.setUpDraft(now: m.now()) == nil, "nor the set-up he had begun")
    #expect(m.texts.texts.isEmpty && !FileManager.default.fileExists(atPath: Self.file(dir).path))
    a.text = Self.mine + " Really."
    #expect(!FileManager.default.fileExists(atPath: Self.file(dir).path))
  }

  /// Both apps say so to circles where they sign an account out, before its folder goes.
  @Test func bothAppsTellCirclesOfASignOut() throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    for f in ["Sources/Suslik/SuslikApp.swift", "iOS/App/PhoneApp.swift"] {
      #expect(try String(contentsOf: root.appendingPathComponent(f), encoding: .utf8).contains("circles.signedOut()"), "\(f)")
    }
  }

  /// This device is removed from the approving ones: what he was writing on it goes with its say.
  @Test func aRemovedDeviceKeepsNone() async throws {
    let server = CirclesServer(lang: "en"), owner = await circlesModel(server)
    let phone = try await AuditKeysTests.add("Alex's second phone", to: server, by: owner)
    phone.keepOwnText(Self.mine, ask: Self.dana, sentence: false)
    await phone.loadLogs()
    _ = await phone.keeping([(try dana(owner), .drafted)]) { .queued }
    #expect(phone.ownText(Self.dana, sentence: false) == Self.mine && !phone.signedAnswers.isEmpty)
    await owner.removeApprover(try #require(phone.device.keyID))
    await phone.loadLogs()
    #expect(phone.texts.texts.isEmpty && phone.signedAnswers.isEmpty)
  }

  /// Circles started afresh has none of the old one's asks; a pin that can't be read now is no new start.
  @Test func anotherGenesisStartsWithNone() throws {
    let dir = Self.folder()
    defer { try? FileManager.default.removeItem(at: dir) }
    let t = OwnTexts(url: Self.file(dir), now: 0)
    t.belong(to: "one")
    t.keep(Self.mine, ask: Self.dana, sentence: false, now: 0)
    let again = OwnTexts(url: Self.file(dir), now: 1)
    again.belong(to: "one")
    #expect(again.texts.count == 1)
    again.belong(to: "two")
    #expect(again.texts.isEmpty && !FileManager.default.fileExists(atPath: Self.file(dir).path))
    // written before this device knew the genesis: it belongs to the first it learns
    let early = OwnTexts(url: nil, now: 0)
    early.keep(Self.mine, ask: Self.dana, sentence: false, now: 0)
    early.belong(to: "one")
    #expect(early.texts.count == 1)
  }
}

/// The front desk isn't running (503 `desk_down`) while the gateway is: circles stays where it was and says why.
@MainActor @Suite(.serialized) struct DeskDownTests {
  /// The app starts in that state: Circles is there, Asks says the server's sentence, and nothing is an endless wait.
  @Test func anAppStartedThenStillHasCircles() async throws {
    let server = CirclesServer(lang: "en"), m = CirclesModel(backend: server, device: ApproverDevice(service: "test", demo: true))
    server.deskDown()
    await m.loadState()
    await m.loadAsksPlace()
    await m.loadCircles()
    #expect(m.available == true && m.deskSays == CirclesServer.deskLine)
    #expect(m.asksAnswer == nil && m.asksFresh.problem != nil && m.circlesAnswer == nil && m.circlesFresh.problem != nil)
    // back: the line goes, the answers come
    server.deskDown(false)
    await m.loadState()
    await m.loadAsksPlace()
    #expect(m.deskSays == nil && m.cards.count == 6)
  }

  /// It goes down under an open page: what was there stays, under the sentence.
  @Test func whatWasReadStaysUnderTheSentence() async throws {
    let server = CirclesServer(lang: "en"), m = await circlesModel(server)
    server.deskDown()
    await m.loadAsks()
    #expect(m.deskSays == CirclesServer.deskLine && m.cards.count == 6 && m.available == true)
  }

  /// No circles there at all (404) is another thing: no section, and no sentence.
  @Test func aServerWithoutCirclesSaysNothing() async throws {
    let m = CirclesModel(backend: RecordedServer([:]), device: ApproverDevice(service: "test", demo: true))
    await m.loadState()
    #expect(m.available != true && m.deskSays == nil)
  }

  /// Only that code is the front desk's: any other 503 is the server away.
  @Test func onlyItsOwnCodeIsTheFrontDesk() {
    func e(_ status: Int, _ body: String) -> Bool { GatewayError(status: status, message: "", body: Data(body.utf8)).deskDown }
    #expect(e(503, #"{"error":"x","code":"desk_down"}"#))
    #expect(!e(502, #"{"error":"x","code":"desk_down"}"#) && !e(503, #"{"error":"x"}"#) && !e(503, "<html>") && !e(503, #"{"code":"other"}"#))
  }

  /// The pages read the sentence and never stay blank.
  @Test func thePagesSayIt() throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let asks = try String(contentsOf: root.appendingPathComponent("Sources/SuslikUI/AsksViews.swift"), encoding: .utf8)
    let circles = try String(contentsOf: root.appendingPathComponent("Sources/SuslikUI/CirclesViews.swift"), encoding: .utf8)
    #expect(asks.contains("model.deskSays.map"))
    #expect(circles.contains("if model.circlesFresh.problem != nil { LoadProblemView(freshness: model.circlesFresh) } else { ProgressView()"))
  }
}

/// The demo's states for the pictures show what each is for.
@MainActor @Suite(.serialized) struct DemoCasesTests {
  private func model(_ c: DemoCircles.Case) async -> CirclesModel {
    let server = CirclesServer(lang: "en")
    await server.demo.show(c)
    return await circlesModel(server)
  }

  @Test func warnedAndUnchecked() async throws {
    let warned = await model(.warned)
    #expect(warned.nothingGoesTogether && warned.cards.allSatisfy { $0.verified } && warned.cards.filter(\.blocking).count == 3)
    let unchecked = await model(.unchecked)
    #expect(unchecked.cards.prefix(2).map(\.readyCode) == ["checking", "stale"] && unchecked.cards.allSatisfy { $0.verified })
  }

  /// Drawn again after his text was checked: the sheet says so, and the same answer over the older card comes back.
  @Test func redraws() async throws {
    for send in [false, true] {
      let m = await model(.redraws), c = try #require(m.cards.first), a = OwnAnswer(m, card: c, sentence: false, keeps: false)
      a.every = .milliseconds(1)
      a.text = "Tuesday evening is better for me."
      _ = await a.act()
      #expect(a.verdict?.cls == "proceed")
      if send {
        #expect(await a.act() == false)
        let now = m.current(c)
        #expect(a.notSent == m.word("result.changed") && m.notSentLine(now) == m.word("own.notSent") && now.body != c.body)
      } else {
        await m.loadAsks()
        #expect(a.look() && a.changedLine == m.word("own.changed"))
      }
    }
  }

  @Test func deskDown() async {
    let m = await model(.deskDown)
    #expect(m.available == true && m.deskSays == CirclesServer.deskLine && m.cards.isEmpty)
  }
}
