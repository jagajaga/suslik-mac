import CirclesCore
import Foundation
import Testing
@testable import SuslikKit

private let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

// feature: circles.edit
// The circles rules a Blocked circle must keep on every path (the rules every app shares): Blocked turns the circle's
// automatic answers and "Tell me right away" off in the same Save, and unblocking turns neither back on; a person on two
// lists is never dropped from one the form is not showing; every circle is saved as a policy.set2; a circle's policy
// reads back as the servers fold it whatever the order of its two forms; and every path that begins or ends a block says
// so by name, in the app, before anything is signed, capped in the system's sheet. Every name is invented.
@MainActor @Suite(.serialized) struct CirclesBlockedRulesTests {
  static let work = "tc_WORKAAAA", close = "tc_CLOSEAAA"
  static let dana = "pe_DANAAAAA", priya = "pe_PRIYAAAA", noor = "pe_NOORAAAA", marco = "pe_MARCOAAA", sam = "pe_SAMOAAAA"

  /// The leaves of the last envelope sent to [path].
  static func leaves(_ server: CirclesServer, _ path: String) throws -> [Value] {
    try Envelope.Signed(wire: try #require(server.body(path))).leaves.map(\.leaf)
  }

  static func model(_ server: CirclesServer) async -> (CirclesModel, Said) {
    let m = await circlesModel(server), said = Said()
    m.device.demoPrompt = { said.add($0) }
    await m.loadCircles()
    await m.loadAskers()
    return (m, said)
  }

  static func block(_ m: CirclesModel, _ id: String) async throws {
    var p = try #require(m.ledger.policy(id))
    p.blocked = true
    await m.saveCircle(id, name: nil, urgent: nil, policy: p.signed, members: nil)
    #expect(m.ledger.policy(id)?.blocked == true)
  }

  // MARK: S4: Blocked turns automatic answers off, unblocking never turns them on

  /// Marked Blocked, the circle's every switch that is on and "Tell me right away" are signed off in the very envelope
  /// of the marker; unblocked again with something ticked, neither comes back by itself.
  @Test func markingBlockedTurnsItsAutomaticAnswersAndUrgentOff() async throws {
    let server = CirclesServer(lang: "en"), (m, _) = await Self.model(server), w = Self.work, path = "api/v1/trust-circles/\(Self.work)"
    await m.setAuto(w, "availability", on: true)
    await m.setAuto(w, "meeting_request", on: true)
    await m.saveCircle(w, name: nil, urgent: true, policy: nil, members: nil)
    #expect(m.ledger.autoOnIntents(w) == ["availability", "meeting_request"] && m.ledger.circleUrgent(w) && m.circleTags(w) == [m.word("urgent")])
    try await Self.block(m, w)
    let signed = try Self.leaves(server, path)
    #expect(signed.compactMap { $0["op"]?.string } == ["circle.name", "policy.set2", "auto_switch.set", "auto_switch.set"], "\(signed)")
    #expect(signed.filter { $0["op"] == "auto_switch.set" }.map { $0["body"] } == [["circle": .text(w), "intent": "availability", "on": false],
                                                                                    ["circle": .text(w), "intent": "meeting_request", "on": false]])
    #expect(signed.first?["body"]?["urgent"] == false && signed[1]["body"]?["blocked"] == true)
    #expect(m.ledger.autoOnIntents(w).isEmpty && !m.ledger.circleUrgent(w) && m.circleTags(w).isEmpty)
    // unblocked with something ticked: no switch and no "Tell me right away" is signed back on
    var off = try #require(m.ledger.policy(w))
    off.blocked = false
    off.ticks.levels["availability"] = 1
    await m.saveCircle(w, name: nil, urgent: nil, policy: off.signed, members: nil)
    let after = try Self.leaves(server, path)
    #expect(after.compactMap { $0["op"]?.string } == ["policy.set2"], "\(after)")
    #expect(m.ledger.autoOnIntents(w).isEmpty && !m.ledger.circleUrgent(w) && m.ledger.policy(w)?.blocked == false)
  }

  /// A Blocked circle another build left with a switch on and "Tell me right away" on (both hidden on its form): the Save
  /// that unticks Blocked and ticks a level turns them off with it, never lets them answer for him unseen.
  @Test func unblockingWithATickTurnsAStaleSwitchOff() async throws {
    let server = CirclesServer(lang: "en"), (m, _) = await Self.model(server), w = Self.work, path = "api/v1/trust-circles/\(Self.work)"
    await m.setAuto(w, "availability", on: true)
    await m.saveCircle(w, name: nil, urgent: true, policy: nil, members: nil)
    try await CirclesBlockedTests.byHand(m, server, "policy.set2", [m.leaf("release", "policy.set2", "policy:\(w)", Ticks.nothingBody(circle: w, blocked: true))],
                                         "api/v1/trust-circles/\(w)/policy")
    #expect(m.ledger.policy(w)?.blocked == true && m.ledger.autoOnIntents(w) == ["availability"] && m.ledger.circleUrgent(w))
    // on the list a Blocked circle is never "Tell me right away"
    #expect(m.circleTags(w).isEmpty)
    var p = try #require(m.ledger.policy(w))
    p.blocked = false
    p.ticks.levels["availability"] = 1
    await m.saveCircle(w, name: nil, urgent: nil, policy: p.signed, members: nil)
    let signed = try Self.leaves(server, path)
    #expect(signed.compactMap { $0["op"]?.string } == ["circle.name", "policy.set2", "auto_switch.set"], "\(signed)")
    #expect(signed.first?["body"]?["urgent"] == false && signed.last?["body"]?["on"] == false && signed.last?["body"]?["intent"] == "availability")
    #expect(m.ledger.autoOnIntents(w).isEmpty && !m.ledger.circleUrgent(w) && m.ledger.policy(w)?.ticks.levels["availability"] == 1)
  }

  /// A Save that takes back what a switch answers turns that switch off with it, and keeps a switch for what it still
  /// lets go.
  @Test func aNarrowerPolicyTurnsOffOnlyTheSwitchesItEnds() async throws {
    let server = CirclesServer(lang: "en"), (m, _) = await Self.model(server), w = Self.work, path = "api/v1/trust-circles/\(Self.work)"
    await m.setAuto(w, "availability", on: true)
    await m.setAuto(w, "whereabouts", on: true)
    await m.saveCircle(w, name: nil, urgent: nil, policy: CirclesLedger.Policy(Ticks.Choice(levels: ["availability": 1])), members: nil)
    let signed = try Self.leaves(server, path)
    #expect(signed.filter { $0["op"] == "auto_switch.set" }.map { $0["body"]?["intent"] } == ["whereabouts"], "\(signed)")
    #expect(m.ledger.autoOnIntents(w) == ["availability"])
  }

  /// A circle another app marked Blocked without turning its switch off: what Suslik wrote for someone on it never goes
  /// by itself (they get nothing from any circle), while the same switch on another circle still sends for its people.
  @Test func aBlockedPersonsAnswerNeverGoesByItself() async throws {
    let server = CirclesServer(lang: "en")
    await server.demo.show(.automatic)
    let (m, _) = await Self.model(server)
    let marco = try #require(m.cards.first { $0.ask == QuestionsTabTests.marco })
    #expect(marco.person == Self.marco && marco.mayGoAutomatically(m.ledger))
    try await CirclesBlockedTests.byHand(m, server, "policy.set2", [m.leaf("release", "policy.set2", "policy:\(Self.work)", Ticks.nothingBody(circle: Self.work, blocked: true))],
                                         "api/v1/trust-circles/\(Self.work)/policy")
    #expect(m.ledger.blocking(Self.marco) == [Self.work] && m.ledger.autoOnIntents(Self.work) == ["availability"])
    #expect(!marco.mayGoAutomatically(m.ledger))
  }

  // MARK: S5: a person on two lists

  /// The review's case: Dana is on Blocked's list and on a newer list of another circle (another app signed it). Every
  /// reader blocks her, and so does every screen here; taking Noor off Blocked, editing the other circle, inviting
  /// someone into Blocked: none drops her from Blocked's list.
  @Test func aPersonOnTwoListsIsNeverDroppedFromBlocked() async throws {
    let server = CirclesServer(lang: "en"), (m, said) = await Self.model(server)
    let close = Self.close, work = Self.work, dana = Self.dana
    try await Self.block(m, close)
    try await CirclesBlockedTests.byHand(m, server, "circle.members", [m.leaf("release", "circle.members", "members:\(work)",
                                                                             ["circle": .text(work), "people": [.text(Self.marco), .text(Self.sam), .text(dana)]])],
                                         "api/v1/trust-circles/\(work)/members")
    #expect(m.ledger.members(close) == [dana, Self.priya, Self.noor] && m.ledger.lists(of: dana) == [close, work] && m.ledger.blocking(dana) == [close])
    // Blocked everywhere: her row, her page, her row in Work's form; never what Work shares
    #expect(m.personRowLine(dana) == "Blocked by Close friends: gets nothing")
    #expect(m.personGetsLines(dana) == ["Gets nothing from any circle: they are in Close friends, which blocks. Their questions still come to you."])
    #expect(m.personAlsoLine(dana, shown: close) == "Also in Work, but Close friends blocks them, so they get nothing from any circle.")
    #expect(m.memberLine(dana, in: work) == "Blocked by Close friends: gets nothing")
    #expect(m.personGetsLines(Self.marco) != m.personGetsLines(dana) && m.personRowLine(Self.marco) == "Work")
    // Noor off Blocked in its form: Dana stays on its list, and only Noor is freed
    let kept = m.ledger.list(close).filter { $0 != Self.noor }
    let noor = "No longer Blocked: 1\u{00A0}person in no circle gets nothing, and their questions wait until you choose a circle: Noor Haddad"
    #expect(m.unblockLine(m.saveLeaves(close, policy: nil, members: kept)) == noor)
    await m.saveCircle(close, name: nil, urgent: nil, policy: nil, members: kept)
    #expect(said.all.last == noor && m.ledger.list(close) == [dana, Self.priya] && m.ledger.blocking(dana) == [close], "\(said.all)")
    // Work's own Save keeps her on both: only someone it adds leaves another circle
    #expect(m.joining([Self.sam, dana], work).isEmpty && m.unblockLine(m.saveLeaves(work, policy: nil, members: [Self.sam, dana])) == nil)
    await m.saveCircle(work, name: nil, urgent: nil, policy: nil, members: [Self.sam, dana])
    #expect(m.ledger.list(work) == [Self.sam, dana] && m.ledger.list(close) == [dana, Self.priya] && m.ledger.blocking(dana) == [close])
    // "Invite someone new" into Blocked signs its list whole
    let lena = try #require(await m.newPerson(name: "Lena Novak", circle: close))
    #expect(m.ledger.list(close) == [dana, Self.priya, lena] && m.ledger.blocking(dana) == [close])
    // Work blocks too, then not: Sam is freed; Dana, still on Blocked Close friends, is not named
    try await Self.block(m, work)
    var open = try #require(m.ledger.policy(work))
    open.blocked = false
    #expect(m.unblockLine(m.saveLeaves(work, policy: open.signed, members: nil)) == "No longer Blocked: 1\u{00A0}person gets what their circles share again: Sam Okafor")
  }

  // MARK: S2: one form

  /// Every circle this app saves is a policy.set2 of the form's choice (ticks.set2_body), a sharing one too, and reads
  /// back as that choice; a circle an older build saved in the old form reads back into the registry's levels, says so,
  /// and its next Save signs the registry's form. No envelope this app sends carries the old form.
  @Test func everyCircleIsSavedAsAPolicySet2() async throws {
    let server = CirclesServer(lang: "en"), (m, _) = await Self.model(server), w = Self.work
    let close = try #require(m.ledger.policy(Self.close))
    #expect(close.oldForm && !close.blocked && close.ticks.levels["availability"] == 2 && close.ticks.parts == ["ct_ts5v4nby": 1])
    let choice = Ticks.Choice(levels: ["availability": 2, "whereabouts": 1], parts: ["ct_ts5v4nby": 1])
    await m.saveCircle(w, name: nil, urgent: nil, policy: CirclesLedger.Policy(choice), members: nil)
    let leaf = try #require(try Self.leaves(server, "api/v1/trust-circles/\(w)").first { $0["op"] == "policy.set2" })
    let body = try Ticks.set2Body(circle: w, choice: choice.value, contours: m.ledger.signedContours)
    #expect(leaf["body"] == body && body["blocked"] == nil && Ticks.readable(body, contours: m.ledger.signedContours))
    let back = try #require(m.ledger.policy(w))
    #expect(!back.oldForm && !back.blocked && back.ticks.levels["availability"] == 2 && back.ticks.levels["whereabouts"] == 1 && back.ticks.parts == ["ct_ts5v4nby": 1])
    #expect(back.intents["whereabouts"] == "city" && back.intents["recommendation"] == "quotable" && back.contours == ["ct_ts5v4nby"])
    // the old-form circle saved as it reads: the registry's form, no marker
    await m.saveCircle(Self.close, name: nil, urgent: nil, policy: close.signed, members: nil)
    #expect(m.ledger.policy(Self.close).map { !$0.oldForm && !$0.blocked && $0.ticks == close.ticks } == true)
    let sent = server.writes.compactMap { server.body($0.path) }.flatMap { (try? Envelope.Signed(wire: $0))?.leaves.map(\.leaf) ?? [] }
    #expect(!sent.isEmpty && !sent.contains { $0["op"] == "policy.set" })
  }

  // MARK: S6: either form, any order

  /// A circle's policy is its newest record of either form, as the servers fold it (core_fold, sender.release_state):
  /// the block read back from whichever is newest, also when the newer one is the old form; and saved as read, a block
  /// stays.
  @Test(arguments: [0, 1, 2, 3, 4, 5])
  func mixedFormsReadBackAsTheServerFoldsThem(_ n: Int) async throws {
    let w = Self.work
    let oldEmpty: Value = ["circle": .text(w), "contours": [], "intents": [:], "trip_lead_days": 3, "quotes_auto": false]
    let oldSome: Value = ["circle": .text(w), "contours": [], "intents": ["availability": "free_busy_day"], "trip_lead_days": 3, "quotes_auto": false]
    let plain = try Ticks.set2Body(circle: w, choice: ["levels": ["availability": 1]], contours: [:])
    let plainEmpty = Ticks.nothingBody(circle: w, blocked: false), marked = Ticks.nothingBody(circle: w, blocked: true)
    let cases: [(String, [(String, Value)], blocked: Bool, oldBlock: Bool, oldForm: Bool)] = [
      ("set2 sharing, then the old form sharing nothing", [("policy.set2", plain), ("policy.set", oldEmpty)], true, true, true),
      ("the old form sharing nothing, then set2 sharing", [("policy.set", oldEmpty), ("policy.set2", plain)], false, false, false),
      ("set2 marked, then the old form sharing", [("policy.set2", marked), ("policy.set", oldSome)], false, false, true),
      ("the old form sharing, then set2 marked", [("policy.set", oldSome), ("policy.set2", marked)], true, false, false),
      ("set2 sharing nothing, then the old form sharing nothing", [("policy.set2", plainEmpty), ("policy.set", oldEmpty)], true, true, true),
      ("the old form sharing nothing, then set2 sharing nothing", [("policy.set", oldEmpty), ("policy.set2", plainEmpty)], false, false, false),
    ]
    let (why, records, blocked, oldBlock, oldForm) = cases[n]
    let server = CirclesServer(lang: "en"), (m, _) = await Self.model(server)
    for (op, body) in records {
      try await CirclesBlockedTests.byHand(m, server, op, [m.leaf("release", op, "policy:\(w)", body)], "api/v1/trust-circles/\(w)/policy")
    }
    let (op, body) = records.last!
    let p = try #require(m.ledger.policy(w))
    #expect(p.blocked == Ticks.blocks(op: op, body: body) && p.blocked == blocked && p.oldBlock == oldBlock && p.oldForm == oldForm, "\(why)")
    #expect(p.intents.filter { $0.value != "none" }.isEmpty == Ticks.sharesNothing(op: op, body: body) || blocked, "\(why): \(p.intents)")
    // saved as it reads: the block, if any, stays (the marker), and nothing else changes it
    await m.saveCircle(w, name: nil, urgent: nil, policy: p.signed, members: nil)
    #expect(m.ledger.policy(w)?.blocked == blocked, "\(why)")
  }

  // MARK: U1, U3, U7: every path says it, in the app, before it signs

  /// The person page's Circle picker, "Invite someone new" and deleting a Blocked circle each say what they do to a
  /// block, by name, before anything is signed (the screens show these very lines), and the confirmation says the same.
  @Test func everyPathSaysWhatItDoesToABlockBeforeItSigns() async throws {
    let server = CirclesServer(lang: "en"), (m, said) = await Self.model(server), work = Self.work, close = Self.close
    try await Self.block(m, work)
    // the picker: out of Blocked into another circle, into Blocked, out of every circle
    #expect(m.moveLines(Self.marco, to: close) == ["No longer Blocked: 1\u{00A0}person gets what their circles share again: Marco Rossi", "Marco Rossi leaves “Work”"])
    #expect(m.moveLines(Self.dana, to: work) == ["Blocked: 1\u{00A0}person will get nothing from any circle: Dana Whitfield", "Dana Whitfield leaves “Close friends”"])
    #expect(m.moveLines(Self.sam, to: nil) == ["No longer Blocked: 1\u{00A0}person in no circle gets nothing, and their questions wait until you choose a circle: Sam Okafor",
                                               "Sam Okafor leaves “Work”"])
    // nothing to say: signed at once
    #expect(m.moveLines(Self.priya, to: close).isEmpty)
    await m.move(Self.dana, to: work)
    #expect(said.all.last == "Blocked: 1\u{00A0}person will get nothing from any circle: Dana Whitfield; Dana Whitfield leaves “Close friends”", "\(said.all)")
    // "Invite someone new" into Blocked: by the name he typed
    #expect(m.newPersonLine(name: "Lena Novak", circle: work) == "Blocked: 1\u{00A0}person will get nothing from any circle: Lena Novak")
    #expect(m.newPersonLine(name: "Lena Novak", circle: close) == nil && m.newPersonLine(name: "Lena Novak", circle: nil) == nil)
    _ = try #require(await m.newPerson(name: "Lena Novak", circle: work))
    #expect(said.all.last == "Blocked: 1\u{00A0}person will get nothing from any circle: Lena Novak", "\(said.all)")
    // deleting Blocked frees everyone on it, into no circle: the dialog names them all, the system's sheet three at most
    #expect(m.unblockLine(m.deleteLeaves(work)) == "No longer Blocked: 4\u{00A0}people in no circle get nothing, and their questions wait until you choose a circle: "
            + "Marco Rossi, Sam Okafor, Dana Whitfield, Lena Novak")
    await m.deleteCircle(work)
    #expect(said.all.last == "No longer Blocked: 4\u{00A0}people in no circle get nothing, and their questions wait until you choose a circle: Marco Rossi, Sam Okafor and 2 more",
            "\(said.all)")
    // the screens ask with these lines before they sign
    let views = try String(contentsOf: root.appendingPathComponent("Sources/SuslikUI/CirclesViews.swift"), encoding: .utf8)
    #expect(views.contains("let lines = model.moveLines(id, to: to)") && views.contains("if let line = model.unblockLine(model.deleteLeaves(id)) { Text(line) }")
            && views.contains("if let line = model.newPersonLine(name: name, circle: circle.isEmpty ? nil : circle) { BlockNote(text: line) }"))
  }

  /// Twenty people on a Blocked circle: the confirmation counts them and names two ("… and 18 more"), so nothing is cut
  /// off where he cannot see it; the form names them all; a move of all of them says three "leaves" lines at most.
  @Test func twentyNamesAreCappedInThePromptAndWholeInTheApp() async throws {
    let server = CirclesServer(lang: "en"), (m, said) = await Self.model(server), work = Self.work
    for i in 1...18 { _ = try #require(await m.newPerson(name: "Person \(i)", circle: work)) }
    let everyone = m.ledger.list(work)
    #expect(everyone.count == 20)
    var p = try #require(m.ledger.policy(work))
    p.blocked = true
    let inApp = try #require(m.blockLine(m.saveLeaves(work, policy: p.signed, members: nil)))
    #expect(inApp.hasPrefix("Blocked: 20\u{00A0}people will get nothing from any circle: Marco Rossi, Sam Okafor, Person 1,") && inApp.hasSuffix("Person 18"))
    await m.saveCircle(work, name: nil, urgent: nil, policy: p.signed, members: nil)
    let prompt = try #require(said.all.last)
    #expect(prompt == "Blocked: 20\u{00A0}people will get nothing from any circle: Marco Rossi, Sam Okafor and 18 more", "\(prompt)")
    var off = try #require(m.ledger.policy(work))
    off.blocked = false
    await m.saveCircle(work, name: nil, urgent: nil, policy: off.signed, members: nil)
    #expect(said.all.last == "No longer Blocked: 20\u{00A0}people get what their circles share again: Marco Rossi, Sam Okafor and 18 more", "\(said.all)")
    // all twenty into a new circle: they leave Work, three lines at most in the system's sheet
    _ = try #require(await m.createCircle(name: "Everyone", urgent: false, policy: .init(), members: everyone))
    #expect(said.all.last == "Marco Rossi leaves “Work”; Sam Okafor leaves “Work” and 18 more", "\(said.all)")
    #expect(said.all.allSatisfy { $0.count < 160 }, "\(said.all.map(\.count))")
  }
}
