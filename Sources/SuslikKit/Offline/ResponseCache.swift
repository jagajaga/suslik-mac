import CryptoKit
import Foundation
import Synchronization

// feature: offline.cache
// The gateway's answers kept on this device, one folder per account, so every place opens at once from what it showed
// last time and still opens with the network gone (owner, 2026-11-26: "all apps must be fast and work offline with
// cache"). GatewayClient puts each GET's answer here with its ETag, asks again with If-None-Match (a 304 keeps the body
// and only moves "saved at" on), and models read it before the network answers (`CacheRead.only`). A gateway without
// ETags just sends whole answers. Shared by the Mac and the iPhone app (no AppKit, no UIKit).

/// One kept answer: its body, the server's validator for it and when this device last had it confirmed.
public struct CachedAnswer: Sendable, Equatable {
  public var body: Data
  public var etag: String?
  public var savedAt: Date
  public init(body: Data, etag: String?, savedAt: Date) { self.body = body; self.etag = etag; self.savedAt = savedAt }
}

/// GET answers per account, on disk (a folder) or in memory only (nil: demo runs, tests).
public final class ResponseCache: Sendable {
  public let dir: URL?
  /// Bytes kept on disk at most; the answers used longest ago go first.
  public let maxBytes: Int
  /// Answers larger than this are not kept (a file, a long transcript's audio): they are not what a page opens with.
  public static let maxAnswerBytes = 4 << 20

  private struct State {
    var memory: [String: CachedAnswer] = [:]
    var bytes: Int?
  }
  private let state = Mutex(State())

  public init(dir: URL?, maxBytes: Int = 48 << 20) {
    self.dir = dir
    self.maxBytes = maxBytes
    if let dir { try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
  }

  /// The folder of an account's offline copies under [root]: one per server and device token, named by their hash (the
  /// token never reaches the disk). Signing out deletes it (`Account.remove`).
  public static func accountDir(root: URL, server: String, token: String) -> URL {
    let id = SHA256.hash(data: Data("\(server)\n\(token)".utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
    return root.appendingPathComponent("Accounts", isDirectory: true).appendingPathComponent(id, isDirectory: true)
  }

  /// The key of a GET: its path (no leading slash) and its query as sent.
  public static func key(path: String, query: String?) -> String {
    let p = path.hasPrefix("/") ? String(path.dropFirst()) : path
    guard let query, !query.isEmpty else { return p }
    return p + "?" + query
  }

  /// Whether answers to [path] may be kept: never what carries secrets or sign-in tokens (the contract's
  /// secret-bearing routes), never files and audio (FileCache keeps files), never the live stream.
  public static func mayKeep(path: String) -> Bool {
    let p = (path.hasPrefix("/") ? String(path.dropFirst()) : path).lowercased()
    guard p.hasPrefix("api/v1/") else { return false }
    let rest = p.dropFirst("api/v1/".count)
    for refused in ["secrets", "secure", "auth", "pair", "devices", "tokens", "events", "live", "uploads", "files/", "tts"] where rest.hasPrefix(refused) {
      return false
    }
    if rest.hasPrefix("connect/") && rest.hasSuffix("/login") { return false }
    // An extension's page and its running sign-in (polled while one waits): its address, code and link.
    if rest.hasPrefix("connect/ext/") { return false }
    for part in ["/audio", "/file", "token", "password", "/download"] where rest.contains(part) { return false }
    return true
  }

  // MARK: reading

  /// The kept answer for [key], or nil. Synchronous: a model reads it before its first frame.
  public func answer(_ key: String) -> CachedAnswer? {
    if let hit = state.withLock({ $0.memory[key] }) { return hit }
    guard let file = file(key), let data = try? Data(contentsOf: file), let a = Self.decode(data) else { return nil }
    state.withLock { $0.memory[key] = a }
    return a
  }

  // MARK: writing

  /// Keeps [body] as the answer for [key] (nothing when it is too big). The connect overview is kept without the
  /// sign-ins it carries, and then without its validator: a 304 must never hand the stripped copy back as the server's.
  public func put(_ key: String, body: Data, etag: String?, at now: Date = Date()) {
    guard body.count <= Self.maxAnswerBytes else { remove(key); return }
    var body = body, etag = etag
    if key.split(separator: "?", maxSplits: 1).first.map({ $0.lowercased() }) == "api/v1/connect" {
      let kept = Connections.withoutSignIns(body)
      if kept != body { body = kept; etag = nil }
    }
    let a = CachedAnswer(body: body, etag: etag, savedAt: now)
    let old = state.withLock { s -> CachedAnswer? in let o = s.memory[key]; s.memory[key] = a; return o }
    guard let file = file(key) else { return }
    let data = Self.encode(a)
    let before = old.map { Self.encode($0).count } ?? ((try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
    try? data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    trim(adding: data.count - before)
  }

  /// A 304: the kept body is still what the server has; it counts as fresh from [now] on.
  public func confirm(_ key: String, at now: Date = Date()) {
    guard var a = answer(key) else { return }
    a.savedAt = now
    put(key, body: a.body, etag: a.etag, at: now)
  }

  public func remove(_ key: String) {
    let held = state.withLock { s in s.memory.removeValue(forKey: key) != nil }
    guard let file = file(key) else { return }
    // Only a file that was there changes the size on disk (a refused route asks this on every read).
    if (try? FileManager.default.removeItem(at: file)) != nil || held { state.withLock { $0.bytes = nil } }
  }

  /// Whether an answer says it must not be kept (`Cache-Control: no-store`).
  public static func noStore(_ cacheControl: String?) -> Bool {
    (cacheControl ?? "").split(separator: ",").contains { $0.split(separator: "=").first?.trimmingCharacters(in: .whitespaces).lowercased() == "no-store" }
  }

  /// Everything of this account (signing out, Clear Cache).
  public func removeAll() {
    state.withLock { $0 = State() }
    guard let dir else { return }
    for f in (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [] { try? FileManager.default.removeItem(at: f) }
  }

  // MARK: on disk

  private func file(_ key: String) -> URL? {
    guard let dir else { return nil }
    let name = SHA256.hash(data: Data(key.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    return dir.appendingPathComponent(name + ".answer")
  }

  /// A header line of JSON (etag, saved at) and the body after it.
  static func encode(_ a: CachedAnswer) -> Data {
    var head: [String: Any] = ["savedAt": a.savedAt.timeIntervalSince1970]
    if let e = a.etag { head["etag"] = e }
    var out = (try? JSONSerialization.data(withJSONObject: head)) ?? Data("{}".utf8)
    out.append(0x0A)
    out.append(a.body)
    return out
  }

  static func decode(_ data: Data) -> CachedAnswer? {
    guard let nl = data.firstIndex(of: 0x0A),
          let head = try? JSONSerialization.jsonObject(with: data[data.startIndex..<nl]) as? [String: Any],
          let saved = head["savedAt"] as? Double else { return nil }
    return CachedAnswer(body: Data(data[(nl + 1)...]), etag: head["etag"] as? String, savedAt: Date(timeIntervalSince1970: saved))
  }

  /// Over [maxBytes]: the answers used longest ago go (modification time: written or confirmed).
  private func trim(adding grew: Int) {
    guard let dir else { return }
    let over: Bool = state.withLock { s in
      if let b = s.bytes { s.bytes = b + grew }
      return (s.bytes ?? Int.max) > maxBytes
    }
    guard over else { return }
    let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
    var files = ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys)) ?? []).compactMap { u -> (URL, Int, Date)? in
      guard let v = try? u.resourceValues(forKeys: Set(keys)) else { return nil }
      return (u, v.fileSize ?? 0, v.contentModificationDate ?? .distantPast)
    }
    var total = files.reduce(0) { $0 + $1.1 }
    files.sort { $0.2 < $1.2 }
    var dropped: Set<String> = []
    for (u, size, _) in files where total > maxBytes * 3 / 4 {
      try? FileManager.default.removeItem(at: u)
      dropped.insert(u.lastPathComponent)
      total -= size
    }
    state.withLock { s in
      s.bytes = total
      if !dropped.isEmpty { s.memory = s.memory.filter { k, _ in self.file(k).map { !dropped.contains($0.lastPathComponent) } ?? true } }
    }
  }
}

// MARK: - how a read uses the cache

/// How the reads in a task use the kept answers (a task-local, so every model and section reads the same way through
/// the same backend calls):
/// - `network` (the default): the server's answer, kept for later; a failure is thrown, as before.
/// - `cacheOnly`: the kept answer at once, never the network; a read without one throws `CacheRead.notKept`.
/// - `fallBack`: the server's answer, or, when the server cannot be reached, the kept one (`CacheRead.Log` says so).
public enum CacheRead {
  public enum Mode: Sendable { case network, cacheOnly, fallBack }

  /// What the reads of one load did: the oldest kept answer used, and the failure that made it fall back.
  public final class Log: Sendable {
    private let s = Mutex<(Date?, GatewayError?)>((nil, nil))
    public init() {}
    /// The oldest kept answer this load used (nil: every answer came from the server).
    public var keptSince: Date? { s.withLock { $0.0 } }
    /// Why it fell back to kept answers (the server could not be reached), if it did.
    public var failure: GatewayError? { s.withLock { $0.1 } }
    func used(_ a: CachedAnswer, because e: GatewayError?) {
      s.withLock { st in
        st.0 = min(st.0 ?? a.savedAt, a.savedAt)
        if let e { st.1 = st.1 ?? e }
      }
    }
  }

  @TaskLocal public static var mode: Mode = .network
  @TaskLocal public static var log: Log?
  /// Reads the user asked for (Retry, Try Again): they ask the server even when another request found it away a moment
  /// ago (GatewayClient.awayNow).
  @TaskLocal public static var asked = false

  /// A read with no kept answer, in `cacheOnly` mode.
  public static let notKept = GatewayError(status: -1, message: "Not kept on this device")

  /// [read] from the kept answers only: its value and how old the oldest answer it used is; nil when one is missing.
  public static func only<T>(isolation: isolated (any Actor)? = #isolation, _ read: () async throws -> T) async -> (value: T, savedAt: Date)? {
    let log = Log()
    let v: T? = await $mode.withValue(.cacheOnly) { await $log.withValue(log) { try? await read() } }
    guard let v else { return nil }
    return (v, log.keptSince ?? Date())
  }

  /// [read]'s value, nil when the server refused it; no answer (and, in a cache-only read, nothing kept) still throws.
  /// For the parts of a page that may be missing without failing the page.
  public static func unlessUnreachable<T>(isolation: isolated (any Actor)? = #isolation, _ read: () async throws -> T) async throws -> T? {
    do { return try await read() } catch let e as GatewayError where e.isNetwork || e.status == CacheRead.notKept.status { throw e } catch { return nil }
  }

  /// What the reads in [work] did, for Freshness.answered: run it with the kept answers as the fall-back.
  public static func reading<T>(isolation: isolated (any Actor)? = #isolation, into log: CacheRead.Log,
                                            _ work: () async throws -> T) async throws -> T {
    try await CacheRead.$mode.withValue(.fallBack) { try await CacheRead.$log.withValue(log) { try await work() } }
  }

}
