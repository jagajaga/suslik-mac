import Foundation

/// A value of the protocol's JSON subset (frontdesk/PROTOCOL.md §1): objects with text keys, arrays, text, integers
/// with |n| < 2^53, booleans and null. No floats, no byte strings. Everything signed or hashed is one of these.
public indirect enum Value: Hashable, Sendable {
  case null
  case bool(Bool)
  case int(Int64)
  case text(String)
  case array([Value])
  case object([String: Value])

  public static let maxInt: Int64 = (1 << 53) - 1

  public subscript(_ key: String) -> Value? {
    if case .object(let o) = self { return o[key] }
    return nil
  }

  public var string: String? { if case .text(let s) = self { return s }; return nil }
  public var int: Int64? { if case .int(let n) = self { return n }; return nil }
  public var bool: Bool? { if case .bool(let b) = self { return b }; return nil }
  public var array: [Value]? { if case .array(let a) = self { return a }; return nil }
  public var object: [String: Value]? { if case .object(let o) = self { return o }; return nil }
  public var isNull: Bool { if case .null = self { return true }; return false }

  /// The object without `key` (a field that is not under a signature, such as the genesis's `hmac`).
  public func removing(_ key: String) -> Value {
    guard var o = object else { return self }
    o[key] = nil
    return .object(o)
  }

  public func setting(_ key: String, _ v: Value) -> Value {
    guard var o = object else { return self }
    o[key] = v
    return .object(o)
  }
}

extension Value: ExpressibleByStringLiteral, ExpressibleByIntegerLiteral, ExpressibleByBooleanLiteral,
  ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral, ExpressibleByNilLiteral
{
  public init(stringLiteral s: String) { self = .text(s) }
  public init(integerLiteral n: Int64) { self = .int(n) }
  public init(booleanLiteral b: Bool) { self = .bool(b) }
  public init(arrayLiteral a: Value...) { self = .array(a) }
  public init(dictionaryLiteral d: (String, Value)...) { self = .object(Dictionary(d, uniquingKeysWith: { $1 })) }
  public init(nilLiteral: ()) { self = .null }
}

// MARK: - strict JSON

extension Value {
  /// Parses JSON into the subset, refusing what the protocol refuses: floats and exponents, integers past 2^53,
  /// duplicate keys, and trailing bytes. (Foundation's parsers take a duplicate key's last value silently.)
  public static func parse(json: Data) throws -> Value {
    var p = JSONReader(bytes: Array(json))
    p.skipSpace()
    let v = try p.value(depth: 0)
    p.skipSpace()
    guard p.i == p.bytes.count else { throw ProtoError("trailing bytes after the JSON value") }
    return v
  }

  public static func parse(json: String) throws -> Value { try parse(json: Data(json.utf8)) }

  /// Compact JSON with sorted keys (the wire form; signatures are over dCBOR, never over this text).
  public var json: String {
    var out = ""
    write(into: &out)
    return out
  }

  public var jsonData: Data { Data(json.utf8) }

  private func write(into out: inout String) {
    switch self {
    case .null: out += "null"
    case .bool(let b): out += b ? "true" : "false"
    case .int(let n): out += String(n)
    case .text(let s): Value.quote(s, into: &out)
    case .array(let a):
      out += "["
      for (i, x) in a.enumerated() {
        if i > 0 { out += "," }
        x.write(into: &out)
      }
      out += "]"
    case .object(let o):
      out += "{"
      for (i, k) in o.keys.sorted().enumerated() {
        if i > 0 { out += "," }
        Value.quote(k, into: &out)
        out += ":"
        o[k]!.write(into: &out)
      }
      out += "}"
    }
  }

  private static func quote(_ s: String, into out: inout String) {
    out += "\""
    for u in s.unicodeScalars {
      switch u {
      case "\"": out += "\\\""
      case "\\": out += "\\\\"
      case "\n": out += "\\n"
      case "\r": out += "\\r"
      case "\t": out += "\\t"
      default:
        if u.value < 0x20 {
          out += String(format: "\\u%04x", u.value)
        } else {
          out.unicodeScalars.append(u)
        }
      }
    }
    out += "\""
  }
}

private struct JSONReader {
  let bytes: [UInt8]
  var i = 0

  init(bytes: [UInt8]) { self.bytes = bytes }

  mutating func skipSpace() {
    while i < bytes.count, [0x20, 0x09, 0x0A, 0x0D].contains(bytes[i]) { i += 1 }
  }

  mutating func value(depth: Int) throws -> Value {
    guard depth < 64 else { throw ProtoError("nested too deep") }
    guard i < bytes.count else { throw ProtoError("truncated JSON") }
    switch bytes[i] {
    case UInt8(ascii: "n"): try literal("null"); return .null
    case UInt8(ascii: "t"): try literal("true"); return .bool(true)
    case UInt8(ascii: "f"): try literal("false"); return .bool(false)
    case UInt8(ascii: "\""): return .text(try string())
    case UInt8(ascii: "["):
      i += 1
      var out: [Value] = []
      skipSpace()
      if i < bytes.count, bytes[i] == UInt8(ascii: "]") { i += 1; return .array(out) }
      while true {
        skipSpace()
        out.append(try value(depth: depth + 1))
        skipSpace()
        guard i < bytes.count else { throw ProtoError("truncated JSON") }
        if bytes[i] == UInt8(ascii: ",") { i += 1; continue }
        if bytes[i] == UInt8(ascii: "]") { i += 1; return .array(out) }
        throw ProtoError("bad JSON array")
      }
    case UInt8(ascii: "{"):
      i += 1
      var out: [String: Value] = [:]
      skipSpace()
      if i < bytes.count, bytes[i] == UInt8(ascii: "}") { i += 1; return .object(out) }
      while true {
        skipSpace()
        guard i < bytes.count, bytes[i] == UInt8(ascii: "\"") else { throw ProtoError("bad JSON object key") }
        let k = try string()
        skipSpace()
        guard i < bytes.count, bytes[i] == UInt8(ascii: ":") else { throw ProtoError("bad JSON object") }
        i += 1
        skipSpace()
        let v = try value(depth: depth + 1)
        guard out[k] == nil else { throw ProtoError("duplicate key in JSON") }
        out[k] = v
        skipSpace()
        guard i < bytes.count else { throw ProtoError("truncated JSON") }
        if bytes[i] == UInt8(ascii: ",") { i += 1; continue }
        if bytes[i] == UInt8(ascii: "}") { i += 1; return .object(out) }
        throw ProtoError("bad JSON object")
      }
    default:
      return .int(try number())
    }
  }

  mutating func literal(_ s: String) throws {
    let b = Array(s.utf8)
    guard i + b.count <= bytes.count, Array(bytes[i..<i + b.count]) == b else { throw ProtoError("bad JSON literal") }
    i += b.count
  }

  mutating func number() throws -> Int64 {
    let start = i
    if i < bytes.count, bytes[i] == UInt8(ascii: "-") { i += 1 }
    let digits = i
    while i < bytes.count, (0x30...0x39).contains(bytes[i]) { i += 1 }
    guard i > digits else { throw ProtoError("bad JSON value") }
    if i - digits > 1, bytes[digits] == 0x30 { throw ProtoError("a leading zero") }
    if i < bytes.count, [UInt8(ascii: "."), UInt8(ascii: "e"), UInt8(ascii: "E")].contains(bytes[i]) {
      throw ProtoError("floats are not part of the format")
    }
    guard i - digits <= 16, let n = Int64(String(decoding: bytes[start..<i], as: UTF8.self)),
      abs(n) <= Value.maxInt
    else { throw ProtoError("an integer out of range") }
    return n
  }

  mutating func string() throws -> String {
    i += 1  // the opening quote
    var out = [UInt8]()
    while true {
      guard i < bytes.count else { throw ProtoError("truncated JSON text") }
      let c = bytes[i]
      i += 1
      if c == UInt8(ascii: "\"") { break }
      if c < 0x20 { throw ProtoError("a control character in JSON text") }
      if c != UInt8(ascii: "\\") { out.append(c); continue }
      guard i < bytes.count else { throw ProtoError("truncated JSON text") }
      let e = bytes[i]
      i += 1
      switch e {
      case UInt8(ascii: "\""): out.append(0x22)
      case UInt8(ascii: "\\"): out.append(0x5C)
      case UInt8(ascii: "/"): out.append(0x2F)
      case UInt8(ascii: "b"): out.append(0x08)
      case UInt8(ascii: "f"): out.append(0x0C)
      case UInt8(ascii: "n"): out.append(0x0A)
      case UInt8(ascii: "r"): out.append(0x0D)
      case UInt8(ascii: "t"): out.append(0x09)
      case UInt8(ascii: "u"):
        var u = try hex4()
        if (0xD800...0xDBFF).contains(u) {
          guard i + 1 < bytes.count, bytes[i] == UInt8(ascii: "\\"), bytes[i + 1] == UInt8(ascii: "u") else {
            throw ProtoError("a lone surrogate in JSON text")
          }
          i += 2
          let lo = try hex4()
          guard (0xDC00...0xDFFF).contains(lo) else { throw ProtoError("a lone surrogate in JSON text") }
          u = 0x10000 + ((u - 0xD800) << 10) + (lo - 0xDC00)
        } else if (0xDC00...0xDFFF).contains(u) {
          throw ProtoError("a lone surrogate in JSON text")
        }
        guard let scalar = Unicode.Scalar(u) else { throw ProtoError("bad JSON escape") }
        out.append(contentsOf: Array(String(Character(scalar)).utf8))
      default: throw ProtoError("bad JSON escape")
      }
    }
    guard let s = String(validating: out, as: UTF8.self) else { throw ProtoError("JSON text is not UTF-8") }
    return s
  }

  mutating func hex4() throws -> UInt32 {
    guard i + 4 <= bytes.count, let n = UInt32(String(decoding: bytes[i..<i + 4], as: UTF8.self), radix: 16) else {
      throw ProtoError("bad JSON escape")
    }
    i += 4
    return n
  }
}

/// Bytes that do not follow the format. Always fail closed on it.
public struct ProtoError: Error, CustomStringConvertible, Equatable {
  public let description: String
  public init(_ d: String) { description = d }
}
