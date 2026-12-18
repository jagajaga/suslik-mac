import Foundation

/// The direct narrowing path (spec §8.2, docs/API.md "The direct path"): approver-signed narrowings posted straight to
/// desk-gate on the asker host, around the gateway and desk-core, so a narrowing either of them leaves out still
/// stops release. Narrowings keeps each one and tries it until desk-gate says it has it.
public enum CirclesDirect {
  @Sendable public static func post(host: String, body: Data) async -> DirectAnswer {
    guard let url = URL(string: "https://\(host)/v1/narrow") else { return .later }
    var r = URLRequest(url: url, timeoutInterval: 15)
    r.httpMethod = "POST"
    r.setValue("application/json", forHTTPHeaderField: "Content-Type")
    r.httpBody = body
    guard let (d, res) = try? await URLSession.shared.data(for: r), let code = (res as? HTTPURLResponse)?.statusCode else { return .later }
    return answer(code, d)
  }

  /// desk-gate took it: 202 with `{"applied": n}`, n above zero. Anything else confirms nothing (a parked domain or a
  /// sign-in page answers 200 too).
  static func answer(_ status: Int, _ body: Data) -> DirectAnswer {
    guard status == 202, let o = try? JSONSerialization.jsonObject(with: body) as? [String: Any], let n = o["applied"] as? Int, n > 0 else { return .later }
    return .confirmed
  }
}
