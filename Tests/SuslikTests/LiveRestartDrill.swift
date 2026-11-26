import AVFoundation
import Foundation
import Testing
@testable import Suslik
@testable import SuslikUI
@testable import SuslikKit

/// The restart drill (the design notes § Surviving restarts): a spoken file goes through the app's own
/// recognizer in real time (100 ms buffers, as the capture delivers them), the segmenter and the live client to a
/// gateway; part way through, the gateway is restarted by a command. When the call ends, every segment the Mac made
/// must be in the meeting the gateway saved: none lost, none twice.
///
///   SUSLIK_LIVE_DRILL=DIR (drill.aiff: `say -v Samantha -o drill.aiff -f script.txt`)
///   SUSLIK_LIVE_DRILL_SERVER=http://127.0.0.1:8790 (suslik/scripts/live-drill-gateway.mjs)
///   SUSLIK_LIVE_DRILL_OUT=…/meetings.jsonl (what that gateway's meetings stub saved)
///   SUSLIK_LIVE_DRILL_RESTART='…' (shell command that restarts it; run at SUSLIK_LIVE_DRILL_AT of the file, 0.4)
///   swift test --filter LiveRestartDrill
@MainActor @Suite(.serialized) struct LiveRestartDrill {
  static let env = ProcessInfo.processInfo.environment

  final class Box: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [LiveRecognizer.Result] = []
    func add(_ r: LiveRecognizer.Result) { lock.withLock { items.append(r) } }
    func take() -> [LiveRecognizer.Result] { lock.withLock { defer { items = [] }; return items } }
  }

  @Test func aRestartMidCallLosesNoSegment() async throws {
    guard let dir = Self.env["SUSLIK_LIVE_DRILL"], let server = Self.env["SUSLIK_LIVE_DRILL_SERVER"],
          let out = Self.env["SUSLIK_LIVE_DRILL_OUT"] else { return }
    let restart = Self.env["SUSLIK_LIVE_DRILL_RESTART"]
    let at = Double(Self.env["SUSLIK_LIVE_DRILL_AT"] ?? "") ?? 0.4
    let url = URL(fileURLWithPath: dir).appendingPathComponent("drill.aiff")
    let file = try AVAudioFile(forReading: url)
    let seconds = Double(file.length) / file.processingFormat.sampleRate
    print("[drill] \(String(format: "%.0f", seconds)) s of speech; restart at \(Int(at * 100)) %")

    try await LiveRecognizer.prepare(Locale(identifier: "en-US")) { _ in }
    let journals = FileManager.default.temporaryDirectory.appendingPathComponent("live-drill-\(UUID().uuidString)")
    let client = LiveClient(transport: GatewayLiveTransport(server: server, token: "drill"), journalDir: journals)
    let session = try await client.start(lang: "en", app: "Restart drill", event: LiveEventInfo(title: "Restart drill"))
    print("[drill] session \(session.id)")
    let callStart = Date()
    let rec = LiveRecognizer(channel: .call, locale: Locale(identifier: "en-US"), callStart: callStart)
    let box = Box()
    try await rec.start { box.add($0) }
    var seg = LiveSegmenter()
    var made: [LiveSegment] = []
    func take() async {
      for r in box.take() where r.isFinal {
        for s in seg.add(TranscriptPiece(speaker: .them, text: r.text, start: r.start, end: r.end, lang: "en")) { made.append(s); await client.send(s) }
      }
      for s in seg.flush(now: Date().timeIntervalSince(callStart)) { made.append(s); await client.send(s) }
    }

    let chunk = AVAudioFrameCount(file.processingFormat.sampleRate / 10)
    var restarted = false
    var restartTask: Task<Int32, Never>?
    while file.framePosition < file.length {
      guard let b = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: chunk) else { break }
      try file.read(into: b, frameCount: chunk)
      if b.frameLength == 0 { break }
      rec.feed(b)
      try await Task.sleep(for: .milliseconds(100))
      await take()
      if !restarted, Double(file.framePosition) / Double(file.length) >= at, let restart {
        restarted = true
        print("[drill] restarting the gateway at \(String(format: "%.1f", Date().timeIntervalSince(callStart))) s, \(made.count) segments made")
        restartTask = Task.detached {
          let p = Process()
          p.executableURL = URL(fileURLWithPath: "/bin/zsh")
          p.arguments = ["-c", restart]
          try? p.run()
          p.waitUntilExit()
          return p.terminationStatus
        }
      }
    }
    await rec.finish()
    try await Task.sleep(for: .milliseconds(500))
    await take()
    for s in seg.flush(now: .infinity, force: true) { made.append(s); await client.send(s) }
    if let restartTask { print("[drill] restart command exited \(await restartTask.value)") }
    print("[drill] made \(made.count) segments; ending")
    let stopAt = Date()
    let ended = try await client.end(discard: false, timeout: 120)
    print("[drill] ended: \(ended?.state ?? "nil") \(String(format: "%.1f", Date().timeIntervalSince(stopAt))) s after Stop")
    #expect(LiveJournal.pending(in: journals).isEmpty, "the journal goes once the call is saved")
    await client.close()

    let saved = (try? String(contentsOfFile: out, encoding: .utf8)) ?? ""
    let meeting = saved.split(separator: "\n").compactMap { line -> [String: Any]? in
      guard let o = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any], o["external_id"] as? String == "live:\(session.id)" else { return nil }
      return o
    }.last
    let got = (meeting?["segments"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }
    let want = made.map(\.text)
    let missing = want.filter { !got.contains($0) }
    print("[drill] meeting has \(got.count) of \(want.count) segments; missing \(missing.count)")
    for m in missing { print("[drill]   missing: \(m)") }
    #expect(ended?.state == "saved")
    #expect(missing.isEmpty)
    #expect(got.count == want.count)
  }
}
