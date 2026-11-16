import AVFoundation
import Foundation

// feature: chat.voice
/// Voice notes as Ogg Opus (RFC 7845), as the Android app records them: the gateway classifies `audio/ogg` as a voice
/// note and the Telegram mirror sends it as a voice. AVFoundation encodes and decodes raw Opus packets but cannot read
/// or write the Ogg container, so the pages are built and parsed here.
public enum OggOpus {
  public struct VoiceInfo: Sendable {
    public var duration: Double
    /// Peak levels 0...1 across the recording, for the bars drawn in the bubble.
    public var waveform: [Float]
  }

  static let rate = 48_000.0
  static let frame = 960  // 20 ms at 48 kHz: what the Android app sends and what Telegram expects.
  /// libopus's usual encoder delay; used when the system encoder does not report its own priming.
  static let defaultPreSkip = 312

  // MARK: Encode

  /// Converts any file AVAudioFile reads (the recorder's .caf or an .m4a) to a mono Ogg Opus voice note.
  public static func encode(from input: URL, to output: URL) throws -> VoiceInfo {
    let samples = try pcm48kMono(input)
    guard !samples.isEmpty else { throw OggOpusError.empty }
    let pcm = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false)!
    guard let opus = opusFormat(channels: 1), let conv = AVAudioConverter(from: pcm, to: opus) else { throw OggOpusError.noEncoder }
    let lead = Int(conv.primeInfo.leadingFrames)
    let preSkip = lead > 0 && lead < 6_000 ? lead : defaultPreSkip

    // Trailing silence so the encoder flushes every real sample; the final granule position trims it off again.
    var padded = samples
    padded.append(contentsOf: repeatElement(0, count: preSkip + 2 * frame))
    let input = AVAudioPCMBuffer(pcmFormat: pcm, frameCapacity: AVAudioFrameCount(padded.count))!
    input.frameLength = input.frameCapacity
    padded.withUnsafeBufferPointer { input.floatChannelData![0].update(from: $0.baseAddress!, count: padded.count) }

    var packets: [[UInt8]] = []
    var fed = false, error: NSError?
    let maxSize = max(conv.maximumOutputPacketSize, 1_500)
    while true {
      let out = AVAudioCompressedBuffer(format: opus, packetCapacity: 64, maximumPacketSize: maxSize)
      let status = conv.convert(to: out, error: &error) { _, st in
        if fed { st.pointee = .endOfStream; return nil }
        fed = true; st.pointee = .haveData; return input
      }
      if status == .error { throw OggOpusError.failed("Opus encoding failed: \(error?.localizedDescription ?? "unknown error")") }
      let bytes = out.data.assumingMemoryBound(to: UInt8.self)
      for i in 0..<Int(out.packetCount) {
        let d = out.packetDescriptions![i]
        packets.append(Array(UnsafeBufferPointer(start: bytes + Int(d.mStartOffset), count: Int(d.mDataByteSize))))
      }
      if status == .endOfStream || (status == .inputRanDry && out.packetCount == 0) { break }
    }
    guard !packets.isEmpty else { throw OggOpusError.failed("The Opus encoder produced no audio.") }

    var w = OggPageWriter(serial: UInt32.random(in: 1...UInt32.max))
    w.write([opusHead(channels: 1, preSkip: preSkip)], granule: 0, bos: true)
    w.write([opusTags()], granule: 0)
    // ~1 s per page; the last page's granule is the true end (preSkip + real samples), which drops the padding.
    let end = Int64(preSkip + samples.count)
    var page: [[UInt8]] = [], segments = 0, granule: Int64 = 0
    for (i, p) in packets.enumerated() {
      let lace = OggPageWriter.lacing(p.count).count
      if !page.isEmpty && (segments + lace > 255 || page.count == 50) {
        w.write(page, granule: min(granule, end)); page = []; segments = 0
      }
      page.append(p); segments += lace; granule += Int64(frame)
      if i == packets.count - 1 { w.write(page, granule: min(granule, end), eos: true) }
    }
    try w.data.write(to: output, options: .atomic)
    return VoiceInfo(duration: Double(samples.count) / rate, waveform: peaks(samples, bars: 48))
  }

  // MARK: Decode

  /// Decodes an Ogg Opus file into a Float32 48 kHz mono .caf that AVAudioPlayer plays; returns its duration in seconds.
  public static func decode(from ogg: URL, to output: URL) throws -> Double {
    let stream = try OggReader.packets(in: OggReader.pages(Array(Data(contentsOf: ogg))))
    guard let head = stream.packets.first, let info = parseHead(head) else { throw OggOpusError.notOggOpus }
    let audio = Array(stream.packets.dropFirst(2))  // OpusHead, OpusTags
    guard !audio.isEmpty else { throw OggOpusError.empty }
    let pcm = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false)!
    guard let opus = opusFormat(channels: info.channels), let conv = AVAudioConverter(from: opus, to: pcm) else { throw OggOpusError.noDecoder }
    conv.downmix = true
    conv.primeMethod = .none  // RFC 7845 pre-skip is applied below, from the header.

    let maxSize = audio.map(\.count).max()!
    var next = 0, error: NSError?, samples: [Float] = []
    while true {
      let out = AVAudioPCMBuffer(pcmFormat: pcm, frameCapacity: AVAudioFrameCount(frame * 16))!
      let status = conv.convert(to: out, error: &error) { want, st in
        if next >= audio.count { st.pointee = .endOfStream; return nil }
        let batch = audio[next..<min(audio.count, next + max(1, Int(want)))]
        next += batch.count
        let buf = AVAudioCompressedBuffer(format: opus, packetCapacity: AVAudioPacketCount(batch.count), maximumPacketSize: maxSize)
        var offset = 0
        for (i, p) in batch.enumerated() {
          p.withUnsafeBytes { buf.data.advanced(by: offset).copyMemory(from: $0.baseAddress!, byteCount: p.count) }
          buf.packetDescriptions![i] = AudioStreamPacketDescription(mStartOffset: Int64(offset), mVariableFramesInPacket: 0, mDataByteSize: UInt32(p.count))
          offset += p.count
        }
        buf.packetCount = AVAudioPacketCount(batch.count); buf.byteLength = UInt32(offset)
        st.pointee = .haveData; return buf
      }
      if status == .error { throw OggOpusError.failed("Opus decoding failed: \(error?.localizedDescription ?? "unknown error")") }
      samples.append(contentsOf: UnsafeBufferPointer(start: out.floatChannelData![0], count: Int(out.frameLength)))
      if status == .endOfStream || out.frameLength == 0 { break }
    }
    // Drop the encoder's priming, and the padding past the last page's granule position.
    let total = stream.lastGranule > 0 ? Int(stream.lastGranule) - info.preSkip : samples.count
    let pcmOut = Array(samples.dropFirst(info.preSkip).prefix(max(0, total)))
    guard !pcmOut.isEmpty else { throw OggOpusError.empty }

    let buf = AVAudioPCMBuffer(pcmFormat: pcm, frameCapacity: AVAudioFrameCount(pcmOut.count))!
    buf.frameLength = buf.frameCapacity
    pcmOut.withUnsafeBufferPointer { buf.floatChannelData![0].update(from: $0.baseAddress!, count: pcmOut.count) }
    try? FileManager.default.removeItem(at: output)
    let file = try AVAudioFile(forWriting: output, settings: pcm.settings, commonFormat: .pcmFormatFloat32, interleaved: false)
    try file.write(from: buf)
    file.close()
    return Double(pcmOut.count) / rate
  }

  /// Duration from the container alone (last granule position minus pre-skip), without decoding; nil if not Ogg Opus.
  public static func duration(ofOgg data: Data) -> Double? {
    guard let stream = try? OggReader.packets(in: OggReader.pages(Array(data))), let head = stream.packets.first,
          let info = parseHead(head), stream.lastGranule > Int64(info.preSkip) else { return nil }
    return Double(stream.lastGranule - Int64(info.preSkip)) / rate
  }

  /// Peak levels 0...1 of any file AVAudioFile reads (a decoded voice note for playback); empty if unreadable.
  public static func waveform(of url: URL, bars: Int = 48) -> [Float] {
    guard let file = try? AVAudioFile(forReading: url), file.length > 0, bars > 0,
          let buf = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 8_192) else { return [] }
    var out = [Float](repeating: 0, count: bars), index: Int64 = 0
    while (try? file.read(into: buf)) != nil, buf.frameLength > 0 {
      let ch = buf.floatChannelData![0]
      for i in 0..<Int(buf.frameLength) {
        let bar = Int(index * Int64(bars) / file.length)
        out[min(bar, bars - 1)] = max(out[min(bar, bars - 1)], abs(ch[i])); index += 1
      }
    }
    return normalised(out)
  }

  // MARK: Pieces

  static func peaks(_ samples: [Float], bars: Int) -> [Float] {
    guard !samples.isEmpty, bars > 0 else { return [] }
    var out = [Float](repeating: 0, count: bars)
    for (i, s) in samples.enumerated() { let b = i * bars / samples.count; out[b] = max(out[b], abs(s)) }
    return normalised(out)
  }

  /// Scaled to the loudest bar so quiet recordings still show a shape, but never amplified past 20x so silence stays flat.
  static func normalised(_ peaks: [Float]) -> [Float] {
    let top = max(peaks.max() ?? 0, 0.05)
    return peaks.map { min(1, $0 / top) }
  }

  /// Reads the file and resamples / downmixes it to 48 kHz mono Float32, the only input the Opus encoder takes.
  static func pcm48kMono(_ url: URL) throws -> [Float] {
    let file: AVAudioFile
    do { file = try AVAudioFile(forReading: url) } catch { throw OggOpusError.unreadable(error.localizedDescription) }
    let src = file.processingFormat
    guard file.length > 0, let all = AVAudioPCMBuffer(pcmFormat: src, frameCapacity: AVAudioFrameCount(file.length)),
          let chunk = AVAudioPCMBuffer(pcmFormat: src, frameCapacity: 8_192) else { return [] }
    // One read(into:) of the whole length stops short (72000 frames came back as 71680), so read in chunks.
    while all.frameLength < all.frameCapacity, (try? file.read(into: chunk)) != nil, chunk.frameLength > 0 {
      let n = min(Int(chunk.frameLength), Int(all.frameCapacity - all.frameLength))
      for c in 0..<Int(src.channelCount) { (all.floatChannelData![c] + Int(all.frameLength)).update(from: chunk.floatChannelData![c], count: n) }
      all.frameLength += AVAudioFrameCount(n)
    }
    if src.sampleRate == rate && src.channelCount == 1 {
      return Array(UnsafeBufferPointer(start: all.floatChannelData![0], count: Int(all.frameLength)))
    }
    let dst = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false)!
    guard let conv = AVAudioConverter(from: src, to: dst) else { throw OggOpusError.unreadable("Cannot convert \(src) to 48 kHz mono.") }
    conv.downmix = true
    var fed = false, error: NSError?, out: [Float] = []
    while true {
      let buf = AVAudioPCMBuffer(pcmFormat: dst, frameCapacity: 16_384)!
      let status = conv.convert(to: buf, error: &error) { _, st in
        if fed { st.pointee = .endOfStream; return nil }
        fed = true; st.pointee = .haveData; return all
      }
      if status == .error { throw OggOpusError.unreadable(error?.localizedDescription ?? "Resampling failed.") }
      out.append(contentsOf: UnsafeBufferPointer(start: buf.floatChannelData![0], count: Int(buf.frameLength)))
      if status == .endOfStream || buf.frameLength == 0 { break }
    }
    return out
  }

  static func opusFormat(channels: Int) -> AVAudioFormat? {
    var d = AudioStreamBasicDescription(mSampleRate: rate, mFormatID: kAudioFormatOpus, mFormatFlags: 0, mBytesPerPacket: 0,
                                        mFramesPerPacket: UInt32(frame), mBytesPerFrame: 0, mChannelsPerFrame: UInt32(channels),
                                        mBitsPerChannel: 0, mReserved: 0)
    return AVAudioFormat(streamDescription: &d)
  }

  /// RFC 7845 §5.1: version 1, channels, pre-skip, input rate, gain 0, mapping family 0.
  static func opusHead(channels: Int, preSkip: Int) -> [UInt8] {
    Array("OpusHead".utf8) + [1, UInt8(channels)] + le(UInt16(preSkip)) + le(UInt32(rate)) + [0, 0, 0]
  }

  static func opusTags(vendor: String = "Suslik") -> [UInt8] {
    Array("OpusTags".utf8) + le(UInt32(vendor.utf8.count)) + Array(vendor.utf8) + le(UInt32(0))
  }

  static func parseHead(_ p: [UInt8]) -> (channels: Int, preSkip: Int)? {
    guard p.count >= 19, p.starts(with: Array("OpusHead".utf8)), p[9] > 0 else { return nil }
    return (Int(p[9]), Int(p[10]) | Int(p[11]) << 8)
  }

  static func le<T: FixedWidthInteger>(_ v: T) -> [UInt8] { withUnsafeBytes(of: v.littleEndian) { Array($0) } }
}

public enum OggOpusError: LocalizedError, Equatable {
  case noEncoder, noDecoder, notOggOpus, empty, corrupt, unreadable(String), failed(String)
  public var errorDescription: String? {
    switch self {
    case .noEncoder: "This Mac has no Opus encoder, so voice messages cannot be recorded."
    case .noDecoder: "This Mac has no Opus decoder, so the voice message cannot be played."
    case .notOggOpus: "The file is not an Ogg Opus voice message."
    case .empty: "The recording is empty."
    case .corrupt: "The voice message file is damaged."
    case .unreadable(let why): "The recording could not be read: \(why)"
    case .failed(let why): why
    }
  }
}

/// One Ogg page (RFC 3533): header fields plus the segment table and body.
struct OggPage: Equatable {
  var flags: UInt8  // 0x01 continued packet, 0x02 first page, 0x04 last page
  var granule: Int64
  var serial: UInt32
  var sequence: UInt32
  var segments: [UInt8]
  var body: [UInt8]
}

/// Builds the pages of one logical stream. Each call is one page and every packet ends on it (voice packets are a few
/// hundred bytes, far below the 255 x 255 a page holds), so no packet ever continues across pages.
struct OggPageWriter {
  let serial: UInt32
  var sequence: UInt32 = 0
  var data = Data()

  mutating func write(_ packets: [[UInt8]], granule: Int64, bos: Bool = false, eos: Bool = false) {
    let segments = packets.flatMap { Self.lacing($0.count) }
    precondition(segments.count <= 255, "too many segments for one Ogg page")
    let page = OggPage(flags: (bos ? 0x02 : 0) | (eos ? 0x04 : 0), granule: granule, serial: serial, sequence: sequence,
                       segments: segments, body: packets.flatMap { $0 })
    data.append(contentsOf: Self.bytes(of: page)); sequence += 1
  }

  /// A packet of n bytes is n / 255 segments of 255 then one of n % 255, which is 0 when n is a multiple of 255.
  static func lacing(_ size: Int) -> [UInt8] { Array(repeating: 255, count: size / 255) + [UInt8(size % 255)] }

  static func bytes(of p: OggPage) -> [UInt8] {
    var b = Array("OggS".utf8) + [0, p.flags] + OggOpus.le(p.granule) + OggOpus.le(p.serial) + OggOpus.le(p.sequence)
    b += [0, 0, 0, 0, UInt8(p.segments.count)] + p.segments + p.body
    let c = crc(b)
    b.replaceSubrange(22..<26, with: OggOpus.le(c))
    return b
  }

  /// Ogg's CRC-32: polynomial 0x04c11db7, not reflected, initial value 0, no final xor, over the page with the CRC zeroed.
  static func crc(_ bytes: [UInt8]) -> UInt32 {
    var r: UInt32 = 0
    for b in bytes { r = (r << 8) ^ table[Int((r >> 24) ^ UInt32(b))] }
    return r
  }

  static let table: [UInt32] = (0..<256).map { i in
    var r = UInt32(i) << 24
    for _ in 0..<8 { r = r & 0x8000_0000 != 0 ? (r << 1) ^ 0x04c1_1db7 : r << 1 }
    return r
  }
}

enum OggReader {
  /// Splits a byte stream into pages, checking each page's CRC.
  static func pages(_ b: [UInt8]) throws -> [OggPage] {
    var out: [OggPage] = [], i = 0
    func u32(_ at: Int) -> UInt32 { (0..<4).reduce(0) { $0 | UInt32(b[at + $1]) << (8 * $1) } }
    while i < b.count {
      guard i + 27 <= b.count, b[i..<i + 4].elementsEqual("OggS".utf8), b[i + 4] == 0 else { throw OggOpusError.corrupt }
      let n = Int(b[i + 26]), segments = i + 27 + n <= b.count ? Array(b[i + 27..<i + 27 + n]) : nil
      guard let segments else { throw OggOpusError.corrupt }
      let start = i + 27 + n, end = start + segments.reduce(0) { $0 + Int($1) }
      guard end <= b.count else { throw OggOpusError.corrupt }
      var raw = Array(b[i..<end]); raw.replaceSubrange(22..<26, with: [0, 0, 0, 0])
      guard OggPageWriter.crc(raw) == u32(i + 22) else { throw OggOpusError.corrupt }
      let granule = Int64(bitPattern: UInt64(u32(i + 6)) | UInt64(u32(i + 10)) << 32)
      out.append(OggPage(flags: b[i + 5], granule: granule, serial: u32(i + 14), sequence: u32(i + 18), segments: segments,
                         body: Array(b[start..<end])))
      i = end
    }
    return out
  }

  /// Reassembles the packets of the first logical stream (a segment under 255 ends a packet, even across pages) and
  /// returns the last valid granule position.
  static func packets(in pages: [OggPage]) -> (packets: [[UInt8]], lastGranule: Int64) {
    guard let serial = pages.first?.serial else { return ([], 0) }
    var packets: [[UInt8]] = [], partial: [UInt8] = [], last: Int64 = 0
    for p in pages where p.serial == serial {
      var at = 0
      for s in p.segments {
        partial += p.body[at..<at + Int(s)]; at += Int(s)
        if s < 255 { packets.append(partial); partial = [] }
      }
      if p.granule >= 0 { last = p.granule }  // -1 marks a page on which no packet ends.
    }
    return (packets, last)
  }
}
