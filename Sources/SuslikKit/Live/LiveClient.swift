import Foundation
import os

/// One socket to the gateway's /api/v1/live. Text frames only: `send` takes a String and nothing else.
public protocol LiveConnection: Sendable {
  func send(_ text: String) async throws
  func receive() async throws -> String
  /// A WebSocket ping that returns when its pong comes (the client times it out: a dead socket may never answer).
  func ping() async throws
  func close()
}

public extension LiveConnection {
  func ping() async throws {}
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
    if let zone = TimeZoneReport.value() { r.setValue(zone, forHTTPHeaderField: TimeZoneReport.header) }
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
    /// URLSession may call the pong handler more than once (an answer, then an error when the socket is cancelled);
    /// a checked continuation resumed twice traps, so only the first call counts (crash 2026-12-01, 2.1.117).
    func ping() async throws {
      try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
        let once = FirstCallOnly()
        task.sendPing { e in
          guard once.claim() else { return }
          if let e { c.resume(throwing: e) } else { c.resume() }
        }
      }
    }
  }
}

/// True for the first `claim()` only, from any thread.
final class FirstCallOnly: @unchecked Sendable {
  private let lock = NSLock()
  private var done = false
  func claim() -> Bool {
    lock.lock(); defer { lock.unlock() }
    if done { return false }
    done = true
    return true
  }
}

public struct LiveClientError: Error, Sendable, Equatable {
  public var status: Int
  public var message: String
  public init(status: Int, message: String) { self.status = status; self.message = message }
}

/// The session's link to the gateway: starts or resumes the session, sends transcript segments, sends questions, ends
/// the call. Everything the gateway says comes out of `frames`.
///
/// It survives the gateway going away (a deploy, 2026-11-24) and sockets that die without a word (2026-11-18): each
/// segment is on disk (LiveJournal) before it goes out and stays "unacked" until the gateway has stored it; the socket
/// is pinged and dropped when it does not answer, a send that hangs drops it too; then it reconnects with backoff for
/// as long as it takes, resumes the same session and sends every unacked segment again (paced under the gateway's
/// 20/s). The end goes only once every segment is acknowledged, with their count, and is tried until the gateway answers.
public actor LiveClient {
  let transport: LiveTransport
  private var conn: LiveConnection?
  private var reader: Task<Void, Never>?
  private var pulse: Task<Void, Never>?
  private var closed = false
  public private(set) var session: LiveSessionInfo?
  /// Sent but not acknowledged (or not sent yet), in seq order.
  public private(set) var unacked: [LiveSegment] = []
  /// Every segment of the call, by seq (what `count` counts and a 409 at the end sends again).
  private var made: [Int: LiveSegment] = [:]
  /// When each unacked segment last went out (resent when the gateway has not acknowledged it for a while).
  private var sentAt: [Int: Date] = [:]
  private var waiters: [String: CheckedContinuation<LiveInFrame, Error>] = [:]
  private var counter = 0
  private let cont: AsyncStream<LiveInFrame>.Continuation
  public nonisolated let frames: AsyncStream<LiveInFrame>
  /// The call's transcript on disk until the gateway has it (nil: memory only, as in tests).
  public private(set) var journal: LiveJournal?
  private let journalDir: URL?
  /// The call's settings, for a new session when the gateway no longer has this one open.
  private var meta: (lang: String, app: String?, event: LiveEventInfo?, mode: String?) = ("auto", nil, nil, nil)
  /// Whether this client may start a new session for the rest of a call (a recovery must not while another call is
  /// live: a start ends the owner's open session).
  private var mayStartSession: @Sendable () async -> Bool = { true }

  /// Seconds between reconnect attempts (tests make them short); each is jittered ±20 %.
  var backoff: [Double] = [0.5, 1, 2, 4, 8, 15]
  /// Liveness: a ping every `pingEvery` s; no pong within `pongTimeout` s, or a connect or send hanging longer than
  /// `ioTimeout` s, and the socket is dead. Unacked segments older than `resendAfter` s go again.
  var pingEvery: Double = 10
  var pongTimeout: Double = 10
  var ioTimeout: Double = 15
  var resendAfter: Double = 15
  /// Segments per second when sending many at once (the gateway takes 20/s per socket).
  var pace = 15
  public private(set) var connected = false
  private var reconnecting = false
  /// The gateway refused this device (signed out, 401/403): no more tries; the journal stays for after a new sign-in.
  private var refused: LiveClientError?
  /// A gateway from before `count` (it refuses the field): the end goes without it, as it used to.
  private var endWithoutCount = false
  /// What each waiting request was (an error the gateway could not tie to an id names the frame type instead).
  private var kinds: [String: String] = [:]

  public init(transport: LiveTransport, journalDir: URL? = nil) {
    self.transport = transport
    self.journalDir = journalDir
    (frames, cont) = AsyncStream.makeStream(of: LiveInFrame.self)
  }

  /// A call from an earlier run (or one cut off): its journal's segments are all unacked until the gateway says otherwise.
  public init(transport: LiveTransport, restoring j: LiveJournal) {
    self.transport = transport
    journalDir = nil
    (frames, cont) = AsyncStream.makeStream(of: LiveInFrame.self)
    journal = j
    meta = (j.lang, j.app, j.event, j.mode)
    if let sid = j.session { session = LiveSessionInfo(id: sid, lang: j.lang, app: j.app, event: j.event) }
    for s in j.segments { made[s.seq] = s }
    unacked = j.segments.sorted { $0.seq < $1.seq }
  }

  func setBackoff(_ b: [Double]) { backoff = b }
  func setTimings(pingEvery: Double, pongTimeout: Double, ioTimeout: Double, resendAfter: Double) {
    self.pingEvery = pingEvery; self.pongTimeout = pongTimeout; self.ioTimeout = ioTimeout; self.resendAfter = resendAfter
  }
  public func allowNewSession(_ f: @escaping @Sendable () async -> Bool) { mayStartSession = f }

  private func nextId(_ p: String) -> String { counter += 1; return "\(p)\(counter)" }

  /// What the client does with its socket, in the unified log (subsystem me.jagajaga.suslik.mac, category live): events and
  /// counts, never transcript text. 2026-11-24 left no trace of what the Mac did when a deploy cut the call.
  private static let log = Logger(subsystem: "me.jagajaga.suslik.mac", category: "live")
  private func trace(_ m: String) { Self.log.notice("\(m, privacy: .public)") }

  /// Opens the socket and starts a new session (and its journal).
  /// `mode`: "room" for an in-person meeting (nil: a call, the gateway's default).
  public func start(lang: String, app: String?, event: LiveEventInfo?, mode: String? = nil) async throws -> LiveSessionInfo {
    meta = (lang, app, event, mode)
    try await open()
    let id = nextId("s")
    let reply = try await request(id, .start(id: id, lang: lang, app: app, event: event, mode: mode))
    guard case .started(_, let s) = reply else { throw LiveClientError(status: 0, message: "Unexpected answer") }
    session = s
    if let journalDir, journal == nil {
      journal = try? LiveJournal.create(in: journalDir, lang: lang, app: app, event: event, mode: mode)
    }
    journal?.setSession(s.id)
    return s
  }

  /// A finished segment: on disk first, then to the gateway; kept until the gateway acknowledges it.
  public func send(_ s: LiveSegment) async {
    guard let sid = session?.id, made[s.seq] == nil else { return }
    journal?.append(s)
    made[s.seq] = s
    unacked.append(s)
    if let conn { await transmit(conn, .segment(session: sid, s)) }
  }

  public func setLanguage(_ lang: String) async {
    meta.lang = lang
    guard let sid = session?.id, let conn else { return }
    await transmit(conn, .lang(session: sid, lang: lang))
  }

  /// Sends a question; the answer comes back as `.answer` frames with the returned id.
  public func ask(_ question: String, voice: Bool) async throws -> String {
    let id = nextId("q")
    try await ask(question, voice: voice, id: id)
    return id
  }

  /// A quick action (feature: live.quick); its answer comes back as `.answer` frames with the returned id.
  public func ask(_ action: LiveQuickAction, label: String) async throws -> String {
    let id = nextId("q")
    try await ask(action, label: label, id: id)
    return id
  }

  /// Sends a question under the app's own id (its card is up before anything goes out, so no answer, error or
  /// timeout can arrive for a card that is not there yet).
  public func ask(_ question: String, voice: Bool, id: String) async throws {
    try await sendAsk(id) { sid in .ask(id: id, session: sid, question: question, voice: voice) }
  }

  public func ask(_ action: LiveQuickAction, label: String, id: String) async throws {
    try await sendAsk(id) { sid in .quick(id: id, session: sid, action: action, question: label) }
  }

  /// Questions sent and not answered yet (their `done` or `error` has not come): what a lost socket may have taken
  /// with it.
  public private(set) var asking = Set<String>()

  /// A question out on the socket, within `ioTimeout` (a send that hangs is a dead socket: dropped, and the card
  /// says so instead of waiting for ever: 2026-12-04, the owner's questions got no answer and no word).
  private func sendAsk(_ id: String, _ frame: (String) -> LiveOutFrame) async throws {
    guard let sid = session?.id else { throw LiveClientError(status: 0, message: String(localized: "Not listening")) }
    guard let c = conn, !reconnecting else { throw LiveClientError(status: 0, message: String(localized: "Not connected to the server: try again in a moment.")) }
    let text = frame(sid).json()
    asking.insert(id)
    trace("ask \(id)")
    do { try await within(ioTimeout) { try await c.send(text) } } catch {
      asking.remove(id)
      trace("ask \(id) not sent: \(error.localizedDescription)")
      drop(c)
      throw LiveClientError(status: 0, message: String(localized: "The question could not be sent: the connection was lost."))
    }
  }

  /// After a resume: what the gateway knows of the questions still waiting. One it has finished comes again (its
  /// answer went to the socket that was lost); one it does not know (it restarted) or a gateway that does not say
  /// (`known` nil) can no longer be answered: its card says so at once, with Try Again.
  private func settleAsks(_ known: [LiveAnswerState]?) {
    guard !asking.isEmpty else { return }
    let byId = Dictionary((known ?? []).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    for id in asking.sorted() {
      if let a = byId[id] {
        // Still being answered there: its next frames come to this socket.
        guard a.state == "done" || a.state == "error" else { continue }
        handle(.answer(id: id, state: a.state, text: a.text, quotes: a.quotes ?? [], error: a.error))
      } else {
        trace("ask \(id) lost with the connection")
        handle(.answer(id: id, state: "error", text: nil, quotes: [], error: String(localized: "The connection to the server was lost before the answer came.")))
      }
    }
  }

  /// Ends the call: once the gateway has every segment (all acknowledged), the end goes with their count and the
  /// answer is awaited (up to `timeout` per try). Without the gateway it waits and tries again for as long as it takes:
  /// the transcript stays in the journal meanwhile. Returns the final state: saved or discarded (the journal goes), or
  /// failed (the gateway holds everything and tries again by itself; the journal stays for a later run).
  public func end(discard: Bool, timeout: Double = 300) async throws -> LiveSessionInfo? {
    guard session != nil else {
      // Never started on the gateway: nothing there to end.
      if journal?.segments.isEmpty ?? true { journal?.remove(); journal = nil }
      return nil
    }
    journal?.markEnded(discard: discard)
    if discard { unacked = []; sentAt = [:] }
    var pause = 1.0
    while !closed {
      if let refused { journal?.release(); throw refused }
      guard let c = conn, !reconnecting, let sid = session?.id else {
        if conn == nil, !reconnecting { startReconnect() }
        try? await Task.sleep(for: .milliseconds(200))
        continue
      }
      if !unacked.isEmpty {
        await resendStale(c)
        try? await Task.sleep(for: .milliseconds(200))
        continue
      }
      let id = nextId("e")
      trace("end \(id), count \(made.count)")
      do {
        let reply = try await request(id, .end(id: id, session: sid, discard: discard, count: discard || endWithoutCount ? nil : made.count), timeout: timeout) { f in
          if case .ended(_, let state, _) = f { return state != "saving" }
          return true
        }
        guard case .ended(_, let state, let s) = reply else { continue }
        if let s { session = s }
        if state == "saved" || state == "discarded" {
          journal?.remove()
          journal = nil
        }
        return s ?? session
      } catch let e as LiveClientError where e.status == 400 && !endWithoutCount {
        // An older gateway that does not take `count` (every segment is acknowledged by now, so nothing is missing).
        trace("end refused (\(e.status)): again without count")
        endWithoutCount = true
      } catch let e as LiveClientError where e.status == 409 {
        // The gateway lacks some of the call: all of it again (a seq it has is a no-op there).
        unacked = made.values.sorted { $0.seq < $1.seq }
        sentAt = [:]
        await replay(c)
      } catch let e as LiveClientError where e.status == 404 {
        // The gateway does not know the session: the whole call goes to a new one.
        try? await continueInNewSession()
      } catch let e as LiveClientError where e.status == 401 || e.status == 403 {
        refused = e
      } catch {
        // No answer, or the socket went: once it is back, again.
        drop(c)
        try? await Task.sleep(for: .seconds(pause))
        pause = min(pause * 2, 15)
      }
    }
    throw CancellationError()
  }

  /// A call from an earlier run (`init(restoring:)`): back on its session (or a new one), the rest of its transcript,
  /// then the end it was waiting for (a call that was cut off is ended as if stopped).
  public func recover() async throws -> LiveSessionInfo? {
    guard let j = journal else { return nil }
    if session == nil {
      // The gateway never had it: a new session, unless there is nothing to keep.
      if j.discard || j.segments.isEmpty { j.remove(); journal = nil; return nil }
      while !closed {
        do { try await open(); try await continueInNewSession(); break } catch { drop(conn) }
        try? await Task.sleep(for: .seconds(backoff.last ?? 15))
      }
    } else {
      startReconnect()
    }
    return try await end(discard: j.discard)
  }

  public func close() {
    closed = true
    reader?.cancel()
    pulse?.cancel()
    conn?.close()
    conn = nil
    connected = false
    failWaiters(CancellationError())
    // Kept on disk if the gateway has not saved it yet; a later run finishes it.
    journal?.release()
    cont.finish()
  }

  // MARK: - socket

  private func open() async throws {
    let c = try await within(ioTimeout) { [transport] in try await transport.connect() }
    // Closed while connecting: this socket is not wanted any more.
    if closed { c.close(); throw CancellationError() }
    conn = c
    connected = true
    trace("open")
    reader?.cancel()
    reader = Task { await self.read(c) }
    if pulse == nil { pulse = Task { await self.beat() } }
  }

  private func read(_ c: LiveConnection) async {
    do {
      while !Task.isCancelled {
        let text = try await c.receive()
        guard let f = LiveInFrame.decode(text) else { continue }
        handle(f)
      }
    } catch {
      if !Task.isCancelled { drop(c) }
    }
  }

  /// A frame out on this socket; a send that fails or hangs means the socket is dead.
  private func transmit(_ c: LiveConnection, _ frame: LiveOutFrame) async {
    if case .segment(_, let s) = frame { sentAt[s.seq] = Date() }
    let text = frame.json()
    do { try await within(ioTimeout) { try await c.send(text) } } catch { trace("send failed: \(error.localizedDescription)"); drop(c) }
  }

  /// The socket is gone (an error, no pong, a hung send): forget it, fail what waits for an answer on it, reconnect.
  private func drop(_ c: LiveConnection?) {
    guard let c, let cur = conn, (cur as AnyObject) === (c as AnyObject) else { return }
    trace("drop")
    conn = nil
    connected = false
    c.close()
    failWaiters(LiveClientError(status: 0, message: "Connection lost"))
    if !closed, session != nil { startReconnect() }
  }

  private func failWaiters(_ e: Error) {
    let ws = waiters
    waiters = [:]
    accept = [:]
    kinds = [:]
    for (_, w) in ws { w.resume(throwing: e) }
  }

  /// Every `pingEvery` s: the socket must answer a ping, and what the gateway has not acknowledged for a while goes again.
  private func beat() async {
    while !closed {
      try? await Task.sleep(for: .seconds(pingEvery))
      guard !closed, let c = conn, !reconnecting else { continue }
      do { try await within(pongTimeout) { try await c.ping() } } catch { trace("no pong"); drop(c); continue }
      await resendStale(c)
    }
  }

  /// Unacked segments that went out more than `resendAfter` s ago (or never), paced.
  private func resendStale(_ c: LiveConnection) async {
    let now = Date()
    let due = unacked.filter { sentAt[$0.seq].map { now.timeIntervalSince($0) > resendAfter } ?? true }
    await replay(c, due)
  }

  /// Sends segments again (all unacked by default), at most `pace` a second.
  private func replay(_ c: LiveConnection, _ segs: [LiveSegment]? = nil) async {
    guard let sid = session?.id else { return }
    for (i, s) in (segs ?? unacked).enumerated() {
      guard let cur = conn, (cur as AnyObject) === (c as AnyObject) else { return }
      if i > 0, i % pace == 0 { try? await Task.sleep(for: .seconds(1)) }
      await transmit(c, .segment(session: sid, s))
    }
  }

  private func handle(_ f: LiveInFrame) {
    switch f {
    case .answer(let id, let state, _, _, _) where state == "done" || state == "error":
      asking.remove(id)
    case .error(let id?, "live.ask", _, _, _):
      asking.remove(id)
    case .ack(let seqs):
      let done = Set(seqs)
      unacked.removeAll { done.contains($0.seq) }
      for s in done { sentAt[s] = nil }
    case .error(nil, _, let status, let message, _) where status == 400:
      // A frame the gateway could not read names its type at the start of the message ("live.end: unknown field count").
      let type = String(message.prefix { $0 != ":" })
      for (id, k) in kinds where k == type { fail(id, LiveClientError(status: status, message: message)) }
    case .started(let id?, _), .ended(let id?, _, _), .error(let id?, _, _, _, _):
      if let w = waiters[id], accept[id]?(f) ?? true {
        waiters[id] = nil
        accept[id] = nil
        kinds[id] = nil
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
    kinds[id] = (try? JSONSerialization.jsonObject(with: Data(frame.json().utf8)) as? [String: Any])?["type"] as? String
    let timer = Task { [weak self] in
      try? await Task.sleep(for: .seconds(timeout))
      if !Task.isCancelled { await self?.fail(id, LiveClientError(status: 0, message: "The server did not answer")) }
    }
    defer { timer.cancel() }
    let text = frame.json()
    let wait = ioTimeout
    return try await withCheckedThrowingContinuation { (c: CheckedContinuation<LiveInFrame, Error>) in
      waiters[id] = c  // before the frame goes out: the reply cannot overtake it
      Task {
        do { try await within(wait) { try await conn.send(text) } } catch { self.fail(id, error); self.drop(conn) }
      }
    }
  }

  private func fail(_ id: String, _ e: Error) {
    accept[id] = nil
    kinds[id] = nil
    waiters.removeValue(forKey: id)?.resume(throwing: e)
  }

  private func startReconnect() {
    guard !reconnecting, !closed, refused == nil else { return }
    reconnecting = true
    Task { await self.reconnect() }
  }

  /// Back on the same session: resume, then send again what it does not have. Runs in its own task (not the reader's,
  /// which a new socket cancels) and keeps trying while the client is open. A session the gateway no longer has open
  /// (or does not know) while segments are missing there: the call goes on in a new session.
  private func reconnect() async {
    defer { reconnecting = false }
    var attempt = 0
    while !closed {
      let delay = backoff[min(attempt, backoff.count - 1)] * Double.random(in: 0.8...1.2)
      attempt += 1
      try? await Task.sleep(for: .seconds(delay))
      if closed { return }
      do {
        try await open()
        guard let sid = session?.id else { return }
        let id = nextId("r")
        let reply = try await request(id, .resume(id: id, session: sid))
        guard case .started(_, let s) = reply else { throw LiveClientError(status: 0, message: "Unexpected answer") }
        session = s
        trace("resumed \(s.state), \(unacked.count) unacked")
        settleAsks(s.answers)
        if s.state == "open" {
          if let c = conn { sentAt = [:]; await replay(c) }
        } else if !unacked.isEmpty {
          try await continueInNewSession()
        }
        return
      } catch let e as LiveClientError where e.status == 404 {
        if (try? await continueInNewSession()) != nil { return }
        drop(conn)
      } catch let e as LiveClientError where e.status == 401 || e.status == 403 {
        conn?.close(); conn = nil; connected = false
        refused = e
        cont.yield(.error(id: nil, of: "live.resume", status: e.status, message: e.message, retryAfterMs: nil))
        return
      } catch {
        trace("reconnect failed: \(error.localizedDescription)")
        if let c = conn { conn = nil; connected = false; c.close(); failWaiters(LiveClientError(status: 0, message: "Connection lost")) }
      }
    }
  }

  /// The rest of the call in a new session (the gateway ended or forgot this one, e.g. its idle sweep while this Mac
  /// was offline): the whole transcript goes there, so that meeting is complete.
  private func continueInNewSession() async throws {
    guard let c = conn else { throw LiveClientError(status: 0, message: "Not connected") }
    guard await mayStartSession() else { throw LiveClientError(status: 0, message: "Another call is live: later") }
    let id = nextId("s")
    let reply = try await request(id, .start(id: id, lang: meta.lang, app: meta.app, event: meta.event, mode: meta.mode))
    guard case .started(_, let s) = reply else { throw LiveClientError(status: 0, message: "Unexpected answer") }
    session = s
    journal?.setSession(s.id)
    // The old session's questions are not answered in this one.
    settleAsks([])
    unacked = made.values.sorted { $0.seq < $1.seq }
    sentAt = [:]
    await replay(c)
  }
}

/// `op`, or a timeout error after `seconds` (also when `op` never returns: a dead socket's ping may never call back).
func within<T: Sendable>(_ seconds: Double, _ op: @escaping @Sendable () async throws -> T) async throws -> T {
  let once = Once<T>()
  return try await withCheckedThrowingContinuation { (c: CheckedContinuation<T, Error>) in
    once.c = c
    let work = Task { do { once.finish(.success(try await op())) } catch { once.finish(.failure(error)) } }
    Task {
      try? await Task.sleep(for: .seconds(seconds))
      once.finish(.failure(LiveClientError(status: 0, message: "Timed out")))
      work.cancel()
    }
  }
}

/// Resumes a continuation once, whoever comes first (the work or its timeout).
private final class Once<T: Sendable>: @unchecked Sendable {
  let lock = NSLock()
  var c: CheckedContinuation<T, Error>?
  func finish(_ r: Result<T, Error>) { lock.withLock { () -> CheckedContinuation<T, Error>? in let x = c; c = nil; return x }?.resume(with: r) }
}
