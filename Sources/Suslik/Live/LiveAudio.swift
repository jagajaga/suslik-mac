@preconcurrency import AVFoundation
import AudioToolbox
import CoreAudio
import Foundation
import SuslikKit
import SuslikUI

// feature: live.session
// The two sounds of a call, in memory only. The microphone (me) through AVAudioEngine with voice processing, so the
// call playing from the speakers is mostly cancelled out of it; the call app's sound (them) through a Core Audio
// process tap on its processes, or on the whole system output when no call app is found. Buffers go straight to the
// recognizers; nothing here writes a file or sends a byte anywhere (LiveNoAudioGuardTests).

/// A copy of one buffer of sound, handed to a recognizer.
typealias SoundSink = @Sendable (AVAudioPCMBuffer) -> Void

/// The owner's microphone.
final class MicCapture: @unchecked Sendable {
  private let engine = AVAudioEngine()
  private(set) var running = false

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
    guard let sink else { return }
    let input = engine.inputNode
    // Echo cancellation of what the speakers play (the call); other sound is not ducked.
    do {
      try input.setVoiceProcessingEnabled(true)
      input.voiceProcessingOtherAudioDuckingConfiguration = AVAudioVoiceProcessingOtherAudioDuckingConfiguration(enableAdvancedDucking: false, duckingLevel: .min)
    } catch {
      try? input.setVoiceProcessingEnabled(false)
    }
    let format = input.outputFormat(forBus: 0)
    guard format.sampleRate > 0, format.channelCount > 0 else { throw LiveAudioError.noMicrophone }
    input.installTap(onBus: 0, bufferSize: 4096, format: format) { buffer, _ in sink(buffer) }
    engine.prepare()
    do {
      try engine.start()
    } catch {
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

/// Core Audio's processes with sound, and the tap on the call's ones.
final class CallAudioTap: @unchecked Sendable {
  private var tap = AudioObjectID(kAudioObjectUnknown)
  private var aggregate = AudioObjectID(kAudioObjectUnknown)
  private var proc: AudioDeviceIOProcID?
  private let queue = DispatchQueue(label: "suslik.live.tap")
  private(set) var tapped: CallApps.Pick?
  /// Loudest sample in the last few seconds (0 = silence: nothing playing, or System Audio Recording not allowed).
  private(set) var recentPeak: Float = 0
  private var peakResetAt = Date()
  /// When the last buffer came (the output device going away stops them without an error).
  private(set) var lastBufferAt = Date()

  /// Hearing nothing: no buffers for 3 s, or only silence.
  var silent: Bool { Date().timeIntervalSince(lastBufferAt) > 3 || recentPeak == 0 }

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
      let bundle: String = readString(id, kAudioProcessPropertyBundleID) ?? ""
      let playing: UInt32 = read(id, kAudioProcessPropertyIsRunningOutput) ?? 0
      return CallApps.Process(id: id, bundleID: bundle, playing: playing != 0)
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

  private static func defaultOutput() throws -> (id: AudioObjectID, uid: String) {
    var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultSystemOutputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    var dev = AudioObjectID(0)
    var size = UInt32(MemoryLayout<AudioObjectID>.size)
    let s = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &dev)
    guard s == noErr, let uid = readString(dev, kAudioDevicePropertyDeviceUID) else { throw LiveAudioError.core("output device", s) }
    return (dev, uid)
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
  func start(_ pick: CallApps.Pick, sink: @escaping SoundSink) throws {
    stop()
    lastBufferAt = Date()
    let desc: CATapDescription
    if pick.ids.isEmpty {
      desc = CATapDescription(stereoGlobalTapButExcludeProcesses: Self.ownProcessObject().map { [$0] } ?? [])
    } else {
      desc = CATapDescription(stereoMixdownOfProcesses: pick.ids.map { AudioObjectID($0) })
    }
    desc.uuid = UUID()
    desc.muteBehavior = .unmuted
    desc.isPrivate = true
    desc.name = "Suslik live assistant"
    var tapID = AudioObjectID(kAudioObjectUnknown)
    var s = AudioHardwareCreateProcessTap(desc, &tapID)
    guard s == noErr else { throw LiveAudioError.core("tap", s) }
    tap = tapID
    let output = try Self.defaultOutput()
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
    guard s == noErr else { stop(); throw LiveAudioError.core("aggregate device", s) }
    aggregate = agg
    // The aggregate's input: the output device's own input streams first (a headset's microphone), then the tap's.
    let skip = Self.inputStreams(output.id).count
    let streams = Self.inputStreams(agg)
    var asbd: AudioStreamBasicDescription
    if streams.count > skip, let f: AudioStreamBasicDescription = Self.read(streams[skip], kAudioStreamPropertyVirtualFormat) { asbd = f }
    else if let f: AudioStreamBasicDescription = Self.read(tapID, kAudioTapPropertyFormat) { asbd = f }
    else { stop(); throw LiveAudioError.core("tap format", -1) }
    guard let format = AVAudioFormat(streamDescription: &asbd) else { stop(); throw LiveAudioError.core("tap format", -2) }
    let queue = queue
    s = AudioDeviceCreateIOProcIDWithBlock(&proc, agg, nil) { [weak self] _, input, _, _, _ in
      // The IO thread's buffer is only valid now: copy it, then work on our own queue.
      guard let copy = Self.copy(input, from: skip, format: format) else { return }
      let tap = self
      queue.async {
        tap?.notePeak(copy)
        sink(copy)
      }
    }
    guard s == noErr else { stop(); throw LiveAudioError.core("io proc", s) }
    s = AudioDeviceStart(agg, proc)
    guard s == noErr else { stop(); throw LiveAudioError.core("start", s) }
    tapped = pick
  }

  private func notePeak(_ b: AVAudioPCMBuffer) {
    lastBufferAt = Date()
    if Date().timeIntervalSince(peakResetAt) > 5 { recentPeak = 0; peakResetAt = Date() }
    guard let ch = b.floatChannelData else { return }
    let n = Int(b.frameLength)
    for c in 0..<Int(b.format.channelCount) {
      let p = ch[c]
      var i = 0
      while i < n { recentPeak = max(recentPeak, abs(p[i])); i += 8 }
    }
  }

  /// The tap's buffers (from index `skip` of the aggregate's input) copied into a buffer of `format`.
  static func copy(_ list: UnsafePointer<AudioBufferList>, from skip: Int, format: AVAudioFormat) -> AVAudioPCMBuffer? {
    let all = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: list))
    guard all.count > skip else { return nil }
    let abl = Array(all[skip...])
    guard let first = abl.first, first.mDataByteSize > 0 else { return nil }
    let bytesPerFrame = max(Int(format.streamDescription.pointee.mBytesPerFrame), 1)
    let frames = AVAudioFrameCount(Int(first.mDataByteSize) / bytesPerFrame)
    guard frames > 0, let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { return nil }
    out.frameLength = frames
    let dst = UnsafeMutableAudioBufferListPointer(out.mutableAudioBufferList)
    for (i, src) in abl.enumerated() where i < dst.count {
      guard let s = src.mData, let d = dst[i].mData else { continue }
      memcpy(d, s, Int(min(src.mDataByteSize, dst[i].mDataByteSize)))
    }
    return out
  }

  func stop() {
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
