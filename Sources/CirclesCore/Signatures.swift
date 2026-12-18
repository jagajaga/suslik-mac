import CryptoKit
import Foundation

/// P-256 keys and raw signatures (frontdesk/PROTOCOL.md §2). A public key is base64url of the 65-byte SEC1
/// uncompressed point; a key id is hex(H(SEC1))[:32]; a signature is ECDSA-SHA256 as raw r‖s (64 bytes). Verifiers
/// accept high and low S.
public enum Keys {
  public static func publicKey(_ pubB64u: String) throws -> P256.Signing.PublicKey {
    let raw = try Bytes.unb64u(pubB64u)
    guard raw.count == 65, raw.first == 4 else { throw ProtoError("not an uncompressed P-256 point") }
    do { return try P256.Signing.PublicKey(x963Representation: raw) } catch { throw ProtoError("not a P-256 point") }
  }

  public static func pub(_ key: P256.Signing.PublicKey) -> String { Bytes.b64u(key.x963Representation) }

  public static func keyID(_ pubB64u: String) throws -> String {
    String(Bytes.hex(Bytes.sha256(try Bytes.unb64u(pubB64u))).prefix(32))
  }

  /// Raw r‖s over `msg` (SHA-256 inside), from any signer. Fails closed: false on anything malformed.
  public static func verify(pub: String, message: Data, signature: String) -> Bool {
    guard let sig = try? Bytes.unb64u(signature), sig.count == 64, let key = try? publicKey(pub),
      let s = try? P256.Signing.ECDSASignature(rawRepresentation: sig)
    else { return false }
    return key.isValidSignature(s, for: message)
  }

  /// DER, as WebAuthn's ES256 assertions carry it.
  public static func verifyDER(pub: Data, message: Data, der: Data) -> Bool {
    guard pub.count == 65, pub.first == 4, let key = try? P256.Signing.PublicKey(x963Representation: pub),
      let s = try? P256.Signing.ECDSASignature(derRepresentation: der)
    else { return false }
    return key.isValidSignature(s, for: message)
  }
}

/// Anything that can sign for the owner: the Secure Enclave approver key on a device, a software key in tests and the
/// demo, the recovery approver key decrypted from the blob for one use. `sign` returns raw r‖s, base64url.
public protocol ApproverSigner: Sendable {
  var pub: String { get }
  func sign(_ message: Data) async throws -> String
}

extension ApproverSigner {
  public var keyID: String { (try? Keys.keyID(pub)) ?? "" }
}

/// A software P-256 key: the recovery approver (decrypted, used, discarded), tests and the demo.
public struct SoftwareSigner: ApproverSigner {
  public let key: P256.Signing.PrivateKey
  public init(_ key: P256.Signing.PrivateKey = .init()) { self.key = key }
  public init(scalarHex: String) throws { key = try P256.Signing.PrivateKey(rawRepresentation: Bytes.unhex(scalarHex)) }
  public var pub: String { Keys.pub(key.publicKey) }
  public var scalarHex: String { Bytes.hex(key.rawRepresentation) }
  public func sign(_ message: Data) async throws -> String { signNow(message) }
  public func signNow(_ message: Data) -> String { Bytes.b64u(try! key.signature(for: message).rawRepresentation) }
}

// MARK: - component signatures (§5)

public enum ComponentSig {
  /// The components the protocol knows (proto.COMPONENTS).
  public static let components: Set<String> = [
    "desk-core", "desk-gate", "desk-export", "day-signer", "desk-llm-proxy", "draft-check", "contour-label",
    "graph-tools", "calendar-horizon", "federation", "fed-signer", "keyring",
  ]

  /// "suslik-<component>-<kind>-v1" ‖ H(dCBOR(obj)).
  public static func message(component: String, kind: String, obj: Value) throws -> Data {
    guard components.contains(component), !kind.isEmpty,
      kind.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) && $0.isASCII || $0 == "-" || $0 == "." })
    else { throw ProtoError("unknown component or kind") }
    return Data("suslik-\(component)-\(kind)-v1".utf8) + Bytes.sha256(try DCBOR.encode(obj))
  }

  public static func verify(pub: String, component: String, kind: String, obj: Value, sig: String) -> Bool {
    guard let m = try? message(component: component, kind: kind, obj: obj) else { return false }
    return Keys.verify(pub: pub, message: m, signature: sig)
  }

  /// `{obj, sig, by}` on the wire, checked against the components' keys the app pinned (from the genesis or a verified
  /// `component.add`, never from the response that carries the object).
  public static func verify(signed: Value, kind: String, components keys: [String: String]) -> Value? {
    guard let obj = signed["obj"], let sig = signed["sig"]?.string, let by = signed["by"]?.string,
      let pub = keys[by], verify(pub: pub, component: by, kind: kind, obj: obj, sig: sig), obj["v"]?.int == 1
    else { return nil }
    return obj
  }
}
