import CryptoKit
import Foundation
import Testing

@testable import CirclesCore

// feature: peers.verify
/// The safety number (docs/CIRCLES.md §10.4) against jagajaga/suslik's federation/vectors/safety.json, copied byte for
/// byte into Vectors/federation (scripts/sync-circles-vectors.sh), the same file Rust and Kotlin test against.
@Suite struct SafetyVectorTests {
  static let dir = V.dir.appending(path: "federation")

  @Test func copyIsTheServersBytes() throws {
    let source = String(decoding: try Data(contentsOf: Self.dir.appending(path: "SOURCE")), as: UTF8.self)
    var pinned: [String: String] = [:]
    for line in source.split(separator: "\n") where !line.hasPrefix("#") {
      let parts = line.split(separator: " ", omittingEmptySubsequences: true)
      pinned[String(parts[1])] = String(parts[0])
    }
    let files = try FileManager.default.contentsOfDirectory(atPath: Self.dir.path()).filter { $0.hasSuffix(".json") }
    #expect(Set(files) == Set(pinned.keys))
    #expect(pinned["safety.json"] != nil)
    for (name, sha) in pinned {
      #expect(Bytes.hex(Bytes.sha256(try Data(contentsOf: Self.dir.appending(path: name)))) == sha, "\(name) differs from the server's copy")
    }
  }

  static var cases: [Value] {
    (try? Value.parse(json: Data(contentsOf: dir.appending(path: "safety.json"))))?["cases"]?.array ?? []
  }

  @Test func everyVectorByteForByte() throws {
    #expect(Self.cases.count >= 3)
    for c in Self.cases {
      let a = V.hex(c["root_a"]!.string!), b = V.hex(c["root_b"]!.string!)
      let want = c["groups"]!.array!.map { $0.string! }
      #expect(try Safety.number(a, b) == want)
      // the same number whichever side computes it
      #expect(try Safety.number(b, a) == want)
      #expect(try Safety.fingerprint(root: a) == c["fp_a"]!.string!)
      #expect(try Safety.fingerprint(root: b) == c["fp_b"]!.string!)
    }
  }

  @Test func shape() throws {
    let n = try Safety.number(Data(repeating: 9, count: 32), Data(repeating: 8, count: 32))
    #expect(n.count == 12)
    #expect(n.allSatisfy { $0.count == 5 && $0.allSatisfy(\.isASCII) && $0.allSatisfy(\.isNumber) })
    #expect(throws: ProtoError.self) { _ = try Safety.number(Data(repeating: 1, count: 31), Data(repeating: 2, count: 32)) }
    #expect(throws: ProtoError.self) { _ = try Safety.fingerprint(root: Data(repeating: 1, count: 33)) }
  }

  /// Nothing is shown unless both roots hash to their fingerprints and our own is the pinned one.
  @Test func checkedBeforeShown() throws {
    let c = Self.cases[0]
    let a = V.hex(c["root_a"]!.string!), b = V.hex(c["root_b"]!.string!)
    let fa = c["fp_a"]!.string!, fb = c["fp_b"]!.string!
    let want = c["groups"]!.array!.map { $0.string! }
    #expect(Safety.checked(selfRoot: a, selfFP: fa, peerRoot: b, peerFP: fb, pinned: fa) == want)
    // no pin yet, or another root pinned
    #expect(Safety.checked(selfRoot: a, selfFP: fa, peerRoot: b, peerFP: fb, pinned: nil) == nil)
    #expect(Safety.checked(selfRoot: a, selfFP: fa, peerRoot: b, peerFP: fb, pinned: fb) == nil)
    // a root that is not the fingerprint's (a server swapping the peer's key)
    #expect(Safety.checked(selfRoot: a, selfFP: fa, peerRoot: Data(repeating: 3, count: 32), peerFP: fb, pinned: fa) == nil)
    #expect(Safety.checked(selfRoot: Data(repeating: 3, count: 32), selfFP: fa, peerRoot: b, peerFP: fb, pinned: fa) == nil)
    // the peer named as ourselves
    #expect(Safety.checked(selfRoot: a, selfFP: fa, peerRoot: a, peerFP: fa, pinned: fa) == nil)
  }

  @Test func safetyQR() {
    let c = Self.cases[0]
    let fa = c["fp_a"]!.string!, fb = c["fp_b"]!.string!
    #expect(Safety.qrText(fa, fb) == Safety.qrText(fb, fa))
    #expect(Safety.qrText(fa, fb) == "suslik-safety:1:\(min(fa, fb)):\(max(fa, fb))")
    #expect(Safety.matches(scanned: Safety.qrText(fb, fa), own: fa, peer: fb))
    #expect(Safety.matches(scanned: " \(Safety.qrText(fb, fa))\n", own: fa, peer: fb))
    // another pair, another version, upper case, not a safety QR
    let other = String(repeating: "a", count: 64)
    #expect(!Safety.matches(scanned: Safety.qrText(fa, other), own: fa, peer: fb))
    #expect(!Safety.matches(scanned: Safety.qrText(fa, fb).replacingOccurrences(of: ":1:", with: ":2:"), own: fa, peer: fb))
    #expect(!Safety.matches(scanned: Safety.qrText(fa, fb).uppercased(), own: fa, peer: fb))
    #expect(!Safety.matches(scanned: "https://example.org/peer#abc", own: fa, peer: fb))
    #expect(!Safety.matches(scanned: Safety.qrText(fa, fa), own: fa, peer: fa))
  }
}

// feature: peers.pair
@Suite struct PeerInviteTests {
  static let fp = String(repeating: "ab", count: 32)

  static func code(_ fields: [String: Value]) -> String { Bytes.b64u(try! DCBOR.encode(.object(fields))) }

  static var good: [String: Value] {
    ["v": 1, "endpoint": "https://fed.ember-example.org/federation/v1", "group": .text(Bytes.b64u(Data(repeating: 4, count: 32))),
     "token": .text(Bytes.b64u(Data(repeating: 5, count: 16))), "fp": .text(fp), "suite": 77]
  }

  @Test func readsAnInvite() throws {
    let code = Self.code(Self.good)
    let i = try PeerInvite.read(code).get()
    #expect(i.fp == Self.fp)
    #expect(i.host == "fed.ember-example.org")
    #expect(i.group == Bytes.b64u(Data(repeating: 4, count: 32)))
    #expect(i.code == code)
  }

  @Test func refusesAnotherSuite() {
    var f = Self.good
    f["suite"] = 1
    #expect(PeerInvite.read(Self.code(f)) == .failure(.suite))
  }

  @Test func refusesWhatIsNotAnInvite() {
    var cases: [[String: Value]] = []
    for k in Self.good.keys { var f = Self.good; f[k] = nil; cases.append(f) }
    var f = Self.good; f["extra"] = 1; cases.append(f)
    f = Self.good; f["v"] = 2; cases.append(f)
    f = Self.good; f["endpoint"] = "http://fed.ember-example.org/federation/v1"; cases.append(f)
    f = Self.good; f["group"] = .text(Bytes.b64u(Data(repeating: 4, count: 31))); cases.append(f)
    f = Self.good; f["token"] = .text(Bytes.b64u(Data(repeating: 5, count: 32))); cases.append(f)
    f = Self.good; f["fp"] = .text(Self.fp.uppercased()); cases.append(f)
    for c in cases { #expect(PeerInvite.read(Self.code(c)) == .failure(.malformed), "\(c)") }
    #expect(PeerInvite.read("not base64!") == .failure(.malformed))
    #expect(PeerInvite.read(Self.code(Self.good) + "A") == .failure(.malformed))
  }

  @Test func linksCarryTheCode() {
    let code = Self.code(Self.good)
    #expect(PeerInvite.code(in: "https://home.ember-example.org/peer#\(code)") == code)
    #expect(PeerInvite.code(in: "suslik://peer#\(code)") == code)
    #expect(PeerInvite.code(in: "suslik-exp://peer#\(code)") == code)
    #expect(PeerInvite.code(in: "  \(code)\n") == code)
    #expect(PeerInvite.code(in: "suslik://peer?c=\(code)") == code)
    #expect(PeerInvite.code(in: "suslik-exp://peer?c=\(code)") == code)
    #expect(PeerInvite.code(in: "suslik://peer?c=") == nil)
    #expect(PeerInvite.code(in: "https://home.ember-example.org/pair?code=ABCDEFGH") == nil)
    #expect(PeerInvite.code(in: "suslik://pair#\(code)") == nil)
    #expect(PeerInvite.code(in: "http://home.ember-example.org/peer#\(code)") == nil)
    #expect(PeerInvite.code(in: "https://home.ember-example.org/peer") == nil)
    #expect(PeerInvite.landing(server: "https://home.ember-example.org/", code: code)?.absoluteString == "https://home.ember-example.org/peer#\(code)")
    #expect(PeerInvite.landing(server: "demo", code: code) == nil)
  }
}

// feature: peers.revoke
/// The pre-signed revocation's wrap (docs/CIRCLES.md §10.7) against federation/vectors/revocation-wrap.json: what
/// Python's cryptography sealed, CryptoKit opens with the same key-agreement scalar.
@Suite struct RevocationVectorTests {
  static var vector: Value {
    (try? Value.parse(json: Data(contentsOf: SafetyVectorTests.dir.appending(path: "revocation-wrap.json")))) ?? .null
  }

  @Test func opensTheServersWrap() throws {
    let v = Self.vector
    #expect(v["info"]?.string == "suslik-revocation-wrap-v1")
    #expect(Revocation.info == Data(v["info"]!.string!.utf8))
    let key = try P256.KeyAgreement.PrivateKey(rawRepresentation: V.hex(v["scalar_hex"]!.string!))
    #expect(Bytes.b64u(key.publicKey.x963Representation) == v["agree_pub"]!.string!)
    #expect(v["agree_pub"]!.string!.count == 87)
    let opened = try Revocation.open(v["sealed"]!.string!, key: key)
    #expect(String(decoding: opened, as: UTF8.self) == v["plaintext"]!.string!)
  }

  @Test func onlyThisDevicesKeyOpensIt() throws {
    let other = P256.KeyAgreement.PrivateKey()
    #expect(throws: (any Error).self) { try Revocation.open(Self.vector["sealed"]!.string!, key: other) }
    // cut, or a single bit changed: refused, never half-read
    var raw = try Bytes.unb64u(Self.vector["sealed"]!.string!)
    let key = try P256.KeyAgreement.PrivateKey(rawRepresentation: V.hex(Self.vector["scalar_hex"]!.string!))
    raw[raw.count - 1] ^= 1
    #expect(throws: (any Error).self) { try Revocation.open(Bytes.b64u(raw), key: key) }
    #expect(throws: (any Error).self) { try Revocation.open(Bytes.b64u(raw.prefix(65)), key: key) }
  }

  @Test func objIsTheKeysHash() throws {
    let pub = Self.vector["agree_pub"]!.string!
    let obj = try Revocation.obj(agreePub: pub)
    #expect(obj == "revocation:" + Bytes.hex(Bytes.sha256(try Bytes.unb64u(pub))).prefix(32))
    #expect(obj.count == "revocation:".count + 32)
    #expect(throws: (any Error).self) { try Revocation.obj(agreePub: Bytes.b64u(Data(repeating: 4, count: 33))) }
  }

  @Test func theNoticeIsARevocationOfThisRoot() {
    let fp = String(repeating: "ab", count: 32)
    let notice = Data(#"{"kind":"revoked","signed":{"v":1,"kind":"revoked","root":"AAAA","fp":"\#(fp)","ts":1765000000},"sig":"c2ln"}"#.utf8)
    #expect(Revocation.isNotice(notice, fp: fp))
    #expect(Revocation.isNotice(notice, fp: nil))
    #expect(!Revocation.isNotice(notice, fp: String(repeating: "cd", count: 32)))
    #expect(!Revocation.isNotice(Data(Self.vector["plaintext"]!.string!.utf8), fp: nil))
    #expect(Revocation.noticeURL(endpoint: "https://fed.whitfield-example.net/federation/v1")?.absoluteString
      == "https://fed.whitfield-example.net/federation/v1/notice")
    #expect(Revocation.noticeURL(endpoint: "http://fed.whitfield-example.net/federation/v1") == nil)
  }
}
