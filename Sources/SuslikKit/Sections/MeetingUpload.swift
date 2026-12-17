import CryptoKit
import Foundation
import Observation
import UniformTypeIdentifiers

/// One answer of the meetings proxy's resumable uploads (tus 1.0.0): its status and headers (names lowercased).
public struct UploadReply: Sendable, Equatable {
  public var status: Int
  public var headers: [String: String]
  public init(status: Int, headers: [String: String] = [:]) {
    self.status = status
    self.headers = Dictionary(headers.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { a, _ in a })
  }
  public func header(_ name: String) -> String? { headers[name.lowercased()] }
}

/// Why a recording did not go up, in the words a row shows.
public struct UploadFailure: Error, Equatable, Sendable {
  public var message: String
  /// Trying again will not help (the server refuses this file: its size or its kind); a call recording stops being
  /// retried. A server that lacks the route or this account's right for now (a redeploy, a role) is tried again later.
  public var refused: Bool
  public init(_ message: String, refused: Bool = false) { self.message = message; self.refused = refused }
}

/// A recording picked or dropped on this device, sent to Meeting Sync through the gateway's /api/v1/meetings proxy as
/// the Android app sends its recorder's files (meetingsync-core `ResumableUploader`): tus 1.0.0 core + creation, the
/// upload's id is the file's SHA-256, so sending the same file again finds the server's copy (a duplicate, or the
/// partial upload to continue) instead of storing it twice. Chunks of 4 MB; a refused offset (409) or a lost answer
/// asks the server where it is (HEAD) and goes on from there.
public enum RecordingUpload {
  public static let tus = "1.0.0"
  public static let chunk = 4 << 20
  /// Failures in a row (without progress) before it gives up; the row then offers Try Again.
  static let tries = 5

  /// The audio and video a recording may be: no kind the server refuses (its AUDIO_EXT, suslik/meetings/server/app/main.py).
  public static let extensions: Set<String> = ["m4a", "mp3", "wav", "aac", "ogg", "opus", "flac", "amr", "caf", "webm", "mp4", "3gp"]
  /// The same for a file picker: what it lets him pick is what goes up.
  public static let contentTypes: [UTType] = extensions.sorted().compactMap { UTType(filenameExtension: $0) }
  public static func accepts(_ url: URL) -> Bool { extensions.contains(url.pathExtension.lowercased()) }

  /// The file's SHA-256 in lowercase hex, read 1 MB at a time.
  public static func sha256(of url: URL) throws -> String {
    let h = try FileHandle(forReadingFrom: url)
    defer { try? h.close() }
    var hash = SHA256()
    while let d = try h.read(upToCount: 1 << 20), !d.isEmpty {
      try Task.checkCancellation()
      hash.update(data: d)
    }
    return hash.finalize().map { String(format: "%02x", $0) }.joined()
  }

  /// tus Upload-Metadata: "key base64(value)" pairs.
  static func metadata(_ pairs: [(String, String)]) -> String {
    pairs.map { "\($0.0) \(Data($0.1.utf8).base64EncodedString())" }.joined(separator: ",")
  }

  /// The upload's path under the proxy from a Location the server gave (absolute, under /api/v1/meetings, or its own).
  static func path(_ location: String?, sha: String) -> String {
    guard let l = location, let r = l.range(of: "/v1/uploads/", options: .backwards) else { return "/v1/uploads/\(sha)" }
    return String(l[r.lowerBound...])
  }

  static func failure(_ r: UploadReply) -> UploadFailure {
    switch r.status {
    case 401: UploadFailure(String(localized: "Sign in again to upload."))
    case 403: UploadFailure(String(localized: "Only the owner can upload meetings."))
    case 404, 405, 501: UploadFailure(String(localized: "This server does not take uploads."))
    case 413: UploadFailure(String(localized: "The file is too big for the server."), refused: true)
    case 415: UploadFailure(String(localized: "The server does not take this kind of file."), refused: true)
    default: UploadFailure(String(localized: "The server did not take it (\(r.status))."))
    }
  }

  /// What the server is told about a call the recorder made: its name until the summary gives it one, and that the left
  /// channel is the owner's microphone and the right the call (StereoMixer), so the server tells the two sides apart.
  /// A server that does not know these keys ignores them.
  public struct Call: Sendable, Equatable {
    public var app: String
    public init(app: String) { self.app = app }
    var metadata: [(String, String)] { [("title", "\(app) call"), ("channels", "me,them")] }
  }

  /// When it was recorded, with this device's UTC offset: the server dates the meeting where he was.
  static func stamp(_ date: Date, in zone: TimeZone = .autoupdatingCurrent) -> String {
    let f = ISO8601DateFormatter()
    f.timeZone = zone
    return f.string(from: date)
  }

  /// Sends [file] and returns the new recording's id (nil when the server did not say). [call]: what else to say of a
  /// call recording, whose [recordedAt] is then its start. [progress] gets the bytes the
  /// server holds and the file's size; [pause] waits between tries (tests skip it).
  @concurrent public static func send(_ file: URL, to backend: SectionsBackend, recordedAt: Date? = nil, call: Call? = nil,
                          pause: @Sendable (Double) async -> Void = { try? await Task.sleep(nanoseconds: UInt64($0 * 1e9)) },
                          progress: @Sendable (Int64, Int64) async -> Void = { _, _ in }) async throws -> String? {
    let attrs = try FileManager.default.attributesOfItem(atPath: file.path)
    let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
    guard size > 0 else { throw UploadFailure(String(localized: "The file is empty.")) }
    let sha = try sha256(of: file)
    let when = recordedAt ?? (attrs[.creationDate] as? Date) ?? (attrs[.modificationDate] as? Date) ?? Date()
    let stamp = stamp(when)
    let fh = try FileHandle(forReadingFrom: file)
    defer { try? fh.close() }
    func base(_ extra: [String: String] = [:]) -> [String: String] { ["Tus-Resumable": tus].merging(extra) { _, b in b } }

    func create() async throws -> (String, Int64, String?) {
      let r = try await backend.meetingsUpload("POST", "/v1/uploads", headers: base([
        "Upload-Length": String(size),
        "Upload-Metadata": metadata([("sha256", sha), ("filename", file.lastPathComponent), ("recorded_at", stamp)] + (call?.metadata ?? [])),
      ]), body: nil)
      guard r.status == 201 || r.status == 200 else { throw failure(r) }
      return (path(r.header("Location"), sha: sha), Int64(r.header("Upload-Offset") ?? "") ?? 0, r.header("X-Recording-Id"))
    }

    var (at, offset, recording) = try await create()
    await progress(offset, size)
    var failures = 0
    while offset < size {
      try Task.checkCancellation()
      do {
        try fh.seek(toOffset: UInt64(offset))
        let bytes = try fh.read(upToCount: min(chunk, Int(size - offset))) ?? Data()
        guard !bytes.isEmpty else { throw UploadFailure(String(localized: "The file changed while it was uploading.")) }
        let r = try await backend.meetingsUpload("PATCH", at, headers: base([
          "Upload-Offset": String(offset), "Content-Type": "application/offset+octet-stream",
        ]), body: bytes)
        switch r.status {
        case 200, 204:
          guard let next = Int64(r.header("Upload-Offset") ?? ""), next > offset else { throw URLError(.badServerResponse) }
          offset = next
          recording = r.header("X-Recording-Id") ?? recording
          failures = 0
          await progress(offset, size)
        case 409:
          // The server holds a different amount (a lost answer): go on from where it is.
          offset = try await held(at, backend: backend, headers: base())
        case 404, 410, 460:
          // Expired, or the checksum did not match: start that file again.
          (at, offset, recording) = try await create()
          await progress(offset, size)
        case 400, 401, 403, 413, 415:
          // A chunk refused (a proxy's body limit under the chunk's size) says nothing for good about the file: only
          // the create, which gives the whole size and kind, can refuse it for good.
          var f = failure(r)
          f.refused = false
          throw f
        default:
          throw URLError(.badServerResponse)  // 5xx, 408, 429: try again
        }
      } catch let e as UploadFailure {
        throw e
      } catch is CancellationError {
        throw CancellationError()
      } catch {
        failures += 1
        if failures >= tries { throw UploadFailure(String(localized: "The upload stopped: \(PlainReason.of(error))")) }
        await pause(min(16, Double(1 << (failures - 1))))
        if let o = try? await held(at, backend: backend, headers: base()) { offset = o; await progress(offset, size) }
      }
    }
    return recording
  }

  /// How much of the upload at [path] the server holds.
  private static func held(_ path: String, backend: SectionsBackend, headers: [String: String]) async throws -> Int64 {
    let r = try await backend.meetingsUpload("HEAD", path, headers: headers, body: nil)
    guard (200..<300).contains(r.status), let o = Int64(r.header("Upload-Offset") ?? "") else { throw URLError(.badServerResponse) }
    return o
  }
}

/// The recordings this device is sending, newest first: a row each with its progress until the meeting is in the
/// list (it then shows there, processing). Shared by the Mac's Meetings and the iPhone's.
@MainActor @Observable
public final class MeetingUploads {
  public struct Item: Identifiable, Equatable, Sendable {
    public enum State: Equatable, Sendable { case hashing, uploading, done, failed(String) }
    public let id: UUID
    public let file: URL
    public var name: String { file.lastPathComponent }
    public var sent: Int64 = 0
    public var size: Int64 = 0
    public var state: State = .hashing
    public var recordingId: String?
    public var fraction: Double { size > 0 ? Double(sent) / Double(size) : 0 }
    public init(id: UUID = UUID(), file: URL) { self.id = id; self.file = file }
  }

  public private(set) var items: [Item] = []
  /// Called when a recording is on the server (the list reloads to show it processing).
  public var onFinished: (@MainActor (String?) -> Void)?
  private let backend: () -> SectionsBackend?
  private var tasks: [UUID: Task<Void, Never>] = [:]

  public init(backend: @escaping () -> SectionsBackend?) { self.backend = backend }

  /// Starts sending each audio or video file (others are ignored); returns how many started.
  @discardableResult
  public func add(_ files: [URL]) -> Int {
    let ok = files.filter(RecordingUpload.accepts)
    for f in ok { start(Item(file: f)) }
    return ok.count
  }

  public func retry(_ id: UUID) {
    guard let i = items.firstIndex(where: { $0.id == id }) else { return }
    let f = items[i].file
    items.remove(at: i)
    start(Item(file: f))
  }

  public func cancel(_ id: UUID) {
    tasks[id]?.cancel()
    tasks[id] = nil
    items.removeAll { $0.id == id }
  }

  /// The rows to show: uploads under way and failed ones (a finished one leaves once the list has its meeting).
  public var shown: [Item] { items.filter { $0.state != .done } }

  private func update(_ id: UUID, _ change: (inout Item) -> Void) {
    if let i = items.firstIndex(where: { $0.id == id }) { change(&items[i]) }
  }

  private func start(_ item: Item) {
    items.insert(item, at: 0)
    guard let backend = backend() else { update(item.id) { $0.state = .failed(String(localized: "Not signed in.")) }; return }
    let id = item.id, file = item.file
    tasks[id] = Task { [weak self] in
      guard let me = self else { return }
      let scoped = file.startAccessingSecurityScopedResource()
      defer { if scoped { file.stopAccessingSecurityScopedResource() } }
      do {
        let rec = try await RecordingUpload.send(file, to: backend, progress: { sent, size in await me.progressed(id, sent, size) })
        me.update(id) { $0.state = .done; $0.recordingId = rec; $0.sent = $0.size }
        me.tasks[id] = nil
        me.onFinished?(rec)
      } catch is CancellationError {
        me.tasks[id] = nil
      } catch {
        let text = (error as? UploadFailure)?.message ?? PlainReason.of(error)
        me.update(id) { $0.state = .failed(text) }
        me.tasks[id] = nil
      }
    }
  }

  private func progressed(_ id: UUID, _ sent: Int64, _ size: Int64) {
    update(id) { $0.sent = sent; $0.size = size; $0.state = .uploading }
  }

  /// "12.4 of 48.0 MB" (Android's upload row).
  public static func amount(_ item: Item) -> String {
    func mb(_ b: Int64) -> String { String(format: "%.1f", Double(b) / 1_048_576) }
    return String(localized: "\(mb(item.sent)) of \(mb(item.size)) MB")
  }
}
