import Foundation
import Testing
@testable import SuslikKit

/// The owner's rule for the live assistant: transcript only, never audio, not on disk and not on the server
/// (2026-11-20). These fail when live code writes anything but the transcript journal to disk, when the journal could
/// hold anything but transcript text, when anything new in the app starts writing sound files, or when the live socket
/// could carry bytes instead of text. feature: live.session
@Suite struct LiveNoAudioGuardTests {
  static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

  static func files(_ dir: String) -> [URL] {
    let e = FileManager.default.enumerator(at: root.appendingPathComponent(dir), includingPropertiesForKeys: nil)
    return (e?.allObjects as? [URL] ?? []).filter { $0.pathExtension == "swift" }
  }

  static func code(_ f: URL) throws -> [(Int, String)] {
    try String(contentsOf: f, encoding: .utf8).components(separatedBy: "\n").enumerated()
      .map { ($0.offset + 1, $0.element) }
      .filter { !$0.1.trimmingCharacters(in: .whitespaces).hasPrefix("//") && !$0.1.trimmingCharacters(in: .whitespaces).hasPrefix("///") }
  }

  static var liveFiles: [URL] { (files("Sources/Suslik/Live") + files("Sources/SuslikKit/Live") + [root.appendingPathComponent("iOS/App/LiveScreen.swift")]) }

  /// Nothing in the live code touches the disk: no files, no audio files, no recorders, no file handles. The one
  /// exception is the transcript journal (LiveJournal.swift, since 2026-11-25: a call must survive the gateway going
  /// away), held to text below.
  @Test func liveCodeWritesNothing() throws {
    #expect(Self.liveFiles.count >= 9, "live sources not found")
    let banned = ["AVAudioFile", "AVAudioRecorder", "ExtAudioFile", "AudioFileCreate", "AudioFileOpen", ".write(to", "write(toFile",
                  "FileManager", "FileHandle", "createFile", "OutputStream", "fopen(", "NSKeyedArchiver", "UserDefaults.standard.set(", "AVAssetWriter"]
    var hits: [String] = []
    for f in Self.liveFiles where f.lastPathComponent != "LiveJournal.swift" {
      for (n, l) in try Self.code(f) where banned.contains(where: { l.contains($0) }) {
        hits.append("\(f.lastPathComponent):\(n): \(l.trimmingCharacters(in: .whitespaces))")
      }
    }
    #expect(hits.isEmpty, "The live assistant keeps no sound and writes nothing:\n\(hits.joined(separator: "\n"))")
  }

  /// The journal writes one thing: an `Entry` (text and numbers: a segment, the call's settings, its session id, the
  /// end) encoded as a JSON line. No sound type appears in it.
  @Test func theJournalWritesTranscriptEntriesOnly() throws {
    let src = try String(contentsOf: Self.root.appendingPathComponent("Sources/SuslikKit/Live/LiveJournal.swift"), encoding: .utf8)
    let code = try Self.code(Self.root.appendingPathComponent("Sources/SuslikKit/Live/LiveJournal.swift")).map(\.1).joined(separator: "\n")
    #expect(code.components(separatedBy: "handle.write(").count == 2, "one write to the file in the journal")
    for t in ["write(to", "write(toFile"] { #expect(!code.contains(t), "the journal writes with \(t)") }
    #expect(code.contains("createFile(atPath: url.path, contents: nil"), "the file starts empty")
    #expect(code.contains("guard let handle, var d = try? JSONEncoder().encode(e) else { return }"))
    #expect(code.contains("try? handle.write(contentsOf: d)"))
    #expect(code.contains("private func write(_ e: Entry)"))
    for t in ["AVAudio", "Buffer", "sample", "[Float]", "[Int16]", "UInt8", "AudioFile"] { #expect(!code.contains(t), "the journal mentions \(t)") }
    let entry = src.components(separatedBy: "public struct Entry")[1].components(separatedBy: "\n  }")[0]
    for t in ["Data", "URL", "Any"] { #expect(!entry.contains(": \(t)"), "Entry carries \(t)") }
  }

  /// Only the voice messages (recorder, Ogg Opus codec for playing them), the demo's made-up voice notes and the call
  /// recorder's parts (RecorderSegments.swift, held to its own folder and the meeting upload by RecorderGuardTests) make
  /// sound files in the whole app.
  @Test func noNewSoundFileWriters() throws {
    let allowed: Set<String> = ["Voice.swift", "OggOpus.swift", "DemoAnswers.swift", "RecorderSegments.swift"]
    var hits: [String] = []
    for f in Self.files("Sources") where !allowed.contains(f.lastPathComponent) {
      for (n, l) in try Self.code(f) where ["AVAudioRecorder(", "AVAudioFile(forWriting", "ExtAudioFileCreate", "AudioFileCreate", "AVAssetWriter("].contains(where: { l.contains($0) }) {
        hits.append("\(f.lastPathComponent):\(n)")
      }
    }
    #expect(hits.isEmpty, "A new place writes sound files:\n\(hits.joined(separator: "\n"))")
  }

  /// The live socket sends text: the connection's send takes a String, the real socket sends `.string` only, and no
  /// frame the app sends has a Data, buffer or sample field.
  @Test func theLiveSocketCarriesTextOnly() throws {
    let client = try String(contentsOf: Self.root.appendingPathComponent("Sources/SuslikKit/Live/LiveClient.swift"), encoding: .utf8)
    #expect(client.contains("func send(_ text: String) async throws"))
    #expect(!client.contains("send(.data"), "the live socket must not send binary frames")
    #expect(client.components(separatedBy: "task.send(").count == 2, "one place sends on the socket")
    #expect(client.contains("task.send(.string(text))"))
    let proto = try String(contentsOf: Self.root.appendingPathComponent("Sources/SuslikKit/Live/LiveProtocol.swift"), encoding: .utf8)
    let out = proto.components(separatedBy: "public enum LiveOutFrame")[1].components(separatedBy: "public func json()")[0]
    for t in ["Data", "AVAudio", "Buffer", "sample", "[Float]", "[Int16]", "UInt8"] { #expect(!out.contains(t), "LiveOutFrame carries \(t)") }
    // And as sent: every frame type is text, and none has a sound-like field.
    let frames: [LiveOutFrame] = [
      .start(id: "s", lang: "auto", app: "Zoom", event: LiveEventInfo(title: "t", attendees: [LiveAttendee(name: "A")])),
      .resume(id: "r", session: "S"), .segment(session: "S", LiveSegment(seq: 1, speaker: .me, t0: 0, t1: 1, text: "hi")),
      .lang(session: "S", lang: "ru"), .ask(id: "q", session: "S", question: "?", voice: true),
      .quick(id: "q", session: "S", action: .catchup, question: "Catch up"), .end(id: "e", session: "S", discard: false),
      .end(id: "e", session: "S", discard: false, count: 12),
    ]
    for f in frames {
      let j = f.json()
      #expect(j.hasPrefix("{\"") && !j.isEmpty)
      #expect(j.range(of: #"audio|pcm|wav|sample|opus|blob|bytes|buffer"#, options: [.regularExpression, .caseInsensitive]) == nil, "\(j)")
    }
  }

  /// The iPhone's microphone (feature: live.room) has one sink, and that sink feeds the recognizer.
  @Test func theIPhoneMicrophoneOnlyFeedsTheRecognizer() throws {
    let src = try String(contentsOf: Self.root.appendingPathComponent("iOS/App/LiveScreen.swift"), encoding: .utf8)
    #expect(src.components(separatedBy: "try m.start {").count == 2, "one place starts the iPhone's microphone")
    #expect(src.contains("try m.start { buffer in r.feed(buffer) }"))
    #expect(src.components(separatedBy: "installTap(").count - 1 == 1)
    #expect(src.contains("input.installTap(onBus: 0, bufferSize: 4096, format: format) { buffer, _ in sink(buffer) }"))
  }

  /// The capture hands sound to the recognizers and nowhere else.
  @Test func capturedSoundOnlyGoesToTheRecognizers() throws {
    let controller = try String(contentsOf: Self.root.appendingPathComponent("Sources/Suslik/Live/LiveController.swift"), encoding: .utf8)
    // Every sink the capture is given feeds recognizers.
    let sinks = controller.components(separatedBy: "for r in rs { r.feed(").count - 1
    #expect(sinks >= 2)
    for (n, l) in try Self.code(Self.root.appendingPathComponent("Sources/Suslik/Live/LiveController.swift")) where l.contains("AVAudioPCMBuffer") {
      Issue.record("LiveController.swift:\(n) handles sound buffers itself: \(l)")
    }
  }
}
