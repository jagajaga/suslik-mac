import Foundation

/// Lenient reading of a JSON answer (the way the Android app reads Meeting Sync's and the gateway's JSON): a missing or
/// mistyped field is nil, never a decoding failure, so a newer server never breaks an older app.
struct J {
  let v: Any?
  init(_ v: Any?) { self.v = v is NSNull ? nil : v }

  static func parse(_ d: Data) throws -> J {
    do { return J(try JSONSerialization.jsonObject(with: d, options: [.fragmentsAllowed])) }
    catch { throw GatewayError(status: 500, message: "The server's answer could not be read") }
  }

  subscript(_ k: String) -> J { J((v as? [String: Any])?[k]) }
  var exists: Bool { v != nil }
  /// A non-blank string.
  var str: String? {
    if let s = v as? String { return s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : s }
    if let n = v as? NSNumber, !(v is Bool) { return n.stringValue }
    return nil
  }
  var string: String { (v as? String) ?? "" }
  var double: Double? { (v as? NSNumber)?.doubleValue ?? (v as? String).flatMap(Double.init) }
  var int: Int? { (v as? NSNumber)?.intValue }
  var int64: Int64? { (v as? NSNumber)?.int64Value ?? (v as? String).flatMap { Int64($0) } }
  var bool: Bool? { v as? Bool ?? (v as? NSNumber)?.boolValue }
  var array: [J] { ((v as? [Any]) ?? []).map(J.init) }
  var strings: [String] {
    array.compactMap { $0.str ?? $0["name"].str ?? $0["text"].str }
  }
  var object: [String: J] { ((v as? [String: Any]) ?? [:]).mapValues(J.init) }
  /// The raw value re-encoded, for the Codable models (Chat, Message).
  func decode<T: Decodable>(_ t: T.Type) throws -> T {
    guard let v, JSONSerialization.isValidJSONObject(v) else { throw GatewayError(status: 500, message: "Unexpected answer") }
    return try JSONDecoder().decode(T.self, from: try JSONSerialization.data(withJSONObject: v))
  }
}

enum JSONBody {
  static func data(_ o: [String: Any]) -> Data { (try? JSONSerialization.data(withJSONObject: o)) ?? Data("{}".utf8) }
}
