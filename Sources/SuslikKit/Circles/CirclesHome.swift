import CirclesCore
import Foundation

// What desk-core writes no answer without (core_desk.render_body): his name, as the answers say it (`owner.name`), and his
// home time zone (`home.set`), without which the day signer writes no days. Both are his signed word: the app offers his
// account's name and this device's zone, and neither counts before he confirms it.

/// The owner's home: his time zone, and the morning, afternoon and evening of each weekday.
public struct CirclesHome: Equatable, Sendable {
  /// One part of a day, in minutes from midnight; the last one may end at 24:00.
  public struct Span: Hashable, Sendable {
    public var from: Int
    public var to: Int
    public init(_ from: Int, _ to: Int) { self.from = from; self.to = to }
  }

  /// The hours a day without its own has (frontdesk/daysign.py DEFAULT_SEGMENTS).
  public static let usual = [Span(8 * 60, 13 * 60), Span(13 * 60, 18 * 60), Span(18 * 60, 23 * 60)]
  public static let dayEnd = 24 * 60

  /// nil: not set. The day signer then writes no days at all, and nothing here guesses one for him.
  public var tz: String?
  /// Seven, Monday first; nil: the usual hours.
  public var days: [[Span]?]

  public init(tz: String? = nil, days: [[Span]?] = Array(repeating: nil, count: 7)) { self.tz = tz; self.days = days }

  /// The signed content row, read as the day signer reads it: a day it would not take falls back to the usual hours.
  public init?(text: String) {
    guard let v = try? Value.parse(json: Data(text.utf8)), v.object != nil else { return nil }
    tz = v["tz"]?.string.flatMap { TimeZone(identifier: $0) == nil ? nil : $0 }
    let list = v["days"]?.array ?? []
    days = list.count == 7 ? list.map(Self.day) : Array(repeating: nil, count: 7)
  }

  private static func day(_ v: Value) -> [Span]? {
    guard let parts = v.array else { return nil }
    let spans = parts.compactMap { p -> Span? in
      guard let x = p.array, x.count == 2, let a = minutes(x[0]), let b = minutes(x[1]) else { return nil }
      return Span(a, b)
    }
    return spans.count == parts.count && ok(spans) ? spans : nil
  }

  private static func minutes(_ v: Value) -> Int? { v.int.map { Int($0) * 60 } ?? v.string.flatMap(minutes) }

  /// "HH:MM" → minutes from midnight.
  public static func minutes(_ s: String) -> Int? {
    let p = s.split(separator: ":", omittingEmptySubsequences: false)
    guard p.count == 2, let h = Int(p[0]), let m = Int(p[1]), (0...24).contains(h), (0..<60).contains(m), h * 60 + m <= dayEnd else { return nil }
    return h * 60 + m
  }
  public static func clock(_ minutes: Int) -> String { String(format: "%02d:%02d", minutes / 60, minutes % 60) }

  /// Three parts, each ending after it starts, none reaching into the next: anything else the day signer drops.
  public static func ok(_ s: [Span]) -> Bool {
    s.count == 3 && s.allSatisfy { 0 <= $0.from && $0.from < $0.to && $0.to <= dayEnd } && s[0].to <= s[1].from && s[1].to <= s[2].from
  }

  /// A zone he can choose: the IANA name of a place, as this device knows it. A short form ("EST", "GMT+3") is none: it says
  /// no place, and the server may not read it.
  public static func isZone(_ id: String) -> Bool {
    id == "UTC" || id.contains("/") && !id.hasPrefix("Etc/") && TimeZone(identifier: id)?.identifier == id
  }
  public static let zones = TimeZone.knownTimeZoneIdentifiers.filter(isZone)

  /// Whether it may be signed: a zone, and every day as the day signer takes it.
  public var valid: Bool { tz.map(Self.isZone) == true && days.count == 7 && days.allSatisfy { $0.map(Self.ok) ?? true } }

  /// The content row's text (docs/API.md `home.set`).
  public var text: String {
    Value.object(["tz": tz.map(Value.text) ?? .null, "days": .array(days.map { d in
      d.map { .array($0.map { .array([.text(Self.clock($0.from)), .text(Self.clock($0.to))]) }) } ?? .null
    })]).json
  }
}

/// One of the two.
public enum AnswerNeed: String, CaseIterable, Sendable, Identifiable {
  case name, zone
  public var id: String { rawValue }
}

extension CirclesLedger {
  /// The language his name was signed with.
  public var ownerLang: String? { newest("release", "owner.name") { _ in true }?.body["lang"]?.string }

  /// His home zone and the parts of his day, as he last signed them; nil before he did, or while this device has no
  /// copy of that row.
  public var home: CirclesHome? {
    records("changes", op: "home.set").last?.body["sha"]?.string.flatMap { content[$0] }.flatMap { CirclesHome(text: $0) }
  }
}

extension CirclesModel {
  /// What still has to be signed before an answer can be drafted: none before the first set-up, and none that waits to be sent.
  public var answerNeeds: [AnswerNeed] {
    guard ledger.state != nil, pinned else { return [] }
    return AnswerNeed.allCases.filter { n in
      switch n {
      case .name: ledger.ownerName == nil && !waits(for: "owner.name")
      case .zone: ledger.home?.tz == nil && !waits(for: "home.set")
      }
    }
  }

  /// Whether a change of [op] he signed still waits to be sent.
  public func waits(for op: String) -> Bool { queue.pending.contains { w in Self.leaves(w).contains { $0["op"]?.string == op } } }

  public func needTitle(_ n: AnswerNeed) -> String { n == .name ? word("displayName") : word("homeTimeZone") }
  public func needLine(_ n: AnswerNeed) -> String { n == .name ? word("displayName.unset") : word("homeTimeZone.unset") }

  /// This device's zone, to offer him; nil when it names no place. The demo's is always the same.
  public var deviceZone: String? { [device.demo ? "Europe/Berlin" : TimeZone.current.identifier].first(where: CirclesHome.isZone) }

  /// The zones that fit what he typed, by their own names and by what his language calls them; at most [limit].
  public func zones(matching text: String, limit: Int = 6) -> [String] {
    let q = text.trimmingCharacters(in: .whitespaces)
    guard !q.isEmpty else { return [] }
    if let exact = CirclesHome.zones.first(where: { $0.caseInsensitiveCompare(q.replacingOccurrences(of: " ", with: "_")) == .orderedSame }) { return [exact] }
    let locale = wordsLocale
    return Array(CirclesHome.zones.lazy.filter { id in
      self.zoneName(id).localizedStandardContains(q) || id.replacingOccurrences(of: "_", with: " ").localizedStandardContains(q)
        || TimeZone(identifier: id)?.localizedName(for: .generic, locale: locale)?.localizedStandardContains(q) == true
    }.prefix(limit))
  }

  /// A zone as a person reads it, in the words' language, from CLDR: "Berlin, Germany", "Берлин, Германия".
  public func zoneName(_ id: String) -> String { ZonePlace.name(id, locale: wordsLocale) }

  /// What changes, for the sheet and the confirmation: "Berlin, Germany → Tbilisi, Georgia", or the zone alone.
  public func zoneChange(_ new: String) -> String {
    guard let old = ledger.home?.tz, old != new else { return zoneName(new) }
    return "\(zoneName(old)) → \(zoneName(new))"
  }

  /// [text] as the name that would be signed; nil when it is blank or holds what a screen does not show.
  public nonisolated static func nameToSign(_ text: String) -> String? {
    let t = text.trimmingCharacters(in: .whitespaces)
    return OneLine.clean(t) == t ? t : nil
  }

  /// Signs his name and his home zone, whichever is given, in one save with one confirmation: the name first, whose op the
  /// envelope then has. The parts of his day stay as he signed them. → whether it was signed and is on its way.
  @discardableResult
  public func setAnswerNeeds(name: String? = nil, zone: String? = nil) async -> Bool {
    var leaves: [Value] = [], rows: [ContentRow] = [], said: [String] = []
    if let name {
      guard let clean = Self.nameToSign(name) else { return false }
      leaves.append(leaf("release", "owner.name", "owner.name", ["name": .text(clean), "lang": .text(ledger.ownerLang ?? words["lang"] ?? local.lang)]))
      said.append(clean)
    }
    if let zone {
      var home = ledger.home ?? CirclesHome()
      said.append(zoneChange(zone))
      home.tz = zone
      guard home.valid else { return false }
      let row = ContentRow(home.text)
      rows.append(row)
      leaves.append(leaf("changes", "home.set", "home", ["sha": .text(row.hash)]))
    }
    guard !leaves.isEmpty else { return false }
    let done = await signed(op: Self.op(leaves), leaves: leaves, path: "api/v1/circles/changes", extra: Self.content(rows),
                            target: name == nil ? "home" : "owner.name", reason: said.joined(separator: ", "))
    await loadSettings()
    return done.kept
  }
}
