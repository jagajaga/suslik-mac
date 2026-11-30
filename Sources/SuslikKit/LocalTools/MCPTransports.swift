import Foundation
import Synchronization

// feature: local_mcp.host
/// A local server as a child process speaking MCP on stdin/stdout (stderr is its log). It runs in a process group of
/// its own, so stopping it also stops what it started (`npx` runs node, which runs geckodriver…): SIGTERM to the
/// group, SIGKILL after `graceSeconds`.
public final class StdioTransport: MCPTransport, @unchecked Sendable {
  public struct Launch: Sendable, Equatable {
    /// An absolute path (see `resolve`).
    public var executable: String
    public var arguments: [String]
    public var environment: [String: String]
    public var directory: String?
    public init(executable: String, arguments: [String], environment: [String: String], directory: String? = nil) {
      self.executable = executable; self.arguments = arguments; self.environment = environment; self.directory = directory
    }
  }

  /// The two system calls that reach a process (tests give their own, so none of theirs starts or stops a real one).
  struct System: Sendable {
    /// Returns the result code and the pid of `real`, which does the posix_spawn.
    var spawn: @Sendable (Launch, () -> (code: Int32, pid: pid_t)) -> (code: Int32, pid: pid_t) = { _, real in real() }
    var kill: @Sendable (pid_t, Int32) -> Void = { _ = Darwin.kill($0, $1) }
  }

  public let launch: Launch
  public let graceSeconds: Double
  private let system: System
  private let onStderr: @Sendable (String) -> Void
  private struct State {
    var pid: pid_t = 0
    var stdin: FileHandle?
    /// The read ends: held here (a FileHandle that goes away closes its descriptor, and the server dies of EPIPE).
    var readers: [FileHandle] = []
    var framer = LineFramer()
    var errBuffer = Data()
    var exited = false
    /// Closed: nothing is started any more. Looked at under the lock the start holds, so a close is before the start
    /// (nothing starts) or after it (it has the pid to stop).
    var closed = false
  }
  private let state = Mutex(State())
  private let writes = DispatchQueue(label: "suslik.mcp.stdin")
  private var exitSource: DispatchSourceProcess?

  public convenience init(_ launch: Launch, graceSeconds: Double = 3, onStderr: @escaping @Sendable (String) -> Void = { _ in }) {
    self.init(launch, graceSeconds: graceSeconds, system: System(), onStderr: onStderr)
  }

  init(_ launch: Launch, graceSeconds: Double, system: System, onStderr: @escaping @Sendable (String) -> Void = { _ in }) {
    self.launch = launch
    self.graceSeconds = graceSeconds
    self.system = system
    self.onStderr = onStderr
  }

  public var pid: pid_t { state.withLock { $0.pid } }
  public var isRunning: Bool { state.withLock { $0.pid > 0 && !$0.exited } }

  /// `command` as an absolute path: itself when it has a slash, else the first match on `path` (a PATH value).
  public static func resolve(_ command: String, path: String) -> String? {
    if command.contains("/") {
      let p = (command as NSString).expandingTildeInPath
      return FileManager.default.isExecutableFile(atPath: p) ? p : nil
    }
    for dir in path.split(separator: ":") where !dir.isEmpty {
      let p = "\(dir)/\(command)"
      if FileManager.default.isExecutableFile(atPath: p) { return p }
    }
    return nil
  }

  public func start(onMessage: @escaping @Sendable (JSONValue) -> Void, onClose: @escaping @Sendable (String) -> Void) throws {
    var inPipe: [Int32] = [0, 0], outPipe: [Int32] = [0, 0], errPipe: [Int32] = [0, 0]
    guard pipe(&inPipe) == 0, pipe(&outPipe) == 0, pipe(&errPipe) == 0 else { throw MCPError.closed("could not make pipes") }
    var actions: posix_spawn_file_actions_t?
    posix_spawn_file_actions_init(&actions)
    defer { posix_spawn_file_actions_destroy(&actions) }
    posix_spawn_file_actions_adddup2(&actions, inPipe[0], 0)
    posix_spawn_file_actions_adddup2(&actions, outPipe[1], 1)
    posix_spawn_file_actions_adddup2(&actions, errPipe[1], 2)
    #if os(macOS)
    if let dir = launch.directory, !dir.isEmpty { posix_spawn_file_actions_addchdir_np(&actions, (dir as NSString).expandingTildeInPath) }
    #endif
    var attr: posix_spawnattr_t?
    posix_spawnattr_init(&attr)
    defer { posix_spawnattr_destroy(&attr) }
    // Its own process group (stopped as a whole), default signal handling, nothing of ours inherited but 0, 1, 2.
    posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_CLOEXEC_DEFAULT))
    posix_spawnattr_setpgroup(&attr, 0)
    var all = sigset_t(), none = sigset_t()
    sigfillset(&all); sigemptyset(&none)
    posix_spawnattr_setsigdefault(&attr, &all)
    posix_spawnattr_setsigmask(&attr, &none)

    let argv = [launch.executable] + launch.arguments
    let envp = launch.environment.map { "\($0.key)=\($0.value)" }
    let toChild = inPipe[1]
    let started: (rc: Int32, pid: pid_t)? = state.withLock { s in
      guard !s.closed else { return nil }
      let (rc, pid) = system.spawn(launch) {
        var pid: pid_t = 0
        let code = withCStrings(argv) { a in withCStrings(envp) { e in posix_spawn(&pid, launch.executable, &actions, &attr, a, e) } }
        return (code, pid)
      }
      guard rc == 0 else { return (rc, 0) }
      // Writing to a server that died must be an error here, not SIGPIPE for the whole app.
      _ = fcntl(toChild, F_SETNOSIGPIPE, 1)
      s.pid = pid
      s.stdin = FileHandle(fileDescriptor: toChild, closeOnDealloc: true)
      return (rc, pid)
    }
    for fd in [inPipe[0], outPipe[1], errPipe[1]] { Darwin.close(fd) }
    guard let (rc, pid) = started else {
      for fd in [inPipe[1], outPipe[0], errPipe[0]] { Darwin.close(fd) }
      throw MCPError.closed("stopped before it started")
    }
    guard rc == 0 else {
      for fd in [inPipe[1], outPipe[0], errPipe[0]] { Darwin.close(fd) }
      throw MCPError.closed("could not start \(launch.executable): \(String(cString: strerror(rc)))")
    }

    let out = FileHandle(fileDescriptor: outPipe[0], closeOnDealloc: true)
    out.readabilityHandler = { [weak self] h in
      let d = h.availableData
      if d.isEmpty { h.readabilityHandler = nil; return }
      guard let self else { return }
      let items = self.state.withLock { $0.framer.feed(d) }
      for item in items {
        switch item {
        case .message(let m): onMessage(m)
        case .junk(let line): self.onStderr("stdout (not MCP): \(line)")
        }
      }
    }
    let err = FileHandle(fileDescriptor: errPipe[0], closeOnDealloc: true)
    err.readabilityHandler = { [weak self] h in
      let d = h.availableData
      guard let self else { return }
      if d.isEmpty { h.readabilityHandler = nil; return }
      let lines: [String] = self.state.withLock { s in
        s.errBuffer.append(d)
        var lines: [String] = []
        while let nl = s.errBuffer.firstIndex(of: 0x0A) {
          lines.append(String(decoding: s.errBuffer[s.errBuffer.startIndex..<nl], as: UTF8.self))
          s.errBuffer.removeSubrange(s.errBuffer.startIndex...nl)
        }
        if s.errBuffer.count > 16_384 { lines.append(String(decoding: s.errBuffer, as: UTF8.self)); s.errBuffer.removeAll() }
        return lines
      }
      for l in lines where !l.trimmingCharacters(in: .whitespaces).isEmpty { self.onStderr(l) }
    }
    // Reaped once, by whichever sees the exit first (the source, or the check below for a child already gone).
    let finish: @Sendable (Int32) -> Void = { [weak self] status in
      self?.state.withLock { $0.exited = true; $0.stdin = nil }
      let code = (status >> 8) & 0xff, signal = status & 0x7f
      onClose(signal != 0 ? "stopped by signal \(signal)" : "exited with code \(code)")
    }
    let src = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .global())
    src.setEventHandler {
      var status: Int32 = 0
      if waitpid(pid, &status, WNOHANG) == pid { src.cancel(); finish(status) }
    }
    exitSource = src
    state.withLock { $0.readers = [out, err] }
    src.resume()
    var status: Int32 = 0
    if waitpid(pid, &status, WNOHANG) == pid { src.cancel(); finish(status) }
  }

  private func withCStrings<R>(_ strings: [String], _ body: (UnsafePointer<UnsafeMutablePointer<CChar>?>) -> R) -> R {
    var ptrs: [UnsafeMutablePointer<CChar>?] = strings.map { strdup($0) }
    ptrs.append(nil)
    defer { for p in ptrs { free(p) } }
    return ptrs.withUnsafeBufferPointer { body($0.baseAddress!) }
  }

  public func send(_ message: JSONValue) async throws {
    let data = LineFramer.encode(message)
    guard let h = state.withLock({ $0.stdin }) else { throw MCPError.closed("the server is not running") }
    try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
      writes.async {
        do { try h.write(contentsOf: data); c.resume() } catch { c.resume(throwing: MCPError.closed("the server stopped reading: \(error.localizedDescription)")) }
      }
    }
  }

  /// SIGTERM to its process group; SIGKILL after the grace period if anything of it is still there.
  public func close() {
    let (pid, exited) = state.withLock { s in
      s.closed = true
      let h = s.stdin
      s.stdin = nil
      try? h?.close()
      return (s.pid, s.exited)
    }
    guard pid > 0 else { return }
    let system = system
    if !exited { system.kill(-pid, SIGTERM) }
    let grace = graceSeconds
    DispatchQueue.global().asyncAfter(deadline: .now() + grace) {
      // The group outlives its leader sometimes (a node child still shutting down): it goes too.
      system.kill(-pid, SIGKILL)
    }
  }
}

// feature: local_mcp.host
/// A local server over streamable HTTP (MCP 2025-06-18): every message is a POST; the answer is JSON or an SSE
/// stream; the server's session id is sent back on every request. Only this Mac's own addresses.
public final class HTTPTransport: MCPTransport, @unchecked Sendable {
  public let url: URL
  public let headers: [String: String]
  private let session: URLSession
  private let sessionId = Mutex<String?>(nil)
  private let handlers = Mutex<(message: (@Sendable (JSONValue) -> Void)?, close: (@Sendable (String) -> Void)?)>((nil, nil))
  private struct Life {
    /// Closed: no request begins any more (but the end of the session).
    var closed = false
    /// Requests begun. One begun before the close may still go out after it.
    var begun = 0
    /// The GET stream's task.
    var listen: Task<Void, Never>?
  }
  private let life = Mutex(Life())
  /// Runs in the GET stream's task before its request (tests hold it there).
  private let beforeListen: @Sendable () async -> Void

  /// Whether `url` is on this Mac (http or https to localhost, 127.0.0.0/8 or ::1).
  public static func isLocal(_ url: URL) -> Bool {
    guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https", let host = url.host?.lowercased() else { return false }
    return host == "localhost" || host == "::1" || host == "[::1]" || host.hasPrefix("127.")
  }

  public convenience init(url: URL, headers: [String: String] = [:]) {
    self.init(url: url, headers: headers, protocols: [])
  }

  /// [protocols]: URLProtocol classes tried first (tests stub the network with them).
  init(url: URL, headers: [String: String] = [:], protocols: [AnyClass], beforeListen: @escaping @Sendable () async -> Void = {}) {
    self.url = url
    self.headers = headers
    self.beforeListen = beforeListen
    let cfg = URLSessionConfiguration.ephemeral
    if !protocols.isEmpty { cfg.protocolClasses = protocols + (cfg.protocolClasses ?? []) }
    cfg.timeoutIntervalForRequest = 300
    cfg.connectionProxyDictionary = [:] // never through a proxy: it is this Mac
    session = URLSession(configuration: cfg)
  }

  public func start(onMessage: @escaping @Sendable (JSONValue) -> Void, onClose: @escaping @Sendable (String) -> Void) throws {
    guard Self.isLocal(url) else { throw MCPError.closed("only servers on this Mac (localhost) can be added") }
    guard !life.withLock({ $0.closed }) else { throw MCPError.closed("closed") }
    handlers.withLock { $0 = (onMessage, onClose) }
  }

  private func request(method: String, body: Data?) -> URLRequest {
    var r = URLRequest(url: url)
    r.httpMethod = method
    r.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
    if body != nil { r.setValue("application/json", forHTTPHeaderField: "Content-Type") }
    r.setValue(MCPClient.protocolVersion, forHTTPHeaderField: "MCP-Protocol-Version")
    for (k, v) in headers { r.setValue(v, forHTTPHeaderField: k) }
    if let sid = sessionId.withLock({ $0 }) { r.setValue(sid, forHTTPHeaderField: "Mcp-Session-Id") }
    r.httpBody = body
    return r
  }

  /// Whether a request may begin: asked right before each, under the close's lock.
  private func begin() -> Bool {
    life.withLock { s in
      guard !s.closed else { return false }
      s.begun += 1
      return true
    }
  }

  public func send(_ message: JSONValue) async throws {
    let post = request(method: "POST", body: message.data())
    guard begin() else { throw MCPError.closed("closed") }
    let (bytes, resp) = try await session.bytes(for: post)
    guard let http = resp as? HTTPURLResponse else { throw MCPError.closed("no HTTP answer") }
    if let sid = http.value(forHTTPHeaderField: "Mcp-Session-Id") {
      let first = sessionId.withLock { s -> Bool in defer { s = sid }; return s == nil }
      if first { openStream() }
    }
    guard (200..<300).contains(http.statusCode) else {
      if http.statusCode == 404, sessionId.withLock({ $0 }) != nil { handlers.withLock { $0.close }?("the server ended the session") }
      throw MCPError.closed("HTTP \(http.statusCode)")
    }
    let deliver = handlers.withLock { $0.message }
    if (http.value(forHTTPHeaderField: "Content-Type") ?? "").contains("text/event-stream") {
      for try await m in Self.events(bytes.lines) { deliver?(m) }
    } else {
      var data = Data()
      for try await b in bytes { data.append(b) }
      if let m = JSONValue.parse(data), m != .null { deliver?(m) }
    }
  }

  /// `data:` payloads of an SSE stream as messages.
  static func events<S: AsyncSequence>(_ lines: S) -> AsyncThrowingStream<JSONValue, Error> where S.Element == String, S: Sendable {
    AsyncThrowingStream { cont in
      let t = Task {
        var data: [String] = []
        do {
          for try await line in lines {
            if line.isEmpty {
              if !data.isEmpty, let m = JSONValue.parse(Data(data.joined(separator: "\n").utf8)) { cont.yield(m) }
              data = []
            } else if line.hasPrefix("data:") {
              data.append(String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces))
            }
          }
          if !data.isEmpty, let m = JSONValue.parse(Data(data.joined(separator: "\n").utf8)) { cont.yield(m) }
          cont.finish()
        } catch { cont.finish(throwing: error) }
      }
      cont.onTermination = { _ in t.cancel() }
    }
  }

  /// The server's own messages (list_changed) on a GET stream, when it offers one.
  private func openStream() {
    // Kept under the lock the close takes it under: a close either keeps it from being made, or cancels it.
    life.withLock { s in
      guard !s.closed else { return }
      s.listen = Task { [weak self] in
        guard let self else { return }
        await beforeListen()
        let get = request(method: "GET", body: nil)
        guard begin(), let (bytes, resp) = try? await session.bytes(for: get),
              (resp as? HTTPURLResponse)?.statusCode == 200 else { return }
        let deliver = handlers.withLock { $0.message }
        do { for try await m in Self.events(bytes.lines) { deliver?(m) } } catch {}
      }
    }
  }

  public func close() {
    let listen = life.withLock { s -> Task<Void, Never>? in
      s.closed = true
      defer { s.listen = nil }
      return s.listen
    }
    listen?.cancel()
    if sessionId.withLock({ $0 }) != nil {
      let r = request(method: "DELETE", body: nil)
      session.dataTask(with: r).resume()
    }
    handlers.withLock { $0.close }?("closed")
  }
}
