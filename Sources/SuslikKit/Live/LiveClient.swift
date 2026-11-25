import Foundation

// feature: live.session
/// One socket to the gateway's /api/v1/live. Text frames only: `send` takes a String and nothing else.
public protocol LiveConnection: Sendable {
  func send(_ text: String) async throws
  func receive() async throws -> String
  func close()
}

public protocol LiveTransport: Sendable {
  func connect() async throws -> LiveConnection
}

/// The real socket: wss://<server>/api/v1/live with the device's bearer token.
public struct GatewayLiveTransport: LiveTransport {
  let url: URL
  let token: String

  public init(server: String, token: String) {
    var comps = URLComponents(string: (server.hasSuffix("/") ? String(server.dropLast()) : server) + "/api/v1/live")!
    comps.scheme = comps.scheme == "http" ? "ws" : "wss"
    url = comps.url!
    self.token = token
  }

  public func connect() async throws -> LiveConnection {
    var r = URLRequest(url: url)
    r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    let task = URLSession.shared.webSocketTask(with: r)
    task.maximumMessageSize = 64 * 1024
    task.resume()
    let c = Socket(task: task)
    // The first ping proves the upgrade went through (a 403 or 401 fails here, not on the first send).
    try await c.ping()
    return c
  }

  final class Socket: LiveConnection, @unchecked Sendable {
    let task: URLSessionWebSocketTask
    init(task: URLSessionWebSocketTask) { self.task = task }
    func send(_ text: String) async throws { try await task.send(.string(text)) }
    func receive() async throws -> String {
      while true {
        switch try await task.receive() {
        case .string(let s): return s
        case .data: continue  // the gateway sends text only
        @unknown default: continue
        }
      }
    }
    func close() { task.cancel(with: .normalClosure, reason: nil) }
    func ping() async throws {
      try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
        task.sendPing { e in if let e { c.resume(throwing: e) } else { c.resume() } }
      }
    }
  }
}

public struct LiveClientError: Error, Sendable, Equatable {
  public var status: Int
  public var message: String
  public init(status: Int, message: String) { self.status = status; self.message = message }
}

/// The session's link to the gateway: starts or resumes the session, sends transcript segments and keeps the ones
/// not yet acknowledged to send again after a reconnect, sends questions, ends the call. Everything the gateway says
/// comes out of `frames`.
public actor LiveClient {
  let transport: LiveTransport
  private var conn: LiveConnection?
  private var reader: Task<Void, Never>?
  private var closed = false
  public private(set) var session: LiveSessionInfo?
  /// Sent but not acknowledged (or not sent yet), in seq order.
  public private(set) var unacked: [LiveSegment] = []
  private var waiters: [String: CheckedContinuation<LiveInFrame, Error>] = [:]
  private var counter = 0
  private let cont: AsyncStream<LiveInFrame>.Continuation
  public nonisolated let frames: AsyncStream<LiveInFrame>
  /// Seconds between reconnect attempts (tests make it short).
  var backoff: [Double] = [0.5, 1, 2, 4, 8, 15]
  public private(set) var connected = false

  public init(transport: LiveTransport) {
    self.transport = transport
    (frames, cont) = AsyncStream.makeStream(of: LiveInFrame.self)
  }

  func setBackoff(_ b: [Double]) { backoff = b }

  private func nextId(_ p: String) -> String { counter += 1; return "\(p)\(counter)" }

  /// Opens the socket and starts a new session.
  public func start(lang: String, app: String?, event: LiveEventInfo?) async throws -> LiveSessionInfo {
    try await open()
    let id = nextId("s")
    let reply = try await request(id, .start(id: id, lang: lang, app: app, event: event))
    guard case .started(_, let s) = reply else { throw LiveClientError(status: 0, message: "Unexpected answer") }
    session = s
    return s
  }

  /// A finished segment: kept until the gateway acknowledges it.
  public func send(_ s: LiveSegment) async {
    guard let sid = session?.id else { return }
    unacked.append(s)
    if let conn { try? await conn.send(LiveOutFrame.segment(session: sid, s).json()) }
  }

  public func setLanguage(_ lang: String) async {
    guard let sid = session?.id, let conn else { return }
    try? await conn.send(LiveOutFrame.lang(session: sid, lang: lang).json())
  }

  /// Sends a question; the answer comes back as `.answer` frames with the returned id.
  public func ask(_ question: String, voice: Bool) async throws -> String {
    guard let sid = session?.id else { throw LiveClientError(status: 0, message: "Not listening") }
    guard let conn else { throw LiveClientError(status: 0, message: "Not connected: try again in a moment") }
    let id = nextId("q")
    try await conn.send(LiveOutFrame.ask(id: id, session: sid, question: question, voice: voice).json())
    return id
  }

  /// A quick action (feature: live.quick); its answer comes back as `.answer` frames with the returned id.
  public func ask(_ action: LiveQuickAction, label: String) async throws -> String {
    guard let sid = session?.id else { throw LiveClientError(status: 0, message: "Not listening") }
    guard let conn else { throw LiveClientError(status: 0, message: "Not connected: try again in a moment") }
    let id = nextId("q")
    try await conn.send(LiveOutFrame.quick(id: id, session: sid, action: action, question: label).json())
    return id
  }

  /// Ends the call: waits (up to `timeout`) until the gateway has saved it, discarded it or failed.
  public func end(discard: Bool, timeout: Double = 300) async throws -> LiveSessionInfo? {
    guard let sid = session?.id else { return nil }
    // Reconnecting: wait for it (a little) rather than lose the end of the call.
    for _ in 0..<100 where conn == nil && !closed { try? await Task.sleep(for: .milliseconds(100)) }
    // What is still unacknowledged goes first: after a reconnect it may not have arrived.
    if let conn { for s in unacked { try? await conn.send(LiveOutFrame.segment(session: sid, s).json()) } }
    let id = nextId("e")
    let reply = try await request(id, .end(id: id, session: sid, discard: discard), timeout: timeout) { f in
      if case .ended(_, let state, _) = f { return state != "saving" }
      return true
    }
    if case .ended(_, _, let s) = reply { session = s ?? session; return s }
    return nil
  }

  public func close() {
    closed = true
    reader?.cancel()
    conn?.close()
    conn = nil
    connected = false
    for (_, w) in waiters { w.resume(throwing: CancellationError()) }
    waiters = [:]
    cont.finish()
  }

  // MARK: - socket

  private func open() async throws {
    let c = try await transport.connect()
    // Closed while connecting: this socket is not wanted any more.
    if closed { c.close(); throw CancellationError() }
    conn = c
    connected = true
    reader?.cancel()
    reader = Task { await self.read(c) }
  }

  private func read(_ c: LiveConnection) async {
    do {
      while !Task.isCancelled {
        let text = try await c.receive()
        guard let f = LiveInFrame.decode(text) else { continue }
        handle(f)
      }
    } catch {
      // Only the current socket's end matters (an older one closing late must not start another reconnect).
      guard !closed, !Task.isCancelled, let cur = conn, (cur as AnyObject) === (c as AnyObject) else { return }
      connected = false
      conn = nil
      if !reconnecting {
        reconnecting = true
        Task { await self.reconnect() }
      }
    }
  }

  private var reconnecting = false

  private func handle(_ f: LiveInFrame) {
    switch f {
    case .ack(let seqs): let done = Set(seqs); unacked.removeAll { done.contains($0.seq) }
    case .started(let id?, _), .ended(let id?, _, _), .error(let id?, _, _, _, _):
      if let w = waiters[id], accept[id]?(f) ?? true {
        waiters[id] = nil
        accept[id] = nil
        if case .error(_, _, let status, let message, _) = f { w.resume(throwing: LiveClientError(status: status, message: message)) }
        else { w.resume(returning: f) }
      }
    default: break
    }
    cont.yield(f)
  }

  private var accept: [String: @Sendable (LiveInFrame) -> Bool] = [:]

  /// Sends a frame and waits for the reply with its id (`until`: which replies count; the others only go to `frames`).
  private func request(_ id: String, _ frame: LiveOutFrame, timeout: Double = 20, until: (@Sendable (LiveInFrame) -> Bool)? = nil) async throws -> LiveInFrame {
    guard let conn else { throw LiveClientError(status: 0, message: "Not connected") }
    if let until { accept[id] = until }
    let timer = Task { [weak self] in
      try? await Task.sleep(for: .seconds(timeout))
      if !Task.isCancelled { await self?.fail(id, LiveClientError(status: 0, message: "The server did not answer")) }
    }
    defer { timer.cancel() }
    let text = frame.json()
    return try await withCheckedThrowingContinuation { (c: CheckedContinuation<LiveInFrame, Error>) in
      waiters[id] = c  // before the frame goes out: the reply cannot overtake it
      Task {
        do { try await conn.send(text) } catch { self.fail(id, error) }
      }
    }
  }

  private func fail(_ id: String, _ e: Error) {
    accept[id] = nil
    waiters.removeValue(forKey: id)?.resume(throwing: e)
  }

  /// Back on the same session: resume, then send again what it does not have. Runs in its own task (not the reader's,
  /// which a new socket cancels). Gives up when the gateway says the session is gone or not ours.
  private func reconnect() async {
    defer { reconnecting = false }
    var attempt = 0
    while !closed {
      let delay = backoff[min(attempt, backoff.count - 1)]
      attempt += 1
      try? await Task.sleep(for: .seconds(delay))
      if closed { return }
      do {
        try await open()
        guard let sid = session?.id else { return }
        let id = nextId("r")
        let reply = try await request(id, .resume(id: id, session: sid))
        if case .started(_, let s) = reply {
          session = s
          // Everything not acknowledged goes again (the gateway ignores a seq it already has).
          if let conn { for seg in unacked { try await conn.send(LiveOutFrame.segment(session: sid, seg).json()) } }
        }
        return
      } catch let e as LiveClientError where [401, 403, 404, 409].contains(e.status) {
        conn?.close(); conn = nil; connected = false
        cont.yield(.error(id: nil, of: "live.resume", status: e.status, message: e.message, retryAfterMs: nil))
        return
      } catch {
        conn?.close()
        conn = nil
        connected = false
      }
    }
  }
}
