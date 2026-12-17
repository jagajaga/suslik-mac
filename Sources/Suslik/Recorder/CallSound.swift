@preconcurrency import AVFoundation
import Foundation
import Observation
import SuslikKit

// feature: meetings.call_record
/// Where a call's two sides come from, as 48 kHz mono samples: his microphone ("mine") and the call app's sound
/// ("theirs"). The app's is `MacCallSound`; tests give a synthetic one.
@MainActor
protocol CallSound: AnyObject {
  /// Starts hearing; each side's samples go to `sink` (from any queue).
  func start(app: String, sink: @escaping @Sendable (StereoMixer.Side, [Float]) -> Void)
  func stop()
  /// It is a call (held 10 s): what may ask for a permission starts now; until then only what is already allowed
  /// runs, so a voice message never brings up a permission prompt.
  func confirmed()
  /// The microphone could not be used (not allowed, none): the others only.
  var micMissing: Bool { get }
  /// The others are probably not heard (System Audio Recording not allowed): his microphone only.
  var othersMissing: Bool { get }
}

/// One side's buffers, in any format, as 48 kHz mono floats.
final class MonoResampler: @unchecked Sendable {
  private let lock = NSLock()
  private var converter: AVAudioConverter?
  private var from: AVAudioFormat?
  static let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: StereoMixer.rate, channels: 1, interleaved: false)!

  func convert(_ b: AVAudioPCMBuffer) -> [Float] {
    lock.withLock {
      if from != b.format {
        from = b.format
        converter = AVAudioConverter(from: b.format, to: Self.target)
        converter?.downmix = true
      }
      guard let c = converter, b.frameLength > 0 else { return [] }
      let capacity = AVAudioFrameCount(Double(b.frameLength) * StereoMixer.rate / b.format.sampleRate) + 1024
      guard let out = AVAudioPCMBuffer(pcmFormat: Self.target, frameCapacity: capacity) else { return [] }
      var given = false
      var error: NSError?
      c.convert(to: out, error: &error) { _, status in
        if given { status.pointee = .noDataNow; return nil }
        given = true
        status.pointee = .haveData
        return b
      }
      guard error == nil, let d = out.floatChannelData else { return [] }
      return Array(UnsafeBufferPointer(start: d[0], count: Int(out.frameLength)))
    }
  }
}

/// The Mac's own: the microphone without voice processing (Live's runs beside it with its own), and a process tap on
/// the call's apps (the whole output when none plays), retapped as Live's is (CallApps.next).
@MainActor @Observable
final class MacCallSound: CallSound {
  private var mic: MicCapture?
  private var tap: CallAudioTap?
  private var widened = false
  private var ticker: Task<Void, Never>?
  private(set) var micMissing = false
  private(set) var othersMissing = false
  private var stopped = false

  @ObservationIgnored private var toMine: SoundSink?
  @ObservationIgnored private var toTheirs: SoundSink?
  /// The first call has been recorded: System Audio Recording has been asked for (the tap asks the first time).
  static let askedKey = "callRecorderAskedSystemAudio"

  func start(app: String, sink: @escaping @Sendable (StereoMixer.Side, [Float]) -> Void) {
    stopped = false
    let mine = MonoResampler(), theirs = MonoResampler()
    toMine = { b in sink(.mine, mine.convert(b)) }
    toTheirs = { b in sink(.theirs, theirs.convert(b)) }
    // Before the call is confirmed, only what asks nothing: the microphone if it is allowed, the tap once it was asked.
    if MicCapture.permission == .authorized { startMic() }
    if UserDefaults.standard.bool(forKey: Self.askedKey) { startTap() }
  }

  func confirmed() {
    if mic == nil, !micMissing {
      Task {
        if await MicCapture.requestPermission() { if !stopped, mic == nil { startMic() } } else { micMissing = true }
      }
    }
    if tap == nil, !othersMissing {
      UserDefaults.standard.set(true, forKey: Self.askedKey)
      startTap()
    }
  }

  private func startMic() {
    guard let toMine else { return }
    let m = MicCapture(voiceProcessing: false)
    do { try m.start(toMine); mic = m } catch { micMissing = true }
  }

  private func startTap() {
    guard let toTheirs, tap == nil else { return }
    let pick = CallApps.pick(CallAudioTap.processes())
    let t = CallAudioTap(name: "Suslik call recorder")
    do { try t.start(pick, sink: toTheirs); tap = t } catch {
      let whole = CallAudioTap(name: "Suslik call recorder")
      if (try? whole.start(.everything, sink: toTheirs)) != nil { tap = whole } else { othersMissing = true }
    }
    ticker?.cancel()
    ticker = Task { [weak self] in
      while !Task.isCancelled {
        try? await Task.sleep(for: .seconds(2))
        self?.retap(toTheirs)
      }
    }
  }

  /// Every 2 s while recording: the call's sound followed as Live follows it (a stalled tap made again, an app that
  /// starts playing added, a silent app's tap widened to the whole output), and whether System Audio Recording is
  /// probably not allowed.
  private var retaps = 0

  private func retap(_ sink: @escaping SoundSink) {
    retaps += 1
    guard let tap else {
      // No tap could be made at the start (the output device switching, not allowed): the whole output is tried again
      // every 10 s, so the rest of the call has the others once it can.
      guard retaps % 5 == 0 else { return }
      let whole = CallAudioTap(name: "Suslik call recorder")
      if (try? whole.start(.everything, sink: sink)) != nil { self.tap = whole; othersMissing = false }
      return
    }
    guard let current = tap.tapped else { return }
    let procs = CallAudioTap.processes()
    let hearing = tap.meter.hearing
    othersMissing = CallApps.probablyNotAllowed(current: current, processes: procs, hearing: hearing)
    var next = CallApps.next(current: current, widened: widened, processes: procs, hearing: hearing)
    // Not allowed, as it seems: the whole output is tapped again every 10 s (as Live does), so allowing System Audio
    // Recording in Settings takes effect in this call, not only the next.
    if next == nil, othersMissing, retaps % 5 == 0 { next = .everything }
    guard let next else { return }
    if !current.ids.isEmpty, next.ids.isEmpty, !hearing.stalled { widened = true }
    let fresh = CallAudioTap(name: "Suslik call recorder")
    guard (try? fresh.start(next, sink: sink)) != nil else { return }
    tap.stop()
    self.tap = fresh
  }

  func stop() {
    stopped = true
    ticker?.cancel(); ticker = nil
    mic?.stop(); mic = nil
    tap?.stop(); tap = nil
  }
}

/// The samples of both sides lined up (StereoMixer) and written in parts (SegmentWriter), on a queue of its own.
final class RecorderPipe: @unchecked Sendable {
  private let queue = DispatchQueue(label: "suslik.recorder.write")
  private var mixer = StereoMixer()
  private let writer: SegmentWriter
  private var open = true
  /// When the first side's first sound began: the file starts there, and the other side lines up with it.
  private var started: Date?
  /// A part could not be written (the disk is full): the banner says so.
  private(set) var failed = false

  init(folder: URL, seconds: Double = CallSegments.seconds) { writer = SegmentWriter(folder: folder, seconds: seconds) }

  func add(_ side: StereoMixer.Side, _ samples: [Float]) {
    guard !samples.isEmpty else { return }
    let arrived = Date()
    queue.async { [self] in
      guard open else { return }
      // A side's first buffer: it lines up with the other by when it arrived (the first side starts the file).
      if !mixer.hasBegun(side) {
        let began = arrived.addingTimeInterval(-Double(samples.count) / StereoMixer.rate)
        if started == nil { started = began }
        mixer.begin(side, late: began.timeIntervalSince(started ?? began))
      }
      mixer.add(side, samples)
      do { try writer.write(mixer.take()) } catch { failed = true }
    }
  }

  /// Whether a part could not be written so far.
  var writeFailed: Bool { queue.sync { failed } }

  /// The rest written and the last part closed (the end of the call, Stop, the app quitting).
  func close() {
    queue.sync {
      guard open else { return }
      open = false
      try? writer.write(mixer.flush())
      writer.close()
    }
  }
}
