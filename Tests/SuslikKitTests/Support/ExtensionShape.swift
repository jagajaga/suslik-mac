// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation

/// The server's strict JSON shape of an extension (Fixtures/connect/extension.schema.json, a copy of the server's
/// tests/fixtures/extensions/api/extension.schema.json made by scripts/sync-catalog.sh; never edited here), checked by
/// the same small validator the server's and the Android app's tests use: the subset of JSON Schema the shape uses
/// ($ref, anyOf, type, enum, const, pattern, maxLength, minimum, required, additionalProperties false).
enum ExtensionShape {
  static let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Fixtures/connect")

  static func fixture(_ name: String) -> Any {
    guard let d = try? Data(contentsOf: dir.appendingPathComponent(name)), let o = try? JSONSerialization.jsonObject(with: d) else {
      fatalError("no fixture connect/\(name)")
    }
    return o
  }

  nonisolated(unsafe) static let shape = fixture("extension.schema.json") as! [String: Any]

  static func def(_ name: String) -> [String: Any] { (shape["$defs"] as! [String: Any])[name] as! [String: Any] }

  /// What of [value] is not one extension as the server answers it; empty when it is.
  static func extensionProblems(_ value: Any?) -> [String] { problems(value, shape, "$") }

  /// What GET /api/v1/connect adds ({extensions, accounts, destinations, backup}), taken out of [answer].
  static func overviewProblems(_ answer: [String: Any]) -> [String] {
    problems(answer.filter { ["extensions", "accounts", "destinations", "backup"].contains($0.key) }, def("overview"), "$")
  }

  static func isBool(_ v: Any?) -> Bool {
    guard let n = v as? NSNumber else { return false }
    return CFGetTypeID(n) == CFBooleanGetTypeID()
  }

  static func problems(_ value: Any?, _ schema: [String: Any], _ at: String) -> [String] {
    let value = value is NSNull ? nil : value
    if let ref = schema["$ref"] as? String {
      return problems(value, ref == "#" ? shape : def(String(ref.split(separator: "/").last ?? "")), at)
    }
    if let any = schema["anyOf"] as? [[String: Any]] {
      var best: [String]?
      for s in any {
        let found = problems(value, s, at)
        if found.isEmpty { return [] }
        if best == nil || found.count < best!.count { best = found }
      }
      return best ?? []
    }
    let t = schema["type"] as? String ?? ""
    let ok: Bool = switch t {
    case "object": value is [String: Any]
    case "array": value is [Any]
    case "string": value is String
    case "boolean": isBool(value)
    case "null": value == nil
    case "integer": !isBool(value) && (value as? NSNumber).map { !CFNumberIsFloatType($0) } == true
    default: true
    }
    guard ok else { return ["\(at): \(String(describing: value)) is not \(t)"] }
    var out: [String] = []
    if let e = schema["enum"] as? [String], !e.contains(value as? String ?? "\u{0}") { out.append("\(at): \(String(describing: value)) is not one of \(e)") }
    if let c = schema["const"] as? String, value as? String != c { out.append("\(at): \(String(describing: value)) is not \(c)") }
    // JSON Schema counts characters as code points.
    if let m = schema["maxLength"] as? Int, let s = value as? String, s.unicodeScalars.count > m { out.append("\(at): longer than \(m)") }
    if let p = schema["pattern"] as? String, let s = value as? String, s.range(of: p, options: .regularExpression) == nil {
      out.append("\(at): \(s) does not match \(p)")
    }
    if let m = schema["minimum"] as? NSNumber, let n = value as? NSNumber, n.int64Value < m.int64Value { out.append("\(at): \(n) < \(m)") }
    if t == "object", let o = value as? [String: Any] {
      for k in schema["required"] as? [String] ?? [] where o[k] == nil { out.append("\(at): \(k) is missing") }
      let props = schema["properties"] as? [String: Any] ?? [:]
      for (k, v) in o.sorted(by: { $0.key < $1.key }) {
        if let p = props[k] as? [String: Any] { out += problems(v, p, "\(at).\(k)") }
        else if schema["additionalProperties"] as? Bool == false { out.append("\(at): \(k) is not in the shape") }
      }
    }
    if t == "array", let a = value as? [Any], let items = schema["items"] as? [String: Any] {
      for (i, v) in a.enumerated() { out += problems(v, items, "\(at)[\(i)]") }
    }
    return out
  }
}
