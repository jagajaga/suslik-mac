import AVFoundation
import Foundation
import Testing
@testable import SuslikKit

@Suite struct OggOpusTests {
  @Test func crcMatchesTheOggCheckValue() {
    // CRC-32 with poly 0x04c11db7, init 0, unreflected, no xorout: the published check value for "123456789".
    #expect(OggPageWriter.crc(Array("123456789".utf8)) == 0x89A1_897F)
    #expect(OggPageWriter.crc([]) == 0)
  }

  @Test func lacesPackets() {
    #expect(OggPageWriter.lacing(600) == [255, 255, 90])
    #expect(OggPageWriter.lacing(510) == [255, 255, 0])
    #expect(OggPageWriter.lacing(0) == [0])
    #expect(OggPageWriter.lacing(100) == [100])
  }

  @Test func pagesRoundTrip() throws {
    var w = OggPageWriter(serial: 0xC0FFEE)
    let a = [UInt8](repeating: 7, count: 600), b = [UInt8](repeating: 9, count: 510), c: [UInt8] = [1, 2, 3]
    w.write([OggOpus.opusHead(channels: 1, preSkip: 312)], granule: 0, bos: true)
    w.write([a, b], granule: 1_920)
    w.write([c], granule: 2_500, eos: true)
    let pages = try OggReader.pages(Array(w.data))
    #expect(pages.map(\.sequence) == [0, 1, 2] && pages.map(\.flags) == [0x02, 0, 0x04] && pages.allSatisfy { $0.serial == 0xC0FFEE })
    #expect(pages[1].segments == [255, 255, 90, 255, 255, 0])
    let s = OggReader.packets(in: pages)
    #expect(s.packets.count == 4 && s.packets[1] == a && s.packets[2] == b && s.packets[3] == c && s.lastGranule == 2_500)
    #expect(OggOpus.parseHead(s.packets[0])! == (1, 312))
    #expect(OggOpus.duration(ofOgg: w.data) == Double(2_500 - 312) / 48_000)

    var broken = Array(w.data); broken[40] ^= 0xFF
    #expect(throws: OggOpusError.corrupt) { try OggReader.pages(broken) }
  }

  @Test func encodesAndDecodesASine() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("oggopus-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let src = dir.appendingPathComponent("in.caf"), ogg = dir.appendingPathComponent("voice.ogg"), out = dir.appendingPathComponent("out.caf")

    let fmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 1, interleaved: false)!
    let n = 72_000  // 1.5 s
    let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(n))!
    buf.frameLength = buf.frameCapacity
    for i in 0..<n { buf.floatChannelData![0][i] = 0.5 * sin(2 * .pi * 440 * Float(i) / 48_000) }
    do {
      let f = try AVAudioFile(forWriting: src, settings: fmt.settings, commonFormat: .pcmFormatFloat32, interleaved: false)
      try f.write(from: buf); f.close()
    }

    let info = try OggOpus.encode(from: src, to: ogg)
    #expect(info.duration == 1.5 && info.waveform.count == 48 && info.waveform.max()! > 0.5)
    let data = try Data(contentsOf: ogg)
    #expect(data.prefix(4) == Data("OggS".utf8))
    #expect(data.range(of: Data("OpusHead".utf8)) != nil && data.range(of: Data("OpusTags".utf8)) != nil)
    let containerDuration = try #require(OggOpus.duration(ofOgg: data))
    #expect(containerDuration == 1.5)  // the last granule is exactly pre-skip + 72000
    let pages = try OggReader.pages(Array(data))
    #expect(pages.last!.flags & 0x04 != 0 && pages.allSatisfy { $0.segments.count <= 255 })

    let decoded = try OggOpus.decode(from: ogg, to: out)
    #expect(abs(decoded - 1.5) < 0.1)
    let file = try AVAudioFile(forReading: out)
    #expect(file.length == 72_000 && file.processingFormat.sampleRate == 48_000)
    let rms = try Self.rms(of: file)
    #expect(rms > 0.2)  // a 0.5-amplitude sine has RMS 0.354
    #expect(OggOpus.waveform(of: out).count == 48)
  }

  /// The recorder may hand over another rate or channel count; it is resampled and downmixed to 48 kHz mono.
  @Test func encodesA44kStereoFile() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("oggopus-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let src = dir.appendingPathComponent("in.caf"), ogg = dir.appendingPathComponent("voice.ogg"), out = dir.appendingPathComponent("out.caf")
    let fmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 44_100, channels: 2, interleaved: false)!
    let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: 44_100)!
    buf.frameLength = buf.frameCapacity
    for c in 0..<2 { for i in 0..<44_100 { buf.floatChannelData![c][i] = 0.5 * sin(2 * .pi * 300 * Float(i) / 44_100) } }
    do {
      let f = try AVAudioFile(forWriting: src, settings: fmt.settings, commonFormat: .pcmFormatFloat32, interleaved: false)
      try f.write(from: buf); f.close()
    }
    let info = try OggOpus.encode(from: src, to: ogg)
    #expect(abs(info.duration - 1) < 0.01)
    #expect(abs(try #require(OggOpus.duration(ofOgg: Data(contentsOf: ogg))) - 1) < 0.01)
    #expect(abs(try OggOpus.decode(from: ogg, to: out) - 1) < 0.01)
    #expect(try Self.rms(of: AVAudioFile(forReading: out)) > 0.2)
  }

  static func rms(of file: AVAudioFile) throws -> Float {
    let buf = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 4_096)!
    var sum: Float = 0, n = 0
    while (try? file.read(into: buf)) != nil, buf.frameLength > 0 {
      for i in 0..<Int(buf.frameLength) { let v = buf.floatChannelData![0][i]; sum += v * v }
      n += Int(buf.frameLength)
    }
    return (sum / Float(max(n, 1))).squareRoot()
  }
}
