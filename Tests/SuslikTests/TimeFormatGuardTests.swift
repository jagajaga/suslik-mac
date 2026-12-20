import Foundation
import Testing

/// One way to say a date or a time: through When (Sources/SuslikKit/When.swift), in the reader's zone, language and
/// 12/24-hour setting. A screen that formats a date itself (`.formatted(date:`, a DateFormatter, "HH:mm", a relative
/// formatter of its own...) fails here: that is how "2 d ago" next to "2 days ago", a UTC day, and "15:00" for a reader
/// who set 12 hours got in. Parsing what the server sends, wire formats, files' names and logs are the exceptions,
/// each listed below with why.
@Suite struct TimeFormatGuardTests {
  static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

  /// What formats a date for a person to read (each a regex over one line of code, comments left out).
  static let patterns: [String: String] = [
    "DateFormatter": #"(?<!ISO8601)\bDateFormatter\b"#,
    "ISO8601DateFormatter": #"\bISO8601DateFormatter\b"#,
    "RelativeDateTimeFormatter": #"\bRelativeDateTimeFormatter\b"#,
    "Date.FormatStyle": #"\bDate\.FormatStyle\b"#,
    ".formatted(date:": #"\.formatted\(\s*date:"#,
    ".formatted(.dateTime": #"\.formatted\(\s*\.dateTime\b"#,
    ".formatted(.relative": #"\.formatted\(\s*\.relative\b"#,
    "format: .dateTime/.relative": #"\bformat:\s*\.(dateTime|relative)\b"#,
    "Text(date, style:)": #"\bstyle:\s*\.(relative|time|date|timer|offset)\b"#,
    "\"HH:mm\"": #""HH:mm"#,
    "dateFormat =": #"\bdateFormat\s*="#,
  ]

  struct Allowed { let file: String; let patterns: Set<String>; let why: String }

  /// Every file that may use one of [patterns] besides the helper, which of them, and why. Keep it short.
  static let allowed: [Allowed] = [
    Allowed(file: "Sources/SuslikKit/When.swift", patterns: Set(patterns.keys), why: "the helper itself"),
    // Parsing what the server sends, and wire formats it reads back
    Allowed(file: "Sources/SuslikKit/People.swift", patterns: ["DateFormatter", "dateFormat ="], why: "parses the meetings service's times"),
    Allowed(file: "Sources/SuslikKit/UpdatesInfo.swift", patterns: ["DateFormatter", "dateFormat ="], why: "parses a release's \"YYYY-MM-DD\""),
    Allowed(file: "Sources/SuslikUI/CardDates.swift", patterns: ["DateFormatter", "dateFormat =", "\"HH:mm\""],
            why: "a card's date fields in the wire format the answer sends (the picker shows them in his own)"),
    Allowed(file: "Sources/SuslikKit/Sections/SectionsBackend.swift", patterns: ["DateFormatter", "dateFormat ="], why: "the daily note's day in a request"),
    Allowed(file: "Sources/SuslikKit/Sections/MeetingUpload.swift", patterns: ["ISO8601DateFormatter"], why: "a recording's time sent with its upload"),
    Allowed(file: "Sources/SuslikKit/TextComments.swift", patterns: ["DateFormatter", "dateFormat ="], why: "the prompt the bot reads, with its UTC offset"),
    Allowed(file: "Sources/SuslikKit/Live/LiveFollow.swift", patterns: ["ISO8601DateFormatter"], why: "parses a followed live session's start"),
    // A zone's place, not a time: CLDR's exemplar city ("VVV") of a time zone, in the reader's language
    Allowed(file: "Sources/SuslikKit/Circles/ZonePlace.swift", patterns: ["DateFormatter", "dateFormat ="], why: "a zone's city from CLDR (\"VVV\"), no date"),
    // Files
    Allowed(file: "Sources/SuslikKit/MeetingExport.swift", patterns: ["DateFormatter", "dateFormat ="], why: "export files (golden files shared with Android)"),
    Allowed(file: "Sources/Suslik/Paste.swift", patterns: ["DateFormatter", "dateFormat ="], why: "a pasted picture's file name stamp"),
    Allowed(file: "Sources/SuslikUI/Voice.swift", patterns: ["DateFormatter", "dateFormat ="], why: "a voice note's file name stamp"),
    Allowed(file: "Sources/Suslik/LiveDiagnosticsSend.swift", patterns: ["DateFormatter", "dateFormat ="], why: "a diagnostics file name stamp"),
    // Logs
    Allowed(file: "Sources/Suslik/ChatList/TextDiagnostics.swift", patterns: ["ISO8601DateFormatter"], why: "a diagnostics log"),
    Allowed(file: "Sources/Suslik/Live/LiveController.swift", patterns: ["ISO8601DateFormatter"], why: "a live call's log"),
    // The demo server: stand-in payloads in the real server's formats
    Allowed(file: "Sources/SuslikKit/DemoAccount.swift", patterns: ["DateFormatter", "dateFormat ="], why: "demo server data"),
    Allowed(file: "Sources/SuslikKit/Live/DemoLive.swift", patterns: ["ISO8601DateFormatter"], why: "demo server data"),
    Allowed(file: "Sources/SuslikKit/DemoMemorySources.swift", patterns: ["DateFormatter", "ISO8601DateFormatter", "dateFormat ="], why: "demo server data"),
    Allowed(file: "Sources/SuslikKit/Sections/DemoGraphs.swift", patterns: ["DateFormatter", "ISO8601DateFormatter", "dateFormat =", "\"HH:mm\""],
            why: "demo server data"),
    Allowed(file: "Sources/SuslikKit/Sections/DemoSections.swift", patterns: ["DateFormatter", "dateFormat =", ".formatted(.dateTime"],
            why: "demo server data (a daily note's heading)"),
  ]

  static func sources() -> [URL] {
    ["Sources/Suslik", "Sources/SuslikKit", "Sources/SuslikUI", "iOS"].flatMap { dir in
      (FileManager.default.enumerator(at: root.appendingPathComponent(dir), includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? [])
        .filter { $0.pathExtension == "swift" }
    }
  }

  /// Which of [patterns] each line of [source] uses, comments left out.
  static func uses(_ source: String) -> [(line: Int, pattern: String)] {
    var out: [(Int, String)] = []
    let regexes = patterns.mapValues { try! NSRegularExpression(pattern: $0) }
    for (n, line) in source.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
      let code = String(line.split(separator: "//", maxSplits: 1, omittingEmptySubsequences: false).first ?? "")
      let r = NSRange(code.startIndex..., in: code)
      for (name, re) in regexes where re.firstMatch(in: code, range: r) != nil { out.append((n + 1, name)) }
    }
    return out
  }

  @Test func datesAreFormattedOnlyThroughWhen() throws {
    let files = Self.sources()
    #expect(files.count > 100, "the scan found only \(files.count) files: is it still reading the sources?")
    let allowed = Dictionary(uniqueKeysWithValues: Self.allowed.map { ($0.file, $0.patterns) })
    var found: [String] = [], used: [String: Set<String>] = [:]
    for f in files {
      let rel = String(f.path.dropFirst(Self.root.path.count + 1))
      for u in Self.uses(try String(contentsOf: f, encoding: .utf8)) {
        if allowed[rel]?.contains(u.pattern) == true { used[rel, default: []].insert(u.pattern); continue }
        found.append("\(rel):\(u.line): \(u.pattern)")
      }
    }
    #expect(found.isEmpty, """
      Say dates and times through When (Sources/SuslikKit/When.swift): When.time, .date, .dateTime, .monthDay, .day, \
      .relative, .isoDay, .schedule... It follows the reader's zone and 12/24-hour setting. Parsing or a file stamp: \
      add the file to TimeFormatGuardTests.allowed with why.
      \(found.sorted().joined(separator: "\n"))
      """)
    // An exception no longer needed goes, so the list stays the true one.
    let stale = Self.allowed.filter { $0.file != "Sources/SuslikKit/When.swift" }
      .flatMap { a in a.patterns.subtracting(used[a.file] ?? []).map { "\(a.file): \($0)" } }
    #expect(stale.isEmpty, "Allowed but not used any more, take it out of TimeFormatGuardTests.allowed:\n\(stale.sorted().joined(separator: "\n"))")
  }

  /// The scan itself sees what it looks for (a guard that reads nothing passes everything).
  @Test func theScanSeesEachWay() {
    let code = """
      Text(d.formatted(date: .omitted, time: .shortened))
      let f = DateFormatter(); f.dateFormat = "HH:mm"
      x.formatted(.dateTime.month()) // d.formatted(.relative(presentation: .named))
      Text(at, format: .relative(presentation: .named)); Text(at, style: .relative)
      let s = Date.FormatStyle(); let r = RelativeDateTimeFormatter(); let i = ISO8601DateFormatter()
      """
    let seen = Set(Self.uses(code).map(\.pattern))
    #expect(seen == Set(Self.patterns.keys).subtracting([".formatted(.relative"]), "\(seen.sorted())")
    #expect(Self.uses("When.time(d) // d.formatted(date: .omitted, time: .shortened)").isEmpty)
    #expect(Self.uses("let i = ISO8601DateFormatter()").map(\.pattern) == ["ISO8601DateFormatter"])
  }
}
