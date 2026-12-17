import CirclesCore
import Foundation

/// A sentence desk-core wrote for a screen. Some come as its word list has them, with a placeholder the app fills from
/// the answer's own fields ("Will send at {time}" and slot_at); one nobody filled is never shown.
public enum ServerLine {
  /// [raw] with [args] in it; nil when there is none, or when a placeholder is left.
  public static func filled(_ raw: String?, _ args: [String: String] = [:]) -> String? {
    guard let raw, !raw.isEmpty else { return nil }
    let names = raw.matches(of: /\{([a-z][a-z0-9_]*)\}/).map { String($0.output.1) }
    guard names.allSatisfy({ args[$0]?.isEmpty == false }) else { return nil }
    return args.reduce(raw) { $0.replacingOccurrences(of: "{\($1.key)}", with: $1.value) }
  }

  public static func filled(_ v: Value?, _ args: [String: String] = [:]) -> String? { filled(v?["line"]?.string, args) }
}
