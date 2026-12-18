import CirclesCore
import Foundation

/// What this device keeps of the digest's verified questions, in the account's folder.
/// - `calendars`: which calendar each one asked about. The server's own list names no calendar, only its hash, so a
///   class is signed later only for a calendar a verified question named here, under that name (spec §8.2 "The app
///   signs only what it shows").
/// - `answered`: the newest sequence answered per question (signer and id). Per question, not per signer: answering the
///   newest must not hide the others still open.
public struct DigestMemory: Codable, Equatable, Sendable {
  public struct Calendar: Codable, Equatable, Sendable {
    public var name: String
    public var detail: String?
  }

  public internal(set) var calendars: [String: Calendar] = [:]
  public internal(set) var answered: [String: Int64] = [:]

  static func key(_ from: String, _ id: String) -> String { "\(from):\(id)" }

  static func load(from url: URL) -> DigestMemory {
    (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(DigestMemory.self, from: $0) } ?? DigestMemory()
  }

  func save(to url: URL) {
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    if let d = try? JSONEncoder().encode(self) { try? d.write(to: url, options: [.atomic, .completeFileProtection]) }
  }
}

extension CirclesModel {
  /// Changes the memory and keeps it; nothing is written when nothing changed.
  func remember(_ f: (inout DigestMemory) -> Void) {
    var m = digestMemory
    f(&m)
    guard m != digestMemory else { return }
    digestMemory = m
    if let files { m.save(to: files.appendingPathComponent("circles-digest.json")) }
  }

  /// The calendars the digest's questions name, kept once each question was verified and opened here.
  func rememberCalendars() {
    let named = digestQuestions.compactMap { q in 
      q.calendar.flatMap { c in q.name.map { (c, DigestMemory.Calendar(name: $0, detail: q.detail)) } }
    }
    if !named.isEmpty { remember { m in for (id, c) in named { m.calendars[id] = c } } }
  }

  /// A row of Settings ▸ Calendars: [named] says whether a verified question told this device which calendar it is, so
  /// its class may be signed (again) here.
  public struct CalendarRow: Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let detail: String?
    public let cls: String?
    public let named: Bool
  }

  public var calendarRows: [CalendarRow] {
    let listed = (settingsAnswer?["calendars"]?.array ?? []).compactMap { c in c["id"]?.string.map { ($0, ServerLine.filled(c) ?? "") } }
    let more = digestMemory.calendars.keys.filter { k in !listed.contains { $0.0 == k } }.sorted().map { ($0, "") }
    return (listed + more).map { id, line in
      let cls = ledger.calendarClass(id), word = cls.map(classWord)
      guard let c = digestMemory.calendars[id] else { return CalendarRow(id: id, title: word ?? line, detail: nil, cls: cls, named: false) }
      return CalendarRow(id: id, title: c.name, detail: word ?? c.detail, cls: cls, named: true)
    }
  }

  /// A class's word ("Mine"), from the class that is signed.
  public func classWord(_ cls: String) -> String {
    switch cls { case "mine": word("mine"); case "shared": word("shared"); case "not_mine": word("notMine"); default: "" }
  }
}
