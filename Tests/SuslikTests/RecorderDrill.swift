import Foundation
import Testing
@testable import Suslik
@testable import SuslikKit

// feature: meetings.call_record
/// The call recorder on a real Mac, in real time, uploading over HTTP: scripts/recorder-e2e.sh runs each phase as its
/// own test process against a stub of the meetings service's uploads (scripts/tus_stub.py), and kills the `record`
/// phase with SIGKILL mid-call. Synthetic sound in place of the microphone and the tap (a build Mac has neither a
/// microphone nor anyone to allow it); the detector, the parts, the joining, the recovery and the upload are the app's.
///
///   SUSLIK_RECORDER_DRILL=voice|clip|call|record|recover SUSLIK_RECORDER_DIR=DIR SUSLIK_RECORDER_SERVER=http://127.0.0.1:PORT \
///     swift test --filter RecorderDrill
@MainActor @Suite(.serialized) struct RecorderDrill {
  static let env = ProcessInfo.processInfo.environment

  static func log(_ s: String) {
    print("[drill] \(s)")
    fflush(stdout)
  }

  /// The real CallWatcher: Core Audio calls its listeners on their own queue, and they must reach the main actor
  /// without a trap. Another process starts playing (afplay, a synthetic tone): the process list changes.
  ///   SUSLIK_RECORDER_WATCH=1 swift test --filter RecorderDrill/theWatcherHearsAnotherProcess
  @Test func theWatcherHearsAnotherProcess() async throws {
    guard Self.env["SUSLIK_RECORDER_WATCH"] == "1" else { return }
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("watch-\(UUID().uuidString).m4a")
    defer { try? FileManager.default.removeItem(at: url) }
    let dir = url.deletingPathExtension()
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let w = SegmentWriter(folder: dir, seconds: 30)
    let n = Int(3 * StereoMixer.rate)
    try w.write((0..<(2 * n)).map { 0.3 * sin(Float($0 / 2) * 2 * .pi * 440 / Float(StereoMixer.rate)) })
    w.close()
    defer { try? FileManager.default.removeItem(at: dir) }
    final class Seen { var calls = 0; var offMain = 0 }
    let seen = Seen()
    let watcher = CallWatcher()
    watcher.start { seen.calls += 1; if !Thread.isMainThread { seen.offMain += 1 } }
    defer { watcher.stop() }
    let play = Process()
    play.executableURL = URL(fileURLWithPath: "/usr/bin/afplay")
    play.arguments = [dir.appendingPathComponent("part-0001.m4a").path]
    try play.run()
    for _ in 0..<50 where seen.calls == 0 { try await Task.sleep(for: .milliseconds(100)) }
    play.terminate()
    Self.log("watch: \(seen.calls) calls, \(seen.offMain) off the main thread, afplay \(play.isRunning ? "running" : "ended \(play.terminationStatus)")")
    #expect(seen.calls > 0, "Core Audio's change reached the watcher")
    #expect(seen.offMain == 0)
  }

  /// Seconds of the call so far, in real time, in steps of 0.5 s: the tone pushed and the detector told each step.
  static func run(_ rec: CallRecording, _ sound: FakeSound, seconds: Double, mic: Bool, theirs: Float = 0.25, each: (Double) -> Void = { _ in }) async {
    var t = 0.0
    while t < seconds {
      try? await Task.sleep(for: .milliseconds(500))
      sound.push(0.5, theirs: theirs)
      rec.update(CallRecordingTests.zoom(mic: mic, playing: mic))
      rec.tick()
      t += 0.5
      each(t)
    }
  }

  @Test func drill() async throws {
    guard let phase = Self.env["SUSLIK_RECORDER_DRILL"], let dir = Self.env["SUSLIK_RECORDER_DIR"],
          let server = Self.env["SUSLIK_RECORDER_SERVER"] else { return }
    let shelf = RecordingShelf(root: URL(fileURLWithPath: dir))
    let sound = FakeSound()
    let defaults = try #require(UserDefaults(suiteName: "callrec-drill-\(UUID().uuidString)"))
    let rec = CallRecording(shelf: shelf, sound: { sound }, server: { server }, send: { file, meta in
      _ = try await RecordingUpload.send(file, to: GatewayClient(server: server, token: "drill"), recordedAt: meta.start, call: .init(app: meta.app))
    }, defaults: defaults, watcher: nil)
    rec.partSeconds = 5
    rec.sendsBySelf = false
    func files() -> [String] {
      (FileManager.default.enumerator(atPath: dir)?.allObjects as? [String] ?? []).filter { $0.hasSuffix(".m4a") || $0.hasSuffix(".json") }.sorted()
    }
    switch phase {
    case "voice":
      // A voice message: the microphone held 5 s while sound plays, then let go.
      rec.update(CallRecordingTests.zoom(mic: true))
      await Self.run(rec, sound, seconds: 5, mic: true) { t in if t == 2.5 { Self.log("voice: while held: \(files())") } }
      rec.update(CallRecordingTests.zoom(mic: false, playing: false))
      try await Task.sleep(for: .seconds(6))
      rec.tick()
      await rec.settle()
      await rec.queue.runOnce()
      Self.log("voice: phase \(rec.phase), files after: \(files())")
      #expect(rec.phase == .idle)
      #expect(files().isEmpty)
    case "clip":
      // A 15 s voice message in an app that keeps a silent output open, its start sound heard.
      rec.update(CallRecordingTests.zoom(mic: true))
      await Self.run(rec, sound, seconds: 1, mic: true)
      await Self.run(rec, sound, seconds: 14, mic: true, theirs: 0) { t in if t == 13 { Self.log("clip: while held: \(rec.phase) \(files())") } }
      rec.update(CallRecordingTests.zoom(mic: false, playing: true))
      try await Task.sleep(for: .seconds(6))
      rec.tick()
      await rec.settle()
      await rec.queue.runOnce()
      Self.log("clip: phase \(rec.phase), files after: \(files())")
      #expect(rec.phase == .idle)
      #expect(files().isEmpty)
    case "call":
      // A call of SUSLIK_RECORDER_SECONDS (16), hung up, saved and uploaded; deleted once the server has it.
      rec.update(CallRecordingTests.zoom(mic: true))
      await Self.run(rec, sound, seconds: Self.env["SUSLIK_RECORDER_SECONDS"].flatMap(Double.init) ?? 16, mic: true)
      Self.log("call: \(rec.phase)")
      #expect(rec.recording)
      rec.update(CallRecordingTests.zoom(mic: false, playing: false))
      try await Task.sleep(for: .seconds(5.5))
      rec.tick()
      await rec.settle()
      Self.log("call: saved: \(files())")
      let ready = shelf.all()
      #expect(ready.map(\.state) == [.ready])
      if let m = ready.first, let f = shelf.file(m) { Self.log("call: joined \(f.lastPathComponent), \(CallSegments.duration(f) ?? 0) s") }
      await rec.queue.runOnce()
      Self.log("call: after upload: \(files()), status \(rec.queue.status)")
      #expect(files().isEmpty)
    case "record":
      // A call that is killed (SIGKILL from the script) once at least three parts are closed.
      rec.update(CallRecordingTests.zoom(mic: true))
      await Self.run(rec, sound, seconds: 120, mic: true) { t in
        let parts = shelf.all().first.map { CallSegments.parts(in: shelf.folder($0.id)) } ?? []
        let closed = parts.filter { CallSegments.duration($0) != nil }.count
        Self.log(String(format: "record: t=%.1f %@ closed parts %d of %d", t, "\(rec.phase)", closed, parts.count))
      }
    case "recover":
      Self.log("recover: before: \(files())")
      rec.start()
      await rec.settle()
      for m in shelf.all() { Self.log("recover: \(m.state) \(m.file ?? "-") \(shelf.file(m).flatMap(CallSegments.duration) ?? 0) s") }
      await rec.queue.runOnce()
      Self.log("recover: after upload: \(files()), status \(rec.queue.status)")
      #expect(files().isEmpty)
    default:
      Issue.record("unknown phase \(phase)")
    }
  }
}
