import Foundation
import Testing
@testable import SuslikKit

/// When: a day stays its calendar day, a time becomes the reader's day of it, and a schedule reads in his own zone
/// and 12/24-hour setting.
@Suite struct WhenTests {
  static let us = Locale(identifier: "en_US"), gb = Locale(identifier: "en_GB")

  static func calendar(_ zone: String) -> Calendar {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: zone)!
    return c
  }

  static let tokyo = calendar("Asia/Tokyo"), losAngeles = calendar("America/Los_Angeles"), utc = calendar("UTC")
  /// 2026-11-08 10:00 UTC (19:00 in Tokyo, 02:00 in Los Angeles).
  static let now = Date(timeIntervalSince1970: 1_794_132_000)

  /// The narrow no-break space Foundation puts before AM/PM, as a plain one.
  static func plain(_ s: String) -> String { s.replacingOccurrences(of: "\u{202F}", with: " ").replacingOccurrences(of: "\u{00A0}", with: " ") }

  @Test func aDayStaysItsCalendarDayInEveryZone() {
    for c in [Self.tokyo, Self.losAngeles, Self.utc] {
      #expect(When.isoDay("2026-11-06", now: Self.now, calendar: c, locale: Self.us) == "Nov 6", "\(c.timeZone)")
      #expect(When.isoDay("2025-11-06", now: Self.now, calendar: c, locale: Self.us) == "Nov 6, 2025", "\(c.timeZone)")
      // A time without an offset is the wall-clock time it says: its own date.
      #expect(When.isoDay("2026-11-06T23:30:00", now: Self.now, calendar: c, locale: Self.us) == "Nov 6", "\(c.timeZone)")
    }
  }

  /// Near midnight the UTC day is not the reader's: the first ten characters are not the day.
  @Test func aTimeIsTheReadersDayOfIt() {
    #expect(When.isoDay("2026-11-06T23:30:00Z", now: Self.now, calendar: Self.tokyo, locale: Self.us) == "Nov 7")
    #expect(When.isoDay("2026-11-06T23:30:00Z", now: Self.now, calendar: Self.losAngeles, locale: Self.us) == "Nov 6")
    #expect(When.isoDay("2026-11-07T01:00:00+00:00", now: Self.now, calendar: Self.losAngeles, locale: Self.us) == "Nov 6")
    #expect(When.isoDay("2026-11-07T08:00:00+09:00", now: Self.now, calendar: Self.utc, locale: Self.us) == "Nov 6")
    // Python's isoformat, with microseconds and a space.
    #expect(When.isoDay("2026-11-06 23:30:00.123456+00:00", now: Self.now, calendar: Self.tokyo, locale: Self.us) == "Nov 7")
    #expect(When.isoDay("last spring", now: Self.now, calendar: Self.tokyo) == "last spring")
    #expect(When.isoDay("", now: Self.now, calendar: Self.tokyo) == "")
    #expect(When.isoDay("2026-13-40", now: Self.now, calendar: Self.tokyo) == "2026-13-40")
  }

  @Test func daysAgoCountsTheReadersDays() {
    // 16:00 UTC on the 6th: 01:00 on the 7th in Tokyo (now the 8th), 08:00 on the 6th in Los Angeles (now the 8th).
    #expect(When.daysAgo("2026-11-06T16:00:00Z", now: Self.now, calendar: Self.tokyo) == "yesterday")
    #expect(When.daysAgo("2026-11-06T16:00:00Z", now: Self.now, calendar: Self.losAngeles) == "2 days ago")
    #expect(When.daysAgo("2026-11-08", now: Self.now, calendar: Self.losAngeles) == "today")
    #expect(When.daysAgo("soon", now: Self.now, calendar: Self.tokyo) == nil)
  }

  @Test func timesFollowTheTwelveOrTwentyFourHourSetting() {
    let d = Date(timeIntervalSince1970: 1_794_132_000 + 5 * 3600 + 5 * 60)  // 15:05 UTC
    #expect(Self.plain(When.time(d, calendar: Self.utc, locale: Self.us)) == "3:05 PM")
    #expect(When.time(d, calendar: Self.utc, locale: Self.gb) == "15:05")
    #expect(Self.plain(When.wallClock("15:05", locale: Self.us)) == "3:05 PM")
    #expect(When.wallClock("15:05", locale: Self.gb) == "15:05")
    #expect(When.wallClock("soon", locale: Self.gb) == "soon")
  }

  @Test func scheduleWords() {
    #expect(When.schedule(every: 1800) == "Every 30 minutes")
    #expect(When.schedule(every: 60) == "Every minute")
    #expect(When.schedule(every: 3600) == "Every hour")
    #expect(When.schedule(every: 4 * 3600) == "Every 4 hours")
    #expect(When.schedule(every: 86_400) == "Every day")
    #expect(When.schedule(every: 2 * 86_400) == "Every 2 days")
    #expect(When.schedule(every: 30) == "Every 30 seconds")
    #expect(When.schedule() == nil)
    #expect(When.schedule(every: nil, daily: []) == nil)
    // Its next runs over the coming day: 18:00 today, then 12:00 tomorrow (UTC); said earliest in the day first.
    let six = 1_794_132_000.0 + 8 * 3600, noon = 1_794_132_000.0 + 26 * 3600
    #expect(When.schedule(daily: [six, noon], calendar: Self.utc, locale: Self.gb) == "Daily at 12:00 and 18:00")
    #expect(Self.plain(When.schedule(daily: [six, noon], calendar: Self.utc, locale: Self.us) ?? "") == "Daily at 12:00 PM and 6:00 PM")
    #expect(When.schedule(daily: [noon], calendar: Self.utc, locale: Self.gb) == "Daily at 12:00")
    // In Tokyo the same runs are at 21:00 and 03:00.
    #expect(When.schedule(daily: [six, noon], calendar: Self.tokyo, locale: Self.gb) == "Daily at 03:00 and 21:00")
    // Two runs at the same time of day are one.
    #expect(When.schedule(daily: [noon, noon - 86_400], calendar: Self.utc, locale: Self.gb) == "Daily at 12:00")
  }

  /// Seven runs a day (Notes: 00:45, 06:45, … 21:45 UTC) are how many and the next one, never a wall of seven times;
  /// the next is the earliest of the next runs, in the reader's zone.
  @Test func manyRunsADayAreCountedWithTheNext() {
    let midnight = 1_794_132_000.0 - 10 * 3600   // a UTC midnight; the runs as sent at 11:00 UTC
    let runs = [0, 6, 9, 12, 15, 18, 21].map { h in midnight + Double(h) * 3600 + 45 * 60 + (h < 12 ? 86_400 : 0) }
    #expect(When.schedule(daily: runs, calendar: Self.utc, locale: Self.gb) == "7 times a day · next at 12:45")
    #expect(Self.plain(When.schedule(daily: runs, calendar: Self.tokyo, locale: Self.us) ?? "") == "7 times a day · next at 9:45 PM")
  }

  /// Every time shown is one unit: no space a line may break at ("1:45 / PM" on a phone).
  @Test func timesNeverBreak() {
    let d = Date(timeIntervalSince1970: 1_794_132_000 + 15 * 3600 + 300)
    let six = 1_794_132_000.0 + 8 * 3600, noon = 1_794_132_000.0 + 26 * 3600
    for t in [When.time(d, calendar: Self.utc, locale: Self.us), When.wallClock("15:05", locale: Self.us),
              When.schedule(daily: [six, noon], calendar: Self.utc, locale: Self.us) ?? ""] {
      #expect(t.range(of: #"\d[ \x{202F}](AM|PM)"#, options: .regularExpression) == nil, "a breakable space in \(t)")
      #expect(t.contains("\u{00A0}"), "\(t)")
    }
  }

  @Test func relativeWordsAreOneSet() {
    #expect(When.relative(Self.now.addingTimeInterval(-30), now: Self.now, locale: Self.us) == "just now")
    #expect(When.relative(Self.now.addingTimeInterval(-2 * 86_400), now: Self.now, locale: Self.us) == "2 days ago")
    #expect(When.relative(Self.now.addingTimeInterval(3 * 3600), now: Self.now, locale: Self.us) == "in 3 hours")
  }
}
