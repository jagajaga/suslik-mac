import Foundation
import Testing
@testable import Suslik
@testable import SuslikKit

// feature: meetings.call_record
/// The call recorder's rules (owner, 2026-12-17): its sound is written only into its own folder in Application
/// Support, leaves the Mac only through the meeting upload (RecordingUpload.send, as Upload Recording… sends a file),
/// and a call's recording is deleted only once the server holds it. Not a call (a voice message) is deleted at once and
/// never sent. These fail when the recorder writes, sends or deletes anywhere else.
@Suite struct RecorderGuardTests {
  static let root = LiveNoAudioGuardTests.root
  static var kit: [URL] { LiveNoAudioGuardTests.files("Sources/SuslikKit/Recorder") }
  static var app: [URL] { LiveNoAudioGuardTests.files("Sources/Suslik/Recorder") }

  static func code(_ name: String) throws -> String {
    let f = try #require((kit + app).first { $0.lastPathComponent == name })
    return try LiveNoAudioGuardTests.code(f).map(\.1).joined(separator: "\n")
  }

  static let diskWriters = ["AVAudioFile(forWriting", "AVAudioRecorder", "AVAssetWriter", "ExtAudioFile", "AudioFileCreate", ".write(to", "write(toFile",
                            "createFile", "FileHandle", "OutputStream", "fopen(", "moveItem", "copyItem", "removeItem", "createDirectory"]

  /// Two files touch the disk: the parts and the joining (RecorderSegments.swift) and the recordings' folders
  /// (RecordingShelf.swift). The capture, the banner and the rest write nothing.
  @Test func onlyTheSegmentsAndTheShelfTouchTheDisk() throws {
    #expect(Self.kit.count >= 5 && Self.app.count >= 4, "recorder sources not found")
    var hits: [String] = []
    for f in Self.kit + Self.app where !["RecorderSegments.swift", "RecordingShelf.swift"].contains(f.lastPathComponent) {
      for (n, l) in try LiveNoAudioGuardTests.code(f) where Self.diskWriters.contains(where: { l.contains($0) }) {
        hits.append("\(f.lastPathComponent):\(n): \(l.trimmingCharacters(in: .whitespaces))")
      }
    }
    #expect(hits.isEmpty, "Only RecorderSegments.swift and RecordingShelf.swift write or delete:\n\(hits.joined(separator: "\n"))")
  }

  /// Where they write: each sound file into the folder it was given (a call's own), the meta into the call's folder,
  /// and that folder is under Application Support/<app>/Recordings.
  @Test func everythingIsWrittenUnderTheRecordersFolder() throws {
    let seg = try Self.code("RecorderSegments.swift")
    #expect(seg.components(separatedBy: "AVAudioFile(forWriting").count - 1 == 2, "the parts and the joined file")
    #expect(seg.contains("AVAudioFile(forWriting: folder.appendingPathComponent(CallSegments.partName(index))"))
    #expect(seg.contains("let temp = output.deletingLastPathComponent().appendingPathComponent(\".joining.m4a\")"))
    #expect(seg.contains("AVAudioFile(forWriting: temp,"))
    let shelf = try Self.code("RecordingShelf.swift")
    #expect(shelf.components(separatedBy: ".write(to").count - 1 == 1)
    #expect(shelf.contains("try data.write(to: folder(m.id).appendingPathComponent(\"meta.json\"), options: .atomic)"))
    #expect(shelf.contains("let (joined, seconds) = try CallSegments.join(parts, into: dir.appendingPathComponent(name))"))
    #expect(shelf.contains("public func folder(_ id: UUID) -> URL { root.appendingPathComponent(id.uuidString) }"))
    #expect(RecordingShelf.standard.root == AppIdentity.current.supportDirectory.appendingPathComponent("Recordings", isDirectory: true))
    // The recorder's own recordings are made through the shelf it was given, nowhere else.
    let rec = try Self.code("CallRecording.swift")
    #expect(rec.contains("static let shared = CallRecording(shelf: .standard,"))
    #expect(rec.contains("RecorderPipe(folder: shelf.folder(m.id)"))
  }

  /// Deleting: a provisional recording (not a call) at once; a ready one only once it is uploaded; a call's parts only
  /// once they are joined into the file that goes up; an account's recordings when it signs out. Nothing else is deleted.
  @Test func aCallIsDeletedOnlyOnceTheServerHasIt() throws {
    let shelf = try Self.code("RecordingShelf.swift")
    #expect(shelf.components(separatedBy: "removeItem").count - 1 == 4)
    #expect(shelf.contains(lines("public func forget(server: String) {",
                                 "    for m in all() where m.server == server { try? FileManager.default.removeItem(at: folder(m.id)) }")))
    func lines(_ l: String...) -> String { l.joined(separator: "\n") }
    #expect(shelf.contains(lines("public func discard(_ m: CallRecordingMeta) {",
                                 "    guard m.state == .provisional else { return }",
                                 "    try? FileManager.default.removeItem(at: folder(m.id))")))
    #expect(shelf.contains(lines("public func uploaded(_ m: CallRecordingMeta) {",
                                 "    guard m.state == .ready else { return }",
                                 "    try? FileManager.default.removeItem(at: folder(m.id))")))
    #expect(shelf.contains(lines("if seconds > 0 {", "      m.state = .ready", "      m.file = name", "      try save(m)",
                                 "      for p in joined { try? FileManager.default.removeItem(at: p) }")))
    let seg = try Self.code("RecorderSegments.swift")
    #expect(seg.components(separatedBy: "removeItem").count - 1 == 2, "the joining's own temporary file and the file it replaces")
    // `uploaded` is called once, right after the upload returned.
    let queue = try Self.code("RecordingQueue.swift")
    #expect(queue.contains(lines("try await send(file, m)", "        shelf.uploaded(m)")))
    let all = try (Self.kit + Self.app).map { try LiveNoAudioGuardTests.code($0).map(\.1).joined(separator: "\n") }.joined(separator: "\n")
    #expect(all.components(separatedBy: ".uploaded(").count - 1 == 1, "uploaded only by the queue")
    #expect(all.components(separatedBy: ".forget(server:").count - 1 == 1, "forgotten only at sign-out")
    let app = try String(contentsOf: PluralGuardTests.root.appendingPathComponent("Sources/Suslik/SuslikApp.swift"), encoding: .utf8)
    #expect(app.contains("CallRecording.shared.signedOut(server: store.session.server)"), "sign-out tells the recorder")
    #expect(all.components(separatedBy: "shelf.discard(").count - 1 == 4, "discarded only by the recorder, for a provisional recording")
    // A folder whose state was already changed is not provisional, so discard would keep it: the failure paths pass
    // the folder as it was made.
    #expect(!all.contains("shelf.discard(m); current = nil") && !all.contains("shelf.discard(m); return false"))
  }

  /// Sending: the recorder talks to no server itself; its recordings go through RecordingUpload.send only.
  @Test func recordingsLeaveOnlyThroughTheMeetingUpload() throws {
    var hits: [String] = []
    let net = ["URLSession", "URLRequest", "meetingsUpload", "webSocket", "NWConnection", "uploadTask", "dataTask", "Process(", "NSTask"]
    for f in Self.kit + Self.app {
      for (n, l) in try LiveNoAudioGuardTests.code(f) where net.contains(where: { l.contains($0) }) { hits.append("\(f.lastPathComponent):\(n)") }
    }
    #expect(hits.isEmpty, "The recorder sends only through RecordingUpload.send:\n\(hits.joined(separator: "\n"))")
    let rec = try Self.code("CallRecording.swift")
    #expect(rec.components(separatedBy: "RecordingUpload.send(").count - 1 == 1)
    #expect(rec.contains("_ = try await RecordingUpload.send(file, to: backend, recordedAt: meta.start)"))
    #expect(rec.contains("send: CallRecording.upload,"))
  }

  /// The sound captured goes into the recording's parts and nowhere else.
  @Test func capturedSoundOnlyGoesIntoTheRecording() throws {
    let rec = try Self.code("CallRecording.swift")
    #expect(rec.components(separatedBy: "sound.start(").count - 1 == 1)
    #expect(rec.contains("sound.start(app: app) { side, samples in pipe.add(side, samples) }"))
    let pipe = try Self.code("CallSound.swift")
    #expect(pipe.contains("mixer.add(side, samples)\n      do { try writer.write(mixer.take()) } catch { failed = true }"))
  }

  /// The live assistant still keeps no sound: the recorder is the one new writer, and it is not in Live's folders.
  @Test func theRecorderIsTheOneNewWriterAndOutsideLive() {
    #expect(!LiveNoAudioGuardTests.liveFiles.contains { $0.path.contains("/Recorder/") })
  }
}
