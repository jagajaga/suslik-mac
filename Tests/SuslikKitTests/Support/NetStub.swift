import Foundation
import Synchronization
import Testing
@testable import SuslikKit

/// The network for the offline tests: a server that answers (with ETags if it likes), none at all (offline: fails at
/// once), or one that never answers (hangs). Only the suites under OfflineNetworkTests use it, one test at a time.
final class NetStub: URLProtocol, @unchecked Sendable {
  enum Mode: Sendable {
    case serve(@Sendable (URLRequest) -> (Int, Data, [String: String]))
    /// As `serve`, but the requests [lost] picks fail as on a connection that died (the rest answer).
    case lose(@Sendable (URLRequest) -> Bool, serve: @Sendable (URLRequest) -> (Int, Data, [String: String]))
    case offline
    case hang
    /// Answers 200 and then a byte every 0.2 s, never finishing (a stalled stream the idle limit never catches).
    case trickle
  }
  private struct State { var mode: Mode = .offline; var requests: [URLRequest] = [] }
  private static let state = Mutex(State())

  static var requests: [URLRequest] { state.withLock { $0.requests } }
  static func set(_ mode: Mode) { state.withLock { $0.mode = mode } }
  static func reset(_ mode: Mode = .offline) { state.withLock { $0 = State(mode: mode) } }

  /// A gateway client on this stub with short time limits, keeping its answers in [cache].
  static func client(cache: ResponseCache? = nil, timeouts: GatewayClient.Timeouts = .init(read: 1, connect: 1, mutation: 1, transfer: 2),
                     now: @escaping @Sendable () -> Date = { Date() }) -> GatewayClient {
    GatewayClient(server: "https://gw.example.test/app", token: "t0k", protocols: [NetStub.self], cache: cache, timeouts: timeouts, now: now)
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
    let mode = Self.state.withLock { st -> Mode in st.requests.append(seen); return st.mode }
    if case .lose(let lost, _) = mode, lost(seen) {
      client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
      return
    }
    switch mode {
    case .serve(let answer), .lose(_, let answer):
      let (code, data, headers) = answer(seen)
      let resp = HTTPURLResponse(url: r.url!, statusCode: code, httpVersion: "HTTP/1.1", headerFields: headers)!
      client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
      client?.urlProtocol(self, didLoad: data)
      client?.urlProtocolDidFinishLoading(self)
    case .offline:
      client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
    case .hang:
      break
    case .trickle:
      let resp = HTTPURLResponse(url: r.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: [:])!
      client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
      drip()
    }
  }

  private let stopped = Mutex(false)

  private func drip() {
    DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) { [weak self] in
      guard let self, !self.stopped.withLock({ $0 }) else { return }
      self.client?.urlProtocol(self, didLoad: Data(" ".utf8))
      self.drip()
    }
  }

  override func stopLoading() { stopped.withLock { $0 = true } }
}

/// Parent of the suites that use NetStub: one test at a time.
@Suite(.serialized) struct OfflineNetworkTests {}
