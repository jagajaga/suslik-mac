import Foundation

// feature: live.session
/// A call's transcript on this Mac until the gateway has it (a call must survive a gateway restart; 2026-11-24:
/// a gateway deploy cut the owner's call and the transcript, held only in memory, was lost). One file per call,
/// `Application Support/Suslik/Live/<id>.jsonl`, one JSON line per entry, appended and flushed as each segment is made:
/// the call's settings, the gateway's session id, each finished segment, and "end" once he pressed Stop. The file goes
/// away when the gateway says the call is saved or discarded; until then a later run of the app finishes the save.
///
/// Transcript only, never sound: an entry is text and numbers (`Entry`), this file is the only place the live code
/// writes to disk, and LiveNoAudioGuardTests holds both.
public final class LiveJournal: @unchecked Sendable {
  /// One line of the file. Text and numbers only.
  public struct Entry: Codable, Sendable, Equatable {
    /// call (the first line: lang, app, event, at) | session (the gateway's id for this call) | seg | end
    public var k: String
    public var session: String?
    public var lang: String?
    public var app: String?
    public var event: LiveEventInfo?
    /// call: "room" for an in-person meeting (nil: a call).
    public var mode: String?
    /// call: when it started (seconds since 1970); end: when Stop was pressed.
    public var at: Double?
    public var seg: LiveSegment?
    /// end: he chose not to keep the call.
    public var discard: Bool?
  }

  public let url: URL
  public private(set) var session: String?
  public private(set) var lang = "auto"
  public private(set) var app: String?
  public private(set) var event: LiveEventInfo?
  public private(set) var mode: String?
  public private(set) var startedAt: Double = 0
  /// Every segment of the call, in the order made (a seq once).
  public private(set) var segments: [LiveSegment] = []
  /// Stop was pressed (nil: the call was cut off, e.g. the app quit, and is finished as if stopped).
  public private(set) var ended: Bool = false
  public private(set) var discard = false
  private var seqs = Set<Int>()
  private let lock = NSLock()
  private var handle: FileHandle?

  /// Application Support/Suslik/Live.
  public static var directory: URL {
    FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Suslik/Live", isDirectory: true)
  }

  /// Files of calls the gateway has not saved yet, oldest first.
  public static func pending(in dir: URL) -> [URL] {
    let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.creationDateKey])) ?? []
    return files.filter { $0.pathExtension == "jsonl" }.sorted { a, b in
      let da = (try? a.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
      let db = (try? b.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
      return da == db ? a.lastPathComponent < b.lastPathComponent : da < db
    }
  }

  /// Journals a live client of this run is using (a recovery leaves them alone).
  private static let inUseLock = NSLock()
  nonisolated(unsafe) private static var inUsePaths = Set<String>()
  private static func inUse<T>(_ f: (inout Set<String>) -> T) -> T { inUseLock.withLock { f(&inUsePaths) } }
  public static func isInUse(_ url: URL) -> Bool { inUse { $0.contains(url.standardizedFileURL.path) } }

  /// A new call's file (private to this user: the folder 0700, the file 0600).
  public static func create(in dir: URL, lang: String, app: String?, event: LiveEventInfo?, mode: String? = nil, at: Date = Date()) throws -> LiveJournal {
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let url = dir.appendingPathComponent("\(Int(at.timeIntervalSince1970))-\(UUID().uuidString.prefix(8)).jsonl")
    guard FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
      throw CocoaError(.fileWriteUnknown)
    }
    let j = LiveJournal(url: url)
    j.lang = lang; j.app = app; j.event = event; j.mode = mode; j.startedAt = at.timeIntervalSince1970
    try j.openForAppend()
    j.write(Entry(k: "call", lang: lang, app: app, event: event, mode: mode, at: j.startedAt))
    return j
  }

  /// A call's file read back (a line cut short by a crash is skipped).
  public static func open(_ url: URL) throws -> LiveJournal {
    let j = LiveJournal(url: url)
    let text = try String(contentsOf: url, encoding: .utf8)
    for line in text.split(separator: "\n") {
      guard let e = try? JSONDecoder().decode(Entry.self, from: Data(line.utf8)) else { continue }
      j.apply(e)
    }
    try j.openForAppend()
    return j
  }

  private init(url: URL) {
    self.url = url
    Self.inUse { _ = $0.insert(url.standardizedFileURL.path) }
  }

  private func openForAppend() throws {
    let h = try FileHandle(forWritingTo: url)
    try h.seekToEnd()
    handle = h
  }

  private func apply(_ e: Entry) {
    switch e.k {
    case "call":
      lang = e.lang ?? lang; app = e.app; event = e.event; mode = e.mode; startedAt = e.at ?? startedAt
    case "session":
      session = e.session
    case "seg":
      if let s = e.seg, !seqs.contains(s.seq) { seqs.insert(s.seq); segments.append(s) }
    case "end":
      ended = true; discard = e.discard ?? false
    default: break
    }
  }

  private func write(_ e: Entry) {
    lock.withLock {
      apply(e)
      guard let handle, var d = try? JSONEncoder().encode(e) else { return }
      d.append(0x0A)
      try? handle.write(contentsOf: d)
      try? handle.synchronize()
    }
  }

  /// The gateway's id for this call (a new one when the call goes on in a new session).
  public func setSession(_ id: String) { write(Entry(k: "session", session: id)) }

  /// A finished segment, on disk before it goes to the gateway (a seq is written once).
  public func append(_ s: LiveSegment) {
    if lock.withLock({ seqs.contains(s.seq) }) { return }
    write(Entry(k: "seg", seg: s))
  }

  /// Stop was pressed: the call is to be saved (or, with discard, forgotten) once the gateway answers.
  public func markEnded(discard: Bool, at: Date = Date()) {
    if lock.withLock({ ended && self.discard == discard }) { return }
    write(Entry(k: "end", at: at.timeIntervalSince1970, discard: discard))
  }

  /// No longer needed here (saved or discarded by the gateway): the file goes.
  public func remove() {
    lock.withLock {
      try? handle?.close()
      handle = nil
      try? FileManager.default.removeItem(at: url)
    }
    release()
  }

  /// Closed but kept (the call still has to be saved; a later run finishes it).
  public func release() {
    lock.withLock { try? handle?.close(); handle = nil }
    Self.inUse { _ = $0.remove(url.standardizedFileURL.path) }
  }
}
