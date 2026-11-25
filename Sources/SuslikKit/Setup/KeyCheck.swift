import Foundation

// feature: setup.local_mac

public enum KeyVerdict: Equatable, Sendable { case ok, rejected, unreachable }

/// Asks the provider whether a pasted API key is accepted (a read-only call: the model list). The key travels only in
/// the request's header; it is never in a URL, a log line or an error.
public enum KeyCheck {
  public static func check(_ provider: AIProvider, key: String, protocols: [AnyClass] = []) async -> KeyVerdict {
    let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !key.isEmpty else { return .rejected }
    var request: URLRequest
    switch provider {
    case .anthropicKey:
      request = URLRequest(url: URL(string: "https://api.anthropic.com/v1/models")!)
      request.setValue(key, forHTTPHeaderField: "x-api-key")
      request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
    case .openaiKey:
      request = URLRequest(url: URL(string: "https://api.openai.com/v1/models")!)
      request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
    case .claudeSubscription, .chatgptSubscription:
      return .ok
    }
    request.httpMethod = "GET"
    request.timeoutInterval = 15
    let config = URLSessionConfiguration.ephemeral
    config.timeoutIntervalForRequest = 15
    if !protocols.isEmpty { config.protocolClasses = protocols }
    let session = URLSession(configuration: config)
    defer { session.finishTasksAndInvalidate() }
    guard let (_, response) = try? await session.data(for: request), let http = response as? HTTPURLResponse else { return .unreachable }
    switch http.statusCode {
    case 200..<300: return .ok
    case 401, 403: return .rejected
    default: return .unreachable
    }
  }
}
