import CryptoKit
import Foundation

/// RFC 8949 §4.2.1 deterministic CBOR of a protocol value (frontdesk/PROTOCOL.md §1): shortest integers and lengths,
/// definite lengths, map keys sorted bytewise by their own encoding, no duplicates. The decoder refuses anything the
/// encoder would not have written.
public enum DCBOR {
  public static func encode(_ v: Value) throws -> Data {
    var out = Data()
    try write(v, into: &out)
    return out
  }

  private static func head(_ major: UInt8, _ n: UInt64, into out: inout Data) {
    let m = major << 5
    switch n {
    case 0..<24: out.append(m | UInt8(n))
    case 24..<0x100: out.append(m | 24); out.append(UInt8(n))
    case 0x100..<0x10000:
      out.append(m | 25)
      withUnsafeBytes(of: UInt16(n).bigEndian) { out.append(contentsOf: $0) }
    case 0x10000..<0x1_0000_0000:
      out.append(m | 26)
      withUnsafeBytes(of: UInt32(n).bigEndian) { out.append(contentsOf: $0) }
    default:
      out.append(m | 27)
      withUnsafeBytes(of: n.bigEndian) { out.append(contentsOf: $0) }
    }
  }

  private static func write(_ v: Value, into out: inout Data) throws {
    switch v {
    case .null: out.append(0xF6)
    case .bool(let b): out.append(b ? 0xF5 : 0xF4)
    case .int(let n):
      guard abs(n) <= Value.maxInt else { throw ProtoError("integer out of range") }
      if n >= 0 { head(0, UInt64(n), into: &out) } else { head(1, UInt64(-1 - n), into: &out) }
    case .text(let s):
      let b = Data(s.utf8)
      head(3, UInt64(b.count), into: &out)
      out.append(b)
    case .array(let a):
      head(4, UInt64(a.count), into: &out)
      for x in a { try write(x, into: &out) }
    case .object(let o):
      var items: [(Data, Data)] = []
      for (k, x) in o {
        var kb = Data()
        try write(.text(k), into: &kb)
        var xb = Data()
        try write(x, into: &xb)
        items.append((kb, xb))
      }
      items.sort { $0.0.lexicographicallyPrecedes($1.0) }
      for (a, b) in zip(items, items.dropFirst()) where a.0 == b.0 { throw ProtoError("duplicate map key") }
      head(5, UInt64(items.count), into: &out)
      for (k, x) in items { out.append(k); out.append(x) }
    }
  }

  public static func decode(_ data: Data) throws -> Value {
    let b = [UInt8](data)
    var i = 0
    let v = try dec(b, &i, 0)
    guard i == b.count else { throw ProtoError("trailing bytes") }
    guard try encode(v) == data else { throw ProtoError("not deterministic CBOR") }
    return v
  }

  private static func dec(_ b: [UInt8], _ i: inout Int, _ depth: Int) throws -> Value {
    guard depth <= 64 else { throw ProtoError("nested too deep") }
    guard i < b.count else { throw ProtoError("truncated") }
    let ib = b[i]
    let major = ib >> 5, info = ib & 31
    i += 1
    if major == 7 {
      switch info {
      case 20: return .bool(false)
      case 21: return .bool(true)
      case 22: return .null
      default: throw ProtoError("unsupported simple value")
      }
    }
    var n: UInt64
    switch info {
    case 0..<24: n = UInt64(info)
    case 24...27:
      let size = 1 << Int(info - 24)
      guard i + size <= b.count else { throw ProtoError("truncated") }
      n = 0
      for k in 0..<size { n = (n << 8) | UInt64(b[i + k]) }
      i += size
    default: throw ProtoError("indefinite length")
    }
    switch major {
    case 0:
      guard n <= UInt64(Value.maxInt) else { throw ProtoError("integer out of range") }
      return .int(Int64(n))
    case 1:
      guard n < UInt64(Value.maxInt) else { throw ProtoError("integer out of range") }
      return .int(-1 - Int64(n))
    case 3:
      guard n <= UInt64(b.count - i) else { throw ProtoError("truncated") }
      guard let s = String(validating: b[i..<i + Int(n)], as: UTF8.self) else { throw ProtoError("bad UTF-8") }
      i += Int(n)
      return .text(s)
    case 4:
      guard n <= UInt64(b.count) else { throw ProtoError("truncated") }
      var out: [Value] = []
      for _ in 0..<n { out.append(try dec(b, &i, depth + 1)) }
      return .array(out)
    case 5:
      guard n <= UInt64(b.count) else { throw ProtoError("truncated") }
      var out: [String: Value] = [:]
      for _ in 0..<n {
        guard case .text(let k) = try dec(b, &i, depth + 1), out[k] == nil else { throw ProtoError("bad map key") }
        out[k] = try dec(b, &i, depth + 1)
      }
      return .object(out)
    default: throw ProtoError("byte strings and tags are not used")
    }
  }
}

// MARK: - hashes and text encodings

public enum Bytes {
  public static func sha256(_ d: Data) -> Data { Data(SHA256.hash(data: d)) }

  /// hex(H(dCBOR(v))): the hash of a signed object, a record or a content row.
  public static func dhash(_ v: Value) throws -> String { hex(sha256(try DCBOR.encode(v))) }

  public static func hex(_ d: Data) -> String { d.map { String(format: "%02x", $0) }.joined() }

  public static func unhex(_ s: String) throws -> Data {
    let u = Array(s.utf8)
    guard u.count % 2 == 0 else { throw ProtoError("not hex") }
    var out = Data(capacity: u.count / 2)
    var k = 0
    while k < u.count {
      guard let hi = nibble(u[k]), let lo = nibble(u[k + 1]) else { throw ProtoError("not hex") }
      out.append(hi << 4 | lo)
      k += 2
    }
    return out
  }

  private static func nibble(_ c: UInt8) -> UInt8? {
    switch c {
    case 0x30...0x39: c - 0x30
    case 0x61...0x66: c - 0x61 + 10
    case 0x41...0x46: c - 0x41 + 10
    default: nil
    }
  }

  /// A 32-byte hash as lowercase hex, exactly.
  public static func unhex32(_ s: String) throws -> Data {
    guard s.utf8.count == 64, s == s.lowercased() else { throw ProtoError("not a 32-byte lowercase hex hash") }
    return try unhex(s)
  }

  private static let b64chars = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_".utf8)

  public static func b64u(_ d: Data) -> String {
    d.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
      .replacingOccurrences(of: "=", with: "")
  }

  /// base64url without padding, with exactly one spelling per value (no stray bits in the last character).
  public static func unb64u(_ s: String) throws -> Data {
    guard s.utf8.allSatisfy({ b64chars.contains($0) }), s.utf8.count % 4 != 1 else { throw ProtoError("not base64url") }
    var t = s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
    t += String(repeating: "=", count: (4 - t.utf8.count % 4) % 4)
    guard let d = Data(base64Encoded: t), b64u(d) == s else { throw ProtoError("not canonical base64url") }
    return d
  }

  public static func random(_ n: Int) -> Data {
    var d = Data(count: n)
    let ok = d.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, n, $0.baseAddress!) }
    precondition(ok == errSecSuccess, "the system's random source failed")
    return d
  }

  /// A fresh 128-bit salt, base64url.
  public static func salt() -> String { b64u(random(16)) }
}
