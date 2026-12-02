@preconcurrency import AVFoundation
import CoreAudioTypes
import Foundation

// feature: live.session
/// The call's sound as the tap's aggregate device hands it over, made into one channel for the recognizers.
///
/// The aggregate's input can hold more than the tap: a 16" MacBook Pro's speakers bring a 6-channel 44.1 kHz stream of
/// their own (2026-12-02: "aggregate input streams 2 … 6 ch, flags 9", and AVAudioFormat refuses 6 channels without a
/// channel layout, so the call failed with "tap format: -2"). Nothing here refuses a format: any rate, channel count,
/// sample type and interleaving is averaged down to mono Float32 at the stream's rate.
public enum TapSound {
  /// Which of the aggregate's input streams carry the tap, and in what format.
  public struct Shape: @unchecked Sendable {
    /// The IO buffer list's buffers that are the tap's; nil: the last ones (one, or one per channel when
    /// non-interleaved).
    public var buffers: Range<Int>?
    public var stream: AudioStreamBasicDescription
    public init(buffers: Range<Int>?, stream: AudioStreamBasicDescription) { self.buffers = buffers; self.stream = stream }

    /// The format the recognizers are given: one Float32 channel at the stream's rate (48 kHz when it says none).
    public var mono: AVAudioFormat { TapSound.mono(rate: stream.mSampleRate) }
  }

  /// A tap's usual format, for when nothing can be read: 48 kHz stereo Float32 interleaved.
  public static let usual = AudioStreamBasicDescription(
    mSampleRate: 48_000, mFormatID: kAudioFormatLinearPCM, mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
    mBytesPerPacket: 8, mFramesPerPacket: 1, mBytesPerFrame: 8, mChannelsPerFrame: 2, mBitsPerChannel: 32, mReserved: 0)

  public static func mono(rate: Double) -> AVAudioFormat {
    AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate > 0 ? rate : 48_000, channels: 1, interleaved: false)!
  }

  static func nonInterleaved(_ a: AudioStreamBasicDescription) -> Bool { a.mFormatFlags & kAudioFormatFlagIsNonInterleaved != 0 }

  /// The tap's stream among the aggregate's input `streams`: the last one in the tap's own rate and channel count,
  /// else the last one (an aggregate lists its sub-devices' streams first, then its taps'); nil when there are none.
  public static func tapStream(_ streams: [AudioStreamBasicDescription], tap: AudioStreamBasicDescription?) -> Int? {
    guard !streams.isEmpty else { return nil }
    if let tap, let i = streams.lastIndex(where: { $0.mChannelsPerFrame == tap.mChannelsPerFrame && $0.mSampleRate == tap.mSampleRate }) { return i }
    return streams.count - 1
  }

  /// The IO buffers of stream `index`: one buffer per interleaved stream, one per channel of a non-interleaved one.
  public static func buffers(_ streams: [AudioStreamBasicDescription], stream index: Int) -> Range<Int> {
    func count(_ a: AudioStreamBasicDescription) -> Int { nonInterleaved(a) ? max(Int(a.mChannelsPerFrame), 1) : 1 }
    let start = streams[..<index].reduce(0) { $0 + count($1) }
    return start..<(start + count(streams[index]))
  }

  /// The shape of the aggregate's input: its streams' formats and the tap's own (either may be missing).
  public static func shape(streams: [AudioStreamBasicDescription], tap: AudioStreamBasicDescription?) -> (shape: Shape, index: Int?) {
    if let i = tapStream(streams, tap: tap) { return (Shape(buffers: buffers(streams, stream: i), stream: streams[i]), i) }
    return (Shape(buffers: nil, stream: tap ?? usual), nil)
  }

  /// The tap's buffers of `list` averaged into one channel (nil: no frames). A list shorter than the shape expects
  /// (the device changed under it) is read from its last buffers.
  public static func mono(_ list: UnsafePointer<AudioBufferList>, shape: Shape, rate: Double? = nil) -> AVAudioPCMBuffer? {
    let all = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: list))
    guard all.count > 0 else { return nil }
    let a = shape.stream
    let deinterleaved = nonInterleaved(a)
    let want = shape.buffers ?? {
      let n = deinterleaved ? max(Int(a.mChannelsPerFrame), 1) : 1
      return (all.count - min(n, all.count))..<all.count
    }()
    let range = want.upperBound <= all.count && want.lowerBound >= 0 ? want : (all.count - min(want.count, all.count))..<all.count
    let isFloat = a.mFormatFlags & kAudioFormatFlagIsFloat != 0
    var bytes = Int(a.mBitsPerChannel) / 8
    if bytes == 0 { bytes = 4 }
    guard isFloat ? (bytes == 4 || bytes == 8) : (2...4).contains(bytes) else { return nil }

    // Each buffer: its data, its channels (the buffer says; else the format), its frames.
    var parts: [(UnsafeRawPointer, Int)] = []
    var frames = Int.max
    for i in range {
      let b = all[i]
      guard let d = b.mData, b.mDataByteSize > 0 else { continue }
      let ch = b.mNumberChannels > 0 ? Int(b.mNumberChannels) : (deinterleaved ? 1 : max(Int(a.mChannelsPerFrame), 1))
      parts.append((UnsafeRawPointer(d), ch))
      frames = min(frames, Int(b.mDataByteSize) / (bytes * ch))
    }
    guard !parts.isEmpty, frames > 0, frames != .max else { return nil }
    guard let out = AVAudioPCMBuffer(pcmFormat: mono(rate: rate ?? a.mSampleRate), frameCapacity: AVAudioFrameCount(frames)),
          let dst = out.floatChannelData?[0] else { return nil }
    out.frameLength = AVAudioFrameCount(frames)
    let channels = Float(parts.reduce(0) { $0 + $1.1 })
    func sample(_ p: UnsafeRawPointer, _ k: Int) -> Float {
      let at = k * bytes
      switch (isFloat, bytes) {
      case (true, 4): return p.loadUnaligned(fromByteOffset: at, as: Float32.self)
      case (true, _): return Float(p.loadUnaligned(fromByteOffset: at, as: Float64.self))
      case (false, 2): return Float(p.loadUnaligned(fromByteOffset: at, as: Int16.self)) / 32_768
      case (false, 3):
        let b0 = Int32(p.load(fromByteOffset: at, as: UInt8.self)), b1 = Int32(p.load(fromByteOffset: at + 1, as: UInt8.self))
        let b2 = Int32(p.load(fromByteOffset: at + 2, as: Int8.self))
        return Float(b2 << 16 | b1 << 8 | b0) / 8_388_608
      default: return Float(p.loadUnaligned(fromByteOffset: at, as: Int32.self)) / 2_147_483_648
      }
    }
    for f in 0..<frames {
      var sum: Float = 0
      for (p, ch) in parts { for c in 0..<ch { sum += sample(p, f * ch + c) } }
      dst[f] = sum / channels
    }
    return out
  }

  /// Everything an AudioStreamBasicDescription says, for the diagnostics: "44100.0 Hz, lpcm, flags 9 (float packed),
  /// 6 ch, 32 bit, 24 bytes/frame, 24 bytes/packet, 1 frames/packet".
  public static func describe(_ a: AudioStreamBasicDescription) -> String {
    let id = withUnsafeBytes(of: a.mFormatID.bigEndian) { String(decoding: $0, as: UTF8.self) }
    let names: [(AudioFormatFlags, String)] = [
      (kAudioFormatFlagIsFloat, "float"), (kAudioFormatFlagIsBigEndian, "big-endian"), (kAudioFormatFlagIsSignedInteger, "signed"),
      (kAudioFormatFlagIsPacked, "packed"), (kAudioFormatFlagIsAlignedHigh, "aligned-high"), (kAudioFormatFlagIsNonInterleaved, "non-interleaved"),
      (kAudioFormatFlagIsNonMixable, "non-mixable"),
    ]
    let flags = names.filter { a.mFormatFlags & $0.0 != 0 }.map(\.1).joined(separator: " ")
    return "\(a.mSampleRate) Hz, \(id), flags \(a.mFormatFlags) (\(flags)), \(a.mChannelsPerFrame) ch, \(a.mBitsPerChannel) bit, "
      + "\(a.mBytesPerFrame) bytes/frame, \(a.mBytesPerPacket) bytes/packet, \(a.mFramesPerPacket) frames/packet"
  }
}
