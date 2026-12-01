import AVFoundation
import CoreMedia
import Foundation
import Speech

// feature: live.session
/// On-device speech recognition of one channel in one language (macOS 26 SpeechAnalyzer). English and the other
/// languages SpeechTranscriber has use it; Russian is not among them on macOS 26.7 (checked on suslik-mac, 2026-11-20),
/// so it uses DictationTranscriber, the same framework's on-device dictation model, which has ru-RU. Nothing leaves
/// the device: the sound is converted in memory and given to the analyzer. The Mac's calls and the iPhone's in-person
/// meetings use it alike.
public final class LiveRecognizer: @unchecked Sendable {
  public struct Result: Sendable {
    public var text: String
    public var start: Double
    public var end: Double
    public var isFinal: Bool
    public var confidence: Double?
    public init(text: String, start: Double, end: Double, isFinal: Bool, confidence: Double? = nil) {
      self.text = text; self.start = start; self.end = end; self.isFinal = isFinal; self.confidence = confidence
    }
  }

  public let channel: LiveChannel
  public let locale: Locale
  /// Seconds from the start of the call when this recognizer got its first sound (its own times start at 0).
  private var offset: Double?
  private let callStart: Date
  private var analyzer: SpeechAnalyzer?
  private var input: AsyncStream<AnalyzerInput>.Continuation?
  private var resultsTask: Task<Void, Never>?
  private var target: AVAudioFormat?
  private var converter: AVAudioConverter?
  private let lock = NSLock()

  public init(channel: LiveChannel, locale: Locale, callStart: Date) {
    self.channel = channel
    self.locale = locale
    self.callStart = callStart
  }

  /// Whether this language uses SpeechTranscriber (else DictationTranscriber).
  public static func usesSpeechTranscriber(_ locale: Locale) async -> Bool {
    let id = locale.identifier(.bcp47)
    return await SpeechTranscriber.supportedLocales.contains { $0.identifier(.bcp47) == id }
  }

  static func module(for locale: Locale) async -> any SpeechModule {
    if await usesSpeechTranscriber(locale) {
      return SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [.volatileResults],
                               attributeOptions: [.audioTimeRange, .transcriptionConfidence])
    }
    return DictationTranscriber(locale: locale, contentHints: [], transcriptionOptions: [.punctuation],
                                reportingOptions: [.volatileResults], attributeOptions: [.audioTimeRange, .transcriptionConfidence])
  }

  /// Downloads the language's model once (≈10–20 s); progress 0…1 while it does.
  public static func prepare(_ locale: Locale, progress: @escaping @Sendable (Double) -> Void) async throws {
    let m = await module(for: locale)
    if let req = try await AssetInventory.assetInstallationRequest(supporting: [m]) {
      let watch = Task { while !Task.isCancelled { progress(req.progress.fractionCompleted); try? await Task.sleep(for: .milliseconds(300)) } }
      defer { watch.cancel() }
      try await req.downloadAndInstall()
    }
  }

  public func start(onResult: @escaping @Sendable (Result) -> Void) async throws {
    let module = await Self.module(for: locale)
    let analyzer = SpeechAnalyzer(modules: [module])
    target = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module])
    let (stream, cont) = AsyncStream.makeStream(of: AnalyzerInput.self)
    lock.withLock { input = cont }
    self.analyzer = analyzer
    resultsTask = Task { [weak self] in
      do {
        if let t = module as? SpeechTranscriber {
          for try await r in t.results { self?.deliver(r.text, range: r.range, isFinal: r.isFinal, onResult) }
        } else if let d = module as? DictationTranscriber {
          for try await r in d.results { self?.deliver(r.text, range: r.range, isFinal: r.isFinal, onResult) }
        }
      } catch {}
    }
    try await analyzer.start(inputSequence: stream)
  }

  private func deliver(_ text: AttributedString, range: CMTimeRange, isFinal: Bool, _ onResult: @Sendable (Result) -> Void) {
    let s = String(text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
    guard !s.isEmpty || isFinal else { return }
    var confs: [Double] = []
    for run in text.runs { if let c = run.transcriptionConfidence { confs.append(c) } }
    let off = lock.withLock { offset ?? 0 }
    let start = range.start.isNumeric ? range.start.seconds : 0
    let end = range.end.isNumeric ? range.end.seconds : start
    onResult(Result(text: s, start: off + start, end: off + max(end, start), isFinal: isFinal,
                    confidence: confs.isEmpty ? nil : confs.reduce(0, +) / Double(confs.count)))
  }

  /// One buffer of the channel's sound (any format: converted here to what the model takes).
  public func feed(_ buffer: AVAudioPCMBuffer) {
    // `input` goes away on the main actor (finish, cancel) while capture threads still feed: read it under the lock.
    guard let target, let input = lock.withLock({ self.input }) else { return }
    lock.withLock { if offset == nil { offset = Date().timeIntervalSince(callStart) } }
    if buffer.format == target { input.yield(AnalyzerInput(buffer: buffer)); return }
    if converter == nil || converter?.inputFormat != buffer.format {
      converter = AVAudioConverter(from: buffer.format, to: target)
      converter?.downmix = true  // voice-processed microphones and taps can have more channels than the model's one
    }
    guard let converter else { return }
    let ratio = target.sampleRate / buffer.format.sampleRate
    let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio + 1024)
    guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return }
    var given = false
    var err: NSError?
    converter.convert(to: out, error: &err) { _, status in
      if given { status.pointee = .noDataNow; return nil }
      given = true
      status.pointee = .haveData
      return buffer
    }
    if err == nil, out.frameLength > 0 { input.yield(AnalyzerInput(buffer: out)) }
  }

  /// Finishes what was heard so far (its last words come as final results), then stops.
  public func finish() async {
    lock.withLock { input }?.finish()
    lock.withLock { input = nil }
    try? await analyzer?.finalizeAndFinishThroughEndOfInput()
    _ = await resultsTask?.value
    analyzer = nil
  }

  /// Stops at once (the language lost the detection, or the call was discarded).
  public func cancel() async {
    lock.withLock { input }?.finish()
    lock.withLock { input = nil }
    await analyzer?.cancelAndFinishNow()
    resultsTask?.cancel()
    analyzer = nil
  }
}
