import CArgon2
import CryptoKit
import Foundation

/// The recovery code and its keys (frontdesk/PROTOCOL.md §6). The code is 128 random bits typed as 26 base32
/// characters; the blob `{v, salt, nonce, ct}` lives on the server (anchor/recovery-blob.cbor), authenticated by a key
/// only the code gives, so the gateway cannot forge it.
///
///     out = Argon2id(password = the 16 code bytes, salt = blob.salt, t = 3, m = 262144 KiB, p = 1, length = 64)
///     out[0:32]  the recovery X-Wing seed (its public key is recovery_pub)
///     out[32:64] the blob key: ct = AES-256-GCM(key, nonce, dCBOR({recovery_approver, audit_seeds, pins}),
///                aad = "suslik-recovery-blob-v1")
public enum Recovery {
  public static let timeCost: UInt32 = 3
  public static let memoryKiB: UInt32 = 262_144
  static let aad = Data("suslik-recovery-blob-v1".utf8)

  public struct Derived: Sendable {
    public let recoverySeed: Data
    public let blobKey: SymmetricKey
    public var recoveryPub: String { (try? Seal.publicKey(seed: recoverySeed)) ?? "" }
  }

  /// Argon2id with the reference implementation (Vendor/argon2). Takes about a second and 256 MiB.
  public static func argon2id(password: Data, salt: Data, t: UInt32 = timeCost, mKiB: UInt32 = memoryKiB, length: Int = 64) throws -> Data {
    var out = Data(count: length)
    let rc = out.withUnsafeMutableBytes { o in
      password.withUnsafeBytes { p in
        salt.withUnsafeBytes { s in
          argon2id_hash_raw(t, mKiB, 1, p.baseAddress, password.count, s.baseAddress, salt.count, o.baseAddress, length)
        }
      }
    }
    guard rc == ARGON2_OK.rawValue else { throw ProtoError("Argon2id failed (\(rc))") }
    return out
  }

  public static func derive(code: Data, salt: Data) throws -> Derived {
    guard code.count == 16, salt.count == 16 else { throw ProtoError("a code and its salt are 128 bits each") }
    let out = try argon2id(password: code, salt: salt)
    return Derived(recoverySeed: out.prefix(32), blobKey: SymmetricKey(data: out.suffix(32)))
  }

  /// What the blob holds: the recovery approver's P-256 scalar, every audit-key seed (newest last) and the pins:
  /// `{components: hex(sha256(dCBOR(components))), recovery_pub}` (the genesis's own fingerprint would be circular: the
  /// genesis names the blob by hash).
  public struct Contents: Sendable, Equatable {
    public var recoveryApprover: String  // hex P-256 scalar
    public var auditSeeds: [String]  // hex
    public var pins: [String: String]
    public init(recoveryApprover: String, auditSeeds: [String], pins: [String: String]) {
      self.recoveryApprover = recoveryApprover
      self.auditSeeds = auditSeeds
      self.pins = pins
    }
    var value: Value {
      .object(["recovery_approver": .text(recoveryApprover), "audit_seeds": .array(auditSeeds.map { .text($0) }),
               "pins": .object(pins.mapValues { .text($0) })])
    }
  }

  /// A new blob for `contents` under the code: `{v: 1, salt, nonce, ct}`, with a fresh salt.
  public static func makeBlob(code: Data, contents: Contents, salt: Data = Bytes.random(16)) throws -> (blob: Value, derived: Derived) {
    let d = try derive(code: code, salt: salt)
    let nonce = Bytes.random(12)
    let box = try AES.GCM.seal(try DCBOR.encode(contents.value), using: d.blobKey, nonce: AES.GCM.Nonce(data: nonce), authenticating: aad)
    let blob: Value = .object(["v": 1, "salt": .text(Bytes.b64u(salt)), "nonce": .text(Bytes.b64u(nonce)),
                               "ct": .text(Bytes.b64u(box.ciphertext + box.tag))])
    return (blob, d)
  }

  /// Opens a blob with the typed code. A wrong code, or a blob the gateway changed, fails the GCM tag.
  public static func openBlob(_ blob: Value, code: Data) throws -> (Contents, Derived) {
    guard blob["v"]?.int == 1, let s = blob["salt"]?.string, let n = blob["nonce"]?.string, let c = blob["ct"]?.string else {
      throw ProtoError("a recovery blob is {v, salt, nonce, ct}")
    }
    let salt = try Bytes.unb64u(s), nonce = try Bytes.unb64u(n), ct = try Bytes.unb64u(c)
    guard nonce.count == 12, ct.count > 16 else { throw ProtoError("a bad recovery blob") }
    let d = try derive(code: code, salt: salt)
    let box = try AES.GCM.SealedBox(nonce: AES.GCM.Nonce(data: nonce), ciphertext: ct.dropLast(16), tag: ct.suffix(16))
    let plain: Data
    do { plain = try AES.GCM.open(box, using: d.blobKey, authenticating: aad) } catch { throw ProtoError("the code does not open this recovery blob") }
    let v = try DCBOR.decode(plain)
    guard let ra = v["recovery_approver"]?.string, let seeds = v["audit_seeds"]?.array?.compactMap(\.string),
      let pins = v["pins"]?.object?.compactMapValues(\.string)
    else { throw ProtoError("a bad recovery blob") }
    return (Contents(recoveryApprover: ra, auditSeeds: seeds, pins: pins), d)
  }
}
