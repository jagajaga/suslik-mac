import CirclesCore
import Foundation
import Testing
@testable import SuslikKit

// feature: peers.pair
// feature: peers.verify
// feature: peers.ask
// feature: peers.remove
// feature: peers.rejoin
// feature: asks.outgoing
// feature: peers.revoke
// Connected Susliks (PeersModel against the demo's desk-core, whose chains are real): the list with the person each
// Suslik is bound to, the safety number worked out here and never the server's, and every write one envelope with the
// contract's ops, objs and bodies, signed here and sent only with the server there. Every name and host is invented.

@MainActor
func peersModel(_ server: CirclesServer = CirclesServer()) async -> PeersModel {
  let c = await circlesModel(server)
  let m = PeersModel(circles: c, server: "https://home.alex.example.net")
  await m.load()
  return m
}

/// The one envelope a write carried, and its change leaves.
func signedLeaves(_ body: Value?) throws -> (env: Envelope.Signed, leaves: [Value]) {
  let s = try Envelope.Signed(wire: try #require(body?["signed"]))
  return (s, s.leaves.map(\.leaf).filter { $0["t"]?.string == "change" })
}

@MainActor @Suite(.serialized) struct PeersTests {
  @Test func peersAreListedWithTheirPeople() async throws {
    let m = await peersModel()
    #expect(m.available == true)
    #expect(m.selfFP == DemoPeers().fp)
    #expect(m.peers.count == 3)
    let dana = try #require(m.peers.first { $0.person == "pe_DANAAAAA" })
    #expect(m.personName(dana) == "Dana Whitfield")
    #expect(dana.verified && dana.hub == true && dana.host == "fed.whitfield.example.net")
    let marco = try #require(m.peers.first { $0.person == "pe_MARCOAAA" })
    #expect(!marco.verified)
    let newcomer = try #require(m.peers.first { $0.person == nil })
    #expect(m.personName(newcomer) == nil)
    #expect(m.cards.map(\.kind) == [.paired])
    #expect(m.cards.first?.peer == newcomer.fp)
    #expect(m.peers(of: "pe_DANAAAAA").map(\.fp) == [dana.fp])
    // the newcomer's card asks him to name it; Marco, unverified, has no card
    #expect(m.tally == .init(connected: 3, waiting: 1, toName: 1))
  }

  /// One row per Suslik, even when federation lists it once per group.
  @Test func aSuslikInTwoGroupsIsListedOnce() async throws {
    let m = await peersModel()
    let fp = String(repeating: "1", count: 64)
    let row: (String) -> Value = { st in ["fp": .text(fp), "endpoint": "https://a.example.org/federation/v1", "verified": false, "blocked": false,
                                           "paired_at": 1, "group": "g", "hub": false, "state": .text(st), "person": .null, "asker": .null] }
    m.take(peers: ["self": ["fp": .text(String(repeating: "2", count: 64))], "peers": [row("closed"), row("active")]], cards: nil)
    #expect(m.peers.count == 1)
    #expect(m.peers[0].state == "active")
  }

  // MARK: the safety number

  @Test func theSafetyNumberIsWorkedOutHere() async throws {
    let m = await peersModel()
    let dana = try #require(m.peers.first { $0.person == "pe_DANAAAAA" })
    await m.loadSafety(dana.fp)
    guard case .ready(let groups, let qr, let own)? = m.safety[dana.fp] else { Issue.record("no number: \(String(describing: m.safety[dana.fp]))"); return }
    let d = DemoPeers()
    #expect(own == d.fp)
    #expect(groups == (try Safety.number(d.root, DemoPeers.root(seed: 0x61))))
    #expect(qr == Safety.qrText(d.fp, dana.fp))
    #expect(m.pinnedRoot == d.fp)
  }

  /// The server's `groups` are never read: a gateway that changes them changes nothing; one that swaps a root (a key
  /// that is not the fingerprint's) gets no number at all.
  @Test func aServerCannotChooseTheNumber() async throws {
    let m = await peersModel()
    let dana = try #require(m.peers.first { $0.person == "pe_DANAAAAA" })
    let d = DemoPeers()
    let good: Value = ["self": ["fp": .text(d.fp), "root": .text(Bytes.b64u(d.root))],
                       "peer": ["fp": .text(dana.fp), "root": .text(Bytes.b64u(DemoPeers.root(seed: 0x61)))], "version": 1, "verified": true,
                       "groups": .array(Array(repeating: "00000", count: 12))]
    guard case .ready(let groups, _, _) = PeersModel.safetyNumber(good, peer: dana.fp, pinned: d.fp) else { Issue.record("no number"); return }
    #expect(groups != Array(repeating: "00000", count: 12))
    let swapped = good.setting("peer", ["fp": .text(dana.fp), "root": .text(Bytes.b64u(DemoPeers.root(seed: 0x77)))])
    #expect(PeersModel.safetyNumber(swapped, peer: dana.fp, pinned: d.fp) == .mismatch)
    let otherPeer = good.setting("peer", ["fp": .text(DemoPeers.fp(DemoPeers.root(seed: 0x77))), "root": .text(Bytes.b64u(DemoPeers.root(seed: 0x77)))])
    #expect(PeersModel.safetyNumber(otherPeer, peer: dana.fp, pinned: d.fp) == .mismatch)
    #expect(PeersModel.safetyNumber(good, peer: dana.fp, pinned: nil) == .mismatch)
    #expect(PeersModel.safetyNumber(good, peer: dana.fp, pinned: dana.fp) == .mismatch)
    #expect(PeersModel.safetyNumber(good.setting("version", 2), peer: dana.fp, pinned: d.fp) == .mismatch)
  }

  // MARK: the envelopes

  @Test func connectSignsAnInvite() async throws {
    let server = CirclesServer()
    let m = await peersModel(server)
    await m.makeInvite()
    let inv = try #require(m.invite)
    #expect(inv.link.absoluteString == "https://home.alex.example.net/peer#\(inv.code)")
    let (s, leaves) = try signedLeaves(server.body("api/v1/peers/invites"))
    #expect(s.env["op"]?.string == "peer.invite")
    #expect(leaves.count == 1)
    let l = leaves[0]
    let nonce = try #require(l["body"]?["invite"]?.string)
    #expect(nonce.count == 32 && Safety.isFingerprint(nonce + nonce))
    #expect(l["chain"] == "changes" && l["op"] == "peer.invite" && l["obj"]?.string == "invite:\(nonce)")
    #expect(l["body"]?.object?.keys.sorted() == ["invite"])
  }

  @Test func acceptingSignsAcceptAndTheBindingInOneEnvelope() async throws {
    let server = CirclesServer()
    let m = await peersModel(server)
    let fp = DemoPeers.fp(DemoPeers.root(seed: 0x70))
    let payload: Value = ["v": 1, "endpoint": "https://fed.okafor.example.org/federation/v1", "group": .text(Bytes.b64u(Data(repeating: 7, count: 32))),
                          "token": .text(Bytes.b64u(Data(repeating: 8, count: 16))), "fp": .text(fp), "suite": 77]
    let code = Bytes.b64u(try DCBOR.encode(payload))
    let invite = try PeerInvite.read(code).get()
    #expect(await m.accept(invite, whose: .new(name: "Chidi Okafor")) == fp)
    let body = try #require(server.body("api/v1/peers/accept"))
    #expect(body["code"]?.string == code)
    let (s, leaves) = try signedLeaves(body)
    #expect(s.env["op"]?.string == "peer.accept")
    let accept = try #require(leaves.first { $0["op"] == "peer.accept" })
    let bind = try #require(leaves.first { $0["op"] == "asker.peer" })
    let name = try #require(leaves.first { $0["op"] == "person.name" })
    let person = try #require(accept["body"]?["person"]?.string)
    #expect(person.hasPrefix("pe_"))
    #expect(accept["chain"] == "changes" && accept["obj"]?.string == "peer:\(fp)")
    #expect(accept["body"] == ["group": .text(invite.group), "fp": .text(fp), "person": .text(person)])
    #expect(bind["chain"] == "askers" && bind["obj"]?.string?.hasPrefix("as_") == true)
    #expect(bind["body"] == ["person": .text(person), "root": .text(fp)])
    #expect(name["chain"] == "changes" && name["obj"]?.string == "person:\(person)")
    // the name rides as a salted content row, and the chains now say it
    let sha = try #require(name["body"]?["name_sha"]?.string)
    #expect(body["signed"]?["content"]?[sha]?["text"]?.string == "Chidi Okafor")
    #expect(m.circles.personName(person) == "Chidi Okafor")
    #expect(m.peers.contains { $0.fp == fp && $0.person == person && !$0.verified })
  }

  @Test func anExistingPersonNeedsNoName() async throws {
    let server = CirclesServer()
    let m = await peersModel(server)
    let newcomer = try #require(m.peers.first { $0.person == nil })
    await m.bind(newcomer.fp, whose: .person("pe_PRIYAAAA"))
    let (_, leaves) = try signedLeaves(server.body("api/v1/peers/\(newcomer.fp)/bind"))
    #expect(leaves.map { $0["op"]?.string } == ["asker.peer"])
    #expect(leaves[0]["body"] == ["person": "pe_PRIYAAAA", "root": .text(newcomer.fp)])
    #expect(m.peer(newcomer.fp)?.person == "pe_PRIYAAAA")
    #expect(!m.cards.contains { $0.kind == .paired })
  }

  @Test func matchesSignsBothFingerprints() async throws {
    let server = CirclesServer()
    let m = await peersModel(server)
    let marco = try #require(m.peers.first { $0.person == "pe_MARCOAAA" })
    // no number worked out here: nothing to sign
    await m.verify(marco.fp)
    #expect(server.body("api/v1/peers/\(marco.fp)/verify") == nil)
    await m.loadSafety(marco.fp)
    await m.verify(marco.fp)
    let (s, leaves) = try signedLeaves(server.body("api/v1/peers/\(marco.fp)/verify"))
    #expect(s.env["op"]?.string == "peer.verify")
    #expect(leaves.count == 1)
    #expect(leaves[0]["chain"] == "changes" && leaves[0]["obj"]?.string == "verify:\(marco.fp)")
    #expect(leaves[0]["body"] == ["peer": .text(marco.fp), "fp_self": .text(DemoPeers().fp), "fp_peer": .text(marco.fp), "version": 1])
    #expect(m.peer(marco.fp)?.verified == true)
  }

  @Test func aScannedSafetyQRMatchesOnlyThisPair() async throws {
    let m = await peersModel()
    let marco = try #require(m.peers.first { $0.person == "pe_MARCOAAA" })
    await m.loadSafety(marco.fp)
    #expect(m.scannedMatches(Safety.qrText(marco.fp, DemoPeers().fp), peer: marco.fp))
    #expect(!m.scannedMatches(Safety.qrText(String(repeating: "c", count: 64), DemoPeers().fp), peer: marco.fp))
  }

  @Test func removeRevokesTheBindingAndMayBlock() async throws {
    let server = CirclesServer()
    let m = await peersModel(server)
    let marco = try #require(m.peers.first { $0.person == "pe_MARCOAAA" })
    #expect(await m.remove(marco.fp, block: true))
    #expect(server.writes.last?.method == "DELETE")
    let (s, leaves) = try signedLeaves(server.body("api/v1/peers/\(marco.fp)"))
    #expect(s.env["op"]?.string == "peer.remove")
    let remove = try #require(leaves.first { $0["op"] == "peer.remove" })
    let revoke = try #require(leaves.first { $0["op"] == "asker.revoke" })
    #expect(remove["chain"] == "changes" && remove["obj"]?.string == "peer:\(marco.fp)")
    #expect(remove["body"] == ["peer": .text(marco.fp), "block": true])
    #expect(revoke["chain"] == "askers" && revoke["obj"]?.string == "as_MARCOPER")
    #expect(revoke["body"] == ["asker": "as_MARCOPER"])
    #expect(m.peer(marco.fp)?.person == nil)
  }

  @Test func askBindsTheExactBodyByItsHash() async throws {
    let server = CirclesServer()
    let m = await peersModel(server)
    let dana = try #require(m.peers.first { $0.person == "pe_DANAAAAA" })
    #expect(await m.ask(dana.fp, text: "  Is Dana free on Sunday afternoon?\n", ownerOnly: true, lang: "en"))
    let body = try #require(server.body("api/v1/peers/\(dana.fp)/asks"))
    #expect(body["text"]?.string == "Is Dana free on Sunday afternoon?")
    #expect(body["owner_only"] == true && body["lang"]?.string == "en")
    let sha = try Bytes.dhash(["text": "Is Dana free on Sunday afternoon?", "owner_only": true, "lang": "en"])
    let (s, leaves) = try signedLeaves(body)
    #expect(s.env["op"]?.string == "peer.ask")
    #expect(leaves.count == 1)
    #expect(leaves[0]["chain"] == "changes" && leaves[0]["obj"]?.string == "ask:\(sha)")
    #expect(leaves[0]["body"] == ["peer": .text(dana.fp), "type": "ask", "body_sha256": .text(sha)])
    #expect(m.asked.first?.text == "Is Dana free on Sunday afternoon?" && m.asked.first?.state == .queued)
    // without a language, the hash is over {text, owner_only} only
    #expect(await m.ask(dana.fp, text: "And Monday?", ownerOnly: false, lang: nil))
    let b2 = try #require(server.body("api/v1/peers/\(dana.fp)/asks"))
    #expect(b2["lang"] == nil)
    #expect(try signedLeaves(b2).leaves[0]["body"]?["body_sha256"]?.string == (try Bytes.dhash(["text": "And Monday?", "owner_only": false])))
    // too long: nothing is signed
    let before = server.writes.count
    #expect(!(await m.ask(dana.fp, text: String(repeating: "a", count: PeersModel.askMax + 1), ownerOnly: false)))
    #expect(server.writes.count == before)
  }

  @Test func rejoinAndTheHubsAcceptance() async throws {
    let server = CirclesServer()
    let m = await peersModel(server)
    await m.rejoin(groups: ["Z3JvdXAtb25l", "Z3JvdXAtdHdv"])
    let all = server.writes.filter { $0.path == "api/v1/peers/rejoin" }
    #expect(all.count == 2)
    let (_, leaves) = try signedLeaves(server.body("api/v1/peers/rejoin"))
    #expect(leaves.count == 1 && leaves[0]["op"] == "peer.rejoin" && leaves[0]["obj"]?.string == "rejoin:Z3JvdXAtdHdv")
    #expect(leaves[0]["body"] == ["group": "Z3JvdXAtdHdv"])
    let fp = String(repeating: "d", count: 64)
    let card = try #require(PeersModel.Card(["id": "rejoin-x", "kind": "rejoin", "group": "Z3JvdXA", "peer": .text(fp), "at": 1, "data": [:]]))
    await m.acceptRejoin(card)
    let (_, add) = try signedLeaves(server.body("api/v1/peers/rejoin/accept"))
    #expect(add.count == 1 && add[0]["op"] == "peer.add" && add[0]["obj"]?.string == "add:Z3JvdXA:\(fp)")
    #expect(add[0]["body"] == ["group": "Z3JvdXA", "peer": .text(fp)])
  }

  @Test func unknownCardsAndStatesAreNotShownAsTheyCame() throws {
    #expect(PeersModel.Card(["id": "x", "kind": "something.new", "at": 1])?.kind == .other)
    #expect(PeersModel.Card(["id": "x", "kind": "epoch_mismatch", "at": 1])?.kind == .epochMismatch)
    #expect(PeersModel.Card(["id": "x", "kind": "paired", "peer": "not a fingerprint", "at": 1])?.peer == nil)
    #expect(PeersModel.OutgoingAsk(["id": "a", "peer": "p", "state": "delivered"])?.state == .unknown)
  }

  // MARK: the pre-signed revocation

  /// peer.revocation {agree_pub} with the key's hash as its obj; the sealed notice is kept only when it opens here and
  /// revokes this owner's own root.
  @Test func theRevocationIsKeptSealedToThisDevice() async throws {
    let server = CirclesServer()
    let m = await peersModel(server)
    #expect(!m.revocationKept)
    #expect(await m.keepRevocation())
    let (s, leaves) = try signedLeaves(server.body("api/v1/peers/revocation"))
    #expect(s.env["op"]?.string == "peer.revocation")
    let pub = try m.circles.device.revocationAgreePub()
    #expect(leaves.count == 1)
    let obj = try Revocation.obj(agreePub: pub)
    #expect(leaves[0]["chain"] == "changes" && leaves[0]["obj"]?.string == obj)
    #expect(leaves[0]["body"] == ["agree_pub": .text(pub)])
    #expect(m.revocationKept)
    let notice = try #require(m.circles.device.revocationNotice())
    #expect(Revocation.isNotice(notice, fp: m.pinnedRoot))
    // the connected Susliks' endpoints are kept beside it, and stay when a server stops listing one
    #expect(Set(m.circles.device.revocationEndpoints) == Set(m.peers.map(\.endpoint)))
    m.take(peers: ["self": ["fp": .text(m.selfFP ?? "")], "peers": []], cards: nil)
    #expect(m.circles.device.revocationEndpoints.count == 3)
    // a wrap that does not open here, or revokes another root, is not kept
    #expect(throws: (any Error).self) { try m.circles.device.keepRevocation(wrapped: Bytes.b64u(Data(repeating: 4, count: 90)), fp: nil) }
  }

  /// "Revoke my Suslik" posts the kept notice unchanged to every endpoint's /notice, directly; the server is not needed.
  @Test func revokingTellsEveryPeerDirectly() async throws {
    let server = CirclesServer()
    let m = await peersModel(server)
    #expect(await m.keepRevocation())
    let kept = try #require(m.circles.device.revocationNotice())
    final class Posts: @unchecked Sendable { var list: [(URL, Data)] = []; let lock = NSLock() }
    let posts = Posts()
    m.notify = { u, d in
      posts.lock.withLock { posts.list.append((u, d)) }
      return u.host() == "suslik.rossi.example.org" ? 404 : 202
    }
    server.down()
    let writes = server.writes.count
    let r = try #require(await m.revokeMySuslik())
    #expect(r.told == 2 && r.of == 3)
    #expect(m.notice?.bad == true)
    #expect(server.writes.count == writes)
    #expect(Set(posts.list.map(\.0.absoluteString)) == Set(m.peers.map { $0.endpoint + "/notice" }))
    let unchanged = posts.list.allSatisfy { $0.1 == kept }
    #expect(unchanged)
  }

  /// Connecting the first time keeps the revocation under the same confirmation, whose words say so.
  @Test func connectingKeepsTheRevocation() async throws {
    let server = CirclesServer()
    let m = await peersModel(server)
    #expect(m.connectReason.contains("revocation"))
    await m.makeInvite()
    #expect(m.invite != nil)
    #expect(m.revocationKept)
    #expect(server.body("api/v1/peers/revocation") != nil)
    #expect(m.connectReason == "Connect a Suslik")
  }

  // MARK: offline

  /// Writes need the server: offline, it says so, and nothing waits to be sent later.
  @Test func writesNeedTheServer() async throws {
    let server = CirclesServer()
    let m = await peersModel(server)
    let dana = try #require(m.peers.first { $0.person == "pe_DANAAAAA" })
    server.down()
    #expect(!(await m.ask(dana.fp, text: "Lunch on Tuesday?", ownerOnly: false)))
    #expect(m.notice?.bad == true)
    #expect(m.notice?.text.isEmpty == false)
    #expect(m.circles.queue.isEmpty)
    await m.makeInvite()
    #expect(m.invite == nil)
    #expect(!(await m.remove(dana.fp, block: false)))
    #expect(m.circles.queue.isEmpty)
  }

  /// Connected Susliks' row says the badge's number first, any breakdown is a part of it, and each thing it counts is
  /// a card on the page asking the owner to act: Marco, unverified, has no card, so he is not "waiting".
  @Test func theRowSaysItsBadge() async throws {
    let m = await peersModel()
    let leading: (String) -> Int? = { Int($0.prefix { $0.isNumber }) }
    let acting = { m.cards.filter(\.kind.asksToAct).count }
    #expect(m.peers.contains { !$0.verified && $0.person != nil }, "the demo has an unverified Suslik with its person")
    #expect(PeersModel.rowLine(m.tally) == "1 waiting for you")
    #expect(m.badge == 1 && leading(PeersModel.rowLine(m.tally)) == m.badge && m.badge == acting())
    // as the owner works through the page: Marco's compared (no card, no change), then the new card put away
    let marco = try #require(m.peers.first { $0.person == "pe_MARCOAAA" }).fp
    await m.loadSafety(marco)
    await m.verify(marco)
    #expect(m.badge == 1 && m.badge == acting())
    await m.dismiss(try #require(m.cards.first))
    #expect(m.badge == 0 && PeersModel.rowLine(m.tally) == "3 connected")
    for t in [PeersModel.Tally(connected: 3, waiting: 2, toName: 1), .init(connected: 4, waiting: 3, toName: 3),
              .init(connected: 1, waiting: 1, toName: 0), .init(connected: 5, waiting: 4, toName: 2)] {
      let line = PeersModel.rowLine(t)
      #expect(leading(line) == t.waiting, "\(line)")
      let parts = line.components(separatedBy: " · ").dropFirst().compactMap(leading)
      #expect(parts.allSatisfy { $0 < t.waiting }, "\(line)")
    }
    #expect(PeersModel.rowLine(.init(connected: 3, waiting: 2, toName: 1)) == "2 waiting for you · 1 to name")
    #expect(PeersModel.rowLine(.init(connected: 0, waiting: 0, toName: 0)).isEmpty)
    // the cards that only tell him something are not counted
    #expect(PeersModel.Card.Kind.paired.asksToAct && PeersModel.Card.Kind.rejoin.asksToAct)
    #expect(![PeersModel.Card.Kind.removed, .epochMismatch, .endpointMoved, .other].contains { $0.asksToAct })
  }

  /// Every card can be put away, "New connected Suslik" too: the server forgets it, and so does the list.
  @Test func anyCardCanBeDismissed() async throws {
    let server = CirclesServer()
    let m = await peersModel(server)
    let card = try #require(m.cards.first { $0.kind == .paired })
    await m.dismiss(card)
    #expect(m.cards.isEmpty && m.notice == nil)
    await m.load()
    #expect(m.cards.isEmpty)
  }

  @Test func a404MeansNoEntry() async {
    final class NoPeers: SectionsBackend, @unchecked Sendable {
      func sectionsData(_ method: String, _ path: String, query: [URLQueryItem], body: Data?) async throws -> Data {
        throw GatewayError(status: 404, message: "Not found")
      }
    }
    let m = PeersModel(circles: CirclesModel(backend: NoPeers(), device: ApproverDevice(service: "test", demo: true)), server: "https://x.example.org")
    await m.probe()
    #expect(m.available == false)
  }
}

extension OfflineNetworkTests {
  /// The last peers list and Asked by me are kept on this device and shown offline, saying how old they are.
  @MainActor @Suite struct PeersOfflineTests {
    nonisolated static let fp = String(repeating: "e", count: 64)
    nonisolated static func answer(_ r: URLRequest) -> (Int, Data, [String: String]) {
      let path = r.url?.path() ?? ""
      let json: Value
      if path.hasSuffix("/api/v1/peers") {
        json = ["self": ["fp": .text(String(repeating: "f", count: 64)), "endpoint": "https://fed.alex.example.net/federation/v1"],
                "peers": [["fp": .text(fp), "endpoint": "https://fed.lindqvist.example/federation/v1", "verified": true, "blocked": false,
                           "paired_at": 1_765_000_000, "group": "Zw", "hub": false, "state": "active", "person": "pe_ASTRIDAA", "asker": "as_ASTRIDAA"]]]
      } else if path.hasSuffix("/api/v1/peers/cards") {
        json = ["cards": []]
      } else if path.hasSuffix("/api/v1/asks/outgoing") {
        json = ["asks": [["id": "oa_1", "peer": .text(fp), "person": "pe_ASTRIDAA", "sent_at": 1_765_000_000_000, "send_at": 1_765_000_100,
                          "state": "answered", "answered_at": 1_765_000_900_000, "text": "Coffee on Thursday?", "lang": "en", "answer": "Yes, at ten."]]]
      } else {
        return (404, Data(#"{"error":"not_found"}"#.utf8), ["Content-Type": "application/json"])
      }
      return (200, json.jsonData, ["Content-Type": "application/json"])
    }

    @Test func keptListsOpenOffline() async throws {
      NetStub.reset(.serve(Self.answer))
      let cache = ResponseCache(dir: OfflineCacheTests.tempDir())
      let online = PeersModel(circles: CirclesModel(backend: NetStub.client(cache: cache), device: ApproverDevice(service: "test", demo: true)),
                              server: "https://gw.example.test")
      await online.load()
      await online.loadAsked()
      #expect(online.peers.map(\.fp) == [Self.fp])
      #expect(online.asked.first?.answer == "Yes, at ten.")

      NetStub.set(.offline)
      let offline = PeersModel(circles: CirclesModel(backend: NetStub.client(cache: cache), device: ApproverDevice(service: "test", demo: true)),
                               server: "https://gw.example.test")
      await offline.load()
      await offline.loadAsked()
      #expect(offline.peers.map(\.fp) == [Self.fp])
      #expect(offline.peers.first?.verified == true)
      #expect(offline.asked.map(\.id) == ["oa_1"])
      #expect(offline.peersFresh.state == .offline)
      #expect(offline.askedFresh.state == .offline)
    }
  }
}
