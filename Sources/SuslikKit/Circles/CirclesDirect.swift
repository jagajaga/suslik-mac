import Foundation

/// The direct narrowing path (spec §8.2, docs/API.md "The direct path"): approver-signed narrowings posted straight to
/// desk-gate on the asker host, around the gateway and desk-core, so a narrowing either of them leaves out still
/// stops release. Best effort: the same envelope also goes through the gateway.
public enum CirclesDirect {
  // feature: circles.stop_all
  @Sendable public static func post(host: String, body: Data) async {
    guard let url = URL(string: "https://\(host)/v1/narrow") else { return }
    var r = URLRequest(url: url, timeoutInterval: 15)
    r.httpMethod = "POST"
    r.setValue("application/json", forHTTPHeaderField: "Content-Type")
    r.httpBody = body
    _ = try? await URLSession.shared.data(for: r)
  }
}
