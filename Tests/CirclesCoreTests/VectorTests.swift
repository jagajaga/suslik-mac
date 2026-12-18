import CryptoKit
import Foundation
import Testing

@testable import CirclesCore

/// The server's protocol vectors (jagajaga/suslik frontdesk/vectors, copied by scripts/sync-circles-vectors.sh): the
/// Swift implementation must reproduce every byte and refuse every tampered case.
enum V {
  static let dir = Bundle.module.url(forResource: "Vectors", withExtension: nil)!

  static func data(_ name: String) -> Data { try! Data(contentsOf: dir.appending(path: name)) }
  static func load(_ name: String) -> Value { try! Value.parse(json: data(name)) }
  static func hex(_ s: String) -> Data { try! Bytes.unhex(s) }
}

@Suite struct CirclesVectorCopyTests {
  /// A copy that differs from what Vectors/SOURCE pins (the server's file's SHA-256) fails: vectors are never edited by
  /// hand here, only synced.
  @Test func copiesAreTheServersBytes() throws {
    let source = String(decoding: V.data("SOURCE"), as: UTF8.self)
    var pinned: [String: String] = [:]
    for line in source.split(separator: "\n") where !line.hasPrefix("#") {
      let parts = line.split(separator: " ", omittingEmptySubsequences: true)
      pinned[String(parts[1])] = String(parts[0])
    }
    let files = try FileManager.default.contentsOfDirectory(atPath: V.dir.path()).filter { $0.hasSuffix(".json") }
    #expect(Set(files) == Set(pinned.keys), "every server vector is pinned in SOURCE, and nothing else is in Vectors/")
    for (name, sha) in pinned {
      #expect(Bytes.hex(Bytes.sha256(V.data(name))) == sha, "\(name) differs from the server's copy")
    }
    #expect(pinned.count >= 7)
  }
}

@Suite struct DCBORVectorTests {
  @Test func encodesEveryValueByteForByte() throws {
    let v = V.load("dcbor.json")
    for case let item in v["ok"]!.array! {
      let enc = try DCBOR.encode(item["json"]!)
      #expect(Bytes.hex(enc) == item["cbor_hex"]!.string!, "\(item["json"]!)")
      #expect(try DCBOR.decode(enc) == item["json"]!)
    }
  }

  @Test func refusesWhatTheFormatRefuses() {
    let v = V.load("dcbor.json")
    for item in v["bad_json"]!.array! {
      #expect(throws: ProtoError.self, "\(item["why"]!)") { _ = try Value.parse(json: item["json"]!.string!) }
    }
    for item in v["bad_cbor"]!.array! {
      #expect(throws: ProtoError.self, "\(item["why"]!)") { _ = try DCBOR.decode(V.hex(item["cbor_hex"]!.string!)) }
    }
  }

  @Test func base64urlHasOneSpelling() throws {
    #expect(throws: ProtoError.self) { _ = try Bytes.unb64u("AB") }  // stray bits in the last character
    #expect(try Bytes.unb64u("AA") == Data([0]))
    #expect(throws: ProtoError.self) { _ = try Bytes.unb64u("AA==") }
    #expect(throws: ProtoError.self) { _ = try Bytes.unhex32(String(repeating: "A", count: 64)) }
  }
}

@Suite struct KeyVectorTests {
  @Test func publicKeysAndKeyIDs() throws {
    for k in V.load("keys.json")["keys"]!.array! {
      let s = try SoftwareSigner(scalarHex: k["priv_scalar_hex"]!.string!)
      #expect(s.pub == k["pub"]!.string!)
      #expect(try Keys.keyID(s.pub) == k["key_id"]!.string!)
    }
  }

  @Test func componentSignature() throws {
    let v = V.load("component.json")
    let msg = try ComponentSig.message(component: v["component"]!.string!, kind: v["kind"]!.string!, obj: v["obj"]!)
    #expect(Bytes.hex(msg) == v["msg_hex"]!.string!)
    #expect(ComponentSig.verify(pub: v["pub"]!.string!, component: "desk-core", kind: "card", obj: v["obj"]!, sig: v["sig"]!.string!))
    #expect(!ComponentSig.verify(pub: v["pub"]!.string!, component: "desk-gate", kind: "card", obj: v["obj"]!, sig: v["sig"]!.string!))
    #expect(!ComponentSig.verify(pub: v["pub"]!.string!, component: "desk-core", kind: "slice", obj: v["obj"]!, sig: v["sig"]!.string!))
    #expect(!ComponentSig.verify(pub: v["pub"]!.string!, component: "desk-core", kind: "card", obj: v["obj"]!.setting("state", "sent"),
                                 sig: v["sig"]!.string!))
  }

  @Test func ownSignaturesVerifyRaw() async throws {
    let s = SoftwareSigner()
    let sig = try await s.sign(Data("x".utf8))
    #expect(try Bytes.unb64u(sig).count == 64)
    #expect(Keys.verify(pub: s.pub, message: Data("x".utf8), signature: sig))
    #expect(!Keys.verify(pub: s.pub, message: Data("y".utf8), signature: sig))
  }
}

@Suite struct EnvelopeVectorTests {
  @Test func everyCase() throws {
    for c in V.load("envelope.json")["cases"]!.array! {
      let env = c["env"]!
      #expect(Bytes.hex(try Envelope.commitment(env)) == c["C_hex"]!.string!)
      #expect(Envelope.label(op: env["op"]!.string!) == Data(c["label"]!.string!.utf8))
      for l in c["leaves"]!.array! {
        let lh = try Envelope.leafHash(l["leaf"]!)
        #expect(Bytes.hex(lh) == l["leaf_hash"]!.string!)
        let root = try Envelope.root(leafHash: lh, index: Int(l["index"]!.int!), path: l["path"]!.array!.map { $0.string! })
        #expect(Bytes.hex(root) == c["root_hex"]!.string!)
        #expect(Bytes.hex(try Envelope.message(env: env, root: root)) == c["msg_hex"]!.string!)
        #expect(Envelope.verifyLeaf(env: env, leaf: l["leaf"]!, index: Int(l["index"]!.int!), path: l["path"]!.array!.map { $0.string! },
                                    sig: c["sig"]!.string!, pub: c["pub"]!.string!))
        // the asker page's form: C, never the envelope
        #expect(Envelope.verifyPageLeaf(c: c["C_hex"]!.string!, headsApprovers: env["heads"]!["approvers"]!.string!, op: env["op"]!.string!,
                                        leaf: l["leaf"]!, index: Int(l["index"]!.int!), path: l["path"]!.array!.map { $0.string! },
                                        sig: c["sig"]!.string!, pub: c["pub"]!.string!))
      }
      for t in c["tampered"]!.array! {
        var e = env, leaves = c["leaves"]!.array!
        var index0 = Int(leaves[0]["index"]!.int!)
        if let p = t["env_patch"]?.object { for (k, x) in p { e = e.setting(k, x) } }
        if let p = t["leaf0_patch"]?.object {
          var leaf = leaves[0]["leaf"]!
          for (k, x) in p { leaf = leaf.setting(k, x) }
          leaves[0] = leaves[0].setting("leaf", leaf)
        }
        if let i = t["index0"]?.int { index0 = Int(i) }
        let ok = Envelope.verifyLeaf(env: e, leaf: leaves[0]["leaf"]!, index: index0, path: leaves[0]["path"]!.array!.map { $0.string! },
                                     sig: c["sig"]!.string!, pub: c["pub"]!.string!)
        #expect(!ok, "tampered: \(t["why"]!)")
      }
    }
  }

  @Test func signsWhatVerifies() async throws {
    let s = SoftwareSigner()
    let heads = Dictionary(uniqueKeysWithValues: Envelope.chains.map { ($0, String(repeating: "ab", count: 32)) })
    let env = Envelope.make(op: "policy.set", key: s.keyID, ctr: 3, heads: heads)
    let leaves = (0..<3).map { Envelope.changeLeaf(chain: "release", op: "policy.set", obj: "tc_\($0)", baseVersion: 0, body: ["n": .int(Int64($0))]) }
    let signed = try await Envelope.sign(env: env, leaves: leaves, signer: s)
    for l in signed.leaves {
      #expect(Envelope.verifyLeaf(env: signed.env, leaf: l.leaf, index: l.index, path: l.path, sig: signed.sig, pub: s.pub))
    }
    // a leaf moved to another index, or put in another envelope, fails
    let l = signed.leaves[1]
    #expect(!Envelope.verifyLeaf(env: signed.env, leaf: l.leaf, index: 0, path: l.path, sig: signed.sig, pub: s.pub))
    #expect(!Envelope.verifyLeaf(env: env.setting("ctr", 4), leaf: l.leaf, index: l.index, path: l.path, sig: signed.sig, pub: s.pub))
    // the wire form round-trips
    #expect(try Envelope.Signed(wire: Value.parse(json: signed.wire.json)) == signed)
    // padding is random: two signings of the same leaves have different paths
    let again = try await Envelope.sign(env: env, leaves: leaves, signer: s)
    #expect(again.leaves[0].path.last != signed.leaves[0].path.last)
  }
}

@Suite struct GenesisAndChainVectorTests {
  static func records(_ v: Value) -> [String: [Data]] {
    var out: [String: [Data]] = [:]
    for r in v["records"]!.array! {
      let raw = V.hex(r["cbor_hex"]!.string!)
      let chain = try! DCBOR.decode(raw)["chain"]!.string!
      out[chain, default: []].append(raw)
    }
    return out
  }

  @Test func replaysToTheVectorsHeads() throws {
    let v = V.load("chain.json")
    let graw = V.hex(v["genesis_hex"]!.string!)
    let g = try DCBOR.decode(graw)
    // the fingerprint hashes the committed genesis (ts and salt inside C), never the file
    #expect(Bytes.hex(try DCBOR.encode(try Genesis.committed(g))) == v["genesis_committed_hex"]!.string!)
    #expect(try Genesis.fingerprint(graw) == v["fingerprint"]!.string!)
    #expect(try Genesis.fingerprint(graw) != Bytes.hex(Bytes.sha256(graw)))
    #expect(Genesis.shortFingerprint(v["fingerprint"]!.string!) == v["short_fingerprint"]!.string!)
    #expect(try Genesis.mac(secret: V.hex(v["enrol_secret_hex"]!.string!), bundle: g) == g["hmac"]!.string!)
    #expect(try Genesis.mac(secret: Data(repeating: 0, count: 16), bundle: g) != g["hmac"]!.string!)
    let st = try Chains.verify(genesis: graw, records: Self.records(v), pinned: v["fingerprint"]!.string!)
    #expect(st.heads == v["heads"]!.object!.mapValues { $0.string! })
    #expect(Set(st.validKeys.keys) == Set(v["valid_keys"]!.array!.map { $0.string! }))
    // each head hashes the record's committed form (no time or counter), never its bytes
    for r in v["records"]!.array! {
      let rec = try DCBOR.decode(V.hex(r["cbor_hex"]!.string!))
      #expect(Bytes.hex(try DCBOR.encode(try Chains.committed(rec))) == r["committed_hex"]!.string!, "\(r["name"]!.string!)")
      #expect(try Chains.recordHash(rec) == r["hash"]!.string!)
      #expect(Bytes.hex(Bytes.sha256(V.hex(r["cbor_hex"]!.string!))) != r["hash"]!.string!)
    }
  }

  /// The genesis commits its time with a 128-bit salt: one without it, or with a short one, is refused.
  @Test func aGenesisWithoutItsSaltIsRefused() throws {
    let g = try DCBOR.decode(V.hex(V.load("chain.json")["genesis_hex"]!.string!))
    try Genesis.check(g)
    #expect(throws: ProtoError.self) { try Genesis.check(g.removing("salt")) }
    #expect(throws: ProtoError.self) { try Genesis.check(g.setting("salt", .text(Bytes.b64u(Data(count: 8))))) }
  }

  @Test func refusesAnotherGenesisATamperedRecordAndAGap() throws {
    let v = V.load("chain.json")
    let graw = V.hex(v["genesis_hex"]!.string!)
    let recs = Self.records(v), pin = v["fingerprint"]!.string!
    #expect(throws: Chains.Failure.self) { _ = try Chains.verify(genesis: graw, records: recs, pinned: String(repeating: "0", count: 64)) }
    // the release record without the approver.add before it: signed by a key the chain does not know
    #expect(throws: Chains.Failure.self) { _ = try Chains.verify(genesis: graw, records: ["release": recs["release"]!], pinned: pin) }
    // one byte of a signature changed
    var bad = recs
    var raw = try DCBOR.decode(bad["release"]![0])
    let sig = try Bytes.unb64u(raw["sig"]!.string!)
    var flipped = sig
    flipped[0] ^= 1
    raw = raw.setting("sig", .text(Bytes.b64u(flipped)))
    bad["release"] = [try DCBOR.encode(raw)]
    #expect(throws: Chains.Failure.self) { _ = try Chains.verify(genesis: graw, records: bad, pinned: pin) }
    // a record replayed twice: wrong position, then wrong prev
    var twice = recs
    twice["release"] = recs["release"]! + recs["release"]!
    #expect(throws: Chains.Failure.self) { _ = try Chains.verify(genesis: graw, records: twice, pinned: pin) }
  }

  @Test func marksCatchARollback() throws {
    let v = V.load("chain.json")
    let graw = V.hex(v["genesis_hex"]!.string!)
    let pin = v["fingerprint"]!.string!
    let st = try Chains.verify(genesis: graw, records: Self.records(v), pinned: pin)
    let seen = Chains.seen(st)
    #expect(Chains.check(st, against: seen) == .ok)
    var recs = Self.records(v)
    recs["release"] = []
    let rolled = try Chains.verify(genesis: graw, records: recs, pinned: pin)
    #expect(Chains.check(rolled, against: seen) == .behind(chain: "release"))
  }

  @Test func typedCodes() throws {
    let a = V.load("asker.json")["typed_code"]!
    let secret = V.hex(a["secret_hex"]!.string!)
    #expect(try TypedCode.encode(secret) == a["code"]!.string!)
    #expect(try TypedCode.decode(a["code"]!.string!) == secret)
    #expect(try TypedCode.decode(TypedCode.grouped(a["code"]!.string!).lowercased()) == secret)
    for _ in 0..<50 {
      let r = Bytes.random(16)
      #expect(try TypedCode.decode(TypedCode.encode(r)) == r)
    }
    #expect(throws: ProtoError.self) { _ = try TypedCode.decode("STOAWITS6OCG5XWX5DFOQRVLLB") }  // the last two bits are not zero
    #expect(throws: ProtoError.self) { _ = try TypedCode.decode("STOAWITS6OCG5XWX5DFOQRVLL") }
  }
}

@Suite struct SealVectorTests {
  @Test func opensTheServersSealWithTheSeedAsTheProtocolDerivesIt() throws {
    let v = V.load("seal.json")
    let seed = V.hex(v["seed_hex"]!.string!)
    #expect(try Seal.publicKey(seed: seed) == v["pub"]!.string!, "CryptoKit's X-Wing seed is the protocol's seed")
    let plain = try Seal.open(seed: seed, purpose: v["purpose"]!.string!, v["sealed"]!.string!)
    #expect(String(decoding: plain, as: UTF8.self) == v["plaintext"]!.string!)
    #expect(throws: (any Error).self) { _ = try Seal.open(seed: seed, purpose: "digest", v["sealed"]!.string!) }
  }

  @Test func sealsWhatTheSeedOpens() throws {
    let seed = Bytes.random(32)
    let sealed = try Seal.seal(to: Seal.publicKey(seed: seed), purpose: "revocation", Data("stop".utf8))
    #expect(try Seal.open(seed: seed, purpose: "revocation", sealed) == Data("stop".utf8))
    #expect(throws: (any Error).self) { _ = try Seal.open(seed: Bytes.random(32), purpose: "revocation", sealed) }
  }
}

@Suite struct AskerVectorTests {
  @Test func theAskTheChallengeAndTheCode() throws {
    let v = V.load("asker.json")
    let ask = v["ask"]!
    #expect(Bytes.hex(try DCBOR.encode(ask)) == v["ask_cbor_hex"]!.string!)
    #expect(try Asker.askSHA256(ask) == v["ask_sha256"]!.string!)
    let w = v["webauthn"]!
    #expect(Bytes.b64u(try Asker.challenge(gateNonce: w["gate_nonce"]!.string!, ts: w["ts"]!.int!, askSHA256: v["ask_sha256"]!.string!))
            == w["challenge_b64u"]!.string!)
    let c = v["confirm"]!
    #expect(try Asker.credentialHash(c["cred_pub"]!.string!) == c["cred_hash"]!.string!)
    #expect(try Asker.confirmationCode(credPub: c["cred_pub"]!.string!, askerID: c["asker"]!.string!, nonce: c["nonce"]!.string!)
            == c["code"]!.string!)
    #expect(throws: ProtoError.self) { _ = try Asker.askSHA256(ask.setting("text", .text("Cafe\u{301}"))) }
    #expect(throws: ProtoError.self) { _ = try Asker.askSHA256(ask.setting("extra", 1)) }
  }

  /// A passkey assertion made the way a browser makes one, checked; then every field that a gate could change.
  @Test func assertions() throws {
    let v = V.load("asker.json")
    let ask = v["ask"]!
    let host = "ask.example.org"
    let cred = P256.Signing.PrivateKey()
    let credPub = Bytes.b64u(cred.publicKey.x963Representation)
    let nonce = Bytes.b64u(Bytes.random(16)), ts: Int64 = 1_765_700_000_000
    func assertion(ask: Value, type: String = "webauthn.get", flags: UInt8 = 0x05, origin: String = "https://ask.example.org") throws -> Value {
      let ch = try Asker.challenge(gateNonce: nonce, ts: ts, askSHA256: Asker.askSHA256(ask))
      let cdj = Data(#"{"type":"\#(type)","challenge":"\#(Bytes.b64u(ch))","origin":"\#(origin)","crossOrigin":false}"#.utf8)
      let ad = Bytes.sha256(Data(host.utf8)) + Data([flags, 0, 0, 0, 1])
      let sig = try cred.signature(for: ad + Bytes.sha256(cdj)).derRepresentation
      return ["cred": "c1", "authenticatorData": .text(Bytes.b64u(ad)), "clientDataJSON": .text(Bytes.b64u(cdj)),
              "signature": .text(Bytes.b64u(sig)), "gate_nonce": .text(nonce), "ts": .int(ts)]
    }
    let ttl: Int64 = 7 * 86_400_000
    let a = try assertion(ask: ask)
    #expect(Asker.verifyAssertion(a, ask: ask, credPub: credPub, host: host, now: ts + 1000, ttlMs: ttl) == nil)
    #expect(Asker.verifyAssertion(a, ask: ask.setting("owner_only", true), credPub: credPub, host: host, now: ts, ttlMs: ttl) == .wrongChallenge)
    #expect(Asker.verifyAssertion(a, ask: ask.setting("text", "Is Alex free on the 10th?"), credPub: credPub, host: host, now: ts, ttlMs: ttl)
            == .wrongChallenge)
    #expect(Asker.verifyAssertion(a, ask: ask, credPub: Bytes.b64u(P256.Signing.PrivateKey().publicKey.x963Representation), host: host,
                                  now: ts, ttlMs: ttl) == .badSignature)
    #expect(Asker.verifyAssertion(a, ask: ask, credPub: credPub, host: "other.example.org", now: ts, ttlMs: ttl) == .wrongOrigin)
    #expect(Asker.verifyAssertion(a, ask: ask, credPub: credPub, host: host, now: ts + ttl + 1, ttlMs: ttl) == .tooOld)
    #expect(Asker.verifyAssertion(try assertion(ask: ask, flags: 0x01), ask: ask, credPub: credPub, host: host, now: ts, ttlMs: ttl)
            == .notUserVerified)
    #expect(Asker.verifyAssertion(try assertion(ask: ask, type: "webauthn.create"), ask: ask, credPub: credPub, host: host, now: ts, ttlMs: ttl)
            == .wrongType)
  }
}

@Suite(.serialized) struct RecoveryVectorTests {
  /// Vectors/app/recovery.json is made by scripts/circles_recovery_vector.py with the reference Argon2 (argon2-cffi).
  @Test func argon2idAndTheBlob() throws {
    let v = V.load("app/recovery.json")
    let code = V.hex(v["code_hex"]!.string!)
    let blob = v["blob"]!
    let out = try Recovery.argon2id(password: code, salt: Bytes.unb64u(blob["salt"]!.string!))
    #expect(Bytes.hex(out) == v["argon2id_hex"]!.string!)
    let (contents, derived) = try Recovery.openBlob(blob, code: code)
    #expect(derived.recoveryPub == v["recovery_pub"]!.string!)
    #expect(contents.recoveryApprover == v["contents"]!["recovery_approver"]!.string!)
    #expect(contents.auditSeeds == v["contents"]!["audit_seeds"]!.array!.map { $0.string! })
    #expect(contents.pins == v["contents"]!["pins"]!.object!.mapValues { $0.string! })
    #expect(contents.pins["recovery_pub"] == derived.recoveryPub)
    var wrong = code
    wrong[0] ^= 1
    #expect(throws: ProtoError.self) { _ = try Recovery.openBlob(blob, code: wrong) }
    var forged = try Bytes.unb64u(blob["ct"]!.string!)
    forged[3] ^= 1
    #expect(throws: ProtoError.self) { _ = try Recovery.openBlob(blob.setting("ct", .text(Bytes.b64u(forged))), code: code) }
  }

  @Test func makesABlobItOpens() throws {
    let code = Bytes.random(16)
    let c = Recovery.Contents(recoveryApprover: SoftwareSigner().scalarHex, auditSeeds: [Bytes.hex(Bytes.random(32))], pins: ["components": "ab"])
    let (blob, d) = try Recovery.makeBlob(code: code, contents: c)
    let (back, d2) = try Recovery.openBlob(blob, code: code)
    #expect(back == c)
    #expect(d.recoveryPub == d2.recoveryPub)
  }
}

@Suite struct LocalWordsTests {
  /// The words compiled into the app are the vectors' words.json, byte for byte (scripts/sync-circles-vectors.sh writes both).
  @Test func compiledWordsAreTheVectors() {
    #expect(LocalWordsData.json + "\n" == String(decoding: V.data("words.json"), as: UTF8.self))
  }

  @Test func codesAndPlaceholders() {
    let w = LocalWords(lang: "en")
    #expect(w.intent("availability") == "When I'm free")
    #expect(w.intent("no_such_intent") == w("intent.other"))
    #expect(w.reason("no_such_reason", person: "Dana") == w("ready.no_draft"))
    #expect(w.risk("no_such_risk", [:], n: 1) == nil)
    #expect(w("risk.union", ["person": "Dana", "from": "3 Mar", "to": "9 Mar"]) == "Dana would know you are away 3 Mar–9 Mar")
    #expect(LocalWords(lang: "xx").lang == "en")
    #expect(LocalWords(lang: "ru")("intent.availability") != w("intent.availability"))
  }

  /// A card held while its asker is suspended reads its own words, as a probe hold does: never reason.other.
  @Test func aSuspendedCardSaysSo() {
    for lang in ["en", "ru"] {
      let w = LocalWords(lang: lang)
      #expect(w.ready("suspended", person: "Dana") == w("ready.suspended", ["person": "Dana"]) && !w.ready("suspended", person: "Dana").contains("{"))
      #expect(w.reason("suspended", person: "Dana") == w("reason.suspended", ["person": "Dana"]))
      #expect(w.ready("suspended", person: "Dana") != w("reason.other", ["person": "Dana"]))
    }
  }

  /// The day signer's warning says no count, whatever the card's: both of its days, in either language.
  @Test func theWarningSaysItsDaysAndNoCount() throws {
    for lang in ["en", "ru"] {
      let line = try #require(LocalWords(lang: lang).risk("blocking_run", ["from": "Tue 12 Jan", "to": "Wed 13 Jan"], n: 2))
      #expect(line == LocalWords(lang: lang)("risk.blocking_run", ["from": "Tue 12 Jan", "to": "Wed 13 Jan"]))
      #expect(line.hasSuffix("Tue 12 Jan–Wed 13 Jan") && !line.contains("{"))
    }
  }

  /// A question past the last day of the calendar fetch says so, never reason.other.
  @Test func aDayBeyondTheCalendarSaysSo() {
    for lang in ["en", "ru"] {
      let w = LocalWords(lang: lang)
      #expect(w.reason("beyond_calendar", person: "Dana") == w("reason.beyond_calendar") && w("reason.beyond_calendar") != w("reason.other", ["person": "Dana"]))
      #expect(!w("reason.beyond_calendar").isEmpty)
    }
  }

  /// A counted risk word ("risk.<code>#<form>") reads its plural form for the risk's count, in the words' language.
  @Test func aCountedRiskReadsItsPluralForm() throws {
    let en = LocalWords(lang: "en"), ru = LocalWords(lang: "ru")
    let args = ["person": "Dana", "from": "3 Mar", "to": "9 Mar"]
    for (n, form) in [(1, "one"), (2, "other"), (5, "other")] {
      #expect(en.risk("told_changed", args, n: n) == en("risk.told_changed#\(form)", args).replacingOccurrences(of: "{n}", with: String(n)))
    }
    for (n, form) in [(1, "one"), (3, "few"), (5, "many"), (21, "one")] {
      let line = try #require(ru.risk("told_changed", args, n: n))
      #expect(line == ru("risk.told_changed#\(form)", args).replacingOccurrences(of: "{n}", with: String(n)) && !line.contains("{"))
    }
  }
}

@Suite struct CanonicalBodyTests {
  /// Every canonical form the server makes passes the app's check and hashes to the vectors' body_sha256
  /// (dhash({text})); every input the server refuses for a character class the app checks is refused here too.
  @Test func passesAndRefusals() throws {
    let v = V.load("canonical.json")
    for p in v["passes"]!.array! {
      let out = p["out"]!.string!
      #expect(BodyCheck.refusal(out) == nil, "\(p["why"]!)")
      #expect(try Bytes.dhash(["text": .text(out)]) == p["body_sha256"]!.string!)
    }
    let mine: Set<String> = ["format", "bidi", "tag", "variation_selector", "private_use", "control", "default_ignorable", "empty"]
    var checked = 0
    for r in v["refusals"]!.array! where mine.contains(r["code"]!.string!) {
      let got = BodyCheck.refusal(r["in"]!.string!)
      #expect(got != nil, "\(r["code"]!) \(r["char"]!)")
      checked += 1
    }
    #expect(checked >= 10)
    // the raw inputs of the passes that the server changed are not canonical as they are
    #expect(BodyCheck.refusal("  Hello,\tworld!  ") != nil)
    #expect(BodyCheck.refusal("Cafe\u{301} at 9") != nil)
  }

  /// What he types becomes the server's own form, byte for byte, for every text the server lets through; and no text it
  /// refuses for a character becomes one that passes.
  @Test func theFormIsTheServers() throws {
    let v = V.load("canonical.json"), passes = v["passes"]!.array!
    #expect(passes.count >= 30)
    for p in passes {
      let got = BodyForm.of(p["in"]!.string!), out = p["out"]!.string!
      #expect(Array(got.unicodeScalars) == Array(out.unicodeScalars), "\(p["why"]!)")
      #expect(try Bytes.dhash(["text": .text(got)]) == p["body_sha256"]!.string!)
    }
    for r in v["refusals"]!.array! where ["format", "bidi", "tag", "variation_selector", "private_use", "control", "default_ignorable"].contains(r["code"]!.string!) {
      #expect(BodyCheck.refusal(BodyForm.of(r["in"]!.string!)) != nil, "\(r["char"]!)")
    }
    for (text, form) in [("See you then.\n", "See you then."), ("See  you", "See you"), ("Cafe\u{301}", "Caf\u{e9}"), ("a\r\nb", "a\nb"),
                         ("a \n b", "a\nb"), ("a\r\n\r\n\r\nb", "a\n\nb"), (" \n", "")] {
      #expect(Array(BodyForm.of(text).unicodeScalars) == Array(form.unicodeScalars), "\(text.debugDescription)")
    }
  }
}

/// The digest's groups (digest_groups.json): every ready_reason in the one group desk-core counts it in, a new one in
/// review; the Asks row groups by this table.
@Suite struct DigestGroupsTests {
  @Test func everyReasonIsInTheServersGroup() {
    let v = V.load("digest_groups.json")
    #expect(v["groups"]?.array?.compactMap(\.string) == DigestGroups.groups)
    let want = (v["reasons"]?.object ?? [:]).compactMapValues(\.string)
    #expect(!want.isEmpty && DigestGroups.reasons == want)
    for (reason, group) in want { #expect(DigestGroups.group(reason) == group, "\(reason)") }
    #expect(DigestGroups.group("a_reason_from_tomorrow") == "review")
  }
}
