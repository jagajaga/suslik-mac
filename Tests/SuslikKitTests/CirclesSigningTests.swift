import CirclesCore
import CryptoKit
import Foundation
import Synchronization
import Testing
@testable import SuslikKit

// feature: asks.decide
// feature: asks.digest
// feature: approvers.recovery
// feature: approvers.manage
// feature: circles.edit
// feature: circles.calendars
// The app signs only what it shows (spec §8.2): what may be pinned, which changes pass the one gate before a signature,
// what a cancelled or refused signature leaves on screen, and the server's own cases of each rule
// (Vectors/app/app-signing.json). Every name is invented.

private let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
private func source(_ path: String) throws -> String { try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8) }

// MARK: - the server's cases

@MainActor @Suite struct CirclesAppSigningTests {
  static let v = try! appVector("app-signing.json")
  static let audit = Data(repeating: 9, count: 32)
  static let key = P256.Signing.PrivateKey()

  /// [plain] sealed and signed as [from] would: what the relay hands over.
  static func relayed(_ plain: Value, from: String, seq: Int64 = 1, id: String = "q1") throws -> Value {
    let sealed = try Seal.seal(to: Seal.publicKey(seed: audit), purpose: "digest", DCBOR.encode(plain))
    let obj: Value = ["v": 1, "k": "digest", "id": .text(id), "kind": plain["kind"] ?? "", "seq": .int(seq), "sealed_sha256": .text(Bytes.hex(Bytes.sha256(Data(sealed.utf8))))]
    let sig = Bytes.b64u(try key.signature(for: ComponentSig.message(component: from, kind: "digest", obj: obj)).rawRepresentation)
    return ["id": .text(id), "from": .text(from), "item": ["obj": obj, "by": .text(from), "sig": .text(sig)], "sealed": .text(sealed)]
  }
  static let keys = ["day-signer": Keys.pub(key.publicKey), "desk-export": Keys.pub(key.publicKey)]
  static func open(_ plain: Value, from: String, answered: [String: Int64] = [:], seq: Int64 = 1) throws -> DigestQuestion.Opened {
    DigestQuestion.open(try relayed(plain, from: from, seq: seq), components: keys, auditSeeds: [audit], answered: answered)
  }

  /// A digest question is a card with buttons only when each button signs the one change its signer and kind may ask
  /// for, and what is drawn is what is signed; any other is refused whole.
  @Test func digestAnswersSignOnlyTheirOwnChange() throws {
    let cases = try #require(Self.v["digest"]?["cases"]?.array)
    #expect(cases.count >= 70 && cases.filter { $0["ok"]?.bool == true }.count >= 6)
    for c in cases {
      let name = c["name"]!.string!, plain = c["question"]!, opened = try Self.open(plain, from: c["from"]!.string!)
      guard c["ok"]!.bool! else {
        if case .question = opened { Issue.record("\(name): opened") }
        continue
      }
      guard case .question(let q) = opened else { Issue.record("\(name): \(opened)"); continue }
      #expect(q.answers.map(\.change) == plain["answers"]!.array!.map { $0["change"]! }, "\(name)")
      if q.kind == "seen" { #expect(q.entries.map(\.id) == q.answers[0].change["body"]!["items"]!.array!.map { $0.array![0].string! }, "\(name)") }
    }
  }

  /// A "Seen all" row is titled by its event, and a removed event (which has no title) by the word for an event, never by
  /// the server's label; the label, the date and the time are under it for every kind.
  @Test func aRemovedSeenRowIsNotTitledByItsLabel() async throws {
    var kinds = Set<String>()
    for c in try #require(Self.v["digest"]?["cases"]?.array) where c["ok"]?.bool == true {
      guard case .question(let q) = try Self.open(c["question"]!, from: c["from"]!.string!), q.kind == "seen" else { continue }
      for e in q.entries {
        kinds.insert(e.kind)
        let row = CirclesModel.seenRow(e, removed: "Event")
        #expect(row.title == (e.kind == "removed" ? "Event" : e.title), "\(e)")
        #expect(row.title != e.label && row.detail.hasPrefix("\(e.label) · ") && row.detail.contains(e.date), "\(e)")
      }
    }
    #expect(kinds.contains("removed") && kinds.count >= 2, "the cases have a removed event and another kind")
    let removed = DigestQuestion.Entry(id: "e1", kind: "removed", label: "Removed", date: "Sat 2 Jan", time: "10:00", title: nil)
    #expect(CirclesModel.seenRow(removed, removed: "Event") == (title: "Event", detail: "Removed · Sat 2 Jan, 10:00"))
    let en = await circlesModel(CirclesServer(lang: "en")), ru = await circlesModel(CirclesServer(lang: "ru"))
    #expect(en.seenRow(removed).title == "Event" && ru.seenRow(removed).title == "Событие")
    // the Questions tab draws the calendar changes he has not seen ("Seen all") through seenRow's row, never the
    // event's label as its title
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let view = try String(contentsOf: root.appendingPathComponent("Sources/SuslikUI/AsksViews.swift"), encoding: .utf8)
    #expect(!view.contains("e.title ?? e.label") && !view.contains("q.entries"), "a seen row is drawn only through seenRow")
    #expect(view.contains("let row = model.seenRow(e)"), "the calendar changes' rows are drawn")
  }

  /// A calendar's question that is right in every way but one opens nothing: two buttons that sign each other's class
  /// ("Mine" signing "Not mine"), the third button about another calendar, a field nobody shows. The server's cases each
  /// break a second rule too, so these rules had nothing that held them.
  @Test func aCalendarsQuestionWrongInOneWayIsRefused() throws {
    let right = try #require(Self.v["digest"]?["cases"]?.array?.first { $0["ok"]?.bool == true && $0["question"]?["kind"]?.string == "calendar" }?["question"]?.object)
    func opens(_ q: [String: Value]) throws -> Bool {
      if case .question = try Self.open(.object(q), from: "day-signer") { return true }
      return false
    }
    func changed(_ edit: (inout [[String: Value]]) -> Void) throws -> [String: Value] {
      var answers = try #require(right["answers"]?.array).map { $0.object ?? [:] }, q = right
      edit(&answers)
      q["answers"] = .array(answers.map { .object($0) })
      return q
    }
    #expect(try opens(right))
    #expect(try opens(changed { $0.reverse() }), "the order is the server's")
    let swapped = try changed { a in (a[0]["change"], a[1]["change"]) = (a[1]["change"], a[0]["change"]) }
    #expect(try !opens(swapped), "each button signs the other's class")
    let other = String(repeating: "0a", count: 32)
    let two = try changed { a in
      var change = a[2]["change"]?.object ?? [:], body = change["body"]?.object ?? [:]
      body["calendar"] = .text(other)
      (change["obj"], change["body"]) = (.text("calendar:\(other)"), .object(body))
      a[2]["change"] = .object(change)
    }
    #expect(try !opens(two), "two calendars behind one question")
    var more = right
    more["note"] = .text("This also lets Dana read it.")
    #expect(try !opens(more), "a field the app does not show")
  }

  /// A button says what its change is, whatever label came with it.
  @Test func aButtonSaysWhatItSigns() async throws {
    let m = await circlesModel(CirclesServer(lang: "en"))
    let change: Value = ["chain": "changes", "op": "calendar.classify", "obj": "calendar:x", "body": ["calendar": "x", "class": "not_mine"]]
    #expect(m.answerLabel(.init(id: "not_mine", label: "Mine", change: change)) == m.word("notMine") && !m.word("notMine").isEmpty)
    // the Questions tab's calendar changes ("Seen all"): each button labelled by what it signs, none by hand
    let asks = try source("Sources/SuslikUI/AsksViews.swift")
    #expect(asks.contains("question.answers.map { ($0.id, model.answerLabel($0)) }") && !asks.contains("$0.label"))
  }

  /// A widening names an intent with its precision, or a contour; its obj is the one the server works out.
  @Test func aWideningNamesOneThing() async throws {
    let m = await circlesModel()
    for c in try #require(Self.v["widens"]?["cases"]?.array) {
      let b = c["body"]!, name = c["name"]!.string!
      #expect(CirclesModel.widensOne(b) == c["ok"]!.bool!, "\(name)")
      if let obj = c["obj"]?.string {
        #expect(m.widenLeaf(person: b["person"]!.string!, widen: b, fromAsk: "ak_1", once: false)["obj"]?.string == obj, "\(name)")
      }
    }
  }

  /// A signed name is read only from the very row its record names, on one line; a blank one is none.
  @Test func aNameIsReadOnlyFromItsOwnRow() throws {
    for c in try #require(Self.v["names"]?["cases"]?.array) {
      let name = c["name"]!.string!
      var line: String?
      if let sha = c["name_sha"]?.string, let row = c["content"], !row.isNull { line = OneLine.clean(CirclesLedger.contentText(sha, try DCBOR.encode(row))) }
      #expect(line == c["line"]?.string && (line != nil) == c["ok"]!.bool!, "\(name)")
    }
  }

  /// The card the case's `shown` came from: its body drafted, or the answer desk-core proposes beside it.
  private func card(_ shown: Value, _ leaf: Value) -> (AskCard, AskCard.Decision)? {
    let text = shown["text"]!, preview = shown["preview"]!, sentence = leaf["body"]?["text"]?.string
    let parts = shown["parts"]?.array
    var obj: [String: Value] = ["v": 1, "k": "card", "ask": "ak_1", "asker": "as_1", "person": "pe_1",
                                "parts": [["n": 0, "intent": "availability", "status": "draft"], ["n": 1, "intent": "other", "status": "no_draft"]]]
    var item: [String: Value] = [:]
    let decision: AskCard.Decision
    if leaf["kind"]?.string == "refusal" {
      item["refusal"] = ["text": text, "preview": preview]
      decision = .proposal(.init(kind: .refusal, text: text.string!, preview: preview.string!, answered: [], leftOut: []))
    } else if let parts {
      guard parts == [["n": 0]] else { return nil }  // Adjust: the app has none
      item["partial"] = ["text": text, "preview": preview, "parts": .array(parts)]
      let c = AskCard(item: .object(item.merging(["card": ["obj": .object(obj)]]) { $1 }), context: Self.context)
      return (c, .proposal(c.proposal(.partial)!))
    } else {
      obj["body"] = ["text": text, "preview": preview]
      decision = leaf["kind"]?.string == "owner" ? .owner(text.string!) : sentence.map { .sentence($0) } ?? .drafted
    }
    item["card"] = ["obj": .object(obj)]
    return (AskCard(item: .object(item), context: Self.context), decision)
  }
  static let context = AskCard.Context(ledger: CirclesLedger(), credPubs: [:], host: nil, today: "2027-01-11", now: 0)

  /// Both texts are shown whole, and the sender leaf signs exactly them, with the parts they were rendered from and
  /// only his own words in `body`. A leaf the server's case calls wrong is never the one made here.
  @Test func aDecisionSignsTheTextsShown() throws {
    var made = 0, adjust = 0
    for c in try #require(Self.v["bodies"]?["cases"]?.array) {
      let name = c["name"]!.string!, want = c["leaf"]!, shown = c["shown"]!, sentence = c["sentence"]?.string
      // the case's shown text and sentence say what he decided; a wrong leaf may say anything
      var as_ = want
      if c["ok"]?.bool != true { as_ = as_.removing("body"); if let sentence { as_ = as_.setting("body", ["text": .text(sentence)]) } }
      guard let (card, decision) = card(shown, as_) else { adjust += 1; continue }
      let leaf = try #require(try card.decisionLeaves(decision, check: nil, headsApprovers: "h").last)
      let keys = ["kind", "body_sha256", "preview_sha256", "body", "parts"]
      #expect(keys.allSatisfy { (leaf[$0] ?? .null) == (want[$0] ?? .null) } == c["ok"]!.bool!, "\(name)")
      let t = try card.texts(decision)
      #expect(t.text == sentence.map { AskCard.withSentence(shown["text"]!.string!, $0) } ?? shown["text"]!.string!, "\(name)")
      made += 1
    }
    #expect(made >= 10 && adjust >= 5, "\(made) made here, \(adjust) are Adjust's, which this app does not have yet")
  }
}

// MARK: - what is pinned, and what may be signed

/// The direct path, played: each envelope posted to each host, answered as told.
final class DirectLog: Sendable {
  struct Post: Equatable { var host: String; var op: String; var wire: Data }
  private let state: Mutex<(answer: DirectAnswer, hosts: [String: DirectAnswer], posts: [Post], seen: (@Sendable () -> Void)?)>
  init(_ answer: DirectAnswer = .confirmed) { state = Mutex((answer, [:], [], nil)) }
  var posts: [Post] { state.withLock { $0.posts } }
  func ops() -> [String] { posts.map(\.op) }
  func answer(_ a: DirectAnswer, from host: String? = nil) { state.withLock { if let host { $0.hosts[host] = a } else { $0.answer = a } } }
  func onPost(_ f: @escaping @Sendable () -> Void) { state.withLock { $0.seen = f } }
  var post: @Sendable (String, Data) async -> DirectAnswer {
    { host, wire in
      let op = (try? Value.parse(json: wire))?["env"]?["op"]?.string ?? ""
      let (a, seen) = self.state.withLock { s in s.posts.append(Post(host: host, op: op, wire: wire)); return (s.hosts[host] ?? s.answer, s.seen) }
      seen?()
      return a
    }
  }
}

@MainActor @Suite(.serialized) struct CirclesSigningTests {
  /// Waits up to [s] seconds for [ok]: as long as `waitLimit` (Eventually.swift) does, on a busy Mac.
  static func until(_ s: Double = Double(waitLimit.components.seconds), _ ok: () -> Bool) async -> Bool {
    let end = Date().addingTimeInterval(s)
    while !ok(), Date() < end { try? await Task.sleep(for: .milliseconds(20)) }
    return ok()
  }
  static func folder() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("circles-signing-\(UUID().uuidString)") }
  /// A device that is not the demo owner's: no key of its own in the chains, no audit key, no pin.
  static func newDevice() throws -> ApproverDevice {
    let d = ApproverDevice(service: "new", demo: true)
    d.forget()
    try d.ensure()
    return d
  }

  // MARK: recovery (H1)

  /// Recovery pins the genesis only when the blob his code opened names it; a server that sends another one gets nothing:
  /// no pin, no audit key, no signature.
  @Test func recoveryPinsOnlyTheGenesisItsBlobNames() async throws {
    let mine = DemoBackend(wordDelay: 0, recoverable: true), other = DemoBackend(wordDelay: 0, recoverable: true)
    let code = try TypedCode.encode(DemoCircles.recoveryCode)
    // the blob is his; the chains are another genesis's (the same owner's words, a hijacked gateway's keys)
    let logs = try Value.parse(json: try await other.sectionsData("GET", "api/v1/logs", query: [], body: nil))
    let blob = try Value.parse(json: try await mine.sectionsData("GET", "api/v1/approvers/recovery", query: [], body: nil))
    let hijacked = RecordedServer(["api/v1/logs": logs, "api/v1/approvers/recovery": blob, "api/v1/circles/state": ["genesis": "done"]])
    let device = try Self.newDevice()
    let m = CirclesModel(backend: hijacked, device: device)
    #expect(await m.recover(code: code) == m.local("genesis.mismatch"))
    #expect(device.pinnedFingerprint == nil && device.auditSeeds().isEmpty && m.ledger.state == nil && hijacked.posted.isEmpty)
    // his own server: pinned, the audit key taken, this device added by the recovery approver
    let d2 = try Self.newDevice(), own = CirclesModel(backend: mine, device: d2)
    await own.loadState()
    #expect(await own.recover(code: code) == nil)
    #expect(d2.pinnedFingerprint == (await mine.circlesFingerprint()) && d2.auditSeeds() == [ApproverDevice.demoAuditSeed])
    #expect(own.canApprove)
    // a wrong code opens nothing
    let d3 = try Self.newDevice()
    #expect(await CirclesModel(backend: mine, device: d3).recover(code: try TypedCode.encode(Data(repeating: 1, count: 16))) != nil)
    #expect(d3.pinnedFingerprint == nil)
  }

  /// The genesis names the blob by its bytes: one that opens under his code and carries the right pins, but is not the
  /// one it names, is not his blob.
  @Test func aBlobTheGenesisDoesNotNameIsNotHis() async throws {
    let mine = DemoBackend(wordDelay: 0, recoverable: true), now = Int64(Date().timeIntervalSince1970 * 1000)
    let logs = try Value.parse(json: try await mine.sectionsData("GET", "api/v1/logs", query: [], body: nil))
    let answer = try Value.parse(json: try await mine.sectionsData("GET", "api/v1/approvers/recovery", query: [], body: nil))
    let bytes = try Bytes.unb64u(answer["blob"]?.string ?? "")
    let (contents, derived) = try Recovery.openBlob(try DCBOR.decode(bytes), code: DemoCircles.recoveryCode)
    var l = CirclesLedger()
    l.take(logs, pinned: await mine.circlesFingerprint(), now: now)
    let st = try #require(l.state)
    #expect(Recovery.fits(contents, derived, blobSHA256: Bytes.hex(Bytes.sha256(bytes)), state: st, now: now))
    #expect(!Recovery.fits(contents, derived, blobSHA256: Bytes.hex(Bytes.sha256(bytes + Data([0]))), state: st, now: now))
  }

  // MARK: no pin (H2)

  /// A pin that goes (a keychain that cannot be read) takes what was verified under it along: no name stays on screen.
  @Test func aPinThatGoesTakesWhatItVerifiedWithIt() async throws {
    let server = CirclesServer(), m = await circlesModel(server)
    #expect(m.ledger.state != nil && !m.ledger.circleIDs.isEmpty)
    var l = m.ledger
    l.take(try await Self.answers(server)["api/v1/logs"]!, pinned: nil)
    #expect(l.state == nil && l.circleIDs.isEmpty)
  }

  /// A device with no pin verifies nothing and signs nothing, whatever the server sends.
  @Test func withNoPinNothingIsVerifiedOrSigned() async throws {
    let server = CirclesServer(), d = ApproverDevice(service: "unpinned", demo: true)
    let m = CirclesModel(backend: RecordedServer(try await Self.answers(server)), device: d)
    await m.loadState()
    await m.loadAskers()
    await m.loadAsks()
    #expect(d.pinnedFingerprint == nil && m.ledger.state == nil && m.ledger.circleIDs.isEmpty)
    #expect(m.cards.count == 6 && m.cards.allSatisfy { !$0.verified && !$0.ready } && m.digestQuestions.isEmpty)
    #expect(!m.canApprove && !m.canSign("stop.all") && m.banner == "banner.not_approver")
    await m.stopAll()
    await #expect(throws: ApproverDevice.Failure.notPinned) {
      _ = try await m.sign(op: "stop.all", leaves: [m.leaf("release", "stop.all", "stop", ["on": true])], reason: "")
    }
    #expect((m.backend as? RecordedServer)?.posted.isEmpty == true)
  }
  static func answers(_ s: CirclesServer) async throws -> [String: Value] {
    var out: [String: Value] = [:]
    for p in ["api/v1/circles/state", "api/v1/askers", "api/v1/asks", "api/v1/asks/digest", "api/v1/logs"] {
      out[p] = try Value.parse(json: try await s.demo.sectionsData("GET", p, query: [], body: nil))
    }
    return out
  }

  /// A new device takes its pins from the device that added it, under their one-time secret, and its audit key from the
  /// chain that pin replays; the server cannot put a genesis of its own in their place.
  @Test func aNewDeviceIsPinnedByTheDeviceThatAddsIt() async throws {
    let server = CirclesServer(), owner = await circlesModel(server)
    let d = try Self.newDevice(), new = CirclesModel(backend: server.demo, device: d)
    await new.loadState()
    let code = try #require(await new.offerThisDevice())
    // the QR names what it is, as Android writes and reads it: the code alone would scan as any text
    #expect(CirclesModel.deviceQR(code: code) == "suslik-approver:v1:" + code)
    let found = try #require(await owner.takePending(code: CirclesModel.deviceQR(code: code)))
    #expect(try found.pub == d.pub && found.agree == d.agreementPub())
    #expect(await owner.addApprover(pub: found.pub, agreementPub: found.agree, name: "Alex's iPad"))
    #expect(await owner.sendPins(secret: found.secret))
    #expect(await new.takePins())
    #expect(d.pinnedFingerprint == owner.device.pinnedFingerprint && d.auditSeeds() == [ApproverDevice.demoAuditSeed] && new.canApprove)
    // pins the server wrote itself are under no secret it knows
    let d2 = try Self.newDevice(), victim = CirclesModel(backend: server.demo, device: d2)
    _ = try #require(await victim.offerThisDevice())
    let forged: Value = ["pins": ["fingerprint": .text(String(repeating: "a", count: 64))], "mac": .text(Bytes.b64u(Data(count: 32)))]
    _ = try await server.demo.sectionsData("POST", "api/v1/approvers/pending/pins", query: [], body: forged.jsonData)
    #expect(await victim.takePins() == false && d2.pinnedFingerprint == nil)
  }

  // MARK: two changes of one object in one envelope

  /// Confirming a new device signs `asker.pending` and `asker.nonce` at once, both on the asker: each names the stored
  /// version and the leaves of that object before it. The demo takes exactly that, as desk-core does: a stale first one, a
  /// gap or a version named twice refuses the whole envelope, and nothing of it is kept.
  @Test func twoChangesOfOneObjectCountUpInTheirEnvelope() async throws {
    let server = CirclesServer(lang: "en"), m = await circlesModel(server), asker = "as_PRIYAAAA"
    let path = "api/v1/askers/\(asker)/nonce", cred = String(repeating: "5c", count: 32), n = m.ledger.version("askers", asker)
    func leaves(_ a: Int, _ b: Int) -> [Value] {
      [Envelope.changeLeaf(chain: "askers", op: "asker.pending", obj: asker, baseVersion: a, body: ["asker": .text(asker), "cred_sha256": .text(cred)]),
       Envelope.changeLeaf(chain: "askers", op: "asker.nonce", obj: asker, baseVersion: b,
                           body: ["asker": .text(asker), "cred_sha256": .text(cred), "nonce": .text(Bytes.b64u(Data(repeating: 1, count: 8))), "ts": .int(m.now())])]
    }
    for (a, b) in [(n, n), (n, n + 2), (n - 1, n), (n + 1, n + 2)] {
      let (s, _) = try await m.sign(op: "asker.nonce", leaves: leaves(a, b), reason: "")
      await #expect(throws: GatewayError.self, "\(a), \(b)") { _ = try await server.sectionsData("POST", path, query: [], body: s.wire.jsonData) }
    }
    await m.loadLogs()
    #expect(m.ledger.version("askers", asker) == n && m.ledger.devices(asker)[cred] == nil)
    await m.sendNonce(asker: asker, credSHA256: cred)
    let sent = try Envelope.Signed(wire: try #require(server.body(path))).leaves.map(\.leaf)
    #expect(sent.map { $0["op"]?.string } == ["asker.pending", "asker.nonce"] && sent.map { $0["base_version"]?.int } == [Int64(n), Int64(n) + 1])
    await m.loadLogs()
    #expect(m.ledger.devices(asker)[cred] == .nonceSent && m.ledger.version("askers", asker) == n + 2)
  }

  // MARK: cancelled or refused (H6)

  /// He cancels Touch ID, or the server refuses: nothing is shown as sent. Each of the ways to answer leaves its card, or
  /// its question, where it was, and the app says so; once he confirms, the same tap goes through.
  @Test func aCancelledOrRefusedSignatureLeavesTheCardOpen() async throws {
    let server = CirclesServer(lang: "en"), m = await circlesModel(server)
    let refused = GatewayError(status: 422, message: "No.", body: Data(#"{"error":"No.","code":"x"}"#.utf8))
    let ready = m.readyCards, open = m.waitingCards.map(\.ask)
    let dinner = try #require(m.cards.first { $0.ask == QuestionsTabTests.dinner })
    #expect(dinner.cardSend == dinner.suggestion?.text.map { AskCard.CardSend.suggestion($0) }, "the card's Send is what Suslik wrote")
    let sofa = try #require(m.cards.first { $0.someDrafts }), no = try #require(m.proposal(sofa, .refusal)), partial = try #require(m.proposal(sofa, .partial))
    let body = try #require(await m.checkOwnerBody(sofa, text: "Not this week.", lang: "en").checking), verdict = try #require(await m.verdict(sofa, body: body))
    let seen = try #require(m.digestQuestions.first { $0.kind == "seen" })
    for cancels in [true, false] {
      m.device.demoPrompt = cancels ? { @Sendable _ in throw ApproverDevice.Failure.cancelled } : nil
      server.refuseWrites(cancels ? nil : refused)
      let says = cancels ? m.word("sign.cancelled") : "No."
      func nothingHappened(_ what: String) {
        #expect(m.notice?.text == says, "\(what): \(m.notice?.text ?? "no notice")")
        #expect(m.waitingCards.map(\.ask) == open && m.decidedHere.isEmpty && m.queue.isEmpty, "\(what)")
        m.dismissNotice()
      }
      #expect(await m.sendSuggestion(dinner) == .notSent); nothingHappened("Send what Suslik wrote")
      await m.send(ready[0]); nothingHappened("Send the template")
      #expect(await m.send(no, of: sofa) == false); nothingHappened("the polite no")
      #expect(await m.send(partial, of: sofa) == false); nothingHappened("the parts he can answer")
      #expect(await m.sendOwner(sofa, body: body, verdict: verdict) == false); nothingHappened("his own words")
      await m.answer(seen, seen.answers[0]); nothingHappened("Seen all")
      #expect(m.digestQuestions.contains(seen), "the question stays")
      if cancels { #expect(await m.checkOwnerBody(sofa, text: "Maybe.", lang: "en").checking == nil); nothingHappened("the check") }
    }
    #expect(server.bodies("api/v1/asks/decisions").count == 4, "cancelled, nothing was sent: these are the refused ones")
    #expect(server.bodies("api/v1/asks/\(dinner.ask)/check").count == 1, "Send's check refused once, never signed when cancelled")
    server.refuseWrites(nil)
    m.device.demoPrompt = { _ in }
    #expect(await m.sendSuggestion(dinner) == .sent)
    await m.answer(seen, seen.answers[0])
    #expect(!m.waitingCards.contains { $0.ask == dinner.ask } && !m.digestQuestions.contains { $0.kind == "seen" })
    // the card's Send opens nothing but the held screen, and the sheets close only on what `send` returned
    let asks = try source("Sources/SuslikUI/AsksViews.swift")
    for call in ["if case .held(let v) = await model.sendSuggestion(card) { open(.held(card, text, v)) }",
                 "if await model.send(proposal, of: card) { close() }", "if await own.act() { close(); return }"] {
      #expect(asks.contains(call), "\(call)")
    }
  }

  // MARK: the proposals (H4)

  /// "Send the parts I can answer" and the polite no sign exactly the text their sheet showed, and only the card's own.
  @Test func aProposalSignsTheTextItsSheetShowed() async throws {
    let server = CirclesServer(), m = await circlesModel(server)
    let sofa = try #require(m.cards.first { $0.someDrafts }), p = try #require(m.proposal(sofa, .partial))
    #expect(p.answered.map(\.intent) == ["availability"] && p.leftOut.map(\.intent) == ["other"] && p.text == sofa.item["partial"]?["text"]?.string)
    var other = AskCard.Proposal(kind: .partial, text: p.text + " Any time.", preview: p.preview, answered: p.answered, leftOut: p.leftOut)
    #expect(await m.send(other, of: sofa) == false && server.writes.isEmpty, "another text than the card's")
    other = AskCard.Proposal(kind: .partial, text: p.text, preview: p.preview, answered: p.answered, leftOut: [])
    #expect(await m.send(other, of: sofa) == false && server.writes.isEmpty, "another list of what is left out")
    let heads = try #require(m.ledger.heads["approvers"])
    #expect((try? sofa.decisionLeaves(.proposal(other), headsApprovers: heads)) == nil, "the leaves are made for the card's own only")
    #expect(await m.send(p, of: sofa))
    let posted = try #require(server.body("api/v1/asks/decisions")), leaf = try #require(try Envelope.Signed(wire: posted).leaves.last?.leaf)
    #expect(leaf["body_sha256"]?.string == (try AskCard.textSHA(p.text)) && leaf["parts"] == [["n": 1]] && leaf["kind"]?.string == "template")
    let asks = try source("Sources/SuslikUI/AsksViews.swift")
    let sheet = try #require(asks.range(of: "struct ProposalSheet").map { String(asks[$0.upperBound...].prefix(2600)) })
    for piece in ["text: proposal.text", "preview: proposal.preview", "proposal.leftOut", "canAct: proposal.sound"] { #expect(sheet.contains(piece), "\(piece)") }
  }

  /// A proposal with a hidden character in it, or in its preview, or whose parts are not the card's drafted ones, is
  /// not one to sign.
  @Test func aProposalWithAHiddenCharacterIsNotSigned() async throws {
    let m = await circlesModel(), sofa = try #require(m.cards.first { $0.someDrafts })
    func changed(_ k: String, _ v: Value) -> AskCard {
      let ctx = AskCard.Context(ledger: m.ledger, credPubs: m.credPubs, host: m.askerHost, today: m.today(), now: m.now())
      return AskCard(item: sofa.item.setting("partial", sofa.item["partial"]!.setting(k, v)), context: ctx)
    }
    let ha = try #require(m.ledger.heads["approvers"]), text = sofa.item["partial"]!["text"]!.string!
    for k in ["text", "preview"] {
      let c = changed(k, .text(text + "\u{200B}")), p = try #require(c.proposal(.partial))
      #expect(!p.sound && (try? c.decisionLeaves(.proposal(p), headsApprovers: ha)) == nil, "\(k)")
    }
    #expect(changed("parts", [["n": 0]]).proposal(.partial) == nil && changed("parts", [["n": 1, "precision": "segments"]]).proposal(.partial) == nil)
  }

  /// "Add a sentence" signs the answer with his sentence under it, and shows both texts; his sentence alone is `body`.
  @Test func aSentenceGoesUnderTheAnswer() async throws {
    let server = CirclesServer(), m = await circlesModel(server), c = try #require(m.readyCards.first)
    let body = try #require(await m.checkOwnerBody(c, text: "Call me on Monday.", lang: "en").checking), v = try #require(await m.verdict(c, body: body))
    #expect(await m.sendOwner(c, body: body, verdict: v, sentence: true))
    let posted = try #require(server.body("api/v1/asks/decisions")), leaf = try #require(try Envelope.Signed(wire: posted).leaves.last?.leaf)
    #expect(leaf["kind"]?.string == "template" && leaf["body"] == ["text": "Call me on Monday."])
    #expect(leaf["body_sha256"]?.string == (try AskCard.textSHA(c.body! + "\n\nCall me on Monday.")))
    #expect(leaf["preview_sha256"]?.string == (try AskCard.textSHA(c.preview! + "\n\nCall me on Monday.")))
  }

  // MARK: heads (L1)

  /// A `heads` refusal that names no heads is no reason to sign again.
  @Test func aHeadsRefusalThatNamesNoneSignsNothingMore() async throws {
    let server = CirclesServer(), m = await circlesModel(server), phone = try await CirclesTests.phone(m)
    server.refuseNext([CirclesTests.headsRefusal([:])])
    await m.removeApprover(phone)
    #expect(server.bodies("api/v1/approvers/\(phone)").count == 1 && m.notice?.bad == true)
  }

  // MARK: the gate (N2, N3)

  /// No signature without a line for it: an op the app has no words for, an intent or precision it does not know, or a
  /// name that is not signed, and nothing is sent.
  @Test func whatTheAppCannotSayIsNotSigned() async throws {
    let server = CirclesServer(lang: "en"), m = await circlesModel(server)
    @MainActor func refused(_ op: String, _ body: Value, _ why: String, chain: String = "release") async {
      m.dismissNotice()
      await m.signedWrite(op: op, leaves: [m.leaf(chain, op, "x", body)], path: "api/v1/circles/changes", target: "x", reason: "")
      #expect(m.notice?.text == m.word(why) && m.notice?.bad == true && !m.word(why).isEmpty, "\(op) \(body): \(m.notice?.text ?? "signed")")
    }
    let policy: (Value) -> Value = { ["circle": "tc_WORKAAAA", "contours": [], "intents": $0, "trip_lead_days": 3, "quotes_auto": false] }
    await refused("trip.share", [:], "grant.unshown")
    await refused("policy.set", policy(["astrology": "segments"]), "grant.unshown")
    await refused("policy.set", policy(["whereabouts": "street"]), "grant.unshown")
    // the old form is never signed now, whatever it holds: every circle is saved as a policy.set2
    await refused("policy.set", policy(["availability": "free_busy_day"]), "grant.unshown")
    // a part without a signed name, a circle without one, a part never shared
    func set2(_ parts: [String: Value], circle: String = "tc_WORKAAAA") throws -> Value {
      try Ticks.set2Body(circle: circle, choice: ["levels": [:], "parts": .object(parts)], contours: ["ct_wk6t3jcz": [:], "ct_ts5v4nby": [:]])
    }
    await refused("policy.set2", try set2(["ct_wk6t3jcz": 1]), "grant.unnamed")
    await refused("policy.set2", try set2(["ct_ts5v4nby": 1], circle: "tc_NOBODY00"), "grant.unnamed")
    await refused("policy.set2", try set2(["ct_ts5v4nby": 1]).setting("parts", ["ct_hq4m7xke": 1]), "grant.unshown")
    await refused("circle.members", ["circle": "tc_WORKAAAA", "people": ["pe_MARCOAAA", "pe_SAMOAAAA", "pe_NOBODY00"]], "grant.unnamed")
    await refused("policy.widen", ["person": "pe_DANAAAAA", "contour": "ct_wk6t3jcz", "void": false], "grant.unnamed")
    await refused("policy.widen", ["person": "pe_DANAAAAA", "contour": "ct_ts5v4nby", "intent": "plans", "precision": "segments", "void": false], "grant.unshown")
    await refused("auto_switch.set", ["circle": "tc_NOBODY00", "intent": "availability", "on": true], "grant.unnamed")
    await refused("quote.mark", ["key": "edge:1", "sha256": "ab", "contours": [], "receivers": ["circles": ["tc_NOBODY00"], "people": []]], "grant.unnamed")
    #expect(server.writes.isEmpty)
    // the same ones, taking something back, go
    await m.setAuto("tc_NOBODY00", "availability", on: false)
    #expect(server.writes.map(\.path) == ["api/v1/trust-circles/tc_NOBODY00/auto"])
  }

  /// Every line of a policy is said, an unnamed contour too; one the app cannot say in full is not drawn, and a choice
  /// with a part that is never shared makes no body, so it cannot be saved.
  @Test func aPolicyIsSaidWholeOrNotAtAll() async throws {
    let m = await circlesModel(CirclesServer(lang: "en"))
    await m.loadCircles()
    var p = CirclesLedger.Policy()
    p.intents = ["availability": "segments", "whereabouts": "city", "plans": "none"]
    p.contours = ["ct_ts5v4nby", "ct_wk6t3jcz"]
    let lines = try #require(m.policyLines(p))
    #expect(lines.map(\.kind) == [.intent("availability"), .intent("whereabouts"), .contour("ct_ts5v4nby"), .contour("ct_wk6t3jcz")])
    #expect(lines.allSatisfy { !$0.title.isEmpty } && lines[3].title == m.local("card.unverified_name") && !lines[3].named && lines[2].named)
    p.intents["astrology"] = "segments"
    #expect(m.policyLines(p) == nil)
    // the form's choice: a part never shared ("never leaves") makes no body, so it is refused before Save
    let never = CirclesLedger.Policy(Ticks.Choice(parts: ["ct_hq4m7xke": 1]))
    #expect(m.set2Body("tc_WORKAAAA", never) == nil && m.policyRefusal(never, was: nil) == "grant.unshown")
  }

  /// A circle whose signed policy holds an intent or a precision this app has no word for is drawn with it by its id, and
  /// the form's choice can still take it back: what the registry's levels let go is all a Save signs.
  @Test func somethingUnknownStillLetsHimTakeBack() async throws {
    let m = await circlesModel(CirclesServer(lang: "en"))
    await m.loadCircles()
    var was = CirclesLedger.Policy()
    was.intents = ["availability": "segments", "whereabouts": "street", "astrology": "signs"]
    was.contours = ["ct_ts5v4nby"]
    let lines = try #require(m.policyLines(was, signed: true)).map(\.text)
    #expect(lines.contains { $0.contains("street") } && lines.contains { $0.contains("signs") })
    #expect(CirclesModel.intentRows(was) == CirclesModel.intentOrder + ["astrology"] && CirclesModel.intentRows(nil) == CirclesModel.intentOrder)
    // nothing ticked: it lets nothing go, and may be saved
    #expect(m.policyRefusal(CirclesLedger.Policy(Ticks.Choice()), was: was) == nil)
  }

  /// A circle that already holds a contour without a signed name takes only changes that let out no more: no kind at a
  /// finer level, no new part, no part at a finer level.
  @Test func anUnnamedContourAllowsOnlyWhatWidensNothing() async throws {
    let m = await circlesModel()
    await m.loadCircles()
    let choice = Ticks.Choice(levels: ["availability": 1, "whereabouts": 1], parts: ["ct_wk6t3jcz": 1, "ct_ts5v4nby": 1])
    var was = try #require(m.releases(CirclesLedger.Policy(choice)))
    was.ticks = choice
    #expect(was.contours == ["ct_ts5v4nby", "ct_wk6t3jcz"] && m.ledger.contourName("ct_wk6t3jcz") == nil)
    func may(_ f: (inout Ticks.Choice) -> Void) -> Bool { var c = choice; f(&c); return m.maySave(CirclesLedger.Policy(c), was: was) }
    #expect(may { _ in } && may { $0.levels["whereabouts"] = "ask" } && may { $0.levels["availability"] = "ask" } && may { $0.parts["ct_ts5v4nby"] = "off" }
            && may { $0.parts["ct_wk6t3jcz"] = "off" })
    #expect(!may { $0.levels["availability"] = 2 } && !may { $0.parts["ct_hm7f2qla"] = 1 } && !may { $0.parts["ct_ts5v4nby"] = 2 })
    #expect(!m.maySave(CirclesLedger.Policy(choice), was: nil), "a new circle never starts with one")
    // the form asks the same question before its Save can be tapped
    let views = try source("Sources/SuslikUI/CirclesViews.swift")
    #expect(views.contains("model.maySave(d.policy, was: base?.policy)") && views.contains("model.maySave(draft.policy, was: nil), act: save"))
  }

  // MARK: the calendars, the trips

  /// A calendar's class is signed from Settings only once a verified question named that calendar here; the name is kept,
  /// and a server's list names none.
  @Test func aCalendarIsSortedOnlyByTheNameAQuestionGaveIt() async throws {
    let dir = Self.folder()
    defer { try? FileManager.default.removeItem(at: dir) }
    let server = CirclesServer(lang: "en")
    func open() async -> CirclesModel {
      let m = CirclesModel(backend: server, device: ApproverDevice(service: "test", demo: true), files: dir)
      await m.loadState()
      await m.loadSettings()
      return m
    }
    var m = await open()
    await m.loadLogs()
    await m.classifyCalendar(DemoCircles.familyCalendar, "mine")
    #expect(server.writes.isEmpty && m.calendarRows.allSatisfy { !$0.named }, "nothing has named it yet")
    await m.loadAsks()
    #expect(m.calendarRows.first { $0.id == DemoCircles.familyCalendar }.map { $0.named && $0.title == "Family" } == true)
    #expect(m.calendarRows.first { $0.id == DemoCircles.mainCalendar }?.named == false)
    // the name is this device's to keep
    m = await open()
    await m.loadLogs()
    await m.classifyCalendar(DemoCircles.familyCalendar, "shared")
    #expect(m.ledger.calendarClass(DemoCircles.familyCalendar) == "shared")
    let leaf = try Envelope.Signed(wire: try #require(server.body("api/v1/circles/changes"))).leaves.first?.leaf
    #expect(leaf?["body"] == ["calendar": .text(DemoCircles.familyCalendar), "class": "shared"])
    await m.classifyCalendar(DemoCircles.familyCalendar, "everyone")
    #expect(server.bodies("api/v1/circles/changes").count == 1)
  }

  /// The trips on screen are the signed ones, with the words of their own content rows.
  @Test func theTripsShownAreTheSignedOnes() async throws {
    let m = await circlesModel()
    await m.addTrip(from: "2027-02-05", to: "2027-02-08", country: "Portugal", city: "Porto\nand a second line", contours: [])
    await m.addTrip(from: "2027-01-20", to: "2027-01-22", country: "Spain", city: "", contours: [])
    let t = m.ledger.trips
    #expect(t.map(\.from) == ["2027-01-20", "2027-02-05"] && t.map(\.city) == [nil, "Porto and a second line"] && t.map(\.country) == ["Spain", "Portugal"])
    #expect(try source("Sources/SuslikUI/CirclesViews.swift").contains("model.ledger.trips"))
  }

  /// Answering the newest question does not hide an older one still open: each is remembered by itself.
  @Test func answeringOneQuestionLeavesTheOthersOpen() async throws {
    let m = await circlesModel(), q = m.digestQuestions
    #expect(q.map(\.kind) == ["calendar", "seen"] && q[0].seq < q[1].seq)
    await m.answer(q[1], q[1].answers[0])
    #expect(m.digestQuestions.map(\.kind) == ["calendar"])
    let plain = try #require(CirclesAppSigningTests.v["digest"]?["cases"]?.array?.first?["question"])
    let key = DigestMemory.key("day-signer", "q1")
    #expect(try CirclesAppSigningTests.open(plain, from: "day-signer", answered: [key: 1], seq: 1) == .answered)
    if case .question = try CirclesAppSigningTests.open(plain, from: "day-signer", answered: [key: 1], seq: 2) {} else { Issue.record("asked again, newer: shown") }
    if case .question = try CirclesAppSigningTests.open(plain, from: "day-signer", answered: ["day-signer:q2": 9], seq: 1) {} else { Issue.record("another one answered: shown") }
  }

  // MARK: Remember

  /// Not offered: the server drafts the answer again with the widening, so he would sign a text he never saw.
  @Test func rememberIsNotOfferedWhileItsTextCannotBeShown() async throws {
    let server = CirclesServer(), m = await circlesModel(server)
    let c = try #require(m.openCards.first { $0.widen != nil && $0.hasAllDrafts })
    await m.send(c, remember: true)
    await m.send(c, remember: true, once: true)
    #expect(server.writes.isEmpty && !CirclesModel.offersRemember)
    // no screen asks for it (the card has no menu, as Android's), or one that does shows it only when it may be offered
    var asking: [String] = []
    for dir in ["Sources/SuslikUI", "Sources/Suslik"] {
      let files = FileManager.default.enumerator(at: root.appendingPathComponent(dir), includingPropertiesForKeys: nil)
      while let f = files?.nextObject() as? URL {
        guard f.pathExtension == "swift", let text = try? String(contentsOf: f, encoding: .utf8) else { continue }
        // no \b: Unicode word boundaries keep "model.send" one word
        if text.contains(/send\([^)]*(remember|once):/), !text.contains("CirclesModel.offersRemember") { asking.append(f.lastPathComponent) }
      }
    }
    #expect(asking.isEmpty, "Remember asked for without offersRemember: \(asking)")
    #expect(try source("Sources/SuslikUI/AsksViews.swift").contains("model.send(card)"), "the scan reads the card's own Send")
  }

  // MARK: when an answer goes out

  /// `slot_at` is null until desk-gate reports it: the line then has no clock time, and the answer can still be taken back.
  @Test func anAnswerWithoutASendingTimeReadsWholeAndCanBeTakenBack() async throws {
    let server = CirclesServer(), m = await circlesModel(server)
    let c = try #require(m.openCards.first { $0.ready })
    let en = Locale(identifier: "en_GB"), at: Value = .int(1_795_620_000_000)
    let time = When.time(Date(timeIntervalSince1970: 1_795_620_000), locale: en)
    for (line, slot, shown) in [("Will send at {time}", at, "Will send at \(time)"), ("Will send soon", .null, "Will send soon"),
                                ("Will send at {time}", .null, nil)] as [(String, Value, String?)] {
      let d: Value = ["state": "queued", "slot_at": slot, "line": .text(line)]
      #expect(AskCard.decidedLine(d, locale: en) == shown)
      #expect(AskCard.canUndo(d))
    }
    #expect(!c.canUndo)
    for state in ["sent", "undone", "changed", "refused"] { #expect(!AskCard.canUndo(["state": .text(state), "slot_at": .null, "line": "Sent"])) }
    let views = try source("Sources/SuslikUI/AsksViews.swift")
    #expect(views.contains("AskCard.decidedLine(d") && views.contains("undo = model.canApprove && card.canUndo"))
  }

  // MARK: his own words

  /// What he types is signed in its canonical form, which is the text the check gets: a trailing line break, a double
  /// space or a decomposed accent is no refusal. The server here refuses any other form, as desk-core does.
  @Test func hisOwnWordsAreSignedInTheirCanonicalForm() async throws {
    let server = CirclesServer(), m = await circlesModel(server), c = try #require(m.readyCards.first)
    for (typed, form) in [("Not this week.\n", "Not this week."), ("Not  this week.", "Not this week."), ("At the cafe\u{301}.", "At the caf\u{e9}."),
                          ("One.\r\n\r\nTwo. ", "One.\n\nTwo.")] {
      #expect(await m.checkOwnerBody(c, text: CirclesModel.ownerForm(typed), lang: "en") == .checking(form), "\(typed.debugDescription)")
      let sent = try #require(server.body("api/v1/asks/\(c.ask)/check"))
      #expect(try Envelope.Signed(wire: sent).leaves.first?.leaf["sha256"]?.string == AskCard.textSHA(form))
      #expect(sent["text"]?.string.map { Array($0.unicodeScalars) } == Array(form.unicodeScalars))
    }
    // the editor puts that form in its field before it asks for a signature, for his own answer and for a sentence alike
    let views = try source("Sources/SuslikKit/Circles/OwnAnswer.swift")
    let form = try #require(views.range(of: "let form = text == proposed ? text : CirclesModel.ownerForm(text)\n    text = form"))
    let check = try #require(views.range(of: "model.checkOwnerBody(card, text: form"))
    #expect(form.upperBound < check.lowerBound && views.components(separatedBy: "checkOwnerBody(").count == 2)
  }

  /// A form the server writes another way is his to read and sign with a new tap: one signature per call, never a second.
  @Test func aFormTheServerProposesWaitsForANewTap() async throws {
    let server = CirclesServer(), m = await circlesModel(server), c = try #require(m.readyCards.first)
    func refusal(_ body: String?) -> GatewayError {
      let v: Value = .object(["error": "sign the canonical form the server answered", "code": "not_canonical"].merging(body.map { ["body": .text($0)] } ?? [:]) { a, _ in a })
      return GatewayError(status: 422, message: "sign the canonical form the server answered", body: v.jsonData)
    }
    server.refuseNext([refusal("Not this week!")])
    #expect(await m.checkOwnerBody(c, text: "Not this week.", lang: "en") == .proposed("Not this week!"))
    #expect(server.writes.count == 1)
    #expect(await m.checkOwnerBody(c, text: "Not this week!", lang: "en") == .checking("Not this week!"))
    // a proposal that hides a character is not one
    server.refuseNext([refusal("Not this\u{200B} week")])
    guard case .refused(let why) = await m.checkOwnerBody(c, text: "Not this week", lang: "en") else { Issue.record("proposed a hidden character"); return }
    #expect(why.contains("U+200B"))
  }

  /// A real refusal says why, in his language, and leaves his text alone; a hidden character is found before he signs.
  @Test func aTextThatCannotGoSaysWhy() async throws {
    for lang in ["en", "ru"] {
      let server = CirclesServer(lang: lang), m = await circlesModel(server), c = try #require(m.readyCards.first)
      #expect(await m.checkOwnerBody(c, text: "See https://example.net/a", lang: lang) == .refused(m.word("body.url")))
      let signed = server.writes.count
      #expect(await m.checkOwnerBody(c, text: "Not\u{200B} now", lang: lang) == .refused(m.word("body.char").replacingOccurrences(of: "{char}", with: "U+200B")))
      #expect(server.writes.count == signed, "nothing signed over a hidden character")
      // canonical.py's own words for a refusal: "<code>: U+0430 CYRILLIC SMALL LETTER A"
      let body: Value = ["error": "mixed_script: U+0430 CYRILLIC SMALL LETTER A", "code": "not_canonical"]
      server.refuseNext([GatewayError(status: 422, message: "mixed_script", body: body.jsonData)])
      guard case .refused(let why) = await m.checkOwnerBody(c, text: "Not now", lang: lang) else { Issue.record("not refused"); return }
      #expect(why.hasSuffix("U+0430 CYRILLIC SMALL LETTER A") && !why.contains("{") && !why.contains("mixed_script"))
    }
    // and the sheet shows it under the text
    let sheet = try source("Sources/SuslikKit/Circles/OwnAnswer.swift"), views = try source("Sources/SuslikUI/AsksViews.swift")
    #expect(sheet.contains("case .refused(let why): notSent = why; return") && views.contains("NotSent(text: own.notSent)"))
  }

  // MARK: server lines

  /// No sentence of desk-core's reaches a screen with a placeholder still in it.
  @Test func anUnfilledPlaceholderIsNeverShown() async throws {
    #expect(ServerLine.filled("{person} sent 2 more", ["person": "Dana"]) == "Dana sent 2 more")
    #expect(ServerLine.filled("{person} sent 2 more") == nil && ServerLine.filled("{person} sent 2 more", ["person": ""]) == nil)
    #expect(ServerLine.filled("") == nil && ServerLine.filled("Sent") == "Sent" && ServerLine.filled("a {B} {} b") == "a {B} {} b")
    let m = await circlesModel(), w: (String) -> String = { m.word($0) }
    let lines = [m.rotationLine(["seq": 1]), m.rotationLine(["seq": 1, "effective_at": 1_795_620_000_000]), m.rotationLine(["line": "From {date}"]),
                 CirclesModel.inviteLine(["line": "Joined on {date}"], word: w), CirclesModel.inviteLine(["line": "Joined on {date}", "opened_at": 1_795_620_000_000], word: w),
                 CirclesModel.deviceTitle([:], word: w), CirclesModel.deviceLine(["line": "{date}"], credSHA256: "4f2a91c0")]
    for l in lines { #expect(!l.isEmpty && !l.contains("{"), "\(l)") }
  }

  // MARK: codes on screen

  /// A recovery code and a new device's one-time code are drawn only by the component the backup key's sheet uses: out of
  /// screenshots, copied for a minute. No circles screen draws one another way.
  @Test func aSecretCodeIsDrawnOnlyByTheGuardedComponent() throws {
    let genesis = try source("Sources/SuslikUI/GenesisViews.swift")
    #expect(genesis.components(separatedBy: "GuardedCode(code:").count == 4)
    for file in ["Sources/SuslikUI/GenesisViews.swift", "Sources/SuslikUI/CirclesViews.swift", "iOS/App/CirclesScreens.swift"] {
      let src = try source(file)
      for raw in ["KeyGrid(", "Text(code", "Text(shown", "Text(offered", "TypedCode.grouped(", "PairQR(text: CirclesModel.deviceQR", "Platform.copy(code", "Platform.copy(offered", "Platform.copy(shown"] {
        #expect(!src.contains(raw), "\(file) draws or copies a code itself: \(raw)")
      }
    }
    let backups = try source("Sources/SuslikUI/BackupsSettings.swift")
    let guarded = try #require(backups.range(of: "struct GuardedCode: View {").map { String(backups[$0.upperBound...].prefix(1800)) })
    #expect(guarded.contains(".outOfCaptures") && guarded.contains("KeyGuard.copy(") && guarded.contains("KeyGrid("))
  }
}
