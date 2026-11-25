import Foundation
import Testing
@testable import SuslikKit

/// The owner's rule for the live assistant: transcript only, never audio, not on disk and not on the server
/// (2026-11-20). These fail when live code writes anything to disk, when anything new in the app starts writing sound
/// files, or when the live socket could carry bytes instead of text. feature: live.session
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

  static var liveFiles: [URL] { (files("Sources/Suslik/Live") + files("Sources/SuslikKit/Live")) }

  /// Nothing in the live code touches the disk: no files, no audio files, no recorders, no file handles.
  @Test func liveCodeWritesNothing() throws {
    #expect(Self.liveFiles.count >= 7, "live sources not found")
    let banned = ["AVAudioFile", "AVAudioRecorder", "ExtAudioFile", "AudioFileCreate", "AudioFileOpen", ".write(to", "write(toFile",
                  "FileManager", "FileHandle", "createFile", "OutputStream", "fopen(", "NSKeyedArchiver", "UserDefaults.standard.set(", "AVAssetWriter"]
    var hits: [String] = []
    for f in Self.liveFiles {
      for (n, l) in try Self.code(f) where banned.contains(where: { l.contains($0) }) {
        hits.append("\(f.lastPathComponent):\(n): \(l.trimmingCharacters(in: .whitespaces))")
      }
    }
    #expect(hits.isEmpty, "The live assistant keeps no sound and writes nothing:\n\(hits.joined(separator: "\n"))")
  }

  /// Only the voice messages (recorder, Ogg Opus codec for playing them) and the demo's made-up voice notes make sound
  /// files in the whole app.
  @Test func noNewSoundFileWriters() throws {
    let allowed: Set<String> = ["Voice.swift", "OggOpus.swift", "DemoAnswers.swift"]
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
    ]
    for f in frames {
      let j = f.json()
      #expect(j.hasPrefix("{\"") && !j.isEmpty)
      #expect(j.range(of: #"audio|pcm|wav|sample|opus|blob|bytes|buffer"#, options: [.regularExpression, .caseInsensitive]) == nil, "\(j)")
    }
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
