import Foundation
import Synchronization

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
    let redirects = KeyCheckRedirects(request.url)
    guard let (_, response) = try? await session.data(for: request, delegate: redirects), let http = response as? HTTPURLResponse,
          !redirects.left else { return .unreachable }
    switch http.statusCode {
    case 200..<300: return .ok
    case 401, 403: return .rejected
    default: return .unreachable
    }
  }
}

/// Follows every redirect. Only the server asked first (its scheme, host and port) may have the key: once another one
/// is asked, the rest are new requests that take nothing of it but the address to ask and the time limit (also back at
/// the first one), and no answer says anything of the key.
private final class KeyCheckRedirects: NSObject, URLSessionTaskDelegate, Sendable {
  private let first: URL?
  private let hasLeft = Mutex(false)
  var left: Bool { hasLeft.withLock { $0 } }

  init(_ first: URL?) { self.first = first }

  func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                  newRequest request: URLRequest) async -> URLRequest? {
    guard let url = request.url else { return nil }
    let left = hasLeft.withLock { left -> Bool in
      if Self.server(url) != Self.server(first) { left = true }
      return left
    }
    guard left else { return request }
    return URLRequest(url: url, timeoutInterval: request.timeoutInterval)
  }

  private static func server(_ url: URL?) -> [String?] {
    let scheme = url?.scheme?.lowercased()
    let port = url?.port ?? (scheme == "https" ? 443 : scheme == "http" ? 80 : nil)
    return [scheme, url?.host()?.lowercased(), port.map { String($0) }]
  }
}
