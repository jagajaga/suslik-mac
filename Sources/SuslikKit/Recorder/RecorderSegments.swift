@preconcurrency import AVFoundation
import Foundation

// The call recorder's sound files: the only place it writes sound (RecorderGuardTests). A call is written in parts of
// `CallSegments.seconds`, each a closed AAC m4a playable on its own, so a crash or a power cut loses at most the part
// being written; at the end the parts are joined into the one file that is uploaded.

/// Writes a call's stereo frames (his microphone left, the others right) into numbered parts in its folder.
public final class SegmentWriter: @unchecked Sendable {
  public let folder: URL
  public let seconds: Double
  private var file: AVAudioFile?
  private var framesInPart: AVAudioFramePosition = 0
  private var index: Int
  /// Closed parts so far.
  public private(set) var closed: Int = 0

  public init(folder: URL, seconds: Double = CallSegments.seconds) {
    self.folder = folder
    self.seconds = seconds
    index = CallSegments.parts(in: folder).count
  }

  /// Interleaved stereo frames at 48 kHz.
  public func write(_ interleaved: [Float]) throws {
    var at = 0
    let total = interleaved.count / 2
    let perPart = AVAudioFramePosition(seconds * StereoMixer.rate)
    while at < total {
      if file == nil { try open() }
      guard let f = file else { return }
      let n = Int(min(AVAudioFramePosition(total - at), perPart - framesInPart))
      guard let buffer = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(n)),
            let ch = buffer.floatChannelData else { return }
      buffer.frameLength = AVAudioFrameCount(n)
      for i in 0..<n {
        ch[0][i] = interleaved[2 * (at + i)]
        ch[1][i] = interleaved[2 * (at + i) + 1]
      }
      try f.write(from: buffer)
      framesInPart += AVAudioFramePosition(n)
      at += n
      if framesInPart >= perPart { closePart() }
    }
  }

  /// Closes the part being written (the end of the call, or the app quitting).
  public func close() { closePart() }

  private func open() throws {
    index += 1
    file = try AVAudioFile(forWriting: folder.appendingPathComponent(CallSegments.partName(index)), settings: CallSegments.settings,
                           commonFormat: .pcmFormatFloat32, interleaved: false)
    framesInPart = 0
  }

  private func closePart() {
    guard let f = file else { return }
    f.close()
    file = nil
    closed += 1
  }
}

public enum CallSegments {
  /// Seconds of sound in each part: what a crash may lose at most.
  public static let seconds: Double = 30
  public static var settings: [String: Any] {
    [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: StereoMixer.rate, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 128_000]
  }

  static func partName(_ i: Int) -> String { String(format: "part-%04d.m4a", i) }

  /// The parts in a call's folder, in order (closed or not).
  public static func parts(in folder: URL) -> [URL] {
    let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
    return names.filter { $0.hasPrefix("part-") && $0.hasSuffix(".m4a") }.sorted().map { folder.appendingPathComponent($0) }
  }

  /// Seconds of sound a file holds; nil when it cannot be read (a part a crash left open has no index yet).
  public static func duration(_ url: URL) -> Double? {
    guard let f = try? AVAudioFile(forReading: url), f.length > 0 else { return nil }
    return Double(f.length) / f.processingFormat.sampleRate
  }

  /// Joins the readable parts, in order, into `output` (one stereo AAC m4a), one part open at a time; a part that
  /// cannot be opened is left out, and one that fails partway gives what was read before it failed. Returns the parts joined and their seconds (none: nothing readable, no file made).
  @discardableResult
  public static func join(_ parts: [URL], into output: URL) throws -> (parts: [URL], seconds: Double) {
    let temp = output.deletingLastPathComponent().appendingPathComponent(".joining.m4a")
    try? FileManager.default.removeItem(at: temp)
    var frames: AVAudioFramePosition = 0
    var joined: [URL] = []
    var out: AVAudioFile?
    for url in parts {
      guard let part = try? AVAudioFile(forReading: url), part.length > 0 else { continue }
      if out == nil { out = try AVAudioFile(forWriting: temp, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false) }
      guard let out else { break }
      let chunk: AVAudioFrameCount = 48_000
      var read: AVAudioFramePosition = 0
      while part.framePosition < part.length {
        guard let b = AVAudioPCMBuffer(pcmFormat: part.processingFormat, frameCapacity: chunk) else { break }
        // A part damaged partway (a disk that filled up) ends where it can no longer be read.
        guard (try? part.read(into: b, frameCount: chunk)) != nil, b.frameLength > 0 else { break }
        try out.write(from: b)
        read += AVAudioFramePosition(b.frameLength)
      }
      part.close()
      frames += read
      // A part nothing could be read from stays until its folder goes with the upload.
      if read > 0 { joined.append(url) }
    }
    guard let out else { return ([], 0) }
    out.close()
    try? FileManager.default.removeItem(at: output)
    try FileManager.default.moveItem(at: temp, to: output)
    return (joined, Double(frames) / StereoMixer.rate)
  }
}
