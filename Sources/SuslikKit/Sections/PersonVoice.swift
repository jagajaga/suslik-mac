import Foundation

/// One sample a voice is built from (Meeting Sync's `GET /v1/voices/<id>` → `samples[]`): a meeting's speaker
/// ("meeting:<job>:<n>"), lines the owner labelled ("lines:<job>:<n>") or a Telegram voice note. `inVoiceprint` false:
/// a meeting linked to the person whose speaker the voice was not learned from (only "Not <name>" works on it).
/// As Android's VoiceSample.
public struct VoiceSample: Hashable, Sendable, Identifiable {
  public var source: String
  /// "meeting", "lines" or "voice note".
  public var kind: String
  public var job: String?
  public var speaker: Int?
  public var title: String
  public var date: Date?
  public var seconds: Double
  public var inVoiceprint: Bool
  public var confirmed: Bool
  /// How sure the match was, 0…1.
  public var score: Double?
  public var id: String { source }

  public init(source: String, kind: String, job: String? = nil, speaker: Int? = nil, title: String = "", date: Date? = nil, seconds: Double = 0,
              inVoiceprint: Bool = true, confirmed: Bool = false, score: Double? = nil) {
    self.source = source; self.kind = kind; self.job = job; self.speaker = speaker; self.title = title; self.date = date
    self.seconds = seconds; self.inVoiceprint = inVoiceprint; self.confirmed = confirmed; self.score = score
  }

  init(_ j: J) {
    self.init(source: j["source"].string, kind: j["kind"].str ?? "meeting", job: j["job"].str, speaker: j["speaker"].int, title: j["title"].string,
              date: MeetingDetail.time(j["date"].str), seconds: j["seconds"].double ?? 0, inVoiceprint: j["in_voiceprint"].bool ?? true,
              confirmed: j["confirmed"].bool ?? false, score: j["score"].double)
  }

  public var isVoiceNote: Bool { kind == "voice note" }
}

/// Another voice, offered when joining this one with it, telling the two apart, or moving a sample to it.
public struct VoiceChoice: Hashable, Sendable, Identifiable {
  public var id: String
  public var label: String
  public var named: Bool
  public var owner: Bool
  public var meetings: Int
  /// How alike it sounds, 0…1, when Meeting Sync lists it as similar.
  public var similarity: Double?

  public init(id: String, label: String, named: Bool, owner: Bool = false, meetings: Int = 0, similarity: Double? = nil) {
    self.id = id; self.label = label; self.named = named; self.owner = owner; self.meetings = meetings; self.similarity = similarity
  }

  public init(_ v: VoiceInfo) {
    self.init(id: v.id, label: v.name ?? v.label, named: v.name != nil, owner: v.owner, meetings: v.meetings)
  }
}

/// A voice in detail (`GET /v1/voices/<id>`): the voice, the samples it is built from (in the order the person page
/// lists them) and the voices that sound like it.
public struct VoiceDetail: Hashable, Sendable {
  public var voice: VoiceInfo
  public var samples: [VoiceSample]
  public var similar: [VoiceChoice]

  public init(voice: VoiceInfo, samples: [VoiceSample], similar: [VoiceChoice] = []) {
    self.voice = voice; self.samples = VoiceSamples.ordered(samples); self.similar = similar
  }

  init(_ j: J) {
    self.init(voice: VoiceInfo(j), samples: j["samples"].array.map(VoiceSample.init).filter { !$0.source.isEmpty },
              similar: j["similar"].array.compactMap { s in
                s["id"].str.map { VoiceChoice(id: $0, label: s["label"].str ?? $0, named: s["named"].bool ?? false, similarity: s["score"].double) }
              })
  }

  public var id: String { voice.id }
  /// How many of its samples the voice was learned from (nothing can be split off a voice of one).
  public var inVoiceprint: Int { samples.filter(\.inVoiceprint).count }
}

/// What can be done with one sample, in the order its menu lists them.
public enum SampleAction: String, CaseIterable, Hashable, Sendable {
  /// Hear that speaker in that meeting.
  case listen
  case openMeeting
  /// "Not <name>": a counter-example; the meeting's speaker is matched again.
  case notThem
  /// Split off as a new voice.
  case split
  /// Split off and joined into a voice picked.
  case move
}

/// The rules of a person page's voice (Android's VoiceSamples, the same on the Mac and the iPhone).
public enum VoiceSamples {
  /// The voiceprint's samples newest first, then the meetings only linked, newest first.
  public static func ordered(_ samples: [VoiceSample]) -> [VoiceSample] {
    samples.enumerated().sorted { a, b in
      if a.element.inVoiceprint != b.element.inVoiceprint { return a.element.inVoiceprint }
      let da = a.element.date ?? .distantPast, db = b.element.date ?? .distantPast
      return da != db ? da > db : a.offset < b.offset
    }.map(\.element)
  }

  /// A sample's actions. Only what the voiceprint holds can be split off (Meeting Sync answers 404 otherwise), and
  /// nothing off a voice of one sample; "Not <name>" works on linked meetings too.
  public static func actions(_ s: VoiceSample, inVoiceprint: Int) -> [SampleAction] {
    var out: [SampleAction] = []
    if s.job != nil, s.speaker != nil { out.append(.listen) }
    if s.job != nil { out.append(.openMeeting) }
    out.append(.notThem)
    if s.inVoiceprint && inVoiceprint > 1 { out += [.split, .move] }
    return out
  }

  /// Voices to join this one with or move a sample to: the ones that sound alike first (most alike on top), then you,
  /// then everyone named, A to Z. An unnamed voice is offered only when it sounds alike.
  public static func choices(voice: String, voices: [VoiceInfo], similar: [VoiceChoice]) -> [VoiceChoice] {
    let known = Dictionary(voices.filter { $0.id != voice }.map { ($0.id, VoiceChoice($0)) }, uniquingKeysWith: { a, _ in a })
    var seen = Set<String>()
    let alike = similar.filter { $0.id != voice && seen.insert($0.id).inserted }.map { s -> VoiceChoice in
      var c = known[s.id] ?? s
      c.similarity = s.similarity
      return c
    }.sorted { ($0.similarity ?? 0) > ($1.similarity ?? 0) }
    let rest = known.values.filter { !seen.contains($0.id) && ($0.named || $0.owner) }.sorted { a, b in
      if a.owner != b.owner { return a.owner }
      return a.label.localizedCaseInsensitiveCompare(b.label) == .orderedAscending
    }
    return alike + rest
  }

  /// A sample's title: its meeting's; a voice note or an untitled recording say what they are.
  public static func title(_ s: VoiceSample) -> String {
    if s.isVoiceNote { return String(localized: "Telegram voice note") }
    return s.title.trimmingCharacters(in: .whitespaces).isEmpty ? String(localized: "Recording") : s.title
  }

  /// Under it: "Oct 29 · 4:26 · 82% match · confirmed", "linked only" for a meeting the voice was not learned from.
  public static func caption(_ s: VoiceSample, now: Date = Date()) -> String {
    var parts: [String] = []
    if let d = s.date { parts.append(When.monthDay(d, now: now)) }
    if s.seconds > 0 { parts.append(MeetingDetail.clock(s.seconds)) }
    if let sc = s.score, sc > 0 {
      let percent = min(100, max(0, Int((sc * 100).rounded())))
      parts.append(String(localized: "\(percent)% match"))
    }
    if s.confirmed { parts.append(String(localized: "confirmed")) }
    if !s.inVoiceprint { parts.append(String(localized: "linked only")) }
    return parts.joined(separator: " · ")
  }

  /// A choice's line: "Sounds 82% alike · 3 meetings".
  public static func subtitle(_ c: VoiceChoice) -> String {
    var parts: [String] = []
    if let s = c.similarity {
      let percent = Int((s * 100).rounded())
      parts.append(String(localized: "Sounds \(percent)% alike"))
    }
    if c.meetings > 0 { parts.append(String(localized: "\(c.meetings) meetings")) }
    return parts.joined(separator: " · ")
  }

  /// How a choice is named in the words around it ("Move to Anna Kovacs?", "you").
  public static func name(_ c: VoiceChoice) -> String { c.owner ? String(localized: "You") : c.label }
}

public extension SectionsBackend {
  /// A voice in detail: its samples and the voices that sound like it. feature: people.voices.samples
  func voiceDetail(_ id: String) async throws -> VoiceDetail {
    VoiceDetail(try J.parse(try await sectionsData("GET", "api/v1/meetings/v1/voices/\(NamingRequest.seg(id))", query: [], body: nil)))
  }

  /// One speaker of one meeting, as Meeting Sync stitches their clips: AAC in MP4, which AVPlayer plays.
  func speakerSample(recording: String, speaker: Int) async -> AudioSource? {
    await audioSource("/v1/recordings/\(NamingRequest.seg(recording))/speakers/\(speaker)/sample?format=m4a")
  }

  /// "Match Speakers": what to tell him afterwards, nil when it found someone (its guesses come with the meeting).
  /// Backs the screen feature people.voices.match_speakers.
  func matchSpeakersNotice(_ recording: String) async -> String? {
    do {
      return try await matchSpeakers(recording) == 0 ? String(localized: "No one to match from the transcript.") : nil
    } catch {
      return PlainReason.of(error)
    }
  }
}

/// What a tap on a meeting speaker's name opens (the transcript, People): the steps while Meeting Sync is still
/// changing them, their page when they are someone, else "Who is…?". feature: people.voices.tap_speaker
public enum SpeakerTap: Hashable, Sendable {
  case progress(job: String)
  case person(id: String, name: String)
  case name
}

@MainActor public extension NamingActivity {
  /// What a tap on speaker `n` of `d` opens; nil for a speaker the meeting does not have.
  func tap(_ n: Int, in d: MeetingDetail) -> SpeakerTap? {
    guard let s = d.speakers.first(where: { $0.speaker == n }) else { return nil }
    if let j = job(recording: d.id, speaker: n, voice: s.voice), j.isRunning { return .progress(job: j.id) }
    if !s.owner, !s.unnamed, let p = s.person { return .person(id: p, name: s.label) }
    return .name
  }
}
