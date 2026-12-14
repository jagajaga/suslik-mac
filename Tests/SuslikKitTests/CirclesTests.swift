import CirclesCore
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
  let demo = DemoBackend(wordDelay: 0)
  private let state = Mutex<(down: Bool, asked: [Asked], body: [String: Data], tamper: ((Data) -> Data)?)>((false, [], [:], nil))

  var asked: [Asked] { state.withLock { $0.asked } }
  var writes: [Asked] { asked.filter { $0.method != "GET" } }
  func down(_ on: Bool = true) { state.withLock { $0.down = on } }
  /// A gateway that changes the asks answer on its way to the app.
  func tamper(_ f: ((Data) -> Data)?) { state.withLock { $0.tamper = f } }
  func body(_ path: String) -> Value? { state.withLock { $0.body[path] }.flatMap { try? Value.parse(json: $0) } }

  func sectionsData(_ method: String, _ path: String, query: [URLQueryItem], body: Data?) async throws -> Data {
    let key = Idempotency.key
    let (down, tamper) = state.withLock { s -> (Bool, ((Data) -> Data)?) in
      s.asked.append(Asked(method: method, path: path, key: method == "GET" ? nil : key))
      if let body { s.body[path] = body }
      return (s.down, s.tamper)
    }
    if down { throw GatewayError(status: 0, message: "offline", urlCode: .notConnectedToInternet) }
    let d = try await demo.sectionsData(method, path, query: query, body: body)
    return path == "api/v1/asks" ? tamper?(d) ?? d : d
  }
}

@MainActor
func circlesModel(_ server: CirclesServer = CirclesServer()) async -> CirclesModel {
  let m = CirclesModel(backend: server, device: ApproverDevice(service: "test", demo: true))
  await m.loadState()
  await m.loadAsks()
  return m
}

@MainActor @Suite(.serialized) struct CirclesTests {
  @Test func cardsAreVerifiedAndReadyIsWorkedOutHere() async throws {
    let m = await circlesModel()
    #expect(m.available == true)
    #expect(m.ledger.failure == nil)
    #expect(m.cards.count == 4)
    #expect(m.cards.allSatisfy(\.verified), "\(m.cards.map(\.check))")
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

  /// A gateway that rewords a card (its body) cannot pass it off: the card fails, offers nothing, and is never ready.
  @Test func aForgedCardIsRefused() async throws {
    let server = CirclesServer()
    server.tamper { d in Data(String(decoding: d, as: UTF8.self).replacingOccurrences(of: "evening mostly free", with: "evening free").utf8) }
    let m = await circlesModel(server)
    let dana = try #require(m.cards.first { $0.question.contains("Friday") })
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
  /// app replays afterwards show them.
  @Test func theCirclesEditorSavesOneEnvelope() async throws {
    let server = CirclesServer()
    let m = await circlesModel(server)
    var p = CirclesLedger.Policy()
    p.intents = ["availability": "free_busy_day"]
    let id = try #require(await m.createCircle(name: "Climbing club", urgent: false, policy: p, members: ["pe_MARCOAAA"]))
    let signed = try Envelope.Signed(wire: try #require(server.body("api/v1/trust-circles")))
    #expect(Set(signed.leaves.compactMap { $0.leaf["op"]?.string }) == ["circle.name", "policy.set", "circle.members"])
    #expect(m.circleName(id) == "Climbing club")
    #expect(m.ledger.policy(id)?.intents == ["availability": "free_busy_day"])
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
    let q = try #require(m.digestQuestions.first)
    #expect(q.answers.map(\.id) == ["mine", "shared", "not_mine"])
    await m.answer(q, q.answers[1])
    let signed = try Envelope.Signed(wire: try #require(server.body("api/v1/circles/changes")))
    #expect(signed.leaves.first?.leaf["body"]?["class"]?.string == "shared")
    // a replayed question (its sequence not above the last one taken) is not shown again
    #expect(DigestQuestion.open(m.digest!["questions"]!.array!.first ?? .null, components: m.ledger.pinnedComponents, auditSeed: ApproverDevice.demoAuditSeed,
                                lastSeq: 1) == nil)
  }

  /// The chains are replayed from the pinned genesis: another genesis is refused and nothing from it is trusted.
  @Test func anotherGenesisIsRefused() async throws {
    let m = await circlesModel()
    var l = CirclesLedger()
    let logs = try Value.parse(json: try await CirclesServer().demo.sectionsData("GET", "api/v1/logs", query: [], body: nil))
    l.take(logs, pinned: m.ledger.state!.fingerprint)
    #expect(l.state == nil && l.failure != nil)
  }
}
