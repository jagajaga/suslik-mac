import Foundation

// From recognizer results to the transcript the gateway keeps: which channel is whom, how pieces join into
// segments, which microphone text is only the call's own sound picked up again, and which language the call is in.
// Pure logic, unit-tested (LiveTranscriptTests); the app's capture and recognizers feed it.

/// Where a recognizer's text came from.
public enum LiveChannel: String, Sendable {
  /// The owner's microphone.
  case mic
  /// The call app's sound (a Core Audio process tap), or the whole system output when no call app is found.
  case call
}

/// Where a piece of text goes.
public enum LiveRoute: Equatable, Sendable {
  case transcript(LiveSpeaker)
  /// He is dictating a question: his words fill the ask box instead of the transcript.
  case question
  case drop
}

public enum LiveRouter {
  /// Me = the microphone, them = the call. While he dictates a question his microphone is the question, not the call.
  public static func route(_ channel: LiveChannel, dictatingQuestion: Bool, micMuted: Bool) -> LiveRoute {
    switch channel {
    case .call: return .transcript(.them)
    case .mic:
      if dictatingQuestion { return .question }
      return micMuted ? .drop : .transcript(.me)
    }
  }

  /// In the room (an in-person meeting): the microphone is everyone at the table, one speaker, and never a question
  /// (the question is typed: speaking it would put it in the meeting's transcript). Without `room`, as above.
  public static func route(_ channel: LiveChannel, dictatingQuestion: Bool, micMuted: Bool, room: Bool) -> LiveRoute {
    guard room else { return route(channel, dictatingQuestion: dictatingQuestion, micMuted: micMuted) }
    switch channel {
    case .call: return .drop
    case .mic: return micMuted ? .drop : .transcript(.room)
    }
  }
}

/// A recognizer result: times in seconds from the start of the call.
public struct TranscriptPiece: Sendable, Equatable {
  public var speaker: LiveSpeaker
  public var text: String
  public var start: Double
  public var end: Double
  public var lang: String?
  public init(speaker: LiveSpeaker, text: String, start: Double, end: Double, lang: String? = nil) {
    self.speaker = speaker; self.text = text; self.start = start; self.end = end; self.lang = lang
  }
}

/// Joins final recognizer results into transcript segments: the same speaker's pieces less than `mergeGap` apart join
/// (up to `maxChars`); a segment is sent once its speaker has been quiet for `mergeGap`, once the other side speaks
/// after it, or once it is long and ends a sentence. Segments come out in the order they were said, numbered from 1.
public struct LiveSegmenter: Sendable {
  public var mergeGap: Double = 1.5
  public var maxChars = 400
  public var sentenceSplit = 240
  private var pending: [LiveSpeaker: TranscriptPiece] = [:]
  public private(set) var nextSeq = 1

  public init(startingAt seq: Int = 1) { nextSeq = max(1, seq) }

  /// The text waiting to be sent, per speaker (shown greyed in the panel until it is a segment).
  public func waiting(_ s: LiveSpeaker) -> String? { pending[s]?.text }

  /// A final result in; the segments now ready.
  public mutating func add(_ piece: TranscriptPiece) -> [LiveSegment] {
    let text = piece.text.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
    guard !text.isEmpty else { return [] }
    var p = piece
    p.text = text
    p.end = max(p.end, p.start)
    var out: [LiveSegment] = []
    // The other side said something before this piece: it goes first.
    for other in [LiveSpeaker.me, .them, .room] where other != p.speaker {
      if let o = pending[other], o.end <= p.start { out += emit(other) }
    }
    if let cur = pending[p.speaker] {
      if p.start - cur.end <= mergeGap && cur.text.count + 1 + p.text.count <= maxChars {
        pending[p.speaker] = TranscriptPiece(speaker: p.speaker, text: cur.text + " " + p.text, start: cur.start, end: max(cur.end, p.end), lang: p.lang ?? cur.lang)
      } else {
        out += emit(p.speaker)
        pending[p.speaker] = p
      }
    } else {
      pending[p.speaker] = p
    }
    if let cur = pending[p.speaker], cur.text.count >= sentenceSplit, Self.endsSentence(cur.text) { out += emit(p.speaker) }
    return out
  }

  /// Segments whose speaker has been quiet for mergeGap by `now` (all of them when `force`, at the end of the call).
  public mutating func flush(now: Double, force: Bool = false) -> [LiveSegment] {
    let due = pending.values.filter { force || now - $0.end >= mergeGap }.sorted { $0.start < $1.start }
    return due.flatMap { emit($0.speaker) }
  }

  private mutating func emit(_ s: LiveSpeaker) -> [LiveSegment] {
    guard let p = pending.removeValue(forKey: s) else { return [] }
    return Self.split(p, maxChars: maxChars).map { piece in
      defer { nextSeq += 1 }
      return LiveSegment(seq: nextSeq, speaker: piece.speaker, t0: piece.start, t1: piece.end, text: piece.text, lang: piece.lang)
    }
  }

  static func endsSentence(_ t: String) -> Bool {
    guard let c = t.last else { return false }
    return ".!?…".contains(c)
  }

  /// A piece longer than maxChars cut at sentence ends (else at spaces), times shared out by length.
  static func split(_ p: TranscriptPiece, maxChars: Int) -> [TranscriptPiece] {
    guard p.text.count > maxChars else { return [p] }
    var chunks: [String] = []
    var cur = ""
    for sentence in sentences(p.text) {
      if !cur.isEmpty && cur.count + 1 + sentence.count > maxChars { chunks.append(cur); cur = "" }
      if sentence.count > maxChars {
        for word in sentence.split(separator: " ") {
          if !cur.isEmpty && cur.count + 1 + word.count > maxChars { chunks.append(cur); cur = "" }
          cur += cur.isEmpty ? String(word.prefix(maxChars)) : " " + word
        }
      } else {
        cur += cur.isEmpty ? sentence : " " + sentence
      }
    }
    if !cur.isEmpty { chunks.append(cur) }
    let total = Double(chunks.reduce(0) { $0 + $1.count })
    var t = p.start
    return chunks.map { c in
      let d = (p.end - p.start) * Double(c.count) / max(total, 1)
      defer { t += d }
      return TranscriptPiece(speaker: p.speaker, text: c, start: t, end: t + d, lang: p.lang)
    }
  }

  static func sentences(_ t: String) -> [String] {
    var out: [String] = []
    var cur = ""
    for ch in t {
      cur.append(ch)
      if ".!?…".contains(ch) { out.append(cur.trimmingCharacters(in: .whitespaces)); cur = "" }
    }
    let rest = cur.trimmingCharacters(in: .whitespaces)
    if !rest.isEmpty { out.append(rest) }
    return out.filter { !$0.isEmpty }
  }
}

/// Without headphones the microphone hears the call from the speakers. Voice processing cancels most of it; what gets
/// through is recognized again as "me". A microphone segment whose words are mostly the other side's words from the
/// same few seconds is that echo and is dropped.
public struct BleedFilter: Sendable {
  public var window: Double = 5
  public var overlap = 0.7
  private var recentThem: [LiveSegment] = []

  public init() {}

  public mutating func heard(_ them: LiveSegment) {
    recentThem.append(them)
    if recentThem.count > 40 { recentThem.removeFirst(recentThem.count - 40) }
  }

  public func isEcho(_ me: LiveSegment, alsoWaiting: String? = nil) -> Bool {
    let mine = Self.words(me.text)
    guard mine.count >= 2 else { return false }
    var theirs = Set<String>()
    for s in recentThem where s.t1 >= me.t0 - window && s.t0 <= me.t1 + window { theirs.formUnion(Self.words(s.text)) }
    if let w = alsoWaiting { theirs.formUnion(Self.words(w)) }
    guard !theirs.isEmpty else { return false }
    let shared = mine.filter { theirs.contains($0) }.count
    return Double(shared) / Double(mine.count) >= overlap
  }

  static func words(_ t: String) -> [String] {
    t.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
  }
}

/// The call's language, decided from the first words: both recognizers listen, and the one whose words it is surer of
/// wins (measured on macOS 26.7: the right one ~0.93 confidence per word, the wrong one ~0.16 or nothing at all).
public struct LanguagePicker: Sendable {
  public let candidates: [String]
  /// Words the leader needs before a decision, unless time runs out.
  public var minWords = 8
  public var margin = 0.2
  public var patience: Double = 30
  private var words: [String: Int] = [:]
  private var confidence: [String: Double] = [:]

  public init(candidates: [String]) { self.candidates = candidates }

  /// A final result of the recognizer for `locale`; `confidence` per word 0…1 (nil: unknown, counted as 0.5).
  public mutating func add(locale: String, text: String, confidence c: Double?) {
    let n = BleedFilter.words(text).count
    guard n > 0 else { return }
    words[locale, default: 0] += n
    confidence[locale, default: 0] += Double(n) * (c ?? 0.5)
  }

  public func mean(_ locale: String) -> Double {
    guard let n = words[locale], n > 0 else { return 0 }
    return (confidence[locale] ?? 0) / Double(n)
  }

  /// The language, once it is clear (or `patience` seconds of the call have passed and anything was heard).
  public func decision(elapsed: Double) -> String? {
    let ranked = candidates.sorted { mean($0) > mean($1) }
    guard let best = ranked.first, (words[best] ?? 0) > 0 else { return nil }
    let second = ranked.dropFirst().first.map(mean) ?? 0
    if (words[best] ?? 0) >= minWords && mean(best) - second >= margin { return best }
    if elapsed >= patience && mean(best) > second { return best }
    return nil
  }
}
