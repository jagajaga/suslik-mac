import AVFoundation
import Foundation
import Testing
@testable import Suslik
@testable import SuslikKit

/// A real run of the live pipeline on a Mac, without a call: speech files go through the app's own recognizers (both
/// languages, as at the start of a call), the language detection, the segmenter and, when a server is given, the
/// session with the gateway (a question and the end of the call). Also opens the Core Audio tap on the whole system
/// output while a file plays, to check the tap and its aggregate device come up and deliver sound buffers.
///
///   SUSLIK_LIVE_SELFTEST=DIR (en.aiff, ru.aiff: `say -v Samantha -o en.aiff …`, `say -v Milena -o ru.aiff …`)
///   [SUSLIK_LIVE_SERVER=https://… SUSLIK_LIVE_TOKEN_FILE=…]  swift test --filter LiveSelfTest
@MainActor @Suite(.serialized) struct LiveSelfTest {
  static var dir: String? { ProcessInfo.processInfo.environment["SUSLIK_LIVE_SELFTEST"] }

  /// Feeds a file to a recognizer in 100 ms buffers (as the capture does), then finishes it.
  nonisolated static func recognize(_ url: URL, locale: String, offset: Double = 0) async throws -> [LiveRecognizer.Result] {
    let file = try AVAudioFile(forReading: url)
    let rec = LiveRecognizer(channel: .call, locale: Locale(identifier: locale), callStart: Date().addingTimeInterval(-offset))
    let results = ResultBox()
    try await rec.start { results.add($0) }
    let chunk = AVAudioFrameCount(file.processingFormat.sampleRate / 10)
    while file.framePosition < file.length {
      guard let b = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: chunk) else { break }
      try file.read(into: b, frameCount: chunk)
      if b.frameLength == 0 { break }
      rec.feed(b)
    }
    await rec.finish()
    return results.all
  }

  final class ResultBox: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [LiveRecognizer.Result] = []
    func add(_ r: LiveRecognizer.Result) { lock.withLock { items.append(r) } }
    var all: [LiveRecognizer.Result] { lock.withLock { items } }
  }

  @Test func transcribesAndDetectsTheLanguage() async throws {
    guard let dir = Self.dir else { return }
    for (file, expected) in [("en.aiff", "en-US"), ("ru.aiff", "ru-RU")] {
      let url = URL(fileURLWithPath: dir).appendingPathComponent(file)
      var picker = LanguagePicker(candidates: ["en-US", "ru-RU"])
      var finals: [String: [LiveRecognizer.Result]] = [:]
      for locale in ["en-US", "ru-RU"] {
        try await LiveRecognizer.prepare(Locale(identifier: locale)) { _ in }
        let rs = try await Self.recognize(url, locale: locale).filter(\.isFinal)
        finals[locale] = rs
        for r in rs { picker.add(locale: locale, text: r.text, confidence: r.confidence) }
        print("[selftest] \(file) via \(locale): mean confidence \(String(format: "%.2f", picker.mean(locale))): \(rs.map(\.text).joined(separator: " "))")
      }
      let lang = picker.decision(elapsed: 60)
      print("[selftest] \(file): language \(lang ?? "?")")
      #expect(lang == expected)
      var seg = LiveSegmenter()
      var segments: [LiveSegment] = []
      for r in finals[expected] ?? [] { segments += seg.add(TranscriptPiece(speaker: .them, text: r.text, start: r.start, end: r.end, lang: String(expected.prefix(2)))) }
      segments += seg.flush(now: .infinity, force: true)
      for s in segments { print("[selftest] segment \(s.seq) [\(LiveController.clock(s.t0))–\(LiveController.clock(s.t1))] \(s.speaker): \(s.text)") }
      #expect(!segments.isEmpty)
      let text = segments.map(\.text).joined(separator: " ").lowercased()
      #expect(expected == "en-US" ? text.contains("budget") : text.contains("бюджет"), "\(text)")
    }
  }

  @Test func theSystemOutputTapComesUpAndDeliversSound() async throws {
    guard let dir = Self.dir else { return }
    LiveDiagnostics.shared.begin(LiveController.diagnosticsHeader())
    let procs = CallAudioTap.processes()
    LiveDiagnostics.shared.processes(procs, why: "selftest")
    print("[selftest] processes with audio: \(procs.map { "\($0.bundleID.isEmpty ? "?" : $0.bundleID)\($0.playing ? " (playing)" : "")" }.joined(separator: ", "))")
    let tap = CallAudioTap()
    let frames = ResultCount()
    try tap.start(CallApps.Pick(ids: [], name: nil)) { b in frames.add(Int(b.frameLength)) }
    let play = Process()
    play.executableURL = URL(fileURLWithPath: "/usr/bin/afplay")
    play.arguments = [URL(fileURLWithPath: dir).appendingPathComponent("en.aiff").path]
    try play.run()
    play.waitUntilExit()
    await until("sound from the tap") { frames.value > 0 }
    let peak = tap.meter.take()
    tap.stop()
    print("[selftest] tap: \(frames.value) frames, peak \(peak) (0 = silence: System Audio Recording not allowed for this process)")
    LiveDiagnostics.shared.note("call: \(tap.counts.take())")
    print("[selftest] diagnostics report:\n\(LiveDiagnostics.shared.report())")
    #expect(frames.value > 0)
  }

  /// The path a call in an app takes: the process playing is found in Core Audio's list, tapped alone, and its tap
  /// delivers buffers; then CallApps.next keeps that tap while it plays and widens it if it stays silent.
  @Test func anAppsTapDeliversSound() async throws {
    guard let dir = Self.dir else { return }
    LiveDiagnostics.shared.begin(["selftest: an app's tap"])
    let play = Process()
    play.executableURL = URL(fileURLWithPath: "/usr/bin/afplay")
    play.arguments = [URL(fileURLWithPath: dir).appendingPathComponent("en.aiff").path]
    try play.run()
    defer { if play.isRunning { play.terminate() } }
    var mine: CallApps.Process?
    await until("afplay in Core Audio's list, playing") {
      mine = CallAudioTap.processes().first { $0.pid == play.processIdentifier && $0.playing }
      return mine != nil
    }
    let app = try #require(mine)
    let tap = CallAudioTap()
    let frames = ResultCount()
    let pick = CallApps.Pick(ids: [app.id], name: "afplay")
    try tap.start(pick) { b in frames.add(Int(b.frameLength)) }
    await until("sound from the app's tap") { frames.value > 0 }
    let procs = CallAudioTap.processes()
    LiveDiagnostics.shared.processes(procs, why: "selftest")
    let hearing = tap.meter.hearing
    LiveDiagnostics.shared.note("call: \(tap.counts.take()); stalled \(hearing.stalled)")
    play.waitUntilExit()
    tap.stop()
    print("[selftest] app tap on afplay (object \(app.id)): \(frames.value) frames\n\(LiveDiagnostics.shared.report())")
    #expect(frames.value > 0)
    #expect(!hearing.stalled)
  }

  /// The call channel as Live runs it: four recognizers at once (English and Russian, call and microphone, as while
  /// the language is detected), the call's fed speech in the aggregate's shape (512 frames, through TapSound.mono,
  /// about real time), the microphone fed its own silence. The call's English recognizer must write the words down
  /// ("bar for others, but no recognition", 2026-12-01). Shapes: the usual tap (48 kHz stereo float32 interleaved),
  /// and a 16" MacBook Pro's speakers (44.1 kHz, their own 6-channel stream of noise before the tap's stereo one:
  /// "tap format: -2", 2026-12-02).
  @Test(arguments: [false, true]) func theCallChannelTranscribesTapShapedSound(macBookProSpeakers: Bool) async throws {
    guard let dir = Self.dir else { return }
    let file = try AVAudioFile(forReading: URL(fileURLWithPath: dir).appendingPathComponent("en.aiff"))
    let rate: Double = macBookProSpeakers ? 44_100 : 48_000
    let tapFormat = try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 2, interleaved: true))
    let own = try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 2, interleaved: true)).streamDescription.pointee
    var six = own
    six.mChannelsPerFrame = 6; six.mBytesPerFrame = 24; six.mBytesPerPacket = 24
    let streams = macBookProSpeakers ? [six, own] : [own]
    let (shape, index) = TapSound.shape(streams: streams, tap: own)
    #expect(index == streams.count - 1)
    print("[selftest] tap shape: \(streams.map(TapSound.describe)) → buffers \(String(describing: shape.buffers))")
    let micFormat = try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 1, interleaved: false))
    // The file in the tap's shape.
    let whole = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
    try file.read(into: whole)
    let conv = try #require(AVAudioConverter(from: file.processingFormat, to: tapFormat))
    let shaped = try #require(AVAudioPCMBuffer(pcmFormat: tapFormat, frameCapacity: AVAudioFrameCount(Double(whole.frameLength) * rate / file.processingFormat.sampleRate) + 4096))
    var given = false
    var err: NSError?
    conv.convert(to: shaped, error: &err) { _, status in
      if given { status.pointee = .endOfStream; return nil }
      given = true; status.pointee = .haveData; return whole
    }
    #expect(err == nil && shaped.frameLength > 0)

    let start = Date()
    var recs: [String: LiveRecognizer] = [:]
    let results: [String: ResultBox] = ["call|en-US": ResultBox(), "call|ru-RU": ResultBox(), "mic|en-US": ResultBox(), "mic|ru-RU": ResultBox()]
    for locale in ["en-US", "ru-RU"] {
      try await LiveRecognizer.prepare(Locale(identifier: locale)) { _ in }
      for channel in [LiveChannel.call, .mic] {
        let key = "\(channel.rawValue)|\(locale)"
        let r = LiveRecognizer(channel: channel, locale: Locale(identifier: locale), callStart: start)
        let box = results[key]!
        try await r.start { box.add($0) }
        recs[key] = r
      }
    }
    let silence = try #require(AVAudioPCMBuffer(pcmFormat: micFormat, frameCapacity: 512))
    silence.frameLength = 512
    let bytes = Int(tapFormat.streamDescription.pointee.mBytesPerFrame)
    var at: AVAudioFrameCount = 0
    // Two seconds of the call's silence first, then the speech, then two more seconds.
    let pad = AVAudioFrameCount(2 * rate)
    let noise = AudioBufferList.allocate(maximumBuffers: 1)
    defer { free(noise.unsafeMutablePointer) }
    let noiseData = UnsafeMutablePointer<Float>.allocate(capacity: 512 * 6)
    defer { noiseData.deallocate() }
    for i in 0..<(512 * 6) { noiseData[i] = Float.random(in: -0.5...0.5) }
    noise[0] = AudioBuffer(mNumberChannels: 6, mDataByteSize: UInt32(512 * 24), mData: noiseData)
    while at < shaped.frameLength + 2 * pad {
      let chunk = try #require(AVAudioPCMBuffer(pcmFormat: tapFormat, frameCapacity: 512))
      chunk.frameLength = 512
      let dst = chunk.audioBufferList.pointee.mBuffers.mData!
      memset(dst, 0, 512 * bytes)
      if at >= pad, at - pad < shaped.frameLength {
        let n = min(512, Int(shaped.frameLength - (at - pad)))
        memcpy(dst, shaped.audioBufferList.pointee.mBuffers.mData!.advanced(by: Int(at - pad) * bytes), n * bytes)
      }
      // The IO proc's list: the speakers' own stream (noise) first, then the tap's.
      let list = AudioBufferList.allocate(maximumBuffers: streams.count)
      defer { free(list.unsafeMutablePointer) }
      if macBookProSpeakers { list[0] = noise[0] }
      list[streams.count - 1] = chunk.audioBufferList.pointee.mBuffers
      let copied = try #require(TapSound.mono(UnsafePointer(list.unsafePointer), shape: shape))
      for (key, r) in recs { r.feed(key.hasPrefix("call") ? copied : silence) }
      at += 512
      try await Task.sleep(nanoseconds: 10_000_000)
    }
    for r in recs.values { await r.finish() }
    for (key, r) in recs.sorted(by: { $0.key < $1.key }) {
      print("[selftest] \(key): \(r.snapshot.line): \(results[key]!.all.filter(\.isFinal).map(\.text).joined(separator: " "))")
    }
    let heard = results["call|en-US"]!.all.filter(\.isFinal).map(\.text).joined(separator: " ").lowercased()
    #expect(heard.contains("budget"), "the call's English recognizer wrote: \(heard)")
    #expect(recs["call|en-US"]!.snapshot.errors.isEmpty)
  }

  /// Speech at 24 kHz labelled 48 kHz (the output device changed its rate under the tap) reaches the recognizer at
  /// twice its speed: its words still come (measured), but its times are half the real ones, and the other way round
  /// they run ahead of the call's clock and the segmenter waits for them. Labelled with its true rate (TapFormat's
  /// correction from CallApps.trueRate) the words and their times are right.
  @Test func aWrongTapRateBreaksTheTimes() async throws {
    guard let dir = Self.dir else { return }
    let file = try AVAudioFile(forReading: URL(fileURLWithPath: dir).appendingPathComponent("en.aiff"))
    let whole = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
    try file.read(into: whole)
    let real = try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 24_000, channels: 2, interleaved: true))
    let conv = try #require(AVAudioConverter(from: file.processingFormat, to: real))
    let shaped = try #require(AVAudioPCMBuffer(pcmFormat: real, frameCapacity: AVAudioFrameCount(Double(whole.frameLength) * 24_000 / file.processingFormat.sampleRate) + 4096))
    var given = false
    var err: NSError?
    conv.convert(to: shaped, error: &err) { _, status in
      if given { status.pointee = .endOfStream; return nil }
      given = true; status.pointee = .haveData; return whole
    }
    try await LiveRecognizer.prepare(Locale(identifier: "en-US")) { _ in }
    let seconds = Double(shaped.frameLength) / 24_000
    func run(labelled rate: Double) async throws -> (text: String, end: Double) {
      let label = try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 2, interleaved: true))
      let r = LiveRecognizer(channel: .call, locale: Locale(identifier: "en-US"), callStart: Date())
      let box = ResultBox()
      try await r.start { box.add($0) }
      let bytes = 8
      var at: AVAudioFrameCount = 0
      while at < shaped.frameLength {
        let n = min(512, shaped.frameLength - at)
        let chunk = try #require(AVAudioPCMBuffer(pcmFormat: label, frameCapacity: 512))
        chunk.frameLength = n
        memcpy(chunk.audioBufferList.pointee.mBuffers.mData!, shaped.audioBufferList.pointee.mBuffers.mData!.advanced(by: Int(at) * bytes), Int(n) * bytes)
        r.feed(chunk)
        at += n
      }
      await r.finish()
      let text = box.all.filter(\.isFinal).map(\.text).joined(separator: " ")
      let end = box.all.filter(\.isFinal).map(\.end).max() ?? 0
      print("[selftest] 24 kHz speech (\(String(format: "%.1f", seconds)) s) labelled \(Int(rate)) Hz: last word ends at \(String(format: "%.1f", end)) s; \(r.snapshot.line): \(text)")
      return (text.lowercased(), end)
    }
    let wrong = try await run(labelled: 48_000)
    let right = try await run(labelled: CallApps.trueRate(frames: 24_000 * 4, seconds: 4, claimed: 48_000) ?? 48_000)
    #expect(wrong.end < seconds * 0.6, "labelled at twice its rate, its times are halved")
    #expect(right.end > seconds * 0.8 && right.end <= seconds + 0.5)
    #expect(right.text.contains("budget"), "\(right.text)")
  }

  final class ResultCount: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    func add(_ k: Int) { lock.withLock { n += k } }
    var value: Int { lock.withLock { n } }
  }

  /// With a server: the transcript goes to /api/v1/live, a question is answered, the call becomes a meeting.
  @Test func aCallThroughTheGateway() async throws {
    guard let dir = Self.dir, let server = ProcessInfo.processInfo.environment["SUSLIK_LIVE_SERVER"],
          let tokenFile = ProcessInfo.processInfo.environment["SUSLIK_LIVE_TOKEN_FILE"],
          let token = try? String(contentsOfFile: tokenFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines) else { return }
    let client = LiveClient(transport: GatewayLiveTransport(server: server, token: token))
    let session = try await client.start(lang: "auto", app: "Self-test", event: LiveEventInfo(title: "Live assistant self-test"))
    print("[selftest] session \(session.id)")
    var seg = LiveSegmenter()
    var offset = 0.0
    for (file, locale) in [("en.aiff", "en-US"), ("ru.aiff", "ru-RU")] {
      let rs = try await Self.recognize(URL(fileURLWithPath: dir).appendingPathComponent(file), locale: locale).filter(\.isFinal)
      for r in rs {
        for s in seg.add(TranscriptPiece(speaker: .them, text: r.text, start: r.start + offset, end: r.end + offset, lang: String(locale.prefix(2)))) { await client.send(s) }
      }
      offset += 20
    }
    for s in seg.flush(now: .infinity, force: true) { await client.send(s) }
    await client.send(LiveSegment(seq: seg.nextSeq, speaker: .me, t0: offset + 1, t1: offset + 4, text: "Okay, so the marketing budget is forty thousand dollars for next quarter."))
    let started = Date()
    let qid = try await client.ask("How much do they want for marketing, and for which period?", voice: false)
    var answer = ""
    var quotes: [LiveQuote] = []
    var firstText: Double?
    for await f in client.frames {
      guard case .answer(qid, let state, let text, let qs, let error) = f else { continue }
      if firstText == nil, text != nil { firstText = Date().timeIntervalSince(started) }
      if state == "done" { answer = text ?? ""; quotes = qs; break }
      if state == "error" { Issue.record("answer error: \(error ?? "")"); break }
    }
    print("[selftest] answer after \(String(format: "%.1f", Date().timeIntervalSince(started))) s (first text \(String(format: "%.1f", firstText ?? -1)) s): \(answer)")
    for q in quotes { print("[selftest]   quote \(LiveController.clock(q.t)) \(q.speaker): \(q.text)") }
    #expect(answer.contains("40") || answer.lowercased().contains("forty") || answer.contains("сорок"))
    let ended = try await client.end(discard: ProcessInfo.processInfo.environment["SUSLIK_LIVE_KEEP"] == nil)
    print("[selftest] ended: \(ended?.state ?? "?") \(ended?.meeting?.link ?? "")")
    await client.close()
  }
}
