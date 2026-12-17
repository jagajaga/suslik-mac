import CirclesCore
import CryptoKit
import Foundation

/// The demo's Connected Susliks (circles phase 4): desk-core's peer routes in memory, with invented Susliks at invented
/// hosts. The demo owner's root is pinned (`root.pin`) and two peers are bound to demo people (`asker.peer`) in the
/// demo's real chains, so the app checks the safety number and the bindings exactly as it checks a server's.
struct DemoPeers: Sendable {
  struct Peer: Sendable {
    /// Its root, when the demo knows it (a Suslik that joined by an invite the demo did not make has none: no safety
    /// number can be worked out for it, as for a real server that sent a root not matching the fingerprint).
    var root: Data?
    var fp: String
    var endpoint: String
    var verified: Bool
    var blocked = false
    var pairedAt: Int64
    var group: Data
    var hub: Bool
    var state = "active"
  }

  /// The demo owner's root (an Ed25519 public key from a fixed, invented seed).
  var root = Self.root(seed: 0x51)
  var endpoint = "https://fed.alex.example.net/federation/v1"
  var peers: [Peer] = []
  var cards: [Value] = []
  var outgoing: [Value] = []

  static func root(seed: UInt8) -> Data {
    (try! Curve25519.Signing.PrivateKey(rawRepresentation: Data(repeating: seed, count: 32))).publicKey.rawRepresentation
  }

  static func fp(_ root: Data) -> String { try! Safety.fingerprint(root: root) }

  /// The demo's pre-signed revocation: {kind, signed: {v, kind, root, fp, ts}, sig} signed with the demo root's
  /// invented seed, sealed as the server seals it (HPKE P-256, info "suslik-revocation-wrap-v1").
  static func revocation(to key: P256.KeyAgreement.PublicKey, fp: String, root: Data, ts: Int64) throws -> String {
    let signed: Value = ["v": 1, "kind": "revoked", "root": .text(Bytes.b64u(root)), "fp": .text(fp), "ts": .int(ts)]
    let seed = try Curve25519.Signing.PrivateKey(rawRepresentation: Data(repeating: 0x51, count: 32))
    let sig = try seed.signature(for: signed.jsonData)
    let notice: Value = ["kind": "revoked", "signed": signed, "sig": .text(Bytes.b64u(sig))]
    var sender = try HPKE.Sender(recipientKey: key, ciphersuite: .P256_SHA256_AES_GCM_256, info: Revocation.info)
    let ct = try sender.seal(notice.jsonData)
    return Bytes.b64u(sender.encapsulatedKey + ct)
  }

  /// The demo's own invented roots come from one-byte seeds: the one whose fingerprint is [fp], if any.
  static func knownRoot(_ fp: String) -> Data? {
    (1...255).lazy.map { root(seed: UInt8($0)) }.first { Self.fp($0) == fp }
  }

  var fp: String { Self.fp(root) }

  /// Dana's Suslik (verified, this side the hub), Marco's (not verified yet), and one that just connected and waits to
  /// be told whose it is.
  static let cast: [(seed: UInt8, endpoint: String, verified: Bool, hub: Bool, person: String?, asker: String?, daysAgo: Int64)] = [
    (0x61, "https://fed.whitfield.example.net/federation/v1", true, true, "pe_DANAAAAA", "as_DANAPEER", 40),
    (0x62, "https://suslik.rossi.example.org/federation/v1", false, false, "pe_MARCOAAA", "as_MARCOPER", 6),
    (0x63, "https://home.kowalski.example.com/federation/v1", false, true, nil, nil, 0),
  ]

  mutating func build(nowMs ms: Int64) {
    peers = Self.cast.map { c in
      Peer(root: Self.root(seed: c.seed), fp: Self.fp(Self.root(seed: c.seed)), endpoint: c.endpoint, verified: c.verified, pairedAt: ms / 1000 - c.daysAgo * 86_400 - 3_600,
           group: Data(repeating: c.seed, count: 32), hub: c.hub)
    }
    let newcomer = peers[2]
    cards = [
      ["id": .text("paired-\(newcomer.fp)"), "kind": "paired", "group": .text(Bytes.b64u(newcomer.group)),
       "peer": .text(newcomer.fp), "at": .int(ms / 1000 - 600), "data": ["peer": .text(newcomer.fp)]],
      // no "endpoint.moved": the server does not make address moves yet (the app still draws the card), as Android's
      // demo leaves it out
    ]
    outgoing = [
      ["id": "oa_DEMO1", "peer": .text(peers[0].fp), "person": "pe_DANAAAAA", "sent_at": .int(ms - 26 * 3_600_000),
       "send_at": .int(ms / 1000 - 25 * 3_600), "state": "answered", "answered_at": .int(ms - 20 * 3_600_000),
       "text": "Is Dana around for dinner on Friday? We could cook at ours.", "lang": "en",
       "answer": "Friday works, from seven. Dana will bring dessert."],
      ["id": "oa_DEMO2", "peer": .text(peers[1].fp), "person": "pe_MARCOAAA", "sent_at": .int(ms - 3 * 3_600_000),
       "send_at": .int(ms / 1000 - 2 * 3_600), "state": "waiting", "answered_at": .null,
       "text": "Will Marco be in town for the workshop in the first week of next month?", "lang": "en", "answer": .null],
    ]
  }

  /// The captures' other cards that ask him to act (feature: peers.rejoin): Marco's Suslik restored and asking to
  /// rejoin, this Suslik restored, and the link with Dana's paused; beside the newcomer's, so their words are seen at a
  /// card's narrow width.
  mutating func addRejoinCards(nowS: Int64) {
    let marco = peers[1], dana = peers[0]
    cards += [
      ["id": .text("rejoin-\(marco.fp)"), "kind": "rejoin", "group": .text(Bytes.b64u(marco.group)), "peer": .text(marco.fp),
       "at": .int(nowS - 1_800)],
      ["id": "restored-demo", "kind": "restored", "group": .text(Bytes.b64u(dana.group)), "at": .int(nowS - 3_600)],
      ["id": .text("quarantined-\(dana.fp)"), "kind": "quarantined", "group": .text(Bytes.b64u(dana.group)), "peer": .text(dana.fp),
       "at": .int(nowS - 7_200)],
    ]
  }

  /// The chain records the demo owner signed for these Susliks: his root pinned, and the two bound to people.
  func leaves(_ change: (String, String, String, Value) -> Value) -> [Value] {
    var out = [change("askers", "root.pin", fp, [:])]
    for (i, c) in Self.cast.enumerated() {
      guard let person = c.person, let asker = c.asker else { continue }
      out.append(change("askers", "asker.peer", asker, ["person": .text(person), "root": .text(peers[i].fp)]))
    }
    return out
  }
}

extension DemoBackend {
  /// Captures: the cards that ask the owner to act besides the newcomer's (rejoin, restored, quarantined).
  public func demoRejoinCards() { account.circles.peerState.addRejoinCards(nowS: Int64(Date().timeIntervalSince1970)) }
}

extension DemoCircles {
  /// Whether [path] is one of the peer routes.
  static func isPeers(_ path: String) -> Bool { path == "api/v1/peers" || path.hasPrefix("api/v1/peers/") || path == "api/v1/asks/outgoing" }

  /// (asker, person) bound to [fp] in the demo's askers chain, unless revoked since: as desk-core's `binding`.
  func binding(_ fp: String) -> (String, String)? {
    var bound: (String, String)?
    for raw in records["askers"] ?? [] {
      guard let leaf = (try? DCBOR.decode(raw))?["leaf"], let op = leaf["op"]?.string else { continue }
      if op == "asker.peer", leaf["body"]?["root"]?.string == fp {
        bound = (leaf["obj"]?.string ?? "", leaf["body"]?["person"]?.string ?? "")
      } else if op == "asker.revoke", let b = bound, leaf["body"]?["asker"]?.string == b.0 {
        bound = nil
      }
    }
    return bound
  }

  mutating func peersRoute(_ method: String, _ path: String, body b: Value) throws -> Data {
    let p = path.split(separator: "/").map(String.init)  // api v1 peers <fp> <what>
    let nowS = Int64(day.timeIntervalSince1970)
    func list() -> Value {
      ["self": ["fp": .text(peerState.fp), "endpoint": .text(peerState.endpoint)],
       "peers": .array(peerState.peers.map { x in
         let fp = x.fp
         let bound = binding(fp)
         return ["fp": .text(fp), "endpoint": .text(x.endpoint), "verified": .bool(x.verified), "blocked": .bool(x.blocked), "paired_at": .int(x.pairedAt),
                 "group": .text(Bytes.b64u(x.group)), "hub": .bool(x.hub), "state": .text(x.state),
                 "person": bound.map { .text($0.1) } ?? .null, "asker": bound.map { .text($0.0) } ?? .null]
       })]
    }
    func index(_ fp: String) throws -> Int {
      guard let i = peerState.peers.firstIndex(where: { $0.fp == fp }) else { throw GatewayError(status: 404, message: "No Suslik with that fingerprint is paired.") }
      return i
    }
    func signed() throws {
      guard let s = b["signed"] else { throw GatewayError(status: 400, message: "The owner's approval is missing.") }
      try take(s)
    }
    switch (method, p.count) {
    case ("GET", 4) where path == "api/v1/asks/outgoing":
      return out(["asks": .array(peerState.outgoing)])
    case ("GET", 3):
      return out(list())
    case ("GET", 4) where p[3] == "cards":
      return out(["cards": .array(peerState.cards)])
    case ("POST", 6) where p[3] == "cards" && p[5] == "dismiss":
      peerState.cards.removeAll { $0["id"]?.string == p[4] }
      return out([:])
    case ("POST", 4) where p[3] == "invites":
      try signed()
      let payload: Value = ["v": 1, "endpoint": .text(peerState.endpoint), "group": .text(Bytes.b64u(Bytes.random(32))),
                            "token": .text(Bytes.b64u(Bytes.random(16))), "fp": .text(peerState.fp), "suite": .int(PeerInvite.suite)]
      return out(["code": .text(Bytes.b64u(try DCBOR.encode(payload))), "payload": payload, "expires": .int(nowS + 86_400)])
    case ("POST", 4) where p[3] == "accept":
      guard let code = b["code"]?.string, case .success(let inv) = PeerInvite.read(code) else {
        throw GatewayError(status: 400, message: "That invite is not complete.")
      }
      try signed()
      if !peerState.peers.contains(where: { $0.fp == inv.fp }) {
        peerState.peers.append(.init(root: DemoPeers.knownRoot(inv.fp), fp: inv.fp, endpoint: inv.endpoint, verified: false, pairedAt: nowS,
                                     group: (try? Bytes.unb64u(inv.group)) ?? Data(), hub: false))
      }
      return out(["peer": .text(inv.fp), "group": .text(inv.group), "verified": false])
    case ("POST", 4) where p[3] == "revocation":
      // fed-signer's "revoked, no successor" about the demo root, sealed to the device's key-agreement key
      try signed()
      let leaf = (try? Envelope.Signed(wire: b["signed"] ?? .null))?.leaves.first { $0.leaf["op"]?.string == "peer.revocation" }?.leaf
      guard let pub = leaf?["body"]?["agree_pub"]?.string, let key = try? P256.KeyAgreement.PublicKey(x963Representation: Bytes.unb64u(pub)) else {
        throw GatewayError(status: 400, message: "agree_pub is not a P-256 key.")
      }
      return out(["wrapped": .text(try DemoPeers.revocation(to: key, fp: peerState.fp, root: peerState.root, ts: nowS)), "fp": .text(peerState.fp)])
    case ("POST", 4) where p[3] == "rejoin":
      try signed()
      return out(["state": "waiting for the other owner"])
    case ("POST", 5) where p[3] == "rejoin" && p[4] == "accept":
      try signed()
      return out(["state": "active"])
    case ("GET", 5) where p[4] == "safety":
      let x = peerState.peers[try index(p[3])]
      guard let root = x.root else { throw GatewayError(status: 404, message: "Not found") }
      return out(["self": ["fp": .text(peerState.fp), "root": .text(Bytes.b64u(peerState.root))],
                  "peer": ["fp": .text(p[3]), "root": .text(Bytes.b64u(root))], "version": 1, "verified": .bool(x.verified),
                  "groups": .array(try Safety.number(peerState.root, root).map { .text($0) })])
    case ("POST", 5) where p[4] == "verify":
      let i = try index(p[3])
      try signed()
      peerState.peers[i].verified = true
      return out(["peer": .text(p[3]), "verified": true])
    case ("POST", 5) where p[4] == "bind":
      _ = try index(p[3])
      try signed()
      peerState.cards.removeAll { $0["id"]?.string == "paired-\(p[3])" }
      return out(["peer": .text(p[3]), "person": binding(p[3]).map { .text($0.1) } ?? .null])
    case ("POST", 5) where p[4] == "asks":
      _ = try index(p[3])
      guard let text = b["text"]?.string, !text.isEmpty else { throw GatewayError(status: 400, message: "The question is empty.") }
      guard let person = binding(p[3])?.1 else { throw GatewayError(status: 403, message: "That Suslik is not bound to a person.") }
      try signed()
      let id = "oa_" + Bytes.hex(Bytes.random(6))
      let sendAt = nowS + 20 * 60
      peerState.outgoing.insert(["id": .text(id), "peer": .text(p[3]), "person": .text(person), "sent_at": .int(nowS * 1000), "send_at": .int(sendAt),
                                 "state": "queued", "answered_at": .null, "text": .text(text), "lang": b["lang"] ?? .null, "answer": .null], at: 0)
      return out(["id": .text(id), "send_at": .int(sendAt), "state": "queued"])
    case ("DELETE", 4):
      let i = try index(p[3])
      try signed()
      let block = (try? Envelope.Signed(wire: b["signed"] ?? .null))?.leaves.first { $0.leaf["op"]?.string == "peer.remove" }?.leaf["body"]?["block"]?.bool ?? false
      if block { peerState.peers[i].blocked = true; peerState.peers[i].state = "closed" } else { peerState.peers.remove(at: i) }
      return out(["removed": true])
    default:
      throw GatewayError(status: 404, message: "Not found")
    }
  }
}

/// The demo's connected Susliks, for the captures to open: Dana's (verified) and Marco's (not yet).
public enum DemoPeersShown {
  public static let dana = DemoPeers.fp(DemoPeers.root(seed: 0x61))
  public static let marco = DemoPeers.fp(DemoPeers.root(seed: 0x62))
}
