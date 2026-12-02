@preconcurrency import AVFoundation
import CoreAudioTypes
import Foundation
import Testing
@testable import SuslikKit

/// The call's sound in whatever shape the tap's aggregate device gives it, made mono for the recognizers. The owner's
/// 16" MacBook Pro (2026-12-02): two input streams, 44.1 kHz, one of them 6 channels, flags 9; the call failed with
/// "tap format: -2" because AVAudioFormat refuses 6 channels without a layout.
@Suite struct TapSoundTests {
  static func asbd(_ rate: Double, _ ch: Int, interleaved: Bool = true, int16: Bool = false) -> AudioStreamBasicDescription {
    let bytes = int16 ? 2 : 4
    var flags: AudioFormatFlags = (int16 ? kAudioFormatFlagIsSignedInteger : kAudioFormatFlagIsFloat) | kAudioFormatFlagIsPacked
    if !interleaved { flags |= kAudioFormatFlagIsNonInterleaved }
    let perFrame = UInt32(interleaved ? bytes * ch : bytes)
    return AudioStreamBasicDescription(mSampleRate: rate, mFormatID: kAudioFormatLinearPCM, mFormatFlags: flags, mBytesPerPacket: perFrame,
                                       mFramesPerPacket: 1, mBytesPerFrame: perFrame, mChannelsPerFrame: UInt32(ch), mBitsPerChannel: UInt32(bytes * 8), mReserved: 0)
  }

  /// A buffer list as a device's IO proc gets it: each buffer its channels' samples, interleaved within the buffer.
  final class List {
    let list: UnsafeMutableAudioBufferListPointer
    private var data: [UnsafeMutableRawPointer] = []
    init(_ buffers: [(channels: Int, samples: [Float])], int16: Bool = false) {
      list = AudioBufferList.allocate(maximumBuffers: buffers.count)
      for (i, b) in buffers.enumerated() {
        let size = b.samples.count * (int16 ? 2 : 4)
        let p = UnsafeMutableRawPointer.allocate(byteCount: max(size, 1), alignment: 16)
        if int16 { for (k, v) in b.samples.enumerated() { p.storeBytes(of: Int16(v * 32_767), toByteOffset: k * 2, as: Int16.self) } }
        else { for (k, v) in b.samples.enumerated() { p.storeBytes(of: v, toByteOffset: k * 4, as: Float.self) } }
        data.append(p)
        list[i] = AudioBuffer(mNumberChannels: UInt32(b.channels), mDataByteSize: UInt32(size), mData: p)
      }
    }
    var pointer: UnsafePointer<AudioBufferList> { UnsafePointer(list.unsafePointer) }
    deinit { data.forEach { $0.deallocate() }; free(list.unsafeMutablePointer) }
  }

  static let frames = 4410  // 100 ms at 44.1 kHz
  static func tone(_ f: Int) -> Float { 0.5 * sin(2 * .pi * 440 * Float(f) / 44_100) }
  /// `frames` frames of `ch` channels interleaved, channel c = value(frame, c).
  static func interleaved(_ ch: Int, _ value: (Int, Int) -> Float) -> [Float] {
    (0..<frames).flatMap { f in (0..<ch).map { c in value(f, c) } }
  }

  /// The mono buffer converts to a recognizer's format (16 kHz mono Int16 here) with the expected number of frames.
  static func convertsForTheRecognizer(_ b: AVAudioPCMBuffer) throws {
    let target = try #require(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: false))
    let conv = try #require(AVAudioConverter(from: b.format, to: target))
    let out = try #require(AVAudioPCMBuffer(pcmFormat: target, frameCapacity: AVAudioFrameCount(Double(b.frameLength) * 16_000 / b.format.sampleRate) + 1024))
    var given = false
    var err: NSError?
    let status = conv.convert(to: out, error: &err) { _, s in
      if given { s.pointee = .endOfStream; return nil }
      given = true; s.pointee = .haveData; return b
    }
    #expect(err == nil && status != .error)
    #expect(out.frameLength > 0)
  }

  @Test func theOwnersMacBookProSpeakersSixChannelsTwoStreams() throws {
    // Stream 0: the speakers' own 6 channels (not the call); stream 1: the tap, stereo, the call's tone.
    let streams = [Self.asbd(44_100, 6), Self.asbd(44_100, 2)]
    let (shape, index) = TapSound.shape(streams: streams, tap: Self.asbd(44_100, 2))
    #expect(index == 1)
    #expect(shape.buffers == 1..<2)
    let list = List([(6, Self.interleaved(6) { _, _ in 0.9 }), (2, Self.interleaved(2) { f, _ in Self.tone(f) })])
    let mono = try #require(TapSound.mono(list.pointer, shape: shape))
    #expect(mono.format.channelCount == 1 && mono.format.sampleRate == 44_100 && mono.format.commonFormat == .pcmFormatFloat32)
    #expect(Int(mono.frameLength) == Self.frames)
    let d = mono.floatChannelData![0]
    for f in stride(from: 0, to: Self.frames, by: 97) { #expect(abs(d[f] - Self.tone(f)) < 1e-5) }
    try Self.convertsForTheRecognizer(mono)
  }

  @Test func aSixChannelTapIsAveragedNotRefused() throws {
    // The 6-channel stream is the tap's (its own format says 6 ch): every channel averaged in.
    let streams = [Self.asbd(44_100, 6), Self.asbd(44_100, 2)]
    let (shape, index) = TapSound.shape(streams: streams, tap: Self.asbd(44_100, 6))
    #expect(index == 0 && shape.buffers == 0..<1)
    let list = List([(6, Self.interleaved(6) { _, c in Float(c + 1) * 0.1 }), (2, Self.interleaved(2) { _, _ in 0 })])
    let mono = try #require(TapSound.mono(list.pointer, shape: shape))
    #expect(Int(mono.frameLength) == Self.frames)
    #expect(abs(mono.floatChannelData![0][100] - 0.35) < 1e-5)
    try Self.convertsForTheRecognizer(mono)
  }

  @Test func twoNonInterleavedStreams() throws {
    // 6 + 2 channels, one buffer each: the tap's are buffers 6 and 7.
    let streams = [Self.asbd(44_100, 6, interleaved: false), Self.asbd(44_100, 2, interleaved: false)]
    let (shape, index) = TapSound.shape(streams: streams, tap: Self.asbd(44_100, 2))
    #expect(index == 1 && shape.buffers == 6..<8)
    let own = (0..<6).map { _ in (1, [Float](repeating: 0.9, count: Self.frames)) }
    let tap = (0..<2).map { c in (1, (0..<Self.frames).map { f in c == 0 ? Self.tone(f) : -Self.tone(f) / 2 }) }
    let list = List(own + tap)
    let mono = try #require(TapSound.mono(list.pointer, shape: shape))
    #expect(Int(mono.frameLength) == Self.frames)
    #expect(abs(mono.floatChannelData![0][50] - Self.tone(50) / 4) < 1e-5)
    try Self.convertsForTheRecognizer(mono)
  }

  @Test(arguments: [1, 2, 3], [true, false]) func oneStreamOfAnyChannels(channels: Int, interleaved: Bool) throws {
    let a = Self.asbd(48_000, channels, interleaved: interleaved)
    let (shape, _) = TapSound.shape(streams: [a], tap: a)
    #expect(shape.buffers == 0..<(interleaved ? 1 : channels))
    let value = { (c: Int) in Float(c + 1) * 0.1 }
    let list = interleaved
      ? List([(channels, Self.interleaved(channels) { _, c in value(c) })])
      : List((0..<channels).map { c in (1, [Float](repeating: value(c), count: Self.frames)) })
    let mono = try #require(TapSound.mono(list.pointer, shape: shape))
    #expect(mono.format.sampleRate == 48_000 && mono.format.channelCount == 1)
    #expect(Int(mono.frameLength) == Self.frames)
    let mean = (0..<channels).map(value).reduce(0, +) / Float(channels)
    #expect(abs(mono.floatChannelData![0][7] - mean) < 1e-5)
    try Self.convertsForTheRecognizer(mono)
  }

  @Test func int16Samples() throws {
    let a = Self.asbd(44_100, 2, int16: true)
    let list = List([(2, Self.interleaved(2) { _, _ in 0.5 })], int16: true)
    let mono = try #require(TapSound.mono(list.pointer, shape: TapSound.Shape(buffers: 0..<1, stream: a)))
    #expect(abs(mono.floatChannelData![0][3] - 0.5) < 1e-3)
  }

  @Test func nothingReadableStillHears() throws {
    // No stream formats and no tap format: the tap's usual 48 kHz stereo, its last buffer.
    let (shape, index) = TapSound.shape(streams: [], tap: nil)
    #expect(index == nil && shape.buffers == nil && shape.stream.mChannelsPerFrame == 2)
    let list = List([(6, Self.interleaved(6) { _, _ in 0.9 }), (2, Self.interleaved(2) { _, _ in 0.25 })])
    let mono = try #require(TapSound.mono(list.pointer, shape: shape))
    #expect(mono.format.sampleRate == 48_000)
    #expect(abs(mono.floatChannelData![0][0] - 0.25) < 1e-5)
  }

  @Test func aListShorterThanTheShapeIsReadFromItsEnd() throws {
    let shape = TapSound.Shape(buffers: 6..<8, stream: Self.asbd(44_100, 2, interleaved: false))
    let list = List([(1, [Float](repeating: 0.2, count: 10)), (1, [Float](repeating: 0.4, count: 10))])
    let mono = try #require(TapSound.mono(list.pointer, shape: shape))
    #expect(mono.frameLength == 10 && abs(mono.floatChannelData![0][0] - 0.3) < 1e-5)
  }

  @Test func theRateCorrectionIsUsed() throws {
    let a = Self.asbd(44_100, 2)
    let list = List([(2, Self.interleaved(2) { _, _ in 0 })])
    let mono = try #require(TapSound.mono(list.pointer, shape: TapSound.Shape(buffers: 0..<1, stream: a), rate: 48_000))
    #expect(mono.format.sampleRate == 48_000)
  }

  @Test func describesEveryField() {
    let s = TapSound.describe(Self.asbd(44_100, 6))
    #expect(s == "44100.0 Hz, lpcm, flags 9 (float packed), 6 ch, 32 bit, 24 bytes/frame, 24 bytes/packet, 1 frames/packet")
  }
}
