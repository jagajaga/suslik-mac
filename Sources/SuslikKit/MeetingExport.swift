import Foundation

/// A meeting written out as a Markdown file (owner: "for meetings, let me download summaries"; 2026-11-18:
/// "let me mass share transcript+summary files"): title, when, how long, where, who, then the summary (description,
/// key points, decisions, action items) and the transcript with times and speakers, or only one of the two; several
/// meetings as a file each or all in one.
///
/// The Android app writes the same files byte for byte (jagajaga/suslik-android sus/…/core/MeetingExport.java): both
/// test their output against the same golden files (Tests/SuslikKitTests/Fixtures/meeting-export). The words in the
/// files stay English in either language.
public enum MeetingExport {
  /// What goes in a file.
  public enum Content: String, CaseIterable, Identifiable, Sendable {
    case both, summary, transcript
    public var id: String { rawValue }
    /// As the save and share choices say it (Mac and iPhone).
    public var title: String {
      switch self {
      case .both: String(localized: "Summary and transcript")
      case .summary: String(localized: "Summary only")
      case .transcript: String(localized: "Transcript only")
      }
    }
  }

  /// Several meetings: a file each, or one file with all of them (oldest first).
  public enum Layout: String, CaseIterable, Identifiable, Sendable {
    case perMeeting, oneFile
    public var id: String { rawValue }
  }

  /// One file to save or share: its name ("2026-11-17 Title.md") and its text.
  public struct File: Hashable, Sendable {
    public var name: String
    public var text: String
    public init(name: String, text: String) { self.name = name; self.text = text }
  }

  public static func markdown(_ d: MeetingDetail, transcript: Bool = false, zone: TimeZone = .current) -> String {
    markdown(d, content: transcript ? .both : .summary, zone: zone)
  }

  public static func markdown(_ d: MeetingDetail, content: Content, zone: TimeZone = .current) -> String {
    var out = "# \(d.title.isEmpty ? "Meeting" : d.title)\n\n"
    var meta: [String] = []
    if let s = d.start { meta.append(format(s, "d MMM yyyy, HH:mm", zone)) }
    if let len = d.duration, len > 0 { meta.append(MeetingDetail.clock(len)) }
    if let p = d.place, !p.isEmpty { meta.append(p) }
    if !meta.isEmpty { out += meta.joined(separator: " · ") + "\n\n" }
    let people = Self.people(d)
    if !people.isEmpty { out += "**With:** " + people.joined(separator: ", ") + "\n\n" }
    if content != .transcript {
      if !d.description.isEmpty { out += d.description.trimmingCharacters(in: .whitespacesAndNewlines) + "\n\n" }
      if !d.keyPoints.isEmpty { out += "## Key points\n\n" + d.keyPoints.map { "- \($0)" }.joined(separator: "\n") + "\n\n" }
      if !d.decisions.isEmpty { out += "## Decisions\n\n" + d.decisions.map { "- \($0)" }.joined(separator: "\n") + "\n\n" }
      if !d.actions.isEmpty {
        out += "## Action items\n\n"
        out += d.actions.map { a in
          let who = [a.owner, a.due].filter { !$0.isEmpty }.joined(separator: " · ")
          return "- [ ] \(a.task)" + (who.isEmpty ? "" : " — \(who)")
        }.joined(separator: "\n") + "\n\n"
      }
      if d.description.isEmpty && d.keyPoints.isEmpty && d.decisions.isEmpty && d.actions.isEmpty {
        out += "_No summary for this meeting._\n\n"
      }
    }
    if content != .summary {
      if !d.turns.isEmpty {
        out += "## Transcript\n\n"
        out += d.turns.map { "**\(MeetingDetail.clock($0.start)) \(d.name(of: $0.speaker)):** \($0.text)" }.joined(separator: "\n\n") + "\n"
      } else if content == .transcript {
        out += "_No transcript for this meeting._\n\n"
      }
    }
    return out.trimmingCharacters(in: .whitespacesAndNewlines) + "\n"
  }

  /// The people in it, each once, in the order the detail lists its speakers.
  public static func people(_ d: MeetingDetail) -> [String] {
    var seen = Set<String>()
    return d.speakers.map { d.name(of: $0.speaker) }.filter { !$0.isEmpty && seen.insert($0).inserted }
  }

  /// A file name for it: "2026-04-09 Vexley.md" (date first so a folder of them sorts by time).
  public static func fileName(_ d: MeetingDetail, zone: TimeZone = .current) -> String {
    var name = d.title.isEmpty ? "Meeting" : d.title
    if let s = d.start { name = format(s, "yyyy-MM-dd", zone) + " " + name }
    return safe(name) + ".md"
  }

  /// All in one file: "2026-11-16 – 2026-11-17 3 meetings.md" (one date when they are all on one day).
  public static func combinedName(_ details: [MeetingDetail], zone: TimeZone = .current) -> String {
    let days = chronological(details).compactMap(\.start).map { format($0, "yyyy-MM-dd", zone) }
    var name = EnglishCount.of(details.count, "meeting")
    if let first = days.first, let last = days.last { name = (first == last ? first : "\(first) – \(last)") + " " + name }
    return safe(name) + ".md"
  }

  /// The files to write: a file per meeting in the order given (same names numbered " 2"), or one with all of them.
  public static func files(_ details: [MeetingDetail], content: Content, layout: Layout, zone: TimeZone = .current) -> [File] {
    guard !details.isEmpty else { return [] }
    if layout == .oneFile, details.count > 1 {
      let text = chronological(details).map { markdown($0, content: content, zone: zone) }.joined(separator: "\n---\n\n")
      return [File(name: combinedName(details, zone: zone), text: text)]
    }
    var taken = Set<String>()
    return details.map { File(name: unique(fileName($0, zone: zone), taken: &taken), text: markdown($0, content: content, zone: zone)) }
  }

  /// Oldest first; meetings without a time after the others, each group in the order given.
  public static func chronological(_ details: [MeetingDetail]) -> [MeetingDetail] {
    details.enumerated().sorted { a, b in
      switch (a.element.start, b.element.start) {
      case let (x?, y?): return x != y ? x < y : a.offset < b.offset
      case (.some, nil): return true
      case (nil, .some): return false
      case (nil, nil): return a.offset < b.offset
      }
    }.map(\.element)
  }

  /// "Title.md", then "Title 2.md", "Title 3.md" (compared ignoring case, as the Mac's disk does).
  static func unique(_ name: String, taken: inout Set<String>) -> String {
    let base = name.hasSuffix(".md") ? String(name.dropLast(3)) : name
    var n = name
    var i = 2
    while taken.contains(n.lowercased()) { n = "\(base) \(i).md"; i += 1 }
    taken.insert(n.lowercased())
    return n
  }

  /// Characters no file system takes become "-", spaces at the ends go, at most 120 characters (before ".md").
  static func safe(_ name: String) -> String {
    let bad = CharacterSet(charactersIn: "/:\\?%*|\"<>\n\r\t")
    let s = name.components(separatedBy: bad).joined(separator: "-").trimmingCharacters(in: .whitespaces)
    // Unicode scalars, not characters: the phone counts code points too.
    return String(String.UnicodeScalarView(s.unicodeScalars.prefix(120)))
  }

  private static func format(_ date: Date, _ pattern: String, _ zone: TimeZone) -> String {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = zone; f.dateFormat = pattern
    return f.string(from: date)
  }

  /// Files to share (the Mac's share menu, the iPhone's), each group in a fresh folder of its own under the temporary
  /// directory's "Suslik Share" (earlier shares' folders go): their URLs, group by group.
  public static func temporary(_ groups: [[File]], root: URL = FileManager.default.temporaryDirectory) throws -> [[URL]] {
    let base = root.appendingPathComponent("Suslik Share", isDirectory: true)
    try? FileManager.default.removeItem(at: base)
    return try groups.map { files in
      let dir = base.appendingPathComponent(UUID().uuidString, isDirectory: true)
      try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
      return try files.map { f in
        let url = dir.appendingPathComponent(f.name)
        try f.text.write(to: url, atomically: true, encoding: .utf8)
        return url
      }
    }
  }
}
