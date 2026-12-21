import CirclesCore
import CryptoKit
import Foundation
import Testing

@testable import SuslikKit

/// "Confirm it's {person}" (suslik-android#79, CIRCLES-RULES S8): nothing is signed for, or sent to, a phone the
/// verified log has not confirmed; he confirms one by the number its invite page shows, chosen among three; a wrong tap
/// fails closed; a key another asker has is no phone.
@MainActor @Suite(.serialized) struct ConfirmNumberTests {
  static let priya = "as_PRIYAAAA", priyaCard = "ak_DEMO2AAAAAAAAAAA"

  /// Priya's phone as the askers answer and the log name it (the demo's one phone that is not confirmed).
  func priyasPhone(_ m: CirclesModel) throws -> ConfirmNumber.Phone {
    let dev = try #require(m.askersAnswer?["people"]?.array?.first { $0["id"]?.string == "pe_PRIYAAAA" }?["devices"]?.array?.first)
    let h = try #require(dev["cred_sha256"]?.string)
    return try #require(m.confirmPhone(asker: Self.priya, cred: h, pub: dev["cred_pub"]?.string))
  }

  func decisions(_ server: CirclesServer) -> Int { server.writes.filter { $0.path.hasPrefix("api/v1/asks/") && $0.path != "api/v1/asks/dismiss" }.count }

  // MARK: no Send to a phone that is not confirmed

  /// Priya's first question, from her phone that is not confirmed: the card says it waits for the confirm and offers
  /// "Confirm it's Priya" only. Send (what Suslik wrote), Send as drafted, Edit's check, the parts, the polite no, Send N
  /// ready and the automatic release all refuse, and nothing reaches the decisions route. Once he confirms her phone,
  /// the same card has its Send again: the confirm is what held it.
  @Test func aFirstAskFromAPhoneNotConfirmedOffersNoSendOnAnyPath() async throws {
    let server = CirclesServer(lang: "en"), m = await circlesModel(server)
    let c = try #require(m.cards.first { $0.ask == Self.priyaCard })
    #expect(c.verified && !c.deviceConfirmed && c.awaitsConfirm && c.risks.contains { $0.code == "first_ask" })
    #expect(c.askedWith == (try priyasPhone(m)).credSHA256, "the card names the phone that asked it")
    #expect(c.cardSend == nil, "no Send, no Edit")
    #expect(c.autoReleaseAt == nil && !c.ready)
    #expect(c.proposal(.refusal) == nil && c.proposal(.partial) == nil && m.proposal(c, .refusal) == nil && m.proposal(c, .partial) == nil)
    #expect(m.readyLine(c) == m.local.ready("unconfirmed", person: m.personName(c.person)))
    let ha = try #require(m.ledger.heads["approvers"])
    for d: AskCard.Decision in [.drafted, .owner("Sure, try Café Santiago."), .sentence("And bring a coat.")] {
      #expect(throws: ProtoError.self, "\(d)") { _ = try c.decisionLeaves(d, check: String(repeating: "0", count: 64), headsApprovers: ha) }
    }
    #expect(m.decisionLeaves(c, remember: false) == nil)

    #expect(await m.sendSuggestion(c) == .notSent)
    #expect(await m.checkOwnerBody(c, text: "Sure, try Café Santiago.", lang: "en") == .failed, "Edit signs nothing for that phone")
    await m.send(c)
    #expect(await m.sendReady([c]) == false)
    #expect(decisions(server) == 0, "nothing was signed for her phone: \(server.writes.map(\.path))")

    // confirmed by number: the same card sends again
    let p = try priyasPhone(m)
    #expect(await m.sendNumber(p))
    let n = try #require(ConfirmNumber.nonce(m.ledger, p))
    #expect(await m.tapNumber(p, nonce: n, try Asker.confirmationCode(credPub: p.credPub, askerID: p.asker, nonce: n)) == .confirmed)
    let after = try #require(m.cards.first { $0.ask == Self.priyaCard })
    #expect(after.deviceConfirmed && !after.awaitsConfirm && after.cardSend != nil)
  }

  /// A question that would be ready (Dana's dinner, its template drafted, what Suslik wrote beside it, its parts
  /// proposal) as Priya's phone asks it: no Send, no batch, no parts, no polite no, nothing automatic, and nothing
  /// signed by any of them. The paths that skip the card's own buttons (send, sendReady, send(proposal:)) included.
  @Test func aReadyLookingCardFromAPhoneNotConfirmedSignsNothing() async throws {
    let server = CirclesServer(lang: "en")
    let demo = await server.demo.account.circles
    server.tamper(Self.asIfPriyaAsked(demo, ["ak_DEMO0AAAAAAAAAAA", "ak_DEMO3AAAAAAAAAAA"]))
    let m = await circlesModel(server)
    let dinner = try #require(m.cards.first { $0.ask == "ak_DEMO0AAAAAAAAAAA" }), two = try #require(m.cards.first { $0.ask == "ak_DEMO3AAAAAAAAAAA" })
    for c in [dinner, two] {
      #expect(c.verified && c.asker == Self.priya && c.askedWith != nil && c.awaitsConfirm, "\(c.ask) \(c.check)")
      #expect(c.cardSend == nil, "\(c.ask)")
      #expect(c.autoReleaseAt == nil, "nothing goes by itself: \(c.ask)")
      #expect(c.proposal(.partial) == nil && c.proposal(.refusal) == nil)
    }
    #expect(dinner.hasAllDrafts && dinner.body != nil, "a card the app would otherwise send as drafted")
    #expect(await m.sendSuggestion(dinner) == .notSent)
    await m.send(dinner)
    #expect(await m.sendReady([dinner, two]) == false)
    // the proposals the same card has from Dana's confirmed phone, sent on Priya's
    let plain = try #require(await circlesModel(CirclesServer(lang: "en")).cards.first { $0.ask == two.ask })
    let proposals = [AskCard.Proposal.Kind.partial, .refusal].compactMap(plain.proposal)
    #expect(!proposals.isEmpty)
    for p in proposals { #expect(await m.send(p, of: two) == false) }
    #expect(decisions(server) == 0, "\(server.writes.map(\.path))")
  }

  /// The asks answer with the questions [asks] as Priya's phone would have asked them: every signed part names her and
  /// her invite and is signed again, the question's assertion made with her passkey over the same ask.
  nonisolated static func asIfPriyaAsked(_ demo: DemoCircles, _ asks: [String]) -> @Sendable (Data) -> Data {
    { d in
      guard let v = try? Value.parse(json: d), let cards = v["cards"]?.array,
        let dana = demo.people.first(where: { $0.id == "pe_DANAAAAA" }), let priya = demo.people.first(where: { $0.id == "pe_PRIYAAAA" })
      else { return d }
      func swap(_ v: Value) -> Value {
        switch v {
        case .text(let s): return .text(s == dana.id ? priya.id : s == dana.asker ? priya.asker : s == "d:\(dana.asker)" ? "d:\(priya.asker)" : s)
        case .array(let a): return .array(a.map(swap))
        case .object(let o):
          if let obj = o["obj"], let by = o["by"]?.string, o["sig"] != nil, let k = obj["k"]?.string { return demo.signed(by, k, swap(obj)) }
          return .object(o.mapValues(swap))
        default: return v
        }
      }
      return v.setting("cards", .array(cards.map { item in
        guard let o = item["card"]?["obj"], let ask = o["ask"]?.string, asks.contains(ask), let q = o["question"], let at = q["assertion"]?["ts"]?.int
        else { return item }
        var card = swap(o).setting("device", "pending")
        card = card.setting("question", q.setting("assertion", demo.assertion(priya, ask: q["ask"] ?? .null, at: at)))
        // and desk-core says it would go by itself within the hour (`auto`)
        var out = swap(item.setting("card", .null)).setting("auto", ["goes": true, "release_at": .int(Int64(Date().timeIntervalSince1970 * 1000) + 3_600_000), "why": .null])
        out = out.setting("card", demo.signed("desk-core", "card", card)).setting("card_sha256", .text((try? Bytes.dhash(card)) ?? ""))
        return out
      })).jsonData
    }
  }

  // MARK: another asker's key

  /// Dana's confirmed passkey, named by the server under Priya's invite (a second fingerprint would revoke it under both):
  /// it is no phone to confirm, no number is signed for it, no confirm, no removal; the to-do and the sheet say so.
  @Test func anotherAskersKeyUnderThisInviteIsRefused() async throws {
    let server = CirclesServer(lang: "en"), m0 = await circlesModel(server)
    let dana = try #require(m0.askersAnswer?["people"]?.array?.first { $0["id"]?.string == "pe_DANAAAAA" }?["devices"]?.array?.first)
    let h = try #require(dana["cred_sha256"]?.string), pub = try #require(dana["cred_pub"]?.string)
    server.tamper { d in
      guard let v = try? Value.parse(json: d), let todo = v["to_confirm"]?.array else { return d }
      return v.setting("to_confirm", .array(todo.map { $0.setting("cred_sha256", .text(h)).setting("cred_pub", .text(pub)) })).jsonData
    }
    let m = await circlesModel(server)
    #expect(m.ledger.devices("as_DANAAAAA")[h] == .confirmed && m.ledger.devices(Self.priya)[h] == nil)
    #expect(m.asksAnswer?["to_confirm"]?.array?.first?["cred_sha256"]?.string == h, "the server names Dana's key under Priya's invite")
    #expect(ConfirmNumber.taken(m.ledger, asker: Self.priya, cred: h))
    #expect(m.confirmPhone(asker: Self.priya, cred: h, pub: pub) == nil, "no phone to confirm")
    #expect(m.phonesToConfirm.isEmpty, "and no to-do for it")
    let writes = server.writes.count
    #expect(await m.sendNonce(asker: Self.priya, credSHA256: h, reason: "") == false)
    let forged = ConfirmNumber.Phone(asker: Self.priya, person: "pe_PRIYAAAA", credSHA256: h, credPub: pub)
    #expect(await m.sendNumber(forged) == false)
    #expect(await m.confirmDevice(forged) == false)
    #expect(await m.tapNumber(forged, nonce: "AAAAAAAAAAA", "000000") == .nothing)
    await m.removePhone(forged)
    #expect(server.writes.count == writes, "nothing signed: \(server.writes.dropFirst(writes).map(\.path))")
    #expect(m.ledger.devices("as_DANAAAAA")[h] == .confirmed, "Dana's phone stays confirmed")
    // her own phone under her own invite is no phone to confirm either: it is confirmed
    #expect(m.confirmPhone(asker: "as_DANAAAAA", cred: h, pub: pub).map(m.confirmStep) == .confirmed)
    #expect(m.word("confirm.taken").contains("{person}") && !m.word("confirm.taken").isEmpty)
  }

  // MARK: the three numbers

  /// The three for the asker vectors' confirmation (asker.json `confirm`), as Android's ConfirmNumber makes them: the
  /// same numbers in the same places on both apps.
  @Test func theThreeAreAndroidsForTheVector() throws {
    let (pub, asker, nonce) = ("BL0X2COL3zXxmn3K4Hc5XY6DBFNiuGMLRQb8cRlSG9tEOTXLae5ULHoMz04PKPakG6JU3jS4NMjLeOOXwg5gdos", "as_aaaaaaaa", "bii8LHYhpkY")
    #expect(try Asker.confirmationCode(credPub: pub, askerID: asker, nonce: nonce) == "788169")
    #expect(try ConfirmNumber.choices(credPub: pub, asker: asker, nonce: nonce) == ["788169", "481287", "767890"])
    #expect(ConfirmNumber.shown("418907") == "418\u{00A0}907")
  }

  /// Over many numbers and keys: three six-digit numbers, the real one once, each at least three places from the
  /// others, the same three each time for one number, and the real one at each place about as often.
  @Test func noDecoyIsASlipOfAnotherOverManyNumbers() throws {
    var at = [0, 0, 0], tight = 0
    let keys = (0..<8).map { _ in Keys.pub(P256.Signing.PrivateKey().publicKey) }
    for i in 0..<12_000 {
      let pub = keys[i % keys.count], asker = "as_\(String(i % 97, radix: 36))AAAAAAA", nonce = Bytes.b64u(Bytes.random(8))
      let real = try Asker.confirmationCode(credPub: pub, askerID: asker, nonce: nonce)
      let three = try ConfirmNumber.choices(credPub: pub, asker: asker, nonce: nonce)
      #expect(three.count == ConfirmNumber.count && Set(three).count == 3)
      #expect(three.allSatisfy { $0.count == 6 && $0.allSatisfy(\.isASCII) && $0.allSatisfy(\.isNumber) })
      #expect(three.filter { $0 == real }.count == 1)
      for a in 0..<3 { for b in (a + 1)..<3 { #expect(ConfirmNumber.differ(three[a], three[b]) >= 3, "\(nonce): \(three)") } }
      tight += zip(three, three.dropFirst()).contains { ConfirmNumber.differ($0, $1) == 3 } ? 1 : 0
      if i % 500 == 0 { #expect(try ConfirmNumber.choices(credPub: pub, asker: asker, nonce: nonce) == three, "the same three each time") }
      at[three.firstIndex(of: real)!] += 1
      for n in three { #expect(ConfirmNumber.right(credPub: pub, asker: asker, nonce: nonce, tapped: n) == (n == real)) }
    }
    #expect(at.allSatisfy { $0 > 3_600 && $0 < 4_400 }, "the real one moves about: \(at)")
    #expect(tight > 0, "the bound is met, not passed by chance")
  }

  // MARK: the steps and a wrong tap

  /// The steps follow the signed log: send, choose (on the device that sent the number only), missed after a wrong tap
  /// (nothing signed, the three offered no more, here or after the app opens again), a new number, choose again with
  /// three new ones, confirmed.
  @Test func aWrongTapFailsClosed() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("confirm-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let server = CirclesServer(lang: "en"), device = ApproverDevice(service: "test", demo: true)
    let m = CirclesModel(backend: server, device: device, files: dir)
    await m.loadState(); await m.loadAsks()
    let p = try priyasPhone(m)
    #expect(m.confirmStep(p) == .send && m.confirmChoices(p).isEmpty && ConfirmNumber.sent(m.ledger, p) == 0)
    #expect(m.phonesToConfirm.map(\.phone) == [p])
    #expect(m.phonesToConfirm.first?.line == "Confirm that the phone that opened Priya Nair's invite is Priya Nair's.", "desk-core's line, the name filled here")

    let said = Said()
    m.device.demoPrompt = { said.add($0) }
    #expect(await m.sendNumber(p))
    #expect(said.all.count == 1 && said.all[0].contains(m.word("sendNumber")) && !said.all[0].contains(m.word("confirmDevice")), "\(said.all)")
    #expect(said.all[0].contains(CirclesModel.credPrint(p.credSHA256)) && said.all[0].hasPrefix("Priya Nair"))
    let first = try #require(ConfirmNumber.nonce(m.ledger, p))
    #expect(m.confirmStep(p) == .choose && ConfirmNumber.sent(m.ledger, p) == 1)
    let three = m.confirmChoices(p), real = try Asker.confirmationCode(credPub: p.credPub, askerID: p.asker, nonce: first)
    #expect(three.count == 3 && three.contains(real))

    // another device of his (another key), or this one with no key now: none of the three are offered there
    let otherKey = try Keys.keyID(Keys.pub(P256.Signing.PrivateKey().publicKey))
    #expect(ConfirmNumber.step(m.ledger, p, missed: m.confirmMissed, me: otherKey) == .elsewhere)
    #expect(ConfirmNumber.step(m.ledger, p, missed: m.confirmMissed, me: nil) == .elsewhere)
    #expect(ConfirmNumber.step(m.ledger, p, missed: m.confirmMissed, me: m.device.keyID) == .choose)

    let writes = server.writes.count
    let wrong = try #require(three.first { $0 != real })
    #expect(await m.tapNumber(p, nonce: first, wrong) == .missed)
    #expect(server.writes.count == writes, "a wrong tap signs nothing")
    #expect(m.confirmStep(p) == .missed && m.confirmChoices(p).isEmpty)
    #expect(await m.tapNumber(p, nonce: first, real) == .nothing, "no second try at the same three")
    #expect(server.writes.count == writes && m.ledger.devices(p.asker)[p.credSHA256] == .nonceSent)

    // the app opened again: still missed
    let again = CirclesModel(backend: server, device: device, files: dir)
    await again.loadState(); await again.loadAsks()
    #expect(again.confirmStep(p) == .missed && again.confirmChoices(p).isEmpty)
    #expect(await again.tapNumber(p, nonce: first, real) == .nothing && server.writes.count == writes)

    // a new number: three new ones, and the right one confirms
    #expect(await m.sendNumber(p))
    let second = try #require(ConfirmNumber.nonce(m.ledger, p))
    #expect(second != first && ConfirmNumber.sent(m.ledger, p) == 2 && m.confirmStep(p) == .choose)
    #expect(m.confirmChoices(p) != three)
    #expect(await m.tapNumber(p, nonce: first, real) == .nothing, "the old number's right one is not this number's")
    let now = try Asker.confirmationCode(credPub: p.credPub, askerID: p.asker, nonce: second)
    #expect(await m.tapNumber(p, nonce: second, now) == .confirmed)
    #expect(m.confirmStep(p) == .confirmed && m.ledger.devices(p.asker)[p.credSHA256] == .confirmed)
    #expect(said.all.last?.contains(m.word("confirmDevice")) == true)
    #expect(m.phonesToConfirm.isEmpty && (m.asksAnswer?["to_confirm"]?.array ?? []).isEmpty, "the to-do is done")
    #expect(await m.sendNumber(p) == false, "no number for a phone that is confirmed")
  }

  /// Only the newest numbers tapped wrong are kept, and one tapped again stays.
  @Test func theNumbersTappedWrongAreKeptNewestFirst() {
    var m = ConfirmNumber.Missed()
    m.add("a")
    #expect(m.has("a") && !m.has("b"))
    for i in 0..<(ConfirmNumber.Missed.kept - 1) { m.add("n\(i)") }
    m.add("a")
    #expect(m.has("a") && m.has("n0"))
    m.add("one more")
    #expect(!m.has("n0") && m.has("a") && m.has("one more"))
  }

  /// A removed phone: nothing to confirm, and no number for it.
  @Test func aRemovedPhoneHasNothingToConfirm() async throws {
    let server = CirclesServer(lang: "en"), m = await circlesModel(server)
    let p = try priyasPhone(m)
    await m.removePhone(p)
    #expect(m.confirmStep(p) == .removed && m.ledger.devices(p.asker)[p.credSHA256] == .revoked)
    #expect(await m.sendNumber(p) == false && m.phonesToConfirm.isEmpty)
    #expect(ConfirmNumber.logState(m.ledger, asker: p.asker, cred: p.credSHA256) == "revoked")
  }
}
