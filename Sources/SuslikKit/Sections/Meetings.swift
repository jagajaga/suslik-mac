import Foundation

/// A recording in Meeting Sync's list (GET /api/v1/meetings/v1/recordings), newest first.
public struct Recording: Hashable, Sendable, Identifiable {
  public struct Place: Hashable, Sendable {
    public var label: String
    public var lat: Double?
    public var lng: Double?
    public init(label: String, lat: Double?, lng: Double?) { self.label = label; self.lat = lat; self.lng = lng }
  }

  public var id: String
  public var title: String?
  public var filename: String
  public var status: String
  public var stage: String?
  public var start: Date?
  public var duration: Double?
  public var place: Place?
  public var event: String?
  /// Who took part (voice or person ids), when processed.
  public var people: [String]
  /// When it reached the server: its place in the list while it has no `start` yet.
  public var received: Date?
  /// The picture the summary chose for it (Meeting Sync's `emoji`); nil until it has one (see MeetingLook).
  public var picture: String?
  /// Why it failed or waits to be tried again (`status` "failed" or "retry"), in the server's plain words; nil from an
  /// older server and for any other status. (Its `error` is the raw error, for the server's log: never read here.)
  public var reason: String?

  public init(id: String, title: String?, filename: String = "", status: String = "done", stage: String? = nil, start: Date?, duration: Double?,
              place: Place? = nil, event: String? = nil, people: [String] = [], reason: String? = nil) {
    self.id = id; self.title = title; self.filename = filename; self.status = status; self.stage = stage; self.start = start
    self.duration = duration; self.place = place; self.event = event; self.people = people; self.reason = reason
  }

  public init(id: String, title: String?, filename: String = "", status: String = "done", stage: String? = nil, start: Date?, duration: Double?,
              received: Date?) {
    self.init(id: id, title: title, filename: filename, status: status, stage: stage, start: start, duration: duration)
    self.received = received
  }

  init(_ j: J) {
    id = j["id"].string
    title = j["title"].str
    filename = j["filename"].string
    status = j["status"].str ?? "done"
    stage = j["stage"].str
    start = MeetingDetail.time(j["meeting_start"].str)
    duration = j["duration_s"].double
    let p = j["place"]
    place = p["label"].str.map { Place(label: $0, lat: p["lat"].double, lng: p["lng"].double) }
    event = j["event"].str
    people = j["participants"].array.compactMap { $0["person"].str }
    received = j["received_at"].double.flatMap { $0.isFinite && $0 > 0 ? Date(timeIntervalSince1970: $0) : nil }
    picture = j["emoji"].str
    reason = j["reason"].str.map(PlainText.flow)
  }

  /// Where the meeting sorts and the time its row shows: its start, else (`dateOnly`) the day it reached the server,
  /// never the current time. (The owner's list once showed imports dated in another zone as "now", on top.)
  public var listTime: (date: Date, dateOnly: Bool)? {
    if let start { return (start, false) }
    return received.map { ($0, true) }
  }

  /// Newest start first; a meeting without one by when it arrived; with neither, last (in the server's order).
  public static func newestFirst(_ rows: [Recording]) -> [Recording] {
    rows.enumerated().sorted { a, b in
      let x = a.element.listTime?.date, y = b.element.listTime?.date
      if x != y { return (x ?? .distantPast) > (y ?? .distantPast) }
      return a.offset < b.offset
    }.map(\.element)
  }

  public var done: Bool { status == "done" }
  public var failed: Bool { status == "failed" || status == "error" }

  /// The title, or the file's name without its extension.
  public var displayTitle: String {
    if let title { return title }
    let f = (filename as NSString).deletingPathExtension
    return f.isEmpty ? "Meeting" : f
  }

  /// The summary's emoji, else 🎙, on a colour of its own (Android MeetingLook).
  public var emoji: String { MeetingLook.emoji(picture, id: id) }
  public var accent: Int { MeetingLook.accent(picture, id: id) }

  /// What a row says while the server still works on it (or why it failed, or waits to be tried again), else where it
  /// was. An older server sends no reason: "Processing failed" alone, and a retry by its stage as before.
  public var statusText: String {
    if failed { return reason.map { String(localized: "Processing failed. \($0)") } ?? String(localized: "Processing failed") }
    if status == "retry", let reason { return String(localized: "Waiting to try again. \(reason)") }
    if !done {
      switch stage {
      case "transcribing": return String(localized: "Transcribing…")
      case "voices", "speakers": return String(localized: "Recognising voices…")
      case "summarizing": return String(localized: "Summarising…")
      default: return String(localized: "Processing…")
      }
    }
    return place?.label ?? event ?? ""
  }

  /// The length as "m:ss" (or "h:mm:ss").
  public var length: String { duration.map(MeetingDetail.clock) ?? "" }

  public func matches(_ q: String, summary: String?) -> Bool {
    let q = q.trimmingCharacters(in: .whitespaces)
    guard !q.isEmpty else { return true }
    return [displayTitle, place?.label ?? "", event ?? "", summary ?? ""].contains { $0.localizedCaseInsensitiveContains(q) }
  }
}

/// A meeting page's tabs, on the Mac and the iPhone.
public enum RecordingTab: String, CaseIterable, Identifiable, Sendable {
  case summary, transcript, people, notes
  public var id: String { rawValue }
  public var title: String {
    switch self {
    case .summary: String(localized: "Summary")
    case .transcript: String(localized: "Transcript")
    case .people: String(localized: "People")
    case .notes: String(localized: "Notes")
    }
  }
}

/// A meeting's picture: the emoji Meeting Sync's summary chose for it (`emoji`), else 🎙, on one of the accent colours.
/// Stable: the colour is a hash of the emoji (of the id while there is none), the same on every launch.
public enum MeetingLook {
  public static let none = "🎙"
  /// The accent colours (red, orange, violet, green, cyan, blue, pink).
  public static let colors = ["#E5574F", "#F2994A", "#9B6BDF", "#3FB37F", "#2DB6C8", "#3E7BFA", "#E0679A"]

  static func picked(_ emoji: String?) -> String? {
    emoji.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
  }

  public static func emoji(_ emoji: String?, id: String) -> String { picked(emoji) ?? none }

  public static func accent(_ emoji: String?, id: String) -> Int {
    // A stable hash (String.hashValue changes every launch).
    let h = (picked(emoji) ?? id).unicodeScalars.reduce(UInt32(5381)) { ($0 &* 33) &+ $1.value }
    return Int(h % UInt32(colors.count))
  }

  public static func color(_ emoji: String?, id: String) -> String { colors[accent(emoji, id: id)] }
}

/// A voice Meeting Sync knows (GET /v1/voices, /v1/voices/unknown, /v1/voices/:id).
public struct VoiceInfo: Hashable, Sendable, Identifiable {
  public struct Suggestion: Hashable, Sendable {
    public var name: String
    public var personId: String?
    /// How alike the voices are, 0…1.
    public var score: Double?
    public var why: String?
    public init(name: String, personId: String?, score: Double?, why: String?) {
      self.name = name; self.personId = personId; self.score = score; self.why = why
    }
  }
  public var id: String
  public var name: String?
  public var owner: Bool
  public var label: String
  public var meetings: Int
  public var seconds: Double
  public var lastSeen: Date?
  public var suggestions: [Suggestion]

  public init(id: String, name: String?, owner: Bool = false, label: String, meetings: Int, seconds: Double = 0, lastSeen: Date?,
              suggestions: [Suggestion] = []) {
    self.id = id; self.name = name; self.owner = owner; self.label = label; self.meetings = meetings; self.seconds = seconds
    self.lastSeen = lastSeen; self.suggestions = suggestions
  }

  init(_ j: J) {
    id = j["id"].string
    name = j["name"].str
    owner = j["owner"].bool ?? false
    label = j["label"].str ?? "Voice"
    meetings = j["meetings"].int ?? 0
    seconds = j["seconds"].double ?? 0
    lastSeen = MeetingDetail.time(j["last_seen"].str)
    suggestions = j["suggestions"].array.compactMap { s in
      guard let n = s["person_name"].str ?? s["name"].str else { return nil }
      return Suggestion(name: n, personId: s["person_id"].str, score: s["voice"].double, why: s["evidence"].array.first?.str)
    }
  }
}

public extension MeetingDetail.Speaker {
  /// A voice heard in several meetings as the speaker picker's speaker (Voices to Name): unnamed, its top suggestion as
  /// the likely one (its voice match is not the transcript's certainty, so none is claimed).
  init(voice v: VoiceInfo) {
    self.init(speaker: 0, label: v.label, person: nil, named: false, owner: false, voice: v.id,
              guess: v.suggestions.first.map { MeetingDetail.Guess(name: $0.name, confidence: nil, evidence: $0.why, personId: $0.personId) })
  }
}

/// A person in the registry (GET /v1/people/:id): names, the voices that are theirs, their recordings.
public struct PersonCard: Hashable, Sendable {
  public var id: String
  public var name: String
  public var aliases: [String]
  public var voices: [String]
  public var recordings: [Recording]

  public init(id: String, name: String, aliases: [String] = [], voices: [String] = [], recordings: [Recording] = []) {
    self.id = id; self.name = name; self.aliases = aliases; self.voices = voices; self.recordings = recordings
  }

  init(_ j: J) {
    id = j["id"].string
    name = j["name"].string
    aliases = j["aliases"].strings
    voices = j["voices"].array.compactMap { $0.str ?? $0["id"].str }
    recordings = j["recordings"].array.map(Recording.init)
  }

  /// A registry id ("p_…"): only those can be renamed and have aliases.
  public var registryId: String? { id.hasPrefix("p_") ? id : nil }
}

/// A row of People: a named voice or a registry person.
public struct PersonEntry: Hashable, Sendable, Identifiable {
  public var id: String
  public var name: String
  public var meetings: Int
  public var lastSeen: Date?
  public var aliases: [String]
  public init(id: String, name: String, meetings: Int, lastSeen: Date?, aliases: [String] = []) {
    self.id = id; self.name = name; self.meetings = meetings; self.lastSeen = lastSeen; self.aliases = aliases
  }

  /// "4 meetings · last Oct 22", "1 meeting · Oct 29".
  public var subtitle: String {
    var s = String(localized: "\(meetings) meetings")
    if let d = lastSeen {
      let when = When.monthDay(d)
      s += " · " + (meetings == 1 ? when : String(localized: "last \(when)"))
    }
    return s
  }

  public func matches(_ q: String) -> Bool {
    let q = q.trimmingCharacters(in: .whitespaces)
    return q.isEmpty || name.localizedCaseInsensitiveContains(q) || aliases.contains { $0.localizedCaseInsensitiveContains(q) }
  }
}

public enum PeopleBook {
  /// Letter sections as in Contacts: A, B, …, then "#" for names that do not start with a letter.
  public static func sections(_ people: [PersonEntry]) -> [(letter: String, people: [PersonEntry])] {
    let sorted = people.sorted { $0.name.compare($1.name, options: [.caseInsensitive, .diacriticInsensitive], locale: .current) == .orderedAscending }
    var groups: [String: [PersonEntry]] = [:]
    for p in sorted {
      let first = p.name.trimmingCharacters(in: .whitespaces).first.map { String($0).uppercased() } ?? "#"
      let key = first.first?.isLetter == true ? first : "#"
      groups[key, default: []].append(p)
    }
    return groups.keys.sorted { a, b in
      if a == "#" { return false }
      if b == "#" { return true }
      return a.compare(b, options: [.caseInsensitive, .diacriticInsensitive], locale: .current) == .orderedAscending
    }.map { ($0, groups[$0]!) }
  }

  /// A person page's line under the name: "4 meetings · last Oct 22 · Updated 2 hours ago · 12 sources · Also Mark".
  public static func meta(entry: PersonEntry?, dossier: PersonDossier?, aliases: [String]) -> String {
    var parts: [String] = []
    if let e = entry { parts.append(e.subtitle) }
    if let u = dossier?.updatedAt {
      parts.append(String(localized: "Updated \(When.relative(u))"))
    }
    if let n = dossier?.dossier?.sourceCount { parts.append(String(localized: "\(n) sources")) }
    if !aliases.isEmpty { parts.append(String(localized: "Also \(aliases.joined(separator: ", "))")) }
    return parts.joined(separator: " · ")
  }

  /// Meetings newest first (the person page's list).
  public static func newestFirst(_ recordings: [Recording]) -> [Recording] {
    recordings.sorted { ($0.start ?? .distantPast) > ($1.start ?? .distantPast) }
  }

  /// "Person B" → "PB", "Madonna" → "M", "  " → "?".
  public static func initials(_ name: String) -> String {
    let parts = name.split(whereSeparator: \.isWhitespace)
    guard let a = parts.first?.first else { return "?" }
    let b = parts.count > 1 ? parts.last?.first.map(String.init) ?? "" : ""
    return (String(a) + b).uppercased()
  }

  /// The names to search the chats for: the name and its aliases, 3+ letters, each once, at most 4.
  public static func searchNames(_ name: String, aliases: [String]) -> [String] {
    var out: [String] = []
    for n in [name] + aliases {
      let t = n.trimmingCharacters(in: .whitespaces)
      guard t.count >= 3, t != "?", !out.contains(where: { $0.caseInsensitiveCompare(t) == .orderedSame }) else { continue }
      out.append(t)
      if out.count == 4 { break }
    }
    return out
  }
}

/// Meetings on a map (Android MapPlaces): recordings with a place, grouped into places, newest first.
public enum MapPlaces {
  public struct Point: Hashable, Sendable, Identifiable {
    public var id: String
    public var title: String
    public var label: String
    public var lat: Double
    public var lng: Double
    public var start: Date?
    /// The meeting's picture (Recording.emoji).
    public var emoji: String
    public init(id: String, title: String, label: String, lat: Double, lng: Double, start: Date?, emoji: String = MeetingLook.none) {
      self.id = id; self.title = title; self.label = label; self.lat = lat; self.lng = lng; self.start = start; self.emoji = emoji
    }
  }
  public struct Place: Hashable, Sendable, Identifiable {
    public var points: [Point]
    public var lat: Double
    public var lng: Double
    public var label: String
    public var id: String { points.first?.id ?? label }
    /// The label up to its first comma ("12 Quay Street").
    public var name: String { label.split(separator: ",").first.map { $0.trimmingCharacters(in: .whitespaces) } ?? label }
    /// The first later part with no digits ("Manchester").
    public var area: String? {
      label.split(separator: ",").dropFirst().map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty && !$0.contains(where: \.isNumber) }
    }
  }

  public static func points(_ recordings: [Recording]) -> [Point] {
    recordings.compactMap { r in
      guard let p = r.place, let lat = p.lat, let lng = p.lng else { return nil }
      return Point(id: r.id, title: r.displayTitle, label: p.label, lat: lat, lng: lng, start: r.start, emoji: r.emoji)
    }
  }

  /// A point joins the first place whose first point has the same label within 0.003°, or is within 0.0003° (≈30 m).
  public static func group(_ points: [Point]) -> [Place] {
    var groups: [[Point]] = []
    for p in points {
      let key = p.label.trimmingCharacters(in: .whitespaces).lowercased()
      if let i = groups.firstIndex(where: { g in
        let f = g[0]
        let dlat = abs(f.lat - p.lat), dlng = abs(f.lng - p.lng)
        let same = f.label.trimmingCharacters(in: .whitespaces).lowercased() == key
        return (same && dlat <= 0.003 && dlng <= 0.003) || (dlat <= 0.0003 && dlng <= 0.0003)
      }) {
        groups[i].append(p)
      } else {
        groups.append([p])
      }
    }
    func newest(_ g: [Point]) -> Date { g.compactMap(\.start).max() ?? .distantPast }
    return groups.map { g in
      let sorted = g.sorted { ($0.start ?? .distantPast) > ($1.start ?? .distantPast) }
      return Place(points: sorted, lat: g.map(\.lat).reduce(0, +) / Double(g.count), lng: g.map(\.lng).reduce(0, +) / Double(g.count),
                   label: sorted[0].label)
    }.sorted { newest($0.points) > newest($1.points) }
  }
}
