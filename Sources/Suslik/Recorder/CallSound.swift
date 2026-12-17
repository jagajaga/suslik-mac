@preconcurrency import AVFoundation
import Foundation
import Observation
import os
import SuslikKit

// feature: meetings.call_record
/// Where a call's two sides come from, as 48 kHz mono samples: his microphone ("mine") and the call app's sound
/// ("theirs"). The app's is `MacCallSound`; tests give a synthetic one.
@MainActor
protocol CallSound: AnyObject {
  /// Starts hearing; each side's samples go to `sink` (from any queue).
  func start(app: String, sink: @escaping @Sendable (StereoMixer.Side, [Float]) -> Void)
  func stop()
  /// It is a call: what may ask for a permission starts now, and everything the call may play is heard; until then only
  /// what is already allowed runs, so a voice message never brings up a permission prompt, and only the app itself is
  /// heard, so a song playing beside a voice message is not taken for the others.
  func confirmed()
  /// Silence from the others means they are silent: they are tapped, and System Audio Recording is known to be allowed.
  /// False when it can't be told (then silence proves nothing: CallDetector.Evidence.deaf).
  var hearsOthers: Bool { get }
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

/// A microphone being heard (MicCapture; a fake in tests).
protocol MicSource: AnyObject {
  func start(_ sink: @escaping SoundSink) throws
  func stop()
  /// No buffers for a few seconds: it stopped without saying so.
  var stalled: Bool { get }
}

extension MicCapture: MicSource {
  var stalled: Bool { meter.hearing.stalled }
}

/// A process tap being heard (CallAudioTap; a fake in tests).
protocol TapSource: AnyObject {
  func start(_ pick: CallApps.Pick, sink: @escaping SoundSink) throws
  func stop()
  var tapped: CallApps.Pick? { get }
  var hearing: CallApps.Hearing { get }
}

extension CallAudioTap: TapSource {
  var hearing: CallApps.Hearing { meter.hearing }
}

/// Whether macOS lets Suslik record system audio. No public call tells, and a denied tap hears zeros, as a silent app
/// does; this asks the privacy database as the system's own check does. Found at run time: should a later macOS lack
/// it, the answer is nil, "not known", and the recorder takes silence as no proof.
enum SystemAudioPermission {
  private typealias Preflight = @convention(c) (CFString, CFDictionary?) -> Int
  private static let preflight: Preflight? = {
    guard let lib = dlopen("/System/Library/PrivateFrameworks/TCC.framework/Versions/A/TCC", RTLD_NOW),
          let f = dlsym(lib, "TCCAccessPreflight") else { return nil }
    return unsafeBitCast(f, to: Preflight.self)
  }()

  /// True: allowed. False: denied, or not asked yet. Nil: not known.
  static var allowed: Bool? { preflight.map { $0("kTCCServiceAudioCapture" as CFString, nil) == 0 } }
}

/// What MacCallSound hears with; tests put their own in.
@MainActor
struct CallDevices {
  var mic: @MainActor () -> MicSource = { MicCapture(voiceProcessing: false) }
  var tap: @MainActor () -> TapSource = { CallAudioTap(name: "Suslik call recorder") }
  var processes: @MainActor () -> [CallApps.Process] = { CallAudioTap.processes() }
  var micAllowed: @MainActor () -> Bool = { MicCapture.permission == .authorized }
  var askForMic: @MainActor () async -> Bool = { await MicCapture.requestPermission() }
  var systemAudioAllowed: @MainActor () -> Bool? = { SystemAudioPermission.allowed }
  var defaults: UserDefaults = .standard
  /// Seconds between two looks at the microphone and the tap (nil: tests call `look` themselves).
  var every: Double? = 2
}

/// The Mac's own: the microphone without voice processing (Live's runs beside it with its own), and a process tap: on
/// the app that may be in a call, then, once it is a call, on every call app that plays (the whole output when none
/// does), retapped as Live's is (CallApps.next). Both are looked at every 2 s and started again when they stopped.
@MainActor @Observable
final class MacCallSound: CallSound {
  private var mic: MicSource?
  private var tap: TapSource?
  private var widened = false
  private var ticker: Task<Void, Never>?
  private(set) var micMissing = false
  private(set) var othersMissing = false
  private var stopped = false
  private var isCall = false
  private var app = ""
  private var looks = 0
  /// macOS's answer about System Audio Recording, read at each look.
  private var allowed: Bool?

  @ObservationIgnored private let devices: CallDevices
  @ObservationIgnored private var toMine: SoundSink?
  @ObservationIgnored private var toTheirs: SoundSink?
  /// The first call has been recorded: System Audio Recording has been asked for (the tap asks the first time).
  static let askedKey = "callRecorderAskedSystemAudio"

  init(devices: CallDevices = CallDevices()) { self.devices = devices }

  /// The running tap was made while it was allowed (one made before hears zeros until it is made again), and did not
  /// fail since.
  private var tapHears = false
  var hearsOthers: Bool { tap != nil && tapHears && allowed == true }

  func start(app: String, sink: @escaping @Sendable (StereoMixer.Side, [Float]) -> Void) {
    stopped = false
    self.app = app
    let mine = MonoResampler(), theirs = MonoResampler()
    toMine = { b in sink(.mine, mine.convert(b)) }
    toTheirs = { b in sink(.theirs, theirs.convert(b)) }
    allowed = devices.systemAudioAllowed()
    // Before the call is confirmed, only what asks nothing: the microphone if it is allowed, the tap if it is or was asked.
    if devices.micAllowed() { startMic() }
    if mayTap { startTap() }
    guard let every = devices.every else { return }
    ticker = Task { [weak self] in
      while !Task.isCancelled {
        try? await Task.sleep(for: .seconds(every))
        self?.look()
      }
    }
  }

  func confirmed() {
    isCall = true
    if mic == nil {
      Task {
        let ok = await devices.askForMic()
        guard !stopped else { return }
        if !ok { micMissing = true } else if mic == nil { startMic() }
      }
    }
    if tap == nil {
      devices.defaults.set(true, forKey: Self.askedKey)
      startTap()
    }
  }

  private var mayTap: Bool { allowed == true || devices.defaults.bool(forKey: Self.askedKey) }

  private func startMic() {
    guard !stopped, let toMine else { return }
    let m = devices.mic()
    do { try m.start(toMine); mic = m; micMissing = false } catch { m.stop(); mic = nil; micMissing = true }
  }

  private func startTap() {
    guard !stopped, tap == nil, let toTheirs else { return }
    let procs = devices.processes()
    let first = isCall ? CallApps.pick(procs) : CallApps.pick(procs, of: app)
    if let first, let t = started(first, toTheirs) { tap = t; othersMissing = false; return }
    // The whole output only for a call: before that it would take any sound for the app's.
    if isCall, let t = started(.everything, toTheirs) { tap = t; othersMissing = false; return }
    othersMissing = true
  }

  private func started(_ pick: CallApps.Pick, _ sink: @escaping SoundSink) -> TapSource? {
    let t = devices.tap()
    do { try t.start(pick, sink: sink); tapHears = allowed == true; return t } catch { t.stop(); return nil }
  }

  /// Every 2 s while recording: both sides still heard?
  func look() {
    // Cancelling the ticker ends its sleep at once: one last look comes after `stop`, and must start nothing.
    guard !stopped else { return }
    looks += 1
    allowed = devices.systemAudioAllowed()
    lookAtMic()
    lookAtTap()
  }

  /// A microphone that failed to start (the input device switching as the call starts) or stopped giving sound (a
  /// failed restart mid-call) is started afresh; `micMissing` says so until it is heard again.
  private func lookAtMic() {
    guard devices.micAllowed() else { return }
    if let mic {
      guard mic.stalled else { return }
      mic.stop()
      self.mic = nil
    }
    startMic()
  }

  /// The call's sound followed as Live follows it (a stalled tap made again, an app that starts playing added, a silent
  /// app's tap widened to the whole output), and whether System Audio Recording is probably not allowed.
  private func lookAtTap() {
    guard let tap, let current = tap.tapped else {
      // No tap could be made (the output device switching, not allowed): tried again every 10 s, so the rest of the
      // call has the others once it can.
      if self.tap == nil, looks % 5 == 0, mayTap { startTap() }
      return
    }
    guard let toTheirs else { return }
    let procs = devices.processes()
    let hearing = tap.hearing
    var next: CallApps.Pick?
    if isCall {
      othersMissing = CallApps.probablyNotAllowed(current: current, processes: procs, hearing: hearing)
      next = CallApps.next(current: current, widened: widened, processes: procs, hearing: hearing)
      // Not allowed, as it seems: the whole output is tapped again every 10 s (as Live does), so allowing System Audio
      // Recording in Settings takes effect in this call, not only the next.
      if next == nil, othersMissing, looks % 5 == 0 { next = .everything }
    } else {
      next = CallApps.next(current: current, processes: procs, of: app, hearing: hearing)
      // Allowed only now: this tap goes on hearing nothing.
      if allowed == true, !tapHears { next = next ?? current }
    }
    guard let next else { return }
    if !current.ids.isEmpty, next.ids.isEmpty, !hearing.stalled { widened = true }
    guard let fresh = started(next, toTheirs) else {
      if hearing.stalled { tapHears = false }
      return
    }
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
  /// How long the others have been heard, counted as their sound comes.
  private let meter = OSAllocatedUnfairLock(initialState: AudibleMeter())
  /// Called (from any queue) at each half second more of the others' sound.
  private let onHeard: (@Sendable () -> Void)?

  init(folder: URL, seconds: Double = CallSegments.seconds, onHeard: (@Sendable () -> Void)? = nil) {
    writer = SegmentWriter(folder: folder, seconds: seconds)
    self.onHeard = onHeard
  }

  /// Seconds of the others' sound above silence so far.
  var heard: TimeInterval { meter.withLock { $0.seconds } }

  func add(_ side: StereoMixer.Side, _ samples: [Float]) {
    guard !samples.isEmpty else { return }
    if side == .theirs {
      let more = meter.withLock { m -> Bool in
        let before = Int(m.seconds * 2)
        m.add(samples)
        return Int(m.seconds * 2) > before
      }
      if more { onHeard?() }
    }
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

  /// Waits until all that came so far is written.
  func settle() { queue.sync {} }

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
