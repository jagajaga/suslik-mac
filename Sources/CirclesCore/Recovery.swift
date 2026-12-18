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

  /// What the blob holds: the recovery approver's P-256 scalar, every audit-key seed (newest last) and the pins
  /// ([pins]).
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

  /// The pins a blob carries (PROTOCOL.md §14): `{components: hex(H(dCBOR(genesis.components))), recovery_pub, genesis}`,
  /// where `genesis` is hex(H(dCBOR(the bundle without blob_sha256 and hmac))): it covers the approvers, the audit key,
  /// the time and the salt. The fingerprint itself would be circular (the bundle names the blob by hash, and the hmac
  /// covers that name), so those two are left out.
  public static func pins(genesis bundle: Value, recoveryPub: String) throws -> [String: String] {
    guard var o = bundle.object, let components = o["components"] else { throw ProtoError("a genesis has components") }
    o["blob_sha256"] = nil
    o["hmac"] = nil
    return ["components": Bytes.hex(Bytes.sha256(try DCBOR.encode(components))), "recovery_pub": recoveryPub,
            "genesis": Bytes.hex(Bytes.sha256(try DCBOR.encode(.object(o))))]
  }

  /// Whether a blob this device opened belongs to the chains a server sent (spec §8.2 "Recovery"), before anything of
  /// theirs is trusted: the pins are the ones of [st]'s genesis and of the recovery key in force (the genesis's, or
  /// the one a signed rotation that took effect put in its place), that record names these very blob bytes, the code
  /// derives that recovery key, and the blob's recovery approver is the one in force.
  public static func fits(_ c: Contents, _ d: Derived, blobSHA256: String, state st: Chains.State, now: Int64) -> Bool {
    let turn = st.rotations.last { !$0.cancelled && $0.effectiveMs <= now }
    let record = turn.flatMap { t in st.records["approvers"]?.first { $0.seq == t.seq } }
    let named = turn == nil ? st.genesis["blob_sha256"]?.string : record?.body["blob_sha256"]?.string
    let approver = turn?.newKey ?? st.genesis["approvers"]?.array?.first { $0["kind"]?.string == "recovery" }?["key"]?.string
    guard pinsFit(c.pins, derived: d.recoveryPub, state: st, now: now), named == blobSHA256, let approver, let rk = try? SoftwareSigner(scalarHex: c.recoveryApprover)
    else { return false }
    return rk.keyID == approver
  }

  /// The pins alone: exactly the three of [st]'s genesis and the recovery key in force at [now], which the code derives
  /// too (Vectors/app/app-signing.json "recovery").
  static func pinsFit(_ have: [String: String], derived: String, state st: Chains.State, now: Int64) -> Bool {
    let recoveryPub = st.effectiveRecoveryPub(now: now)
    return (try? pins(genesis: st.genesis, recoveryPub: recoveryPub)) == have && derived == recoveryPub
  }

  /// A new blob for `contents` under the code: `{v: 1, salt, nonce, ct}`, with a fresh salt.
  public static func makeBlob(code: Data, contents: Contents, salt: Data = Bytes.random(16)) throws -> (blob: Value, derived: Derived) {
    let d = try derive(code: code, salt: salt)
    return (try makeBlob(d, contents: contents, salt: salt), d)
  }

  /// The same, under what the code and [salt] gave before.
  public static func makeBlob(_ d: Derived, contents: Contents, salt: Data) throws -> Value {
    let nonce = Bytes.random(12)
    let box = try AES.GCM.seal(try DCBOR.encode(contents.value), using: d.blobKey, nonce: AES.GCM.Nonce(data: nonce), authenticating: aad)
    return .object(["v": 1, "salt": .text(Bytes.b64u(salt)), "nonce": .text(Bytes.b64u(nonce)),
                    "ct": .text(Bytes.b64u(box.ciphertext + box.tag))])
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
