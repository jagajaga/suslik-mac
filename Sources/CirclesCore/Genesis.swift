import CryptoKit
import Foundation

/// The genesis bundle, its fingerprint and the typed codes (frontdesk/PROTOCOL.md §4).
public enum Genesis {
  public static let keys: Set<String> = ["v", "approvers", "audit_pub", "recovery_pub", "components", "blob_sha256", "ts", "salt", "hmac"]

  /// HMAC-SHA256(enrolment secret, "suslik-genesis-v1" ‖ dCBOR(bundle without hmac)), base64url.
  public static func mac(secret: Data, bundle: Value) throws -> String {
    let body = try DCBOR.encode(bundle.removing("hmac"))
    let m = HMAC<SHA256>.authenticationCode(for: Data("suslik-genesis-v1".utf8) + body, using: SymmetricKey(data: secret))
    return Bytes.b64u(Data(m))
  }

  /// The genesis as everyone without its opening sees it (the asker page): `ts` and its `salt` replaced by
  /// C = hex(sha256(dCBOR({salt, ts}))), so it does not say when circles was set up.
  public static func committed(_ g: Value) throws -> Value {
    guard let ts = g["ts"], let salt = g["salt"] else { throw ProtoError("the genesis commits its time with a salt") }
    return g.removing("ts").removing("salt").setting("C", .text(Bytes.hex(Bytes.sha256(try DCBOR.encode(["salt": salt, "ts": ts])))))
  }

  /// hex(sha256(dCBOR(the committed genesis))): what the terminal, the app and an invite link show and pin, and the
  /// first head of every chain; never the file's hash, which keeps the time as its opening.
  public static func fingerprint(_ genesisBytes: Data) throws -> String {
    Bytes.hex(Bytes.sha256(try DCBOR.encode(try committed(try DCBOR.decode(genesisBytes)))))
  }

  /// Twenty digits in groups of five, for a person to compare on two screens.
  public static func shortFingerprint(_ fpHex: String) -> String {
    // int(fp[:20], 16) % 10^20: 80 bits, so done in two halves.
    let hex = Array(fpHex.prefix(20))
    let hi = UInt64(String(hex[0..<10]), radix: 16) ?? 0, lo = UInt64(String(hex[10..<20]), radix: 16) ?? 0
    // n = hi * 2^40 + lo; n mod 10^20, with 128-bit arithmetic
    let n = UInt128(hi) << 40 | UInt128(lo)
    let s = String(n % 100_000_000_000_000_000_000)
    let padded = String(repeating: "0", count: 20 - s.count) + s
    let chars = Array(padded)
    return stride(from: 0, to: 20, by: 5).map { String(chars[$0..<$0 + 5]) }.joined(separator: " ")
  }

  public static func check(_ g: Value) throws {
    guard let o = g.object, Set(o.keys) == keys, o["v"]?.int == 1 else { throw ProtoError("the genesis has the wrong fields") }
    guard let apps = o["approvers"]?.array, !apps.isEmpty else { throw ProtoError("the genesis names no approver") }
    let kinds = apps.compactMap { $0["kind"]?.string }
    guard kinds.count == apps.count, kinds.filter({ $0 == "recovery" }).count == 1, kinds.contains("hardware") else {
      throw ProtoError("the genesis has one recovery approver and at least one device")
    }
    var agree: Set<String> = []
    for a in apps {
      let device = a["kind"]?.string == "hardware"
      if device {
        guard let sha = Chains.isSHA(a["agree_sha256"]), agree.insert(sha).inserted else {
          throw ProtoError("each device names its own key-agreement key by its sha256")
        }
      }
      guard let ao = a.object, Set(ao.keys) == Set(["key", "pub", "kind"] + (device ? ["agree_sha256"] : [])), let pub = ao["pub"]?.string,
        try Keys.keyID(pub) == ao["key"]?.string
      else { throw ProtoError("an approver's key id does not match its key") }
      _ = try Keys.publicKey(pub)
    }
    guard let comps = o["components"]?.object else { throw ProtoError("components is a map") }
    for (name, pub) in comps {
      guard ComponentSig.components.contains(name), let p = pub.string else { throw ProtoError("unknown component \(name)") }
      _ = try Keys.publicKey(p)
    }
    for k in ["audit_pub", "recovery_pub"] {
      guard let s = o[k]?.string, try Bytes.unb64u(s).count == 1216 else { throw ProtoError("\(k) is not an X-Wing public key") }
    }
    guard o["ts"]?.int != nil, let salt = o["salt"]?.string, (try? Bytes.unb64u(salt))?.count == 16 else {
      throw ProtoError("the genesis commits its time with a 128-bit salt")
    }
  }
}

/// A 128-bit secret typed as 26 base32 characters: the enrolment secret and the recovery code.
public enum TypedCode {
  static let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567")

  public static func encode(_ secret: Data) throws -> String {
    guard secret.count == 16 else { throw ProtoError("a code is 128 bits") }
    var n = UInt128(0)
    for b in secret { n = n << 8 | UInt128(b) }
    // 130 bits: the secret shifted left by two, read as 26 groups of five
    var out = [Character]()
    for i in 0..<26 {
      let shift = 5 * (25 - i) - 2
      let v = shift >= 0 ? (n >> UInt128(shift)) & 31 : (n << UInt128(-shift)) & 31
      out.append(alphabet[Int(v)])
    }
    return String(out)
  }

  public static func decode(_ code: String) throws -> Data {
    let c = code.uppercased().filter { $0 != " " && $0 != "-" }
    guard c.count == 26 else { throw ProtoError("a code is 26 base32 characters") }
    let values = try c.map { ch in
      guard let v = alphabet.firstIndex(of: ch) else { throw ProtoError("a code is 26 base32 characters") }
      return UInt128(v)
    }
    // 130 bits do not fit: the first 25 characters are the top 125 bits, the last gives three more and two zero bits
    var n = UInt128(0)
    for v in values.prefix(25) { n = n << 5 | v }
    guard values[25] & 3 == 0 else { throw ProtoError("not a code") }
    n = n << 3 | values[25] >> 2
    var out = Data(count: 16)
    for i in 0..<16 { out[15 - i] = UInt8(truncatingIfNeeded: n >> UInt128(8 * i)) }
    return out
  }

  /// For showing: groups of four or five, easier to copy by hand. Typing ignores the spaces.
  public static func grouped(_ code: String) -> String {
    let c = Array(code)
    return stride(from: 0, to: c.count, by: 5).map { String(c[$0..<min($0 + 5, c.count)]) }.joined(separator: " ")
  }
}
