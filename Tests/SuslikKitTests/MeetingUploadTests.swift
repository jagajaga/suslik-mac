import Foundation
import Synchronization
import Testing
import UniformTypeIdentifiers
@testable import SuslikKit

// feature: meetings.upload
@Suite struct MeetingUploadTests {
  static func file(_ bytes: Int, ext: String = "m4a") throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("upload-\(UUID().uuidString).\(ext)")
    try Data((0..<bytes).map { UInt8($0 % 251) }).write(to: url)
    return url
  }

  /// A tus server in memory whose answers a test can spoil: `script` gives the reply for the n-th request instead.
  final class Tus: SectionsBackend, @unchecked Sendable {
    let state = Mutex<(data: Data, length: Int64, calls: [String], n: Int)>((Data(), 0, [], 0))
    let script: [Int: UploadReply]
    let metadata = Mutex<[String: String]>([:])
    init(script: [Int: UploadReply] = [:]) { self.script = script }

    func meetingsUpload(_ method: String, _ path: String, headers: [String: String], body: Data?) async throws -> UploadReply {
      try state.withLock { s in
        s.n += 1
        s.calls.append("\(method) \(path)")
        if let r = script[s.n] {
          if r.status == -1 { throw URLError(.networkConnectionLost) }
          if r.status == 1 { s.data.append(body ?? Data()); throw URLError(.timedOut) }  // arrived, answer lost
          return r
        }
        let at = ["Upload-Offset": String(s.data.count), "Location": "https://gw.example/api/v1/meetings/v1/uploads/abc"]
        switch method {
        case "POST":
          let pairs = (headers["Upload-Metadata"] ?? "").split(separator: ",").map { $0.split(separator: " ").map(String.init) }
          metadata.withLock { m in
            m = Dictionary(uniqueKeysWithValues: pairs.map { ($0[0], String(decoding: Data(base64Encoded: $0[1]) ?? Data(), as: UTF8.self)) })
          }
          s.length = Int64(headers["Upload-Length"] ?? "") ?? 0; return UploadReply(status: 201, headers: at)
        case "HEAD": return UploadReply(status: 200, headers: at)
        default:
          guard headers["Upload-Offset"] == String(s.data.count) else { return UploadReply(status: 409, headers: at) }
          s.data.append(body ?? Data())
          var h = ["Upload-Offset": String(s.data.count)]
          if Int64(s.data.count) == s.length { h["X-Recording-Id"] = "rec_new" }
          return UploadReply(status: 204, headers: h)
        }
      }
    }
  }

  @Test func sendsTheWholeFileInChunksToTheProxyPath() async throws {
    let url = try Self.file(RecordingUpload.chunk * 2 + 1000)
    let tus = Tus()
    let sent = Mutex<[Int64]>([])
    let id = try await RecordingUpload.send(url, to: tus, pause: { _ in }) { n, _ in sent.withLock { $0.append(n) } }
    #expect(id == "rec_new")
    #expect(tus.state.withLock { $0.data } == (try Data(contentsOf: url)))
    #expect(tus.state.withLock { $0.calls } == ["POST /v1/uploads", "PATCH /v1/uploads/abc", "PATCH /v1/uploads/abc", "PATCH /v1/uploads/abc"])
    #expect(sent.withLock { $0 }.last == Int64(RecordingUpload.chunk * 2 + 1000))
  }

  /// A call recording says what it is called and which side is whose; any other file says neither.
  @Test func onlyACallRecordingSendsItsTitleAndChannels() async throws {
    let url = try Self.file(2000)
    let start = Date(timeIntervalSince1970: 1_797_514_220)
    let tus = Tus()
    _ = try await RecordingUpload.send(url, to: tus, recordedAt: start, call: .init(app: "Zoom"), pause: { _ in })
    let sent = tus.metadata.withLock { $0 }
    #expect(sent["title"] == "Zoom call" && sent["channels"] == "me,them")
    #expect(sent["filename"] == url.lastPathComponent && sent["recorded_at"] == RecordingUpload.stamp(start))
    let plain = Tus()
    _ = try await RecordingUpload.send(url, to: plain, pause: { _ in })
    #expect(Set(plain.metadata.withLock { $0 }.keys) == ["sha256", "filename", "recorded_at"])
  }

  @Test func theTimeCarriesTheDevicesOffset() throws {
    let start = Date(timeIntervalSince1970: 1_797_514_220)
    #expect(RecordingUpload.stamp(start, in: try #require(TimeZone(secondsFromGMT: 3600))).hasSuffix("+01:00"))
    #expect(ISO8601DateFormatter().date(from: RecordingUpload.stamp(start)) == start)
  }

  @Test func aLostAnswerAsksWhereTheServerIsAndGoesOn() async throws {
    let url = try Self.file(RecordingUpload.chunk + 10)
    // The first chunk arrives but its answer is lost; the connection then drops once.
    let tus = Tus(script: [2: UploadReply(status: 1), 4: UploadReply(status: -1)])
    let id = try await RecordingUpload.send(url, to: tus, pause: { _ in })
    #expect(id == "rec_new")
    #expect(tus.state.withLock { $0.data } == (try Data(contentsOf: url)))
  }

  @Test func aRefusalEndsItInWords() async throws {
    let url = try Self.file(100)
    await #expect(throws: UploadFailure("The file is too big for the server.", refused: true)) {
      try await RecordingUpload.send(url, to: Tus(script: [1: UploadReply(status: 413)]), pause: { _ in })
    }
    // A chunk too big for a proxy: tried again, not given up (the whole file was taken at the create).
    await #expect(throws: UploadFailure("The file is too big for the server.")) {
      try await RecordingUpload.send(url, to: Tus(script: [2: UploadReply(status: 413)]), pause: { _ in })
    }
    // A missing route may be a redeploy: tried again, not given up.
    await #expect(throws: UploadFailure("This server does not take uploads.")) {
      try await RecordingUpload.send(url, to: Tus(script: [1: UploadReply(status: 404)]), pause: { _ in })
    }
  }

  @Test func givesUpAfterFailuresInARow() async throws {
    let url = try Self.file(100)
    let dead = Dictionary(uniqueKeysWithValues: (2...40).map { ($0, UploadReply(status: 503)) })
    await #expect(throws: UploadFailure.self) { try await RecordingUpload.send(url, to: Tus(script: dead), pause: { _ in }) }
  }

  @Test func theProxyPathFromAnyLocation() {
    #expect(RecordingUpload.path("https://gw/api/v1/meetings/v1/uploads/ff", sha: "x") == "/v1/uploads/ff")
    #expect(RecordingUpload.path("/v1/uploads/ff", sha: "x") == "/v1/uploads/ff")
    #expect(RecordingUpload.path(nil, sha: "x") == "/v1/uploads/x")
  }

  @Test func onlyAudioAndVideo() {
    #expect(RecordingUpload.accepts(URL(fileURLWithPath: "/a/Meeting.M4A")))
    #expect(RecordingUpload.accepts(URL(fileURLWithPath: "/a/call.mp4")) && RecordingUpload.accepts(URL(fileURLWithPath: "/a/memo.caf")))
    // The server's AUDIO_EXT (suslik/meetings/server/app/main.py): nothing it would refuse is offered or sent.
    let server: Set<String> = ["m4a", "mp3", "wav", "ogg", "oga", "opus", "aac", "amr", "3gp", "flac", "webm", "mp4", "wma", "caf"]
    #expect(RecordingUpload.extensions.isSubset(of: server), "\(RecordingUpload.extensions.subtracting(server))")
    for refused in ["aiff", "aif", "m4v", "mov", "mkv"] { #expect(!RecordingUpload.accepts(URL(fileURLWithPath: "/a/call.\(refused)")), "\(refused)") }
    #expect(RecordingUpload.contentTypes.count == RecordingUpload.extensions.count, "each kind has a type for the pickers")
    #expect(!RecordingUpload.contentTypes.contains { UTType.quickTimeMovie.conforms(to: $0) || UTType.aiff.conforms(to: $0) })
    #expect(!RecordingUpload.accepts(URL(fileURLWithPath: "/a/notes.pdf")))
  }

  /// The demo answers an upload as Meeting Sync does: the meeting is in the list, processing; the same file again is
  /// the same meeting, not a second one.
  @Test func theDemoListsTheUploadProcessingAndDedupes() async throws {
    let demo = DemoBackend(wordDelay: 0)
    let url = try Self.file(50_000, ext: "mp3")
    let before = try await demo.recordings().count
    let id = try #require(try await RecordingUpload.send(url, to: demo, pause: { _ in }))
    let list = try await demo.recordings()
    #expect(list.count == before + 1)
    let rec = try #require(list.first { $0.id == id })
    #expect(!rec.done && !rec.failed && rec.filename == url.lastPathComponent)
    #expect(try await RecordingUpload.send(url, to: demo, pause: { _ in }) == id)
    #expect(try await demo.recordings().count == before + 1)
  }

  @MainActor @Test func theModelShowsProgressThenLetsTheRowGo() async throws {
    let url = try Self.file(1000)
    let finished = Mutex<String?>(nil)
    let m = MeetingUploads { Tus() }
    m.onFinished = { id in finished.withLock { $0 = id } }
    #expect(m.add([url, URL(fileURLWithPath: "/tmp/not-audio.txt")]) == 1)
    #expect(m.shown.count == 1)
    for _ in 0..<200 where finished.withLock({ $0 }) == nil { try await Task.sleep(nanoseconds: 10_000_000) }
    #expect(finished.withLock { $0 } == "rec_new")
    #expect(m.shown.isEmpty)
  }
}
