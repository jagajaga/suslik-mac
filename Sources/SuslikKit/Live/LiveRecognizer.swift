import AVFoundation
import CoreMedia
import Foundation
import Speech

// feature: live.session
/// On-device speech recognition of one channel in one language (macOS 26 SpeechAnalyzer). English and the other
/// languages SpeechTranscriber has use it; Russian is not among them on macOS 26.7 (checked on the Mac builder, 2026-11-20),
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
  private let convertLock = NSLock()
  private var stats = Stats()

  /// What this recognizer did, for the live diagnostics (LiveDiagnostics): never text, only counts and formats.
  public struct Stats: Sendable, Equatable {
    public var model = "?"
    public var buffersIn = 0
    public var framesIn = 0
    public var buffersOut = 0
    public var framesOut = 0
    public var dropped = 0
    public var partials = 0
    public var finals = 0
    public var inFormat = "-"
    public var outFormat = "-"
    public var errors: [String] = []
    public var state = "made"
    public var line: String {
      "\(state), \(model), in \(buffersIn) buffers/\(framesIn) frames (\(inFormat)) → out \(buffersOut)/\(framesOut) (\(outFormat)), dropped \(dropped), partials \(partials), finals \(finals)"
        + (errors.isEmpty ? "" : ", errors: " + errors.suffix(3).joined(separator: " | "))
    }
  }

  public var snapshot: Stats { lock.withLock { stats } }
  private func note(_ change: (inout Stats) -> Void) { lock.withLock { change(&stats) } }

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
    let model = module is SpeechTranscriber ? "SpeechTranscriber" : "DictationTranscriber"
    let out = target.map(Self.describe) ?? "none"
    note { $0.model = model; $0.outFormat = out; $0.state = "starting" }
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
        self?.note { $0.state = "results ended" }
      } catch {
        self?.note { $0.state = "results failed"; $0.errors.append("results: \(error.localizedDescription)") }
      }
    }
    do { try await analyzer.start(inputSequence: stream) } catch {
      note { $0.state = "start failed"; $0.errors.append("start: \(error.localizedDescription)") }
      throw error
    }
    note { $0.state = "running" }
  }

  /// "48000 Hz 2 ch float32 interleaved".
  static func describe(_ f: AVAudioFormat) -> String {
    let kind: String = switch f.commonFormat {
    case .pcmFormatFloat32: "float32"
    case .pcmFormatInt16: "int16"
    case .pcmFormatInt32: "int32"
    case .pcmFormatFloat64: "float64"
    default: "other"
    }
    return "\(Int(f.sampleRate)) Hz \(f.channelCount) ch \(kind)\(f.isInterleaved ? " interleaved" : "")"
  }

  private func deliver(_ text: AttributedString, range: CMTimeRange, isFinal: Bool, _ onResult: @Sendable (Result) -> Void) {
    let s = String(text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
    note { if isFinal { $0.finals += 1 } else { $0.partials += 1 } }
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
    guard let target, let input = lock.withLock({ self.input }) else { note { $0.dropped += 1 }; return }
    lock.withLock {
      if offset == nil { offset = Date().timeIntervalSince(callStart) }
      stats.buffersIn += 1; stats.framesIn += Int(buffer.frameLength)
      if stats.buffersIn == 1 || buffer.format != converter?.inputFormat { stats.inFormat = Self.describe(buffer.format) }
    }
    if buffer.format == target {
      input.yield(AnalyzerInput(buffer: buffer))
      note { $0.buffersOut += 1; $0.framesOut += Int(buffer.frameLength) }
      return
    }
    // Two taps feed one recognizer for a moment while the call is tapped again: one conversion at a time.
    convertLock.lock()
    defer { convertLock.unlock() }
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
    if let err { note { if $0.errors.count < 20 { $0.errors.append("convert: \(err.localizedDescription)") } }; return }
    if out.frameLength > 0 {
      input.yield(AnalyzerInput(buffer: out))
      note { $0.buffersOut += 1; $0.framesOut += Int(out.frameLength) }
    }
  }

  /// Finishes what was heard so far (its last words come as final results), then stops.
  public func finish() async {
    lock.withLock { input }?.finish()
    lock.withLock { input = nil }
    note { $0.state = "finishing" }
    do { try await analyzer?.finalizeAndFinishThroughEndOfInput() } catch { note { $0.errors.append("finish: \(error.localizedDescription)") } }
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
