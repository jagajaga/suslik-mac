import Foundation
import Synchronization
import Testing

/// Answers every request of a `GatewayClient(protocols: [StubURLProtocol.self])` from the test.
/// State is global, so every suite that uses it nests in `StubbedNetworkTests` (serialized).
final class StubURLProtocol: URLProtocol, @unchecked Sendable {
  enum Outcome: Sendable {
    case answer(Int, Data, [String: String])
    /// A redirect with this code. The request is what URLSession is told to ask next: the test makes it, so it says
    /// nothing of what URLSession itself keeps of the last one.
    case redirect(Int, URLRequest)
    case fail(URLError.Code)
  }
  typealias Handler = @Sendable (URLRequest) -> Outcome

  private struct State { var handler: Handler?; var requests: [URLRequest] = [] }
  private static let state = Mutex(State())

  /// Every request seen since the last `reset()`, with its body in `httpBody`.
  static var requests: [URLRequest] { state.withLock { $0.requests } }

  static func reset() { state.withLock { $0 = State() } }

  static func reply(_ handler: @escaping @Sendable (URLRequest) -> (Int, Data)) {
    state.withLock { $0.handler = { r in let (c, d) = handler(r); return .answer(c, d, [:]) } }
  }
  static func reply(_ handler: @escaping @Sendable (URLRequest) -> (Int, Data, [String: String])) {
    state.withLock { $0.handler = { r in let (c, d, h) = handler(r); return .answer(c, d, h) } }
  }
  /// Every request has the outcome the test gives it.
  static func respond(_ handler: @escaping Handler) { state.withLock { $0.handler = handler } }
  /// Every request fails with this error (no answer at all).
  static func fail(_ code: URLError.Code) { state.withLock { $0.handler = { _ in .fail(code) } } }

  static func json(_ r: URLRequest) -> [String: String]? {
    guard let b = r.httpBody, let o = try? JSONSerialization.jsonObject(with: b) as? [String: Any] else { return nil }
    return o.compactMapValues { $0 as? String }
  }

  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    var r = request
    if r.httpBody == nil, let s = r.httpBodyStream {
      s.open(); defer { s.close() }
      var data = Data(); var buf = [UInt8](repeating: 0, count: 4096)
      while s.hasBytesAvailable { let n = s.read(&buf, maxLength: buf.count); if n <= 0 { break }; data.append(buf, count: n) }
      r.httpBody = data
    }
    let seen = r
    let handler = Self.state.withLock { st -> Handler? in st.requests.append(seen); return st.handler }
    switch handler?(seen) ?? .fail(.badServerResponse) {
    case .answer(let code, let data, let headers):
      let resp = HTTPURLResponse(url: r.url!, statusCode: code, httpVersion: "HTTP/1.1", headerFields: headers)!
      client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
      client?.urlProtocol(self, didLoad: data)
      client?.urlProtocolDidFinishLoading(self)
    case .redirect(let code, let next):
      let resp = HTTPURLResponse(url: r.url!, statusCode: code, httpVersion: "HTTP/1.1", headerFields: ["Location": next.url!.absoluteString])!
      client?.urlProtocol(self, wasRedirectedTo: next, redirectResponse: resp)
    case .fail(let code):
      client?.urlProtocol(self, didFailWithError: URLError(code))
    }
  }
  override func stopLoading() {}
}

/// Parent of every suite that stubs the network: one at a time.
@Suite(.serialized) struct StubbedNetworkTests {}
