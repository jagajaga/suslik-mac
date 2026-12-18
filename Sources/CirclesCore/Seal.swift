import CryptoKit
import Foundation

/// Sealing (frontdesk/PROTOCOL.md §6): HPKE base mode, KEM X-Wing (MLKEM768-X25519), HKDF-SHA256, AES-256-GCM;
/// info = "suslik-seal-<purpose>-v1", empty aad; the sealed value is base64url(enc ‖ ciphertext).
///
/// Private keys are 32-byte seeds: SHAKE256(seed, 96) gives ML-KEM-768's d‖z and the X25519 key, which is X-Wing's own
/// key generation, so CryptoKit's `XWingMLKEM768X25519.PrivateKey(seedRepresentation:)` takes the protocol's seed as
/// it is (the vectors pin that the public key it derives is the protocol's).
public enum Seal {
  public static let purposes: Set<String> = ["audit", "digest", "verdict", "revocation", "history", "keyring", "device"]
  static let suite = HPKE.Ciphersuite.XWingMLKEM768X25519_SHA256_AES_GCM_256
  static let encLength = 1120

  public static func privateKey(seed: Data) throws -> XWingMLKEM768X25519.PrivateKey {
    guard seed.count == 32 else { throw ProtoError("an X-Wing seed is 32 bytes") }
    return try XWingMLKEM768X25519.PrivateKey(seedRepresentation: seed, publicKey: nil)
  }

  /// mlkem_pk (1184 bytes) ‖ x25519_pk (32 bytes), base64url.
  public static func publicKey(seed: Data) throws -> String {
    Bytes.b64u(try privateKey(seed: seed).publicKey.rawRepresentation)
  }

  static func info(_ purpose: String) throws -> Data {
    guard purposes.contains(purpose) else { throw ProtoError("unknown sealing purpose") }
    return Data("suslik-seal-\(purpose)-v1".utf8)
  }

  public static func seal(to pubB64u: String, purpose: String, _ plaintext: Data) throws -> String {
    let raw = try Bytes.unb64u(pubB64u)
    guard raw.count == 1216 else { throw ProtoError("an X-Wing public key is 1216 bytes") }
    let pub = try XWingMLKEM768X25519.PublicKey(rawRepresentation: raw)
    var sender = try HPKE.Sender(recipientKey: pub, ciphersuite: suite, info: try info(purpose))
    let ct = try sender.seal(plaintext)
    return Bytes.b64u(sender.encapsulatedKey + ct)
  }

  public static func open(seed: Data, purpose: String, _ sealed: String) throws -> Data {
    try open(key: try privateKey(seed: seed), purpose: purpose, sealed)
  }

  /// Opens a seal with whichever of [seeds] (oldest first) it was made for, the newest tried first.
  public static func open(seeds: [Data], purpose: String, _ sealed: String) throws -> Data {
    for s in seeds.reversed() { if let d = try? open(seed: s, purpose: purpose, sealed) { return d } }
    throw ProtoError("no key held opens this")
  }

  public static func open(key: XWingMLKEM768X25519.PrivateKey, purpose: String, _ sealed: String) throws -> Data {
    let raw = try Bytes.unb64u(sealed)
    guard raw.count > encLength else { throw ProtoError("a sealed value is too short") }
    var r = try HPKE.Recipient(privateKey: key, ciphersuite: suite, info: try info(purpose),
                               encapsulatedKey: raw.prefix(encLength))
    return try r.open(raw.dropFirst(encLength))
  }
}
