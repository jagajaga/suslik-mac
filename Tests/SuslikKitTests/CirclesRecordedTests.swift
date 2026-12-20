import CirclesCore
import CryptoKit
import Foundation
import Synchronization
import Testing
@testable import SuslikKit

// feature: asks.list
// feature: asks.digest
// feature: people.asks_history
// feature: circles.edit
// Bytes the server's own code made, read by the app's own model: a real desk-core's answers (Vectors/app/recorded.json,
// scripts/circles_recorded_answers.py) and the objects its components sign and seal (Vectors/app/objects.json). The
// demo is the app's idea of these bytes: a mistake made on both sides passes every test against it, as sealed_sha256
// over the decoded bytes and a history opened under another purpose did.

private let vectors = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
  .appendingPathComponent("CirclesCoreTests/Vectors/app")
func appVector(_ name: String) throws -> Value { try Value.parse(json: Data(contentsOf: vectors.appendingPathComponent(name))) }

/// The recorded desk-core: each GET answers as it did, with changes a test makes.
final class RecordedServer: SectionsBackend, @unchecked Sendable {
  private let state: Mutex<(answers: [String: Value], posted: [(String, Value)])>
  init(_ answers: [String: Value]) { state = Mutex((answers, [])) }
  var posted: [(String, Value)] { state.withLock { $0.posted } }
  func change(_ path: String, _ f: (Value) -> Value) { state.withLock { $0.answers[path] = f($0.answers[path] ?? [:]) } }

  func sectionsData(_ method: String, _ path: String, query: [URLQueryItem], body: Data?) async throws -> Data {
    try state.withLock { s in
      if method != "GET" { s.posted.append((path, body.flatMap { try? Value.parse(json: $0) } ?? .null)); return Data(#"{"applied":{}}"#.utf8) }
      guard let a = s.answers[path] else { throw GatewayError(status: 404, message: "Not found") }
      return a.jsonData
    }
  }
}

@MainActor @Suite(.serialized) struct CirclesRecordedTests {
  /// The owner's enrolled app against the recorded server, at the moment it was recorded.
  static func model() async throws -> (CirclesModel, RecordedServer, Value) {
    let r = try appVector("recorded.json")
    let server = RecordedServer(r["answers"]!.object!)
    // it holds the genesis's audit key only: the one everything here is sealed to, it opens from the recorded wraps
    let device = ApproverDevice(service: "recorded", demo: true, scalar: r["approver_scalar"]!.string!, agree: try Bytes.unhex(r["agree_seed"]!.string!))
    try device.keepAudit([Bytes.unhex(r["audit_seed"]!.string!)])
    device.pinnedFingerprint = r["fingerprint"]!.string!
    let m = CirclesModel(backend: server, device: device, local: LocalWords(lang: "en"))
    let now = r["now"]!.int!
    m.now = { now }
    m.today = { "2027-01-15" }
    await m.loadState()
    await m.loadAskers()
    await m.loadAsks()
    await m.loadSettings()
    return (m, server, r)
  }

  /// The chains replay from the pinned genesis, this device approves, and the card, its question and its parse verify.
  @Test func theChainsAndTheCardVerify() async throws {
    let (m, _, r) = try await Self.model()
    #expect(m.available == true && m.ledger.failure == nil && m.ledger.state?.fingerprint == r["fingerprint"]?.string)
    #expect(m.canApprove && m.banner == nil)
    // the first ask is answered and its answer still on its way; the other one waits for him
    let c = try #require(m.waitingCards.first), answered = try #require(m.cards.first { $0.hasAnswer })
    #expect(m.waitingCards.count == 1 && m.cards.count == 2 && c.check == .ok && answered.check == .ok, "\(c.check) \(answered.check)")
    #expect(c.ask == r["ask"]?.string && c.question == "Is Alex free on 21 or 22 January? Thinking of dinner." && c.body?.hasPrefix("Thu 21 Jan") == true)
    #expect(c.deviceConfirmed && c.flag == false && c.hasAllDrafts)
    // no signed receipt came with it, and the card says nothing of a first ask: this device does not take "answered
    // before" from it, and has it checked on its own
    #expect(c.readyCode == "blocking" && !c.ready)
    // another genesis than the pinned one, or none pinned: nothing of it is shown as verified
    m.device.pinnedFingerprint = String(repeating: "0", count: 64)
    #expect(!m.canApprove && m.digestQuestions.isEmpty)
  }

  /// Every question the digest carried opens, with what it signs: the calendar by its name, each changed event as its own
  /// entry, the quote by its key.
  @Test func theDigestsQuestionsOpen() async throws {
    let (m, server, _) = try await Self.model()
    let q = m.digestQuestions
    #expect(q.map(\.kind) == ["calendar", "seen", "lapsed"] && m.refusedQuestions == 0)
    #expect(q[0].name == "Family" && q[0].calendar?.count == 64)
    let seen = q[1], items = try #require(seen.answers.first?.change["body"]?["items"]?.array)
    #expect(seen.entries.map(\.id) == ["ev-2027-01-20", "ev-2027-01-21", "ev-a", "ev-2027-01-22", "ev-b", "ev-c"] && items.count == 6)
    #expect(seen.entries.map(\.kind) == ["removed", "removed", "removed", "removed", "changed", "new"])
    #expect(seen.entries.map(\.title) == [nil, nil, nil, nil, "Invented review Tue 12 Jan 09:00 · a second line", "Invented dentist"])
    #expect(q[2].text.contains("st_INVENTED"))
    #expect(m.calendarRows.contains { $0.title == "Family" && $0.named })
    // "Seen all" signs exactly those items
    await m.answer(seen, seen.answers[0])
    let sent = try #require(server.posted.last { $0.0 == "api/v1/circles/changes" }?.1)
    #expect(try Envelope.Signed(wire: sent).leaves.first?.leaf["body"]?["items"] == .array(items))
  }

  /// A question whose sealed text is another than the signer wrote is not shown, and the screen says so.
  @Test func aChangedQuestionIsSaidNotShown() async throws {
    let (m, server, _) = try await Self.model()
    server.change("api/v1/asks/digest") { d in
      var q = d["questions"]!.array!
      q[0] = q[0].setting("sealed", q[1]["sealed"]!)
      return d.setting("questions", .array(q))
    }
    await m.loadAsks()
    #expect(m.digestQuestions.map(\.kind) == ["seen", "lapsed"] && m.refusedQuestions == 1)
    // the Questions tab shows no digest question (design 07, as Android's #65), so a changed one has nowhere to be shown;
    // a screen that shows them again says when one was left out
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    var silent: [String] = []
    for dir in ["Sources/SuslikUI", "Sources/Suslik", "iOS/App"] {
      let files = FileManager.default.enumerator(at: root.appendingPathComponent(dir), includingPropertiesForKeys: nil)
      while let f = files?.nextObject() as? URL {
        guard f.pathExtension == "swift", let src = try? String(contentsOf: f, encoding: .utf8), src.contains("model.digestQuestions") else { continue }
        if !(src.contains("if model.refusedQuestions > 0 {") && src.contains(#"model.word("digest.unverified")"#)) { silent.append(f.lastPathComponent) }
      }
    }
    #expect(silent.isEmpty, "shows digest questions without saying one was left out: \(silent)")
    // the recorded answers carry their words cut down to the language: the sentence itself is the pack's
    #expect(try Value.parse(json: Data(DemoCoreWordsData.json.utf8))["en"]?["digest.unverified"]?.string?.isEmpty == false)
  }

  /// Today's automatic answers, sealed by desk-core.
  @Test func theAutomaticAnswersOpen() async throws {
    let (m, _, r) = try await Self.model()
    let s = try #require(m.autoSummary)
    #expect(s.unread == 0 && s.sentCount == 1 && s.fellBackCount == 1)
    #expect(s.sent.map(\.ask) == ["ak_AUTO"] && s.sent.map(\.person) == [r["person"]?.string] && s.sent.first?.body == "Alex is free on Wed 20 Jan.")
    #expect(s.fellBack.map(\.reason) == ["unconfirmed"])
  }

  /// draft-check's own verdict, over the text it checked.
  @Test func theHeldVerdictSaysWhy() async throws {
    let (m, _, r) = try await Self.model()
    let c = try #require(m.waitingCards.first), text = try #require(r["checked_text"]?.string)
    let v = try #require(await m.verdict(c, body: text))
    #expect(v.held && v.names == ["boris petrovich"])
    #expect(await m.verdict(c, body: text + " Yes.") == nil, "a verdict about another text is none")
    #expect(try r["check_posted"]?["body"]?.string == text && r["check_posted"]?["body_sha256"]?.string == AskCard.textSHA(text))
  }

  /// The server's own wraps (frontdesk/proto.py seal_seeds): the revocation's new audit key, opened with this device's
  /// key-agreement key and held beside the old one; another device's key opens none of it, and that device says so.
  @Test func theServersWrapsOpen() async throws {
    let (m, _, r) = try await Self.model()
    let all = try r["audit_seeds"]!.array!.map { try Bytes.unhex($0.string!) }
    #expect(all.count == 2 && m.device.auditSeeds().suffix(2) == all[...] && m.auditKeyLine == nil)
    #expect(m.ledger.state?.auditPub(now: m.now()) == (try Seal.publicKey(seed: all[1])) && m.ledger.state?.approvers[r["removed"]!.string!]?.revokedAt == 2)
    let stranger = ApproverDevice(service: "recorded", demo: true, scalar: r["approver_scalar"]!.string!)
    try stranger.keepAudit([all[0]])
    stranger.pinnedFingerprint = r["fingerprint"]!.string!
    let x = CirclesModel(backend: RecordedServer(r["answers"]!.object!), device: stranger, local: LocalWords(lang: "en"))
    x.now = m.now
    await x.loadState()
    await x.loadAsks()
    #expect(!stranger.auditSeeds().contains(all[1]) && x.auditKeyMissing && x.auditKeyLine != nil && x.digestQuestions.isEmpty)
  }

  /// What they asked and what he answered, newest first; the rows with no words in them are not his to read.
  @Test func theHistoryOpens() async throws {
    let (m, _, r) = try await Self.model()
    let h = await m.history(try #require(r["person"]?.string))
    #expect(h.map(\.asked) == [true, false, true])
    #expect(h.map(\.text.localizedLowercase).first == "is alex free on 21 or 22 january? thinking of dinner." && h[1].text.hasPrefix("Wed 20 Jan:")
            && h[2].text == "Is Alex free on 20 January?")
  }

  /// The people, the circles and the settings: every intent and precision the server offers is one the app can say, in
  /// its order, and every preset can be shown whole.
  @Test func theCirclesTheServerOffersCanBeSaid() async throws {
    let (m, _, r) = try await Self.model()
    await m.loadCircles()
    let intents = try #require(m.circlesAnswer?["intents"]?.array)
    #expect(intents.count == CirclesModel.intentOrder.count && intents.compactMap { $0["id"]?.string }.allSatisfy(CirclesModel.intentOrder.contains))
    for i in intents { #expect(i["precisions"]?.array?.compactMap(\.string) == CirclesModel.precisions(i["id"]!.string!), "\(i["id"]!)") }
    let presets = try #require(m.circlesAnswer?["presets"]?.array)
    #expect(!presets.isEmpty && presets.allSatisfy { p in m.preset(p["policy"]!).map { !$0.lines.isEmpty } == true })
    let circle = try #require(m.ledger.circleIDs.first)
    #expect(m.ledger.policy(circle)?.intents == ["availability": "segments", "whereabouts": "city"] && m.ledger.members(circle) == [r["person"]?.string])
    #expect(m.askerHost == "ask.example.test" && m.ledger.ownerName == "Alex")
  }

  /// The pairing relay answers each entry wrapped, as `{"pending": …}` and `{"pins": …}`, and each is read once.
  @Test func theRelaysEntriesAreWrapped() async throws {
    let (m, server, r) = try await Self.model()
    let secret = Data(repeating: 3, count: 16), code = try TypedCode.encode(secret)
    func mac(_ label: String, _ v: Value) throws -> Value {
      .text(Bytes.b64u(Data(HMAC<SHA256>.authenticationCode(for: Data(label.utf8) + (try DCBOR.encode(v)), using: SymmetricKey(data: secret)))))
    }
    #expect(await m.takePending(code: code) == nil, "the recorded mac is under no secret of his")
    let waiting = try #require(r["answers"]?["api/v1/approvers/pending"]?["pending"]), keys = waiting.removing("mac")
    let signed = try mac("suslik-approver-v1", keys)
    server.change("api/v1/approvers/pending") { $0.setting("pending", waiting.setting("mac", signed)) }
    let found = try #require(await m.takePending(code: code))
    #expect(found.pub == keys["pub"]?.string && found.agree == keys["agree_pub"]?.string && found.secret == secret)
    #expect(await m.takePending(code: CirclesModel.deviceQR(code: code)) != nil, "the QR carries the same secret")
    #expect(await m.takePending(code: try TypedCode.encode(Data(repeating: 4, count: 16))) == nil)
    // the pins, for a device that asked: only under its own secret
    let pins = try #require(r["answers"]?["api/v1/approvers/pending/pins"]?["pins"])
    m.device.pinnedFingerprint = nil
    m.pendingSecret = secret
    #expect(await m.takePins() == false && m.device.pinnedFingerprint == nil)
    let sealedPins = try mac("suslik-pins-v1", pins["pins"]!)
    server.change("api/v1/approvers/pending/pins") { $0.setting("pins", pins.setting("mac", sealedPins)) }
    #expect(await m.takePins() && m.device.pinnedFingerprint == r["fingerprint"]?.string)
  }
}

@MainActor @Suite struct CirclesObjectsTests {
  static let o = try! appVector("objects.json")
  static let seed = try! Bytes.unhex(o["audit_seed_hex"]!.string!)
  static let components = o["components"]!.object!.compactMapValues(\.string)

  /// Every object the server's code signed and sealed for the app opens here, and every one it made wrong does not.
  @Test func everyServedObjectOpensAndEveryWrongOneDoesNot() throws {
    var kinds: [String: Int] = [:]
    for c in Self.o["cases"]!.array! where c["served"]?.bool == true {
      let name = c["name"]!.string!, kind = c["kind"]!.string!, item = c["item"]!, ok = c["ok"]!.bool!
      kinds["\(kind) \(ok)", default: 0] += 1
      switch kind {
      case "digest":
        let q: Value = ["id": item["obj"]!["id"]!, "from": item["by"]!, "item": item, "sealed": c["sealed"]!]
        let opened = DigestQuestion.open(q, components: Self.components, auditSeeds: [Self.seed], answered: [:])
        guard ok else { #expect(opened == .refused, "\(name)"); continue }
        guard case .question(let d) = opened else { Issue.record("\(name): \(opened)"); continue }
        let plain = c["opened"]!
        #expect(d.text == OneLine.clean(plain["text"]?.string) && d.answers.map(\.change) == plain["answers"]!.array!.map { $0["change"]! }, "\(name)")
        #expect(d.entries.map(\.title) == (plain["entries"]?.array ?? []).map { $0["title"]?.string } && d.name == plain["name"]?.string, "\(name)")
      case "verdict":
        let v = CirclesModel.Verdict(signed: item, components: Self.components, auditSeeds: [Self.seed])
        #expect((v != nil) == ok, "\(name)")
        if ok { #expect(v?.names == c["opened"]?["names"]?.array?.compactMap(\.string) && v?.contours == c["opened"]?["contours"]?.array?.compactMap(\.string), "\(name)") }
      case "card": #expect(AskCard.isDeskCores(item, components: Self.components) == ok, "\(name)")
      default: Issue.record("\(name): no check for a \(kind)")
      }
    }
    #expect(kinds["digest true"] == 3 && (kinds["digest false"] ?? 0) >= 4 && kinds["verdict true"] == 1 && kinds["card true"] == 1 && kinds["verdict false"] == 2 && kinds["card false"] == 2, "\(kinds)")
  }

  /// A verdict's hidden notes are a count ("2 hidden notes"), through the model.
  @Test func aHeldVerdictCountsItsHiddenNotes() async throws {
    let item = try #require(Self.o["cases"]?.array?.first { $0["kind"]?.string == "verdict" }?["item"])
    let obj = item["obj"]!
    let d = try DCBOR.decode(try Seal.open(seed: Self.seed, purpose: "verdict", obj["detail"]!.string!))
    let v = try #require(CirclesModel.Verdict(signed: item, components: Self.components, auditSeeds: [Self.seed]))
    #expect(v.held && v.names == ["mirela"] && v.contours == ["ct_health", "ct_open"] && v.hidden == 2 && d["hidden"]?.int == 2)
  }

  @Test func desksOwnSummaryOfTheDayOpens() throws {
    let a = Self.o["auto_summary"]!, want = a["opened"]!.array![0]
    let s = try #require(AutoSummary.open(a["summary"]!, auditSeeds: [Self.seed]))
    #expect(s.unread == 0 && s.sent.map(\.body) == want["sent"]!.array!.compactMap { $0["body"]?.string } && s.fellBack.map(\.reason) == ["no_cosign"])
  }

  /// The history's rows as the server seals them (purpose audit): the question, the answer as drafted, his own
  /// words and an automatic answer are shown; a denied ask and a signed card have no words to show.
  @Test func theHistorysRowsOpen() async throws {
    let items = Self.o["history"]!["items"]!
    let device = ApproverDevice(service: "objects", demo: true)
    try device.keepAudit([Self.seed])
    let m = CirclesModel(backend: RecordedServer(["api/v1/circles/people/pe_dana/asks": ["items": items]]), device: device)
    let h = await m.history("pe_dana")
    let want = items.array!.compactMap { $0["opened"]!["question"]?.string ?? $0["opened"]!["body"]?.string ?? $0["opened"]!["auto"]?.string }
    #expect(want.count == 4 && h.map(\.text) == want && h.map(\.asked) == [false, false, false, true])
  }
}
