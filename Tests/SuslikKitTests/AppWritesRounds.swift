import CirclesCore
import CryptoKit
import Foundation
import Testing
@testable import SuslikKit

// feature: asks.decide
// feature: asks.undo
// The rest of the app's signed writes: the ones that answer a question. Their cards, verdicts and digest questions come
// from the real server, so they are made in rounds: the server replays the file so far, and the app's code goes on from
// what it answers, as it starts on a phone (the pinned genesis, its own keys, the logs replayed here). Each round starts
// from three files in APP_WRITES_DIR: apple.json, its cards filled in, out.json (the server's answers) and
// apple.keep.json (this device's keys).

extension AppWritesRecorder {
  static let last = 20

  /// The recorder as the round before left it.
  static func resumed(_ dir: URL) throws -> AppWritesRecorder {
    func read(_ n: String) throws -> Value { try Value.parse(json: Data(contentsOf: dir.appendingPathComponent(n))) }
    return AppWritesRecorder(server: try AppWritesServer(file: try read("apple.json"), out: try read("out.json")), keep: try read("apple.keep.json").object ?? [:])
  }

  /// Device [n] of the round before, started again: its keys, its pin, its audit keys and its counter, then every answer.
  func back(_ n: UInt8) async throws -> CirclesModel {
    let m = device(n)
    m.device.pinnedFingerprint = keep["pin"]?.string
    try m.device.keepAudit(try (keep["audit\(n)"]?.array ?? []).map { try Bytes.unhex($0.string ?? "") })
    _ = m.device.nextCounter(floor: keep["ctr\(n)"]?.int ?? 0)
    await m.loadState()
    await m.loadLogs()
    await m.loadAskers()
    await m.loadSettings()
    await m.loadAsks()
    guard m.ledger.state != nil, m.canApprove else { throw ProtoError("device \(n) does not take the server's chains: \(m.ledger.failure ?? "it is no approver")") }
    return m
  }

  private func id(_ k: String) -> String { keep["ids"]?[k]?.string ?? "" }
  private func key(_ k: String) throws -> P256.Signing.PrivateKey { try P256.Signing.PrivateKey(rawRepresentation: try Bytes.unhex(keep[k]?.string ?? "")) }
  static func ask(_ letter: String) -> String { "ak_" + String(repeating: "A", count: 15) + letter }

  private func card(_ m: CirclesModel, _ letter: String) throws -> AskCard {
    guard let c = m.cards.first(where: { $0.ask == Self.ask(letter) }) else { throw ProtoError("no card \(letter): \(m.cards.map(\.ask))") }
    guard c.verified else { throw ProtoError("card \(letter) is not verified here: \(c.check)") }
    return c
  }

  /// A day later, so no two questions make a sweep: "Is he free on these two days?", two days no other question names.
  private func asksFree(_ letter: String, _ day: Int, by who: String = "annaAsks", on device: String = "Anna's laptop", more: Bool = false, after ms: Int64 = 86_700_000) throws {
    server.tick(ms)
    let d = ["from": String(format: "2028-02-%02d", day), "to": String(format: "2028-02-%02d", day + 1)]
    let free: Value = ["intent": "availability", "range": ["from": .text(d["from"]!), "to": .text(d["to"]!)], "slot": .null, "topic": .null]
    let sofa: Value = ["intent": "other", "range": .null, "slot": .null, "topic": .null]
    server.asks(Self.ask(letter), id(who), try key(device), more ? "Can Alex help me move a sofa, and is he free on \(day) or \(day + 1) February?" : "Is Alex free on \(day) or \(day + 1) February?",
                more ? [sofa, free] : [free])
    server.tick()
  }

  private func checks(_ m: CirclesModel, _ letter: String, _ text: String, _ name: String, _ cls: String = "proceed") async throws {
    let c = try card(m, letter)
    await step(name, "Asks > a card > Edit", by: "checkOwnerBody") {
      let r = await m.checkOwnerBody(c, text: text, lang: "en")
      #expect(r == .checking(text), "\(r)")
    }
    server.world("checked", ["ask": .text(c.ask), "class": .text(cls), "verdict": .null])
    server.tick()
  }

  private func sendsOwn(_ m: CirclesModel, _ letter: String, _ text: String, _ name: String, held: Bool = false, sentence: Bool = false) async throws {
    let c = try card(m, letter)
    let v = try #require(await m.verdict(c, body: text), "no verdict this device takes")
    guard v.held == held else { throw ProtoError("card \(letter): the check says \(v.cls)") }
    let yes = held ? m.confirmHeld(v) : nil
    if held, yes == nil { throw ProtoError("the check of card \(letter) gives no reason this device can open") }
    await step(name, "Asks > a card > \(sentence ? "Add a sentence" : "Edit")", by: "sendOwner") {
      _ = await m.sendOwner(c, body: text, verdict: v, confirmation: yes, sentence: sentence)
    }
  }

  /// The card was left open for [ms] and its day statement ran out: nothing failed, and the app sends its draft in no way
  /// until the server has drawn it again, which it does by the next round ([sends] then).
  private func waitsForItsCheck(_ m: CirclesModel, _ letter: String, after ms: Int64) async throws {
    guard let until = try card(m, letter).flagUntil else { throw ProtoError("card \(letter) has no day statement this device takes") }
    server.tick(ms)
    m.recheck()
    let c = try card(m, letter)
    guard m.now() > until, c.readyCode == "stale" else { throw ProtoError("card \(letter), \(ms / 3_600_000) h later: \(c.readyCode)") }
    try await sendsNothing(m, c)
  }

  /// The app has no Send for this draft, and a tap on an older screen's signs nothing.
  private func sendsNothing(_ m: CirclesModel, _ c: AskCard) async throws {
    let before = server.last?.body
    await m.send(c)
    guard !c.draftMayGo, server.last?.body == before else { throw ProtoError("\(c.ask): a draft went out whose days nobody checked") }
  }

  private func sends(_ m: CirclesModel, _ letter: String, _ name: String, _ more: [String: Value] = [:]) async throws {
    let c = try card(m, letter)
    guard c.body != nil else { throw ProtoError("card \(letter) has no draft: \(c.parts.map { "\($0.intent) \($0.reason ?? "")" })") }
    await step(name, "Asks > a card", by: "send", more: more) { await m.send(c) }
  }

  private func undoes(_ m: CirclesModel, _ letter: String, _ name: String, on device: String = "", expect: String = "taken") async throws {
    let c = try card(m, letter)
    await step(name, "Asks > a card\(device)", by: "undo", expect: expect) { await m.undo(c) }
  }

  /// The digest's questions as the day signer made them, over his calendar.
  private func questions(_ m: CirclesModel) async throws -> Int {
    let asked = m.digestQuestions
    for q in asked {
      let a = try #require(q.answers.first { q.kind != "calendar" || $0.change["body"]?["class"]?.string == "mine" }, "\(q.kind) has no answer")
      await step(q.kind == "calendar" ? "Say that a calendar is his" : "Tap 'Seen all' under his own calendar's changes", "Asks > the digest", by: "answer") { await m.answer(q, a) }
    }
    return asked.count
  }

  func round(_ n: Int) async throws {
    let m = try await back(1), own = ["I will tell you on Monday.", "I will tell you on Tuesday."]
    switch n {
    case 2:
      #expect(try await questions(m) > 0, "the day signer asks about the calendar")
    case 3:
      _ = try await questions(m)
      try asksFree("A", 1)
    case 4:
      try await sends(m, "A", "Send the draft")
      try asksFree("B", 3)
    case 5:
      try await checks(m, "B", own[0], "Write his own answer")
    case 6:
      try await sendsOwn(m, "B", own[0], "Send his own answer")
      try await undoes(m, "B", "Take his own answer back")
      try await checks(m, "B", own[1], "Write another answer")
    case 7:
      try await sendsOwn(m, "B", own[1], "Send his own answer after the undo")
      try asksFree("C", 5)
    case 8:
      let c = try card(m, "C")
      let no = try #require(m.proposal(c, .refusal), "no polite no on the card")
      await step("Send a polite no", "Asks > a card > No", by: "send", more: ["leaves": false]) { _ = await m.send(no, of: c) }
      await step("Stop all release", "Settings > Circles", by: "stopAll", after: { _ in ["stopped": true] }) { await m.stopAll() }
      // past the answer's slot: what waited for it does not go, also once he releases again
      server.tick(3 * 3_600_000)
      await step("Release again", "Asks, Settings > Circles", by: "liftStops", after: { _ in ["stopped": false] }) { await m.liftStops() }
      try asksFree("D", 7)
    case 9:
      try await sends(m, "D", "Send after the stop, to undo it twice")
      try await undoes(m, "D", "Tap Undo")
      try await undoes(m, "D", "Tap Undo again")
      let m4 = device(4)
      await m4.loadState()
      var code: String?
      await step("Another device offers its keys", "Settings > Circles > Approve on this device (the second device)", by: "offerThisDevice") { code = await m4.offerThisDevice() }
      let shown = try #require(code)
      let found = try #require(await m.takePending(code: shown))
      await step("Add a second device", "Settings > Circles > Add a device", by: "addApprover") { _ = await m.addApprover(pub: found.pub, agreementPub: found.agree, name: "Alex's iPad") }
      await step("Send the second device its pins", "Settings > Circles > Add a device", by: "sendPins") { _ = await m.sendPins(secret: found.secret) }
      #expect(await m4.takePins(), "the second device takes its pins")
    case 10:
      try await sends(m, "D", "Answer after two taps on Undo")
      try asksFree("E", 9)
    case 11:
      let m4 = try await back(4)
      try await sends(m, "E", "Send, to undo it on two devices")
      try await undoes(m, "E", "Undo on this device")
      await m4.loadLogs()
      try await undoes(m4, "E", "Undo on the second device", on: " (the second device)")
    case 12:
      try await sends(m, "E", "Answer after an undo on two devices")
      // the second device adds a third one, and this one removes the second before it has seen that
      let m4 = try await back(4), m5 = device(5)
      await m5.loadState()
      var code: String?
      await step("A third device offers its keys", "Settings > Circles > Approve on this device (the third device)", by: "offerThisDevice") { code = await m5.offerThisDevice() }
      let shown = try #require(code)
      let found = try #require(await m4.takePending(code: shown))
      await step("The second device adds a third one", "Settings > Circles > Add a device (the second device)", by: "addApprover") {
        _ = await m4.addApprover(pub: found.pub, agreementPub: found.agree, name: "Alex's old phone")
      }
      await step("The second device sends the third one its pins", "Settings > Circles > Add a device (the second device)", by: "sendPins") { _ = await m4.sendPins(secret: found.secret) }
      #expect(await m5.takePins(), "the third device takes its pins")
      let second = try #require(m4.device.keyID)
      await step("Remove the second device, signed before this one saw the third", "Settings > Circles > Devices", by: "removeApprover", expect: "refused:heads",
                 gate: ["taken", "refused:gate_unknown_key"], then: [("The removal signed again at the newest log", "taken")]) { await m.removeApprover(second) }
      try asksFree("F", 13)
      try asksFree("G", 15)
      try asksFree("H", 17, more: true)
      try asksFree("I", 19, by: "borisAsks", on: "Boris's phone")
    case 13:
      let friends = id("friends")
      var p = try #require(m.ledger.policy(friends))
      p.tripLeadDays += 1
      p.intents["whereabouts"] = "city"
      await step("Say trips a day earlier and more about where he is, with questions waiting", "Settings > Circles > Friends", by: "saveCircle") {
        await m.saveCircle(friends, name: nil, urgent: nil, policy: p, members: nil)
      }
    case 14:
      let deny = try card(m, "I")
      await step("Deny", "Asks > a card > Deny", by: "deny") { await m.deny([deny.ask]) }
      let free: Value = ["intent": "availability", "range": ["from": "2028-02-21", "to": "2028-02-21"], "slot": .null, "topic": .null]
      await step("See what a person would get", "Settings > Circles > Anna Example > What would they get?", by: "preview", more: ["parse": [free]]) {
        _ = await m.preview(id("anna"), text: "Is Alex free on 21 February?", lang: "en", tz: "UTC")
      }
      // three within two hours, while the day signer's flag statements hold: two to send and one in part
      try asksFree("N", 21)
      try asksFree("O", 23, after: 1_500_000)
      try asksFree("P", 25, more: true, after: 1_500_000)
      // four ranges within the hour put him on hold
      for (i, l) in ["J", "K", "L", "M"].enumerated() { try asksFree(l, 22 + i, by: "borisAsks", on: "Boris's phone", after: 600_000) }
    case 15:
      // desk-core passes no receipt on (core_routes: "receipt": None), so no card is ever ready here and "Send N ready" is
      // not on screen: each goes by itself. Once it does, this round has the batch to record as well.
      guard m.readyCards.isEmpty else { throw ProtoError("a card is ready now: record Send N ready, and take asks.decide out of notOffered") }
      try await sends(m, "N", "Send one of two waiting answers")
      try await sends(m, "O", "Send the other one")
      let part = try card(m, "P")
      let some = try #require(m.proposal(part, .partial), "no partial answer on the card")
      await step("Send the parts he can answer", "Asks > a card > Send the parts I can answer", by: "send") { _ = await m.send(some, of: part) }
      let c = try #require(m.cards.first { $0.person == id("boris") && $0.readyCode == "hold" }, "nobody is on hold: \(m.cards.map(\.readyCode))")
      await step("Release the hold", "Asks > a held card > Release", by: "releaseHold") { await m.releaseHold(c) }
      await step("Another app suspends a person's device", "none in this app", by: "elsewhere", copied: "the app only lifts a suspension") {
        await elsewhere(m, "askers", "asker.suspend", id("borisAsks"), ["asker": .text(id("borisAsks")), "on": true])
      }
      await step("Lift the suspension", "Asks > a suspended card > Lift suspension", by: "liftSuspension") { await m.liftSuspension(c) }
      // two that wait for hours: the day signer's statement holds for two
      try asksFree("Q", 3)
    case 16:
      try await waitsForItsCheck(m, "Q", after: 3 * 3_600_000)
      try asksFree("R", 5)
    case 17:
      try await sends(m, "Q", "Send a card left open for three hours, once its days were checked again")
      try await waitsForItsCheck(m, "R", after: 14 * 3_600_000)
      try asksFree("S", 7)
      try asksFree("T", 9)
      try asksFree("U", 11, by: "borisAsks", on: "Boris's phone")
    case 18:
      try await sends(m, "R", "Send a card left open overnight, once its days were checked again")
      try await checks(m, "S", own[0], "Write his own answer, before another change")
      try await checks(m, "T", "See you soon.", "Write a sentence to go under the draft")
      try await checks(m, "U", own[1], "Write an answer the check holds back", "held")
      // a change the server took: the app posts the newest heads to the asker page, and his own answer goes after them
      await step("Change his home time zone, with answers waiting", "Settings > Circles > Home time zone", by: "setAnswerNeeds") { _ = await m.setAnswerNeeds(zone: "Europe/Berlin") }
    case 19:
      try await sendsOwn(m, "S", own[0], "Send his own answer after the newest heads went to the asker page")
      try await sendsOwn(m, "T", "See you soon.", "Send the draft with a sentence under it", sentence: true)
      try await sendsOwn(m, "U", own[1], "Send an answer the check held back", held: true)
      // where he is: a server that asks the day signer for no statement about these days leaves the card without a Send
      server.tick(86_700_000)
      server.asks(Self.ask("V"), id("annaAsks"), try key("Anna's laptop"), "Where is Alex on 26 February?",
                  [["intent": "whereabouts", "range": ["from": "2028-02-26", "to": "2028-02-26"], "slot": .null, "topic": .null]])
      server.tick()
    case 20:
      // waits for fd-core's next server change, which asks the day signer about these days too: recorded once it does
      let c = try card(m, "V")
      if c.draftMayGo { try await sends(m, "V", "Say where he is") } else {
        guard c.body != nil, c.readyCode == "checking" else { throw ProtoError("card V: \(c.readyCode)") }
        try await sendsNothing(m, c)
      }
    default: throw ProtoError("no round \(n)")
    }
  }

  /// The file and the keys beside it, for the server and the next round.
  func write(_ dir: URL, _ env: [String: String]) throws {
    for (n, m) in numbered {
      keep["ctr\(n)"] = .int(m.device.nextCounter(floor: m.counterFloor))
      keep["audit\(n)"] = .array(m.device.auditSeeds().map { .text(Bytes.hex($0)) })
    }
    let v = file(commit: env["APP_WRITES_COMMIT"] ?? "", server: env["APP_WRITES_SERVER"] ?? "")
    try v.jsonData.write(to: dir.appendingPathComponent(auto ? "apple-auto.json" : "apple.json"))
    if !auto { try Value.object(keep).jsonData.write(to: dir.appendingPathComponent("apple.keep.json")) }
  }
}

@MainActor @Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["APP_WRITES_ROUND"] != nil)) struct AppWritesRounds {
  @Test func theNextRound() async throws {
    let env = ProcessInfo.processInfo.environment
    let dir = URL(fileURLWithPath: try #require(env["APP_WRITES_DIR"])), n = try #require(Int(env["APP_WRITES_ROUND"] ?? ""))
    let r = try AppWritesRecorder.resumed(dir)
    var thrown: (any Error)?
    do { try await r.round(n) } catch { thrown = error }
    #expect(thrown == nil && r.server.wrong.isEmpty, "round \(n): \(thrown.map { "\($0)" } ?? "") \(r.server.wrong.joined(separator: "\n"))")
    if thrown == nil, r.server.wrong.isEmpty { try r.write(dir, env) }
  }
}
