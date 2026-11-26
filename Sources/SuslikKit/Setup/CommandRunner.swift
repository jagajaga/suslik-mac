import Foundation

public struct CommandResult: Sendable, Equatable {
  public var status: Int32
  /// The last 40 lines of stdout and stderr, merged.
  public var tail: [String]
  public init(status: Int32, tail: [String]) { self.status = status; self.tail = tail }
}

public protocol CommandRunner: Sendable {
  func run(_ argv: [String], stdin: Data?, env: [String: String],
           onLine: @escaping @Sendable (String) -> Void) async throws -> CommandResult
}

public struct CommandError: Error, Equatable {
  public var message: String
  /// The last lines of the failed command's output (at most 40), for the log tail the user can read.
  public var tail: [String]
  public init(message: String, tail: [String] = []) { self.message = message; self.tail = tail }
}

/// Runs a program with Foundation.Process: no shell, so nothing in argv is interpreted; secrets go in `stdin`.
/// Neither argv nor stdin is ever logged or put in an error.
public struct ProcessRunner: CommandRunner {
  public init() {}

  public func run(_ argv: [String], stdin: Data?, env: [String: String],
                  onLine: @escaping @Sendable (String) -> Void) async throws -> CommandResult {
    #if os(macOS)
    guard let program = argv.first else { throw CommandError(message: String(localized: "The command is empty.")) }
    let merged = ProcessInfo.processInfo.environment.merging(env) { _, new in new }
    guard let exe = Self.resolve(program, path: merged["PATH"]) else { throw CommandError(message: String(localized: "The program to run was not found.")) }
    var args = argv; args.removeFirst()
    let box = RunningProcess()
    let result: CommandResult = try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { cont in
        // A dedicated thread: a long command must not hold a cooperative-pool thread.
        Thread.detachNewThread {
          do { cont.resume(returning: try Self.runBlocking(exe: exe, args: args, env: merged, stdin: stdin, box: box, onLine: onLine)) }
          catch { cont.resume(throwing: error) }
        }
      }
    } onCancel: { box.cancel() }
    if box.wasCancelled { throw CancellationError() }
    return result
    #else
    throw CommandError(message: String(localized: "The program to run was not found."))   // iOS: no child processes
    #endif
  }

  #if os(macOS)

  private static func runBlocking(exe: String, args: [String], env: [String: String], stdin: Data?, box: RunningProcess,
                                  onLine: @Sendable (String) -> Void) throws -> CommandResult {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: exe)
    p.arguments = args
    p.environment = env
    let out = Pipe()
    p.standardOutput = out
    p.standardError = out
    let inPipe = stdin == nil ? nil : Pipe()
    p.standardInput = inPipe ?? FileHandle.nullDevice
    if let inPipe { _ = fcntl(inPipe.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) }
    try box.start(p)
    // Our copies of the child's ends: closing them lets EOF and EPIPE reach us when the child exits.
    try? out.fileHandleForWriting.close()
    try? inPipe?.fileHandleForReading.close()
    if let inPipe, let stdin {
      let writer = inPipe.fileHandleForWriting
      // Its own thread: a child that does not read must not stop us draining its output.
      // The write fails with EPIPE (no SIGPIPE) once the child is gone, so it never outlives it.
      Thread.detachNewThread {
        try? writer.write(contentsOf: stdin)
        try? writer.close()
      }
    }
    var tail: [String] = []
    var pending = Data()
    func emit(_ d: Data) {
      let line = String(decoding: d, as: UTF8.self)
      tail.append(line)
      if tail.count > 40 { tail.removeFirst(tail.count - 40) }
      onLine(line)
    }
    // Wait for output with poll, not a blocking read: once the step is cancelled and the child is gone, stop
    // reading even if something outside our process tree still holds the pipe open. `colima ssh` hands its
    // stdio to the VM's ssh ControlMaster (a daemon, not our descendant), which keeps it until the remote
    // command ends: a cancelled remove waited 15 minutes for a `tailscale funnel` waiting for approval.
    let fd = out.fileHandleForReading.fileDescriptor
    while true {
      var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
      let ready = poll(&pfd, 1, 200)
      if ready < 0 && errno == EINTR { continue }
      if ready == 0 {
        if box.wasCancelled && !p.isRunning { break }
        continue
      }
      let chunk = ready < 0 ? Data() : out.fileHandleForReading.availableData
      if chunk.isEmpty { break }
      pending.append(chunk)
      while let nl = pending.firstIndex(of: 0x0A) {
        emit(pending[pending.startIndex..<nl])
        pending = Data(pending[(nl + 1)...])
      }
    }
    if !pending.isEmpty { emit(pending) }
    p.waitUntilExit()
    return CommandResult(status: p.terminationStatus, tail: tail)
  }

  private static func resolve(_ program: String, path: String?) -> String? {
    if program.contains("/") { return program }
    for dir in (path ?? "/usr/bin:/bin").split(separator: ":") {
      let c = "\(dir)/\(program)"
      if FileManager.default.isExecutableFile(atPath: c) { return c }
    }
    return nil
  }
  #endif
}

#if os(macOS)
/// Lets a cancelled task terminate the child, whether or not it has started yet.
private final class RunningProcess: @unchecked Sendable {
  private let lock = NSLock()
  private var process: Process?
  private var cancelled = false
  var wasCancelled: Bool { lock.withLock { cancelled } }
  func start(_ p: Process) throws {
    try lock.withLock {
      if cancelled { throw CancellationError() }
      try p.run()
      process = p
    }
  }
  func cancel() {
    lock.withLock {
      cancelled = true
      if let process, process.isRunning {
        // The whole tree, not just the child: `colima ssh` runs ssh as its own child, and a grandchild left
        // running would go on with the remote command.
        for pid in Self.descendants(of: process.processIdentifier) { kill(pid, SIGTERM) }
        process.terminate()
      }
    }
  }

  /// Every process below `pid`, deepest first.
  static func descendants(of pid: pid_t) -> [pid_t] {
    var out: [pid_t] = []
    var buf = [pid_t](repeating: 0, count: 256)
    let n = buf.withUnsafeMutableBytes { proc_listchildpids(pid, $0.baseAddress, Int32($0.count)) }
    guard n > 0 else { return out }
    // n is a count of pids (bytes on some releases): unused slots stay 0 either way.
    for child in buf.prefix(min(Int(n), buf.count)) where child > 0 {
      out += descendants(of: child)
      out.append(child)
    }
    return out
  }
}
#endif
