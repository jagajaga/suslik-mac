import Foundation

// feature: setup.local_mac

public struct SetupStep: Hashable, Sendable, Decodable {
  public enum State: String, Sendable, Decodable { case pending, running, done, failed }
  public var id: String
  public var state: State = .pending
  public var started: Date?
  public var finished: Date?

  public init(id: String, state: State = .pending, started: Date? = nil, finished: Date? = nil) {
    self.id = id; self.state = state; self.started = started; self.finished = finished
  }

  private enum CodingKeys: String, CodingKey { case id, state, started, finished }

  /// A missing (or unknown) `state` means `pending`; dates are epoch seconds (the client's decoder).
  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    id = try c.decode(String.self, forKey: .id)
    state = (try? c.decodeIfPresent(State.self, forKey: .state)) ?? .pending
    started = (try? c.decodeIfPresent(Date.self, forKey: .started)) ?? nil
    finished = (try? c.decodeIfPresent(Date.self, forKey: .finished)) ?? nil
  }
}

public struct SetupFailure: Hashable, Sendable, Decodable {
  public var step: String
  public var message: String
  public var logTail: String
  private enum CodingKeys: String, CodingKey { case step, message; case logTail = "log_tail" }

  public init(step: String, message: String, logTail: String) {
    self.step = step; self.message = message; self.logTail = logTail
  }

  /// Tolerant: a failure with a missing or null field is still a failure the user must see.
  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    step = (try? c.decodeIfPresent(String.self, forKey: .step)) ?? ""
    message = (try? c.decodeIfPresent(String.self, forKey: .message)) ?? ""
    logTail = (try? c.decodeIfPresent(String.self, forKey: .logTail)) ?? ""
  }
}

public struct SetupAction: Hashable, Sendable, Decodable {
  /// `answers` or `sign-in`.
  public var kind: String
  public var provider: String?
  public var url: URL?
  public var userCode: String?
  public var needsCode: Bool?
  public var expires: Date?
  private enum CodingKeys: String, CodingKey {
    case kind, provider, url, expires
    case userCode = "user_code"
    case needsCode = "needs_code"
  }

  /// Tolerant: only `kind` is required; any other field that does not decode is left nil.
  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    kind = try c.decode(String.self, forKey: .kind)
    provider = (try? c.decodeIfPresent(String.self, forKey: .provider)) ?? nil
    url = (try? c.decodeIfPresent(URL.self, forKey: .url)) ?? nil
    userCode = (try? c.decodeIfPresent(String.self, forKey: .userCode)) ?? nil
    needsCode = (try? c.decodeIfPresent(Bool.self, forKey: .needsCode)) ?? nil
    expires = (try? c.decodeIfPresent(Date.self, forKey: .expires)) ?? nil
  }
}

public struct SetupResult: Hashable, Sendable, Codable {
  public struct Owner: Hashable, Sendable, Codable {
    public var username: String
    public var password: String
    public var totpURI: String
    private enum CodingKeys: String, CodingKey { case username, password; case totpURI = "totp_uri" }
  }
  public var serverURL: String
  public var pairCode: String
  public var pairExpires: Date
  public var owner: Owner
  public var graph: String
  public var graphOn: Bool { graph == "on" }
  private enum CodingKeys: String, CodingKey {
    case owner, graph
    case serverURL = "server_url"
    case pairCode = "pair_code"
    case pairExpires = "pair_expires"
  }
}

public struct SetupStatus: Sendable, Decodable {
  public var steps: [SetupStep]
  public var failed: SetupFailure?
  public var done: Bool
  public var result: SetupResult?
  public var action: SetupAction?

  private enum CodingKeys: String, CodingKey { case steps, failed, done, result, action }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    steps = try c.decodeIfPresent([SetupStep].self, forKey: .steps) ?? []
    failed = (try? c.decodeIfPresent(SetupFailure.self, forKey: .failed)) ?? nil
    done = try c.decodeIfPresent(Bool.self, forKey: .done) ?? false
    result = try c.decodeIfPresent(SetupResult.self, forKey: .result)
    // An odd action becomes nil instead of failing the whole reply.
    action = (try? c.decodeIfPresent(SetupAction.self, forKey: .action)) ?? nil
  }
}

public enum StatusReply: Sendable, Equatable {
  /// - `unreachable`: no usable HTTP answer (network error, timeout, or a proxy's 502/503/504 with nothing behind
  ///   it); the caller keeps waiting.
  /// - `unreadable`: the server answered 200 (or an unexpected status) but the body is not a setup status;
  ///   the server is there, so this is not "keep waiting".
  /// - `rejected(code)`: a POST got an answer other than 204/403/410/409 (e.g. 400, 413).
  case status(SetupStatus), forbidden, gone, unreachable(String), unreadable(String), rejected(Int)

  public static func == (a: StatusReply, b: StatusReply) -> Bool {
    switch (a, b) {
    case (.forbidden, .forbidden), (.gone, .gone): return true
    case (.unreachable(let x), .unreachable(let y)): return x == y
    case (.unreadable(let x), .unreadable(let y)): return x == y
    case (.rejected(let x), .rejected(let y)): return x == y
    case (.status(let x), .status(let y)):
      return x.steps == y.steps && x.failed == y.failed && x.done == y.done
        && x.result == y.result && x.action == y.action
    default: return false
    }
  }
}

/// Reads and drives the new server's `/setup/*` endpoints. The setup code is a secret: it travels only in
/// the `X-Setup-Code` header, never in a URL, a log line or an error message.
public struct SetupStatusClient: Sendable {
  private let base: URL?
  private let code: String
  private let session: URLSession

  /// [protocols]: URLProtocol classes tried first (tests stub the network with them).
  public init(publicName: String, code: String, protocols: [AnyClass] = []) {
    var comps = URLComponents()
    comps.scheme = "https"
    comps.host = publicName
    base = comps.url
    self.code = code
    let cfg = URLSessionConfiguration.ephemeral
    cfg.timeoutIntervalForRequest = 15
    cfg.waitsForConnectivity = false
    cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
    if !protocols.isEmpty { cfg.protocolClasses = protocols + (cfg.protocolClasses ?? []) }
    session = URLSession(configuration: cfg)
  }

  public func fetch() async -> StatusReply {
    switch await send("status", method: "GET", body: nil) {
    case .failure(let e): return .unreachable(e.message)
    case .success(let (http, data)):
      if let r = Self.mapped(http.statusCode) { return r }
      // The Funnel proxy answers 502/503/504 while nothing listens behind it (before setup_boot.py serves, and
      // the proxy hand-over late in install): that is "reconnecting", not a server that answers wrongly.
      if [502, 503, 504].contains(http.statusCode) { return .unreachable(String(localized: "The server answered \(http.statusCode).")) }
      guard http.statusCode == 200 else { return .unreadable(String(localized: "The server answered \(http.statusCode).")) }
      return Self.decode(data)
    }
  }

  /// POST /setup/signin; `.status` only after a 204 and a fresh read.
  public func sendSignInCode(_ pasted: String) async -> StatusReply {
    let body = try? JSONSerialization.data(withJSONObject: ["code": pasted])
    return await post("signin", body: body)
  }

  /// POST /setup/retry (no body).
  public func retry() async -> StatusReply { await post("retry", body: nil) }

  private func post(_ path: String, body: Data?) async -> StatusReply {
    switch await send(path, method: "POST", body: body) {
    case .failure(let e): return .unreachable(e.message)
    case .success(let (http, _)):
      if let r = Self.mapped(http.statusCode) { return r }
      // 409: the state moved on, so read it again. Other non-204 answers: rejected, nothing from the body.
      if http.statusCode == 409 { return await fetch() }
      guard http.statusCode == 204 else { return .rejected(http.statusCode) }
      return await fetch()
    }
  }

  private struct Failure: Error { var message: String }

  private func send(_ path: String, method: String, body: Data?) async -> Result<(HTTPURLResponse, Data), Failure> {
    guard let base else { return .failure(Failure(message: String(localized: "The server name is not valid."))) }
    var r = URLRequest(url: base.appendingPathComponent("setup").appendingPathComponent(path))
    r.httpMethod = method
    r.timeoutInterval = 15
    r.setValue(code, forHTTPHeaderField: "X-Setup-Code")
    if let body {
      r.httpBody = body
      r.setValue("application/json", forHTTPHeaderField: "Content-Type")
    }
    do {
      let (data, resp) = try await session.data(for: r)
      guard let http = resp as? HTTPURLResponse else { return .failure(Failure(message: String(localized: "The server gave no answer."))) }
      return .success((http, data))
    } catch let e as URLError {
      return .failure(Failure(message: e.localizedDescription))
    } catch {
      return .failure(Failure(message: String(localized: "The server could not be reached.")))
    }
  }

  private static func mapped(_ code: Int) -> StatusReply? {
    switch code {
    case 403: return .forbidden
    case 410: return .gone
    default: return nil
    }
  }

  private static func decode(_ data: Data) -> StatusReply {
    let d = JSONDecoder()
    d.dateDecodingStrategy = .secondsSince1970
    guard let s = try? d.decode(SetupStatus.self, from: data) else {
      return .unreadable(String(localized: "The server's answer was not understood."))
    }
    return .status(s)
  }
}

/// The Mac's order: runtime (Mac only), boot, docker, certificate, fetch, install, database, assistant, suslik.
public enum MacSteps {
  public static let ids: [String] = [
    "runtime", "boot", "docker", "certificate", "fetch", "install", "database", "assistant", "suslik",
  ]
  private static let remoteIds: Set<String> = ["install", "database", "assistant", "suslik"]

  /// The app owns `runtime, boot, docker, certificate, fetch`; for the server's four a remote state other
  /// than `pending` wins. Ids the Mac does not list are ignored; a missing id is `pending`.
  public static func merge(local: [SetupStep], remote: [SetupStep]) -> [SetupStep] {
    ids.map { id in
      let mine = local.first { $0.id == id } ?? SetupStep(id: id)
      if remoteIds.contains(id), let theirs = remote.first(where: { $0.id == id }), theirs.state != .pending {
        return theirs
      }
      return mine
    }
  }
}
