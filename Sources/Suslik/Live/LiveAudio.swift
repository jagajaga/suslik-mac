import AppKit
@preconcurrency import AVFoundation
import AudioToolbox
import CoreAudio
import Foundation
import SuslikKit
import SuslikUI

// feature: live.call_audio
// The two sounds of a call, in memory only. The microphone (me) through AVAudioEngine with voice processing, so the
// call playing from the speakers is mostly cancelled out of it; the call app's sound (them) through a Core Audio
// process tap on its processes, or on the whole system output when no call app is found. Buffers go straight to the
// recognizers; nothing here writes a file or sends a byte anywhere (LiveNoAudioGuardTests).

/// A copy of one buffer of sound, handed to a recognizer.
typealias SoundSink = @Sendable (AVAudioPCMBuffer) -> Void

/// How loud a channel is (the panel's level) and whether sound arrives; written from the audio queues, read on main.
final class SoundMeter: @unchecked Sendable {
  private let lock = NSLock()
  private var peak: Float = 0
  private var lastBuffer = Date()
  private var lastSound = Date()
  /// Below this a sample is silence (a muted call still plays digital zeros or dither).
  static let floor: Float = 0.001

  func note(_ b: AVAudioPCMBuffer) {
    var p: Float = 0
    if b.format.commonFormat == .pcmFormatFloat32 {
      for buf in UnsafeMutableAudioBufferListPointer(b.mutableAudioBufferList) {
        guard let d = buf.mData else { continue }
        let n = Int(buf.mDataByteSize) / MemoryLayout<Float>.size
        let f = d.assumingMemoryBound(to: Float.self)
        var i = 0
        while i < n { p = max(p, abs(f[i])); i += 4 }
      }
    }
    let now = Date()
    lock.withLock {
      peak = max(peak, p)
      lastBuffer = now
      if p > Self.floor { lastSound = now }
    }
  }

  /// The loudest sample since the last call (0…1), and starts over.
  func take() -> Float { lock.withLock { defer { peak = 0 }; return min(peak, 1) } }

  /// Whether buffers come and how long they have been silent.
  var hearing: CallApps.Hearing {
    let now = Date()
    return lock.withLock { CallApps.Hearing(stalled: now.timeIntervalSince(lastBuffer) > 3, quietFor: now.timeIntervalSince(lastSound)) }
  }
}

/// Buffers and the loudest sample since the last read, for the diagnostics (written on audio queues, read on main).
final class BufferCount: @unchecked Sendable {
  private let lock = NSLock()
  private var buffers = 0
  private var frames = 0
  private var peak: Float = 0
  private var since = Date()

  func add(_ b: AVAudioPCMBuffer) {
    var p: Float = 0
    if b.format.commonFormat == .pcmFormatFloat32 {
      for buf in UnsafeMutableAudioBufferListPointer(b.mutableAudioBufferList) {
        guard let d = buf.mData else { continue }
        let f = d.assumingMemoryBound(to: Float.self)
        let n = Int(buf.mDataByteSize) / MemoryLayout<Float>.size
        var i = 0
        while i < n { p = max(p, abs(f[i])); i += 4 }
      }
    }
    lock.withLock { buffers += 1; frames += Int(b.frameLength); peak = max(peak, p) }
  }

  /// "12.0 buffers/s, 48000 frames/s, peak 0.0312" since the last call, and starts over.
  func take() -> String {
    lock.withLock {
      let s = max(Date().timeIntervalSince(since), 0.001)
      defer { buffers = 0; frames = 0; peak = 0; since = Date() }
      return String(format: "%.1f buffers/s, %.0f frames/s, peak %.4f", Double(buffers) / s, Double(frames) / s, peak)
    }
  }
}

/// The owner's microphone.
final class MicCapture: @unchecked Sendable {
  private let engine = AVAudioEngine()
  /// Echo cancellation (Live's). The call recorder runs without it: a second voice-processing unit beside Live's
  /// would fight it, and the recording keeps the microphone as it is.
  private let voiceProcessing: Bool
  init(voiceProcessing: Bool = true) { self.voiceProcessing = voiceProcessing }
  private(set) var running = false
  let meter = SoundMeter()
  let counts = BufferCount()

  static var permission: AVAuthorizationStatus { AVCaptureDevice.authorizationStatus(for: .audio) }

  static func requestPermission() async -> Bool {
    switch permission {
    case .authorized: return true
    case .notDetermined: return await AVCaptureDevice.requestAccess(for: .audio)
    default: return false
    }
  }

  private var sink: SoundSink?
  private var observer: NSObjectProtocol?

  func start(_ sink: @escaping SoundSink) throws {
    self.sink = sink
    try startEngine()
    // A device change mid-call (headphones connected, the call app opening the mic) stops the engine: start it again.
    observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
      guard let self, self.running else { return }
      self.engine.inputNode.removeTap(onBus: 0)
      self.engine.stop()
      try? self.startEngine()
    }
  }

  private func startEngine() throws {
    guard let base = sink else { return }
    let meter = meter, counts = counts
    let sink: SoundSink = { b in meter.note(b); counts.add(b); base(b) }
    let input = engine.inputNode
    // Echo cancellation of what the speakers play (the call); other sound is not ducked.
    if voiceProcessing {
      do {
        try input.setVoiceProcessingEnabled(true)
        input.voiceProcessingOtherAudioDuckingConfiguration = AVAudioVoiceProcessingOtherAudioDuckingConfiguration(enableAdvancedDucking: false, duckingLevel: .min)
      } catch {
        try? input.setVoiceProcessingEnabled(false)
      }
    }
    let format = input.outputFormat(forBus: 0)
    LiveDiagnostics.shared.note("mic: voice processing \(input.isVoiceProcessingEnabled), format \(format)")
    guard format.sampleRate > 0, format.channelCount > 0 else { throw LiveAudioError.noMicrophone }
    input.installTap(onBus: 0, bufferSize: 4096, format: format) { buffer, _ in sink(buffer) }
    engine.prepare()
    do {
      try engine.start()
      LiveDiagnostics.shared.note("mic: started")
    } catch {
      LiveDiagnostics.shared.note("mic: start failed (\(error.localizedDescription)), plain input")
      // Some devices refuse voice processing: plain input then.
      input.removeTap(onBus: 0)
      try? input.setVoiceProcessingEnabled(false)
      let plain = input.outputFormat(forBus: 0)
      input.installTap(onBus: 0, bufferSize: 4096, format: plain) { buffer, _ in sink(buffer) }
      try engine.start()
    }
    running = true
  }

  func stop() {
    if let observer { NotificationCenter.default.removeObserver(observer) }
    observer = nil
    guard running else { return }
    running = false
    engine.inputNode.removeTap(onBus: 0)
    engine.stop()
  }
}

enum LiveAudioError: LocalizedError {
  case noMicrophone
  case core(String, OSStatus)
  var errorDescription: String? {
    switch self {
    case .noMicrophone: String(localized: "No microphone found.")
    case .core(let what, let status): String(localized: "Could not hear the call (\(what): \(Int(status))).")
    }
  }
}

/// The tap's format as its frames really are: which of the aggregate's buffers are the tap's and their format (read
/// when the tap starts, read again when the device's rate or the stream's format changes), and the mono format the
/// recognizers are given, its rate corrected by the rate the frames arrive at (CallApps.trueRate). Read on the IO thread.
final class TapFormat: @unchecked Sendable {
  private let lock = NSLock()
  private var shape: TapSound.Shape
  private var current: AVAudioFormat
  private var frames = 0
  private var since = Date()
  private var windows = 0
  init(_ s: TapSound.Shape) { shape = s; current = s.mono }
  /// The mono format the recognizers are given.
  var format: AVAudioFormat { lock.withLock { current } }
  var now: (shape: TapSound.Shape, rate: Double) { lock.withLock { (shape, current.sampleRate) } }

  func set(_ s: TapSound.Shape, why: String) {
    let f = s.mono
    let old = lock.withLock { () -> AVAudioFormat in defer { shape = s; current = f; frames = 0; since = Date(); windows = 0 }; return current }
    LiveDiagnostics.shared.note("tap: format \(old.sampleRate) → \(TapSound.describe(s.stream)), buffers \(s.buffers.map { "\($0)" } ?? "last") (\(why))")
  }

  private func set(rate: Double, why: String) {
    let f = TapSound.mono(rate: rate)
    let old = lock.withLock { () -> AVAudioFormat in defer { current = f; frames = 0; since = Date(); windows = 0 }; return current }
    if old != f { LiveDiagnostics.shared.note("tap: format \(old.sampleRate) → \(f.sampleRate) Hz, 1 ch (\(why))") }
  }

  /// Counts arriving frames; every 4 s checks their rate against the format's (the first window is skipped: the device
  /// may burst while it starts).
  func count(_ n: Int) {
    let fix: (Double, Double)? = lock.withLock {
      frames += n
      let s = Date().timeIntervalSince(since)
      guard s >= 4 else { return nil }
      defer { frames = 0; since = Date(); windows += 1 }
      guard windows > 0, let rate = CallApps.trueRate(frames: frames, seconds: s, claimed: current.sampleRate) else { return nil }
      return (rate, Double(frames) / s)
    }
    if let (rate, measured) = fix { set(rate: rate, why: String(format: "frames arrive at %.0f a second", measured)) }
  }
}

/// The app a WebKit helper process works for: what the system holds responsible for it (the app Privacy & Security
/// names when a page asks for the microphone). Found at run time; nil when it does not say.
enum WebKitHost {
  private typealias Responsible = @convention(c) (pid_t) -> pid_t
  private static let responsible: Responsible? = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid")
    .map { unsafeBitCast($0, to: Responsible.self) }

  static func bundleID(of pid: pid_t) -> String? {
    guard let host = responsible?(pid), host > 0, host != pid else { return nil }
    return NSRunningApplication(processIdentifier: host)?.bundleIdentifier
  }
}

/// Core Audio's processes with sound, and the tap on the call's ones.
final class CallAudioTap: @unchecked Sendable {
  private var tap = AudioObjectID(kAudioObjectUnknown)
  private var aggregate = AudioObjectID(kAudioObjectUnknown)
  private var proc: AudioDeviceIOProcID?
  private let queue = DispatchQueue(label: "suslik.live.tap")
  /// The format its buffers are given in (the diagnostics say its rate).
  private(set) var tapFormat: TapFormat?
  private var listeners: [(AudioObjectID, AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = []
  private(set) var tapped: CallApps.Pick?
  /// Its level and whether sound arrives (silence all along: nothing playing, or System Audio Recording not allowed;
  /// no buffers: the output device went away, which stops them without an error).
  let meter = SoundMeter()
  let counts = BufferCount()

  /// Every process Core Audio lists, with its bundle id and whether it is playing now.
  static func processes() -> [CallApps.Process] {
    var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyProcessObjectList, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    var size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size) == noErr, size > 0 else { return [] }
    var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
    guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &ids) == noErr else { return [] }
    let me = ProcessInfo.processInfo.processIdentifier
    return ids.compactMap { id in
      guard let pid: pid_t = read(id, kAudioProcessPropertyPID), pid != me else { return nil }
      let own: String = readString(id, kAudioProcessPropertyBundleID) ?? ""
      let bundle = CallApps.isWebKitHelper(own) ? CallApps.owner(own, host: WebKitHost.bundleID(of: pid)) : own
      let playing: UInt32 = read(id, kAudioProcessPropertyIsRunningOutput) ?? 0
      let input: UInt32 = read(id, kAudioProcessPropertyIsRunningInput) ?? 0
      return CallApps.Process(id: id, bundleID: bundle, playing: playing != 0, pid: pid, recording: input != 0)
    }
  }

  private static func read<T>(_ obj: AudioObjectID, _ sel: AudioObjectPropertySelector) -> T? {
    var addr = AudioObjectPropertyAddress(mSelector: sel, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    var size = UInt32(MemoryLayout<T>.size)
    let p = UnsafeMutablePointer<T>.allocate(capacity: 1)
    defer { p.deallocate() }
    guard AudioObjectGetPropertyData(obj, &addr, 0, nil, &size, p) == noErr else { return nil }
    return p.pointee
  }

  private static func readString(_ obj: AudioObjectID, _ sel: AudioObjectPropertySelector) -> String? {
    var addr = AudioObjectPropertyAddress(mSelector: sel, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    var size = UInt32(MemoryLayout<CFString?>.size)
    var value: Unmanaged<CFString>?
    guard AudioObjectGetPropertyData(obj, &addr, 0, nil, &size, &value) == noErr, let v = value else { return nil }
    return v.takeRetainedValue() as String
  }

  private static func ownProcessObject() -> AudioObjectID? {
    var pid = ProcessInfo.processInfo.processIdentifier
    var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    var obj = AudioObjectID(kAudioObjectUnknown)
    var size = UInt32(MemoryLayout<AudioObjectID>.size)
    guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, UInt32(MemoryLayout<pid_t>.size), &pid, &size, &obj) == noErr,
          obj != kAudioObjectUnknown else { return nil }
    return obj
  }

  /// The device the call plays to (its clock drives the aggregate; when it changes the tap stalls and is made again).
  private static func defaultOutput() throws -> (id: AudioObjectID, uid: String) {
    var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    var dev = AudioObjectID(0)
    var size = UInt32(MemoryLayout<AudioObjectID>.size)
    let s = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &dev)
    guard s == noErr, let uid = readString(dev, kAudioDevicePropertyDeviceUID) else { throw LiveAudioError.core("output device", s) }
    return (dev, uid)
  }

  /// The default output and input devices, for the diagnostics.
  static func describeDevices() -> [String] {
    [("default output", kAudioHardwarePropertyDefaultOutputDevice), ("default system output", kAudioHardwarePropertyDefaultSystemOutputDevice),
     ("default input", kAudioHardwarePropertyDefaultInputDevice)].map { label, sel in
      var addr = AudioObjectPropertyAddress(mSelector: sel, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
      var dev = AudioObjectID(0)
      var size = UInt32(MemoryLayout<AudioObjectID>.size)
      let s = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &dev)
      return "\(label): " + (s == noErr ? describeDevice(dev) : "none (\(s))")
    }
  }

  /// "…'s AirPods Pro (id 91), Bluetooth, 24000 Hz, in 1 / out 2 streams".
  static func describeDevice(_ dev: AudioObjectID) -> String {
    let name = readString(dev, kAudioObjectPropertyName).map(LiveDiagnostics.deviceName) ?? "?"
    let transport: UInt32 = read(dev, kAudioDevicePropertyTransportType) ?? 0
    let kinds: [UInt32: String] = [
      kAudioDeviceTransportTypeBuiltIn: "built-in", kAudioDeviceTransportTypeBluetooth: "Bluetooth", kAudioDeviceTransportTypeBluetoothLE: "Bluetooth LE",
      kAudioDeviceTransportTypeUSB: "USB", kAudioDeviceTransportTypeAggregate: "aggregate", kAudioDeviceTransportTypeVirtual: "virtual",
      kAudioDeviceTransportTypeHDMI: "HDMI", kAudioDeviceTransportTypeDisplayPort: "DisplayPort", kAudioDeviceTransportTypeAirPlay: "AirPlay",
      kAudioDeviceTransportTypeThunderbolt: "Thunderbolt", kAudioDeviceTransportTypeContinuityCaptureWired: "Continuity", kAudioDeviceTransportTypeContinuityCaptureWireless: "Continuity",
    ]
    let rate: Float64 = read(dev, kAudioDevicePropertyNominalSampleRate) ?? 0
    var outAddr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams, mScope: kAudioObjectPropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
    var outSize: UInt32 = 0
    _ = AudioObjectGetPropertyDataSize(dev, &outAddr, 0, nil, &outSize)
    return "\(name) (id \(dev)), \(kinds[transport] ?? "transport \(transport)"), \(Int(rate)) Hz, in \(inputStreams(dev).count) / out \(Int(outSize) / MemoryLayout<AudioObjectID>.size) streams"
  }

  /// A device's input streams (a headset used as the output device has its microphone among them).
  static func inputStreams(_ device: AudioObjectID) -> [AudioObjectID] {
    var addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams, mScope: kAudioObjectPropertyScopeInput, mElement: kAudioObjectPropertyElementMain)
    var size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(device, &addr, 0, nil, &size) == noErr, size > 0 else { return [] }
    var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
    guard AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &ids) == noErr else { return [] }
    return ids
  }

  /// Taps `pick` (the whole system output when it names no process) and hands its sound to `sink`. To tap something
  /// else, start a new CallAudioTap and stop this one once it runs (never leave the call unheard on a failed retap).
  /// The tap's name in Core Audio (the call recorder's own tap is told apart from Live's in the diagnostics).
  private let name: String
  init(name: String = "Suslik live assistant") { self.name = name }

  func start(_ pick: CallApps.Pick, sink: @escaping SoundSink) throws {
    stop()
    let desc: CATapDescription
    if pick.ids.isEmpty {
      desc = CATapDescription(stereoGlobalTapButExcludeProcesses: Self.ownProcessObject().map { [$0] } ?? [])
    } else {
      desc = CATapDescription(stereoMixdownOfProcesses: pick.ids.map { AudioObjectID($0) })
    }
    desc.uuid = UUID()
    desc.muteBehavior = .unmuted
    desc.isPrivate = true
    desc.name = name
    let log = LiveDiagnostics.shared
    log.note("tap: \(pick.ids.isEmpty ? "whole system output minus Suslik" : "\(pick.name ?? "?") objects \(pick.ids)")")
    var tapID = AudioObjectID(kAudioObjectUnknown)
    var s = AudioHardwareCreateProcessTap(desc, &tapID)
    log.note("tap: AudioHardwareCreateProcessTap → \(s)")
    guard s == noErr else { throw LiveAudioError.core("tap", s) }
    tap = tapID
    let output: (id: AudioObjectID, uid: String)
    do { output = try Self.defaultOutput() } catch { log.note("tap: no output device (\(error.localizedDescription))"); throw error }
    log.note("tap: aggregate's main device: \(Self.describeDevice(output.id))")
    let outUID = output.uid
    let spec: [String: Any] = [
      kAudioAggregateDeviceNameKey: "Suslik live", kAudioAggregateDeviceUIDKey: UUID().uuidString,
      kAudioAggregateDeviceMainSubDeviceKey: outUID, kAudioAggregateDeviceIsPrivateKey: true, kAudioAggregateDeviceIsStackedKey: false,
      kAudioAggregateDeviceTapAutoStartKey: true,
      kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outUID]],
      kAudioAggregateDeviceTapListKey: [[kAudioSubTapDriftCompensationKey: true, kAudioSubTapUIDKey: desc.uuid.uuidString]],
    ]
    var agg = AudioObjectID(kAudioObjectUnknown)
    s = AudioHardwareCreateAggregateDevice(spec as CFDictionary, &agg)
    log.note("tap: AudioHardwareCreateAggregateDevice → \(s)")
    guard s == noErr else { stop(); throw LiveAudioError.core("aggregate device", s) }
    aggregate = agg
    // The aggregate's input: the output device's own input streams (a headset's microphone, a MacBook Pro speaker's
    // 6-channel stream) and the tap's. Any of them in any format: the tap's is picked and made mono (TapSound).
    let streams = Self.inputStreams(agg)
    let tapASBD: AudioStreamBasicDescription? = Self.read(tapID, kAudioTapPropertyFormat)
    log.note("tap: tap's own format: \(tapASBD.map(TapSound.describe) ?? "unreadable")")
    let read = { () -> TapSound.Shape in
      let formats = streams.compactMap { (s: AudioObjectID) -> AudioStreamBasicDescription? in Self.read(s, kAudioStreamPropertyVirtualFormat) }
      let (shape, index) = TapSound.shape(streams: formats.count == streams.count ? formats : [], tap: tapASBD)
      for (i, f) in formats.enumerated() { log.note("tap: stream \(i) (id \(streams[i])): \(TapSound.describe(f))\(i == index ? " ← the tap's" : "")") }
      return shape
    }
    let shape = read()
    let first = shape.stream
    log.note("tap: aggregate input streams \(streams.count), output device's \(Self.inputStreams(output.id).count); the tap's buffers \(shape.buffers.map { "\($0)" } ?? "last"); format \(first.mSampleRate) Hz, \(first.mChannelsPerFrame) ch, flags \(first.mFormatFlags) → mono \(shape.mono.sampleRate) Hz")
    let format = TapFormat(shape)
    tapFormat = format
    let queue = queue
    let meter = meter, counts = counts
    // The device's rate or a stream's format changes while the tap runs: read the formats again.
    let reread: AudioObjectPropertyListenerBlock = { _, _ in format.set(read(), why: "the device changed it") }
    for (obj, sel) in streams.map({ ($0, kAudioStreamPropertyVirtualFormat) }) + [(agg, kAudioDevicePropertyNominalSampleRate)] {
      var addr = AudioObjectPropertyAddress(mSelector: sel, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
      if AudioObjectAddPropertyListenerBlock(obj, &addr, queue, reread) == noErr { listeners.append((obj, addr, reread)) }
    }
    s = AudioDeviceCreateIOProcIDWithBlock(&proc, agg, nil) { _, input, _, _, _ in
      // The IO thread's buffer is only valid now: copy it (mono), then work on our own queue.
      let now = format.now
      guard let copy = TapSound.mono(input, shape: now.shape, rate: now.rate) else { return }
      queue.async {
        format.count(Int(copy.frameLength))
        meter.note(copy)
        counts.add(copy)
        sink(copy)
      }
    }
    log.note("tap: AudioDeviceCreateIOProcIDWithBlock → \(s)")
    guard s == noErr else { stop(); throw LiveAudioError.core("io proc", s) }
    s = AudioDeviceStart(agg, proc)
    log.note("tap: AudioDeviceStart → \(s)")
    guard s == noErr else { stop(); throw LiveAudioError.core("start", s) }
    tapped = pick
  }

  func stop() {
    for (obj, a, block) in listeners { var addr = a; AudioObjectRemovePropertyListenerBlock(obj, &addr, queue, block) }
    listeners = []
    if aggregate != kAudioObjectUnknown {
      if let proc { AudioDeviceStop(aggregate, proc); AudioDeviceDestroyIOProcID(aggregate, proc) }
      AudioHardwareDestroyAggregateDevice(aggregate)
    }
    if tap != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tap) }
    proc = nil
    aggregate = AudioObjectID(kAudioObjectUnknown)
    tap = AudioObjectID(kAudioObjectUnknown)
    tapped = nil
  }

  deinit { stop() }
}
