import Foundation

/// A call's recording on this Mac, from its first second until the server holds it. Each has its own folder under the
/// recorder's folder in Application Support: `meta.json`, the parts while it records, then the joined file.
public struct CallRecordingMeta: Codable, Sendable, Equatable, Identifiable {
  public enum State: String, Codable, Sendable {
    /// Recording, before the call is confirmed: never uploaded, deleted if it is not a call.
    case provisional
    /// A confirmed call being recorded (found in this state at launch: the app stopped mid-call).
    case recording
    /// Joined and waiting for the server.
    case ready
    /// Nothing in it could be read: kept, and shown, never uploaded.
    case broken
    /// The server refuses it for good (the file is too big, or of a kind it does not take): kept on this Mac, not tried
    /// again; `reason` says why.
    case refused
  }
  public var id: UUID
  /// "Zoom", "Google Meet".
  public var app: String
  public var start: Date
  public var end: Date?
  /// The account it was recorded under (ToolAccount.key: its server and user): it goes only to that account,
  /// never to another user of the same server.
  public var server: String
  public var state: State
  /// The joined file's name in the folder (once ready).
  public var file: String?
  /// Why the server refused it (refused only).
  public var reason: String?

  public init(id: UUID = UUID(), app: String, start: Date, end: Date? = nil, server: String, state: State, file: String? = nil) {
    self.id = id; self.app = app; self.start = start; self.end = end; self.server = server; self.state = state; self.file = file
  }
}

/// The recordings in their folder. Writes only under `root`; deletes a recording only when it is not a call
/// (`discard`) or once the server holds it (`uploaded`), never otherwise (RecorderGuardTests).
public struct RecordingShelf: Sendable {
  public let root: URL

  public init(root: URL) { self.root = root }

  /// The recorder's folder: Application Support/<app's folder>/Recordings.
  public static var standard: RecordingShelf {
    RecordingShelf(root: AppIdentity.current.supportDirectory.appendingPathComponent("Recordings", isDirectory: true))
  }

  public func folder(_ id: UUID) -> URL { root.appendingPathComponent(id.uuidString) }

  /// A new provisional recording's folder and meta.
  public func create(app: String, start: Date, server: String) throws -> CallRecordingMeta {
    let m = CallRecordingMeta(app: app, start: start, server: server, state: .provisional)
    try FileManager.default.createDirectory(at: folder(m.id), withIntermediateDirectories: true)
    try save(m)
    return m
  }

  public func save(_ m: CallRecordingMeta) throws {
    let data = try JSONEncoder.recorder.encode(m)
    try data.write(to: folder(m.id).appendingPathComponent("meta.json"), options: .atomic)
  }

  public func all() -> [CallRecordingMeta] {
    let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
    return names.compactMap { name -> CallRecordingMeta? in
      guard let d = try? Data(contentsOf: root.appendingPathComponent(name).appendingPathComponent("meta.json")) else { return nil }
      return try? JSONDecoder.recorder.decode(CallRecordingMeta.self, from: d)
    }.sorted { $0.start < $1.start }
  }

  /// The file to upload (ready recordings only).
  public func file(_ m: CallRecordingMeta) -> URL? {
    guard m.state == .ready, let f = m.file else { return nil }
    return folder(m.id).appendingPathComponent(f)
  }

  /// A provisional recording that proves to be a call after a long silence keeps its last `seconds` (CallDetector.leadIn):
  /// the parts before them go, and it starts that much later.
  public func keepLast(_ seconds: Double, of m: CallRecordingMeta, partSeconds: Double) -> CallRecordingMeta {
    let parts = CallSegments.parts(in: folder(m.id))
    // The last part is still being written: one more than the seconds need.
    let extra = parts.count - Int((seconds / partSeconds).rounded(.up)) - 1
    guard m.state == .provisional, extra > 0 else { return m }
    for p in parts.prefix(extra) { try? FileManager.default.removeItem(at: p) }
    var m = m
    m.start = m.start.addingTimeInterval(Double(extra) * partSeconds)
    return m
  }

  /// Not a call (CallDetector.Event.discard): its folder goes at once.
  public func discard(_ m: CallRecordingMeta) {
    guard m.state == .provisional else { return }
    try? FileManager.default.removeItem(at: folder(m.id))
  }

  /// The server refuses it for good: kept, never tried again.
  public func refused(_ m: CallRecordingMeta, reason: String) {
    guard m.state == .ready else { return }
    var m = m
    m.state = .refused
    m.reason = reason
    try? save(m)
  }

  /// The server holds it (RecordingUpload.send returned): its folder goes.
  public func uploaded(_ m: CallRecordingMeta) {
    guard m.state == .ready else { return }
    try? FileManager.default.removeItem(at: folder(m.id))
  }

  /// The call is over: its parts joined into one file, named after the app and the start. Nothing readable → broken.
  public func finish(_ m: CallRecordingMeta, end: Date, calendar: Calendar = .autoupdatingCurrent) throws -> CallRecordingMeta {
    var m = m
    m.end = end
    let dir = folder(m.id)
    let parts = CallSegments.parts(in: dir)
    let name = Self.fileName(app: m.app, start: m.start, calendar: calendar)
    let (joined, seconds) = try CallSegments.join(parts, into: dir.appendingPathComponent(name))
    if seconds > 0 {
      m.state = .ready
      m.file = name
      try save(m)
      // Only what is in the joined file (a part it could not read stays until the folder goes with the upload).
      for p in joined { try? FileManager.default.removeItem(at: p) }
    } else {
      m.state = .broken
      try save(m)
    }
    return m
  }

  /// At launch: what an earlier run left. A provisional recording was no call yet: it goes. A recording cut off
  /// mid-call (a crash, a power cut, a force quit) is finished from its closed parts, its end the last part's time.
  /// `found`: the recordings to look at (those on disk at launch, read before a new call can start one); all by default.
  public func recover(_ found: [CallRecordingMeta]? = nil, calendar: Calendar = .autoupdatingCurrent) -> [CallRecordingMeta] {
    var out: [CallRecordingMeta] = []
    for m in found ?? all() {
      switch m.state {
      case .provisional:
        discard(m)
      case .recording:
        let parts = CallSegments.parts(in: folder(m.id))
        let last = parts.compactMap { (try? FileManager.default.attributesOfItem(atPath: $0.path))?[.modificationDate] as? Date }.max()
        if let done = try? finish(m, end: last ?? m.start, calendar: calendar) { out.append(done) }
      case .ready, .broken, .refused:
        out.append(m)
      }
    }
    return out
  }

  /// "Zoom call 2026-12-17 14.05.m4a": what the meeting is called until its summary names it (the server takes the
  /// file's name; it has no title field). The start in his time zone; dots, as a file name cannot hold a colon.
  public static func fileName(app: String, start: Date, calendar: Calendar = .autoupdatingCurrent) -> String {
    let c = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: start)
    let safe = app.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
    return String(format: "%@ call %04d-%02d-%02d %02d.%02d.m4a", safe, c.year ?? 0, c.month ?? 0, c.day ?? 0, c.hour ?? 0, c.minute ?? 0)
  }
}

extension JSONEncoder {
  static var recorder: JSONEncoder { let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; e.outputFormatting = [.sortedKeys]; return e }
}

extension JSONDecoder {
  static var recorder: JSONDecoder { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }
}
