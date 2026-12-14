import Foundation

/// Askers (frontdesk/PROTOCOL.md §7): the canonical ask, its WebAuthn challenge and assertion, the confirmation code.
public enum Asker {
  static let askKeys: Set<String> = ["text", "owner_only", "lang", "tz"]

  /// hex(H(dCBOR({text, owner_only, lang, tz}))), with `text` in NFC.
  public static func askSHA256(_ ask: Value) throws -> String {
    guard let o = ask.object, Set(o.keys) == askKeys, o["owner_only"]?.bool != nil, let text = o["text"]?.string,
      o["lang"]?.string != nil, o["tz"]?.string != nil
    else { throw ProtoError("an ask is exactly {text, owner_only, lang, tz}") }
    guard Array(text.precomposedStringWithCanonicalMapping.unicodeScalars) == Array(text.unicodeScalars) else {
      throw ProtoError("the question is not NFC")
    }
    return try Bytes.dhash(ask)
  }

  /// H(gate_nonce (16 bytes) ‖ ts (8 bytes, big-endian ms) ‖ ask_sha256 (32 bytes)).
  public static func challenge(gateNonce: String, ts: Int64, askSHA256: String) throws -> Data {
    let n = try Bytes.unb64u(gateNonce)
    guard n.count == 16 else { throw ProtoError("the gate's nonce is 128 bits") }
    var t = Data(count: 8)
    for i in 0..<8 { t[7 - i] = UInt8(truncatingIfNeeded: UInt64(ts) >> (8 * UInt64(i))) }
    return Bytes.sha256(n + t + (try Bytes.unhex32(askSHA256)))
  }

  /// Six digits: the first 8 bytes of H(credential SEC1 ‖ asker id ‖ the owner's 64-bit nonce), big-endian, mod 10^6.
  public static func confirmationCode(credPub: String, askerID: String, nonce: String) throws -> String {
    let nb = try Bytes.unb64u(nonce)
    guard nb.count == 8 else { throw ProtoError("the confirmation nonce is 64 bits") }
    let d = Bytes.sha256(try Bytes.unb64u(credPub) + Data(askerID.utf8) + nb)
    var n: UInt64 = 0
    for b in d.prefix(8) { n = n << 8 | UInt64(b) }
    let s = String(n % 1_000_000)
    return String(repeating: "0", count: 6 - s.count) + s
  }

  /// A credential's key hash: hex(H(SEC1)).
  public static func credentialHash(_ credPub: String) throws -> String { Bytes.hex(Bytes.sha256(try Bytes.unb64u(credPub))) }

  public enum AssertionFailure: Error, Equatable {
    case malformed, wrongType, wrongChallenge, wrongOrigin, wrongRelyingParty, notUserVerified, badSignature, tooOld
  }

  /// The asker's passkey assertion over this exact ask (§7.1 step 1): `{cred, authenticatorData, clientDataJSON,
  /// signature, gate_nonce, ts}`, checked against the credential key the `askers` chain holds. `host` is the asker
  /// host when the app knows it (origin and RP ID are then checked too); `now` and `ttl` refuse a stale one.
  public static func verifyAssertion(_ a: Value, ask: Value, credPub: String, host: String?, now: Int64, ttlMs: Int64) -> AssertionFailure? {
    guard let ad = a["authenticatorData"]?.string.flatMap({ try? Bytes.unb64u($0) }),
      let cdj = a["clientDataJSON"]?.string.flatMap({ try? Bytes.unb64u($0) }),
      let sig = a["signature"]?.string.flatMap({ try? Bytes.unb64u($0) }),
      let nonce = a["gate_nonce"]?.string, let ts = a["ts"]?.int, ad.count >= 37,
      let askHash = try? askSHA256(ask), let want = try? challenge(gateNonce: nonce, ts: ts, askSHA256: askHash),
      let client = try? JSONSerialization.jsonObject(with: cdj) as? [String: Any],
      let pub = try? Bytes.unb64u(credPub)
    else { return .malformed }
    guard client["type"] as? String == "webauthn.get" else { return .wrongType }
    guard client["challenge"] as? String == Bytes.b64u(want) else { return .wrongChallenge }
    if let host {
      guard client["origin"] as? String == "https://\(host)" else { return .wrongOrigin }
      guard ad.prefix(32) == Bytes.sha256(Data(host.utf8)) else { return .wrongRelyingParty }
    }
    let flags = ad[ad.startIndex + 32]
    guard flags & 0x01 != 0, flags & 0x04 != 0 else { return .notUserVerified }
    guard now - ts <= ttlMs else { return .tooOld }
    guard Keys.verifyDER(pub: pub, message: ad + Bytes.sha256(cdj), der: sig) else { return .badSignature }
    return nil
  }
}
