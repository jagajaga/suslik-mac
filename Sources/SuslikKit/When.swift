import Foundation

// The one place the apps turn a date or a time into words (TimeFormatGuardTests fails on formatting anywhere else).
//
// Everything is said in the reader's own zone, language and 12/24-hour setting (System Settings ▸ General ▸ Date &
// Time): no hardcoded "HH:mm", no UTC day. The parameters (`now`, `calendar`, `locale`) are for tests; callers leave
// them out. A day the server sends without a time ("2026-11-06") stays that calendar day; a time it sends with "Z" or
// an offset is moved into the reader's zone first.

public enum Dates {
  /// The chat list's short date: the time today, the weekday this week, else day and month.
  public static func short(_ t: TimeInterval, now: Date = Date(), calendar: Calendar = .autoupdatingCurrent,
                           locale: Locale = .autoupdatingCurrent) -> String {
    guard t > 0 else { return "" }
    let d = Date(timeIntervalSince1970: t)
    if calendar.isDate(d, inSameDayAs: now) { return When.time(d, calendar: calendar, locale: locale) }
    if let days = calendar.dateComponents([.day], from: d, to: now).day, days < 7 {
      return d.formatted(When.style(calendar, locale).weekday(.abbreviated))
    }
    return d.formatted(When.style(calendar, locale).day().month(.abbreviated))
  }
}

public enum When {
  static func style(_ calendar: Calendar, _ locale: Locale) -> Date.FormatStyle {
    Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
  }

  private static func sameYear(_ d: Date, _ now: Date, _ calendar: Calendar) -> Bool {
    calendar.component(.year, from: d) == calendar.component(.year, from: now)
  }

  // MARK: a moment

  /// The time of day: "15:00" or "3:00 PM", as the system is set, one unbreakable unit (`unbreakable`).
  public static func time(_ d: Date, calendar: Calendar = .autoupdatingCurrent, locale: Locale = .autoupdatingCurrent) -> String {
    unbreakable(d.formatted(style(calendar, locale).hour().minute()))
  }

  /// A time as one unit a line never breaks inside: every space in it (a plain one, or the narrow no-break space some
  /// locales put before AM/PM) becomes a no-break space ("1:45 / PM" split across two lines on a phone, 5 Dec 2026).
  public static func unbreakable(_ time: String) -> String {
    time.replacingOccurrences(of: " ", with: "\u{00A0}").replacingOccurrences(of: "\u{202F}", with: "\u{00A0}")
  }

  /// From this many run times a day a schedule says how many and the next one, not all of them (a wall of times).
  static let listedTimes = 2

  /// The time of day with its seconds ("15:00:07"): a log line's.
  public static func timeWithSeconds(_ d: Date, calendar: Calendar = .autoupdatingCurrent, locale: Locale = .autoupdatingCurrent) -> String {
    d.formatted(style(calendar, locale).hour().minute().second())
  }

  /// A day with its year: "Dec 5, 2026".
  public static func date(_ d: Date, calendar: Calendar = .autoupdatingCurrent, locale: Locale = .autoupdatingCurrent) -> String {
    d.formatted(style(calendar, locale).day().month(.abbreviated).year())
  }

  /// A day and its time: "Dec 5, 2026 at 15:00"; `full`: "Friday, December 5, 2026 at 15:00".
  public static func dateTime(_ d: Date, full: Bool = false, calendar: Calendar = .autoupdatingCurrent,
                              locale: Locale = .autoupdatingCurrent) -> String {
    let s = style(calendar, locale)
    return d.formatted(full ? s.weekday(.wide).day().month(.wide).year().hour().minute() : s.day().month(.abbreviated).year().hour().minute())
  }

  /// "Nov 6", with the year when it is another one.
  public static func monthDay(_ d: Date, now: Date = Date(), calendar: Calendar = .autoupdatingCurrent,
                              locale: Locale = .autoupdatingCurrent) -> String {
    let s = style(calendar, locale).day().month(.abbreviated)
    return d.formatted(sameYear(d, now, calendar) ? s : s.year())
  }

  /// "Nov": a month on a time axis.
  public static func month(_ d: Date, calendar: Calendar = .autoupdatingCurrent, locale: Locale = .autoupdatingCurrent) -> String {
    d.formatted(style(calendar, locale).month(.abbreviated))
  }

  /// "November 2026": the month as a name standing alone ("Ноябрь 2026", not "of November"), capitalised.
  public static func monthYear(_ d: Date, calendar: Calendar = .autoupdatingCurrent, locale: Locale = .autoupdatingCurrent) -> String {
    let f = DateFormatter()
    f.calendar = calendar; f.locale = locale; f.timeZone = calendar.timeZone
    f.dateFormat = "LLLL yyyy"
    let s = f.string(from: d)
    return s.prefix(1).uppercased() + s.dropFirst()
  }

  /// A moment as a clock says it on this device, in its own time zone: "18:25" today, else as `long` ("Mon, Nov 11 ·
  /// 15:00"). The server sends unix times; the zone is always the device's, never the server's.
  public static func clock(_ d: Date?, now: Date = Date(), calendar: Calendar = .autoupdatingCurrent,
                           locale: Locale = .autoupdatingCurrent) -> String {
    guard let d else { return "" }
    return calendar.isDate(d, inSameDayAs: now) ? time(d, calendar: calendar, locale: locale) : long(d, now: now, calendar: calendar, locale: locale)
  }

  /// "Nov 11" (this year) or "Nov 11, 2025", on this device's calendar.
  public static func day(of d: Date, now: Date = Date(), calendar: Calendar = .autoupdatingCurrent,
                         locale: Locale = .autoupdatingCurrent) -> String {
    monthDay(d, now: now, calendar: calendar, locale: locale)
  }

  /// "Mon, Nov 11 · 15:00" (the year instead of the weekday when it is another one).
  public static func long(_ d: Date?, now: Date = Date(), calendar: Calendar = .autoupdatingCurrent,
                          locale: Locale = .autoupdatingCurrent) -> String {
    guard let d else { return "" }
    let s = style(calendar, locale)
    return sameYear(d, now, calendar) ? d.formatted(s.weekday(.abbreviated).month(.abbreviated).day().hour().minute())
      : d.formatted(s.year().month(.abbreviated).day().hour().minute())
  }

  /// A schedule on some weekdays at one time of day: "Every Monday at 08:00", "Mon and Fri at 08:00". [days] are
  /// Monday-first indexes (0 Monday … 6 Sunday); [at] is one of its moments, whose time of day is said.
  public static func weekly(days: [Int], at: Date, calendar: Calendar = .autoupdatingCurrent,
                            locale: Locale = .autoupdatingCurrent) -> String {
    var cal = calendar
    cal.locale = locale
    let t = time(at, calendar: calendar, locale: locale)
    // weekdaySymbols start on Sunday; the schedule's days on Monday
    let names = days.sorted().map { (($0 + 1) % 7, $0) }
    if names.count == 1 { return String(localized: "Every \(cal.weekdaySymbols[names[0].0]) at \(t)") }
    let list = names.map { cal.shortWeekdaySymbols[$0.0] }.formatted(.list(type: .and).locale(locale))
    return String(localized: "\(list) at \(t)")
  }

  /// When something runs next: "03:00" when it is within a day, else "Mon 08:00".
  public static func upcoming(_ d: Date, now: Date = Date(), calendar: Calendar = .autoupdatingCurrent,
                              locale: Locale = .autoupdatingCurrent) -> String {
    let t = time(d, calendar: calendar, locale: locale)
    if d.timeIntervalSince(now) < 86_400 { return t }
    return "\(d.formatted(style(calendar, locale).weekday(.abbreviated))) \(t)"
  }

  /// "Today, 14:05", "Yesterday, 09:12", "12 Nov, 18:40", "3 Mar 2025, 18:40" (the year only when it is another one).
  public static func dayAndTime(_ d: Date, now: Date = Date(), calendar: Calendar = .autoupdatingCurrent,
                                locale: Locale = .autoupdatingCurrent) -> String {
    let t = time(d, calendar: calendar, locale: locale)
    if calendar.isDate(d, inSameDayAs: now) { return String(localized: "Today, \(t)") }
    if let y = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(d, inSameDayAs: y) {
      return String(localized: "Yesterday, \(t)")
    }
    let s = style(calendar, locale).day().month(.abbreviated)
    return "\(d.formatted(sameYear(d, now, calendar) ? s : s.year())), \(t)"
  }

  /// A moment to wait for, its day always said: "19:00" today, "Wed 9 Dec, 19:00" within the week, "9 Dec, 19:00"
  /// later (a pause's end, a next run on the Memory page; Android's When.moment).
  public static func ahead(_ d: Date, now: Date = Date(), calendar: Calendar = .autoupdatingCurrent,
                           locale: Locale = .autoupdatingCurrent) -> String {
    let t = time(d, calendar: calendar, locale: locale)
    if calendar.isDate(d, inSameDayAs: now) { return t }
    let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: d)).day ?? 0
    var day = monthDay(d, now: now, calendar: calendar, locale: locale)
    if days > 0 && days < 7 {
      let f = DateFormatter()
      f.locale = locale; f.calendar = calendar; f.timeZone = calendar.timeZone
      f.setLocalizedDateFormatFromTemplate("EEE")
      day = f.string(from: d) + " " + day
    }
    return "\(day), \(t)"
  }

  /// A card's answer time: "11:52" today, "18 Nov, 11:52" this year, "3 Jan 2025" before.
  public static func moment(_ d: Date, now: Date = Date(), calendar: Calendar = .autoupdatingCurrent,
                            locale: Locale = .autoupdatingCurrent) -> String {
    let t = time(d, calendar: calendar, locale: locale)
    if calendar.isDate(d, inSameDayAs: now) { return t }
    let f = DateFormatter()
    f.locale = locale; f.calendar = calendar; f.timeZone = calendar.timeZone
    if sameYear(d, now, calendar) {
      f.setLocalizedDateFormatFromTemplate("dMMM")
      return f.string(from: d) + ", " + t
    }
    f.setLocalizedDateFormatFromTemplate("dMMMy")
    return f.string(from: d)
  }

  /// "Today", "Yesterday", "Monday, November 11" (the year instead of the weekday when it is another one).
  public static func day(_ d: Date, now: Date = Date(), calendar: Calendar = .autoupdatingCurrent,
                         locale: Locale = .autoupdatingCurrent) -> String {
    if calendar.isDate(d, inSameDayAs: now) { return String(localized: "Today") }
    if let y = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(d, inSameDayAs: y) { return String(localized: "Yesterday") }
    let s = style(calendar, locale)
    return sameYear(d, now, calendar) ? d.formatted(s.weekday(.wide).month(.wide).day()) : d.formatted(s.year().month(.wide).day())
  }

  /// A chat's day line: "Today", "Yesterday", "Mon 10 Nov" (the year too when it is not this year), as Messages
  /// labels its days.
  public static func dayLabel(_ d: Date, now: Date = Date(), calendar: Calendar = .autoupdatingCurrent,
                              locale: Locale = .autoupdatingCurrent) -> String {
    if calendar.isDate(d, inSameDayAs: now) { return String(localized: "Today") }
    if let y = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(d, inSameDayAs: y) { return String(localized: "Yesterday") }
    return sameYear(d, now, calendar) ? weekdayDay(d, calendar: calendar, locale: locale)
      : d.formatted(style(calendar, locale).weekday(.abbreviated).day().month(.abbreviated).year())
  }

  /// "Tue 12 Jan", the year left out: a day of a span the reader already knows the year of (the days an ask names).
  /// [context] .middleOfSentence for a day inside a sentence: Russian's "чт, 14 янв.", never the standalone "Чт".
  public static func weekdayDay(_ d: Date, calendar: Calendar = .autoupdatingCurrent, locale: Locale = .autoupdatingCurrent,
                                context: FormatStyleCapitalizationContext = .unknown) -> String {
    var s = style(calendar, locale).weekday(.abbreviated).day().month(.abbreviated)
    s.capitalizationContext = context
    return d.formatted(s)
  }

  /// The list's short date (time today, weekday this week, else day and month).
  public static func short(_ d: Date?) -> String { d.map { Dates.short($0.timeIntervalSince1970) } ?? "" }

  /// A Meetings row's time: its start as `short` says; with no start yet, the day it reached the server ("Nov 24"),
  /// never a time of day.
  public static func listTime(_ r: Recording) -> String {
    guard let t = r.listTime else { return "" }
    return t.dateOnly ? t.date.formatted(style(.autoupdatingCurrent, .autoupdatingCurrent).day().month(.abbreviated)) : short(t.date)
  }

  /// "13:00" today, "Nov 26" before (the year when it is another one).
  public static func since(_ d: Date, now: Date = Date(), calendar: Calendar = .autoupdatingCurrent,
                           locale: Locale = .autoupdatingCurrent) -> String {
    let s = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone, capitalizationContext: .middleOfSentence)
    if calendar.isDate(d, inSameDayAs: now) { return d.formatted(s.hour().minute()) }
    return d.formatted(sameYear(d, now, calendar) ? s.day().month(.abbreviated) : s.day().month(.abbreviated).year())
  }

  /// A time ahead: "19:00" today, "Mon 19:00" within the week, "1 Dec" for a day's start or further off.
  public static func until(_ d: Date, now: Date = Date(), calendar: Calendar = .autoupdatingCurrent,
                           locale: Locale = .autoupdatingCurrent) -> String {
    let hm = calendar.dateComponents([.hour, .minute], from: d)
    let startOfDay = hm.hour == 0 && hm.minute == 0
    let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: d)).day ?? 0
    var s = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone, capitalizationContext: .middleOfSentence)
    if days == 0 && !startOfDay { return d.formatted(s.hour().minute()) }
    if days < 7 && !startOfDay { return d.formatted(s.weekday(.abbreviated).hour().minute()) }
    s = s.day().month(.abbreviated)
    if !sameYear(d, now, calendar) { s = s.year() }
    return d.formatted(startOfDay ? s : s.hour().minute())
  }

  // MARK: how long ago

  /// "just now", "5 minutes ago", "yesterday", "2 days ago", "in 3 hours": the same words everywhere.
  public static func relative(_ d: Date, now: Date = Date(), locale: Locale = .autoupdatingCurrent) -> String {
    let past = now.timeIntervalSince(d)
    if past >= 0 && past < 60 { return String(localized: "just now") }
    let f = RelativeDateTimeFormatter()
    f.locale = locale
    f.dateTimeStyle = .named
    f.unitsStyle = .full
    return f.localizedString(for: d, relativeTo: now)
  }

  /// `relative` of seconds since 1970.
  public static func relative(_ t: TimeInterval, now: Date = Date(), locale: Locale = .autoupdatingCurrent) -> String {
    relative(Date(timeIntervalSince1970: t), now: now, locale: locale)
  }

  /// A short age: "just now", "5 min ago", "5 h ago", "3 days ago" (a time ahead, a clock off by a little: "just now").
  public static func ago(_ d: Date, now: Date = Date()) -> String {
    let s = max(0, Int(now.timeIntervalSince(d)))
    if s < 60 { return String(localized: "just now") }
    if s < 3600 { return String(localized: "\(s / 60) min ago") }
    if s < 86_400 { return String(localized: "\(s / 3600) h ago") }
    return String(localized: "\(s / 86_400) days ago")
  }

  /// A moment with its age, the Backups page's (the same as the Android app's): "04:41 · 5 h ago" today,
  /// "28 Nov, 04:41 · 7 days ago" this year, "3 Jan 2025 · 340 days ago" before (`moment`, then `ago`).
  public static func withAge(_ d: Date, now: Date = Date(), calendar: Calendar = .autoupdatingCurrent,
                             locale: Locale = .autoupdatingCurrent) -> String {
    "\(moment(d, now: now, calendar: calendar, locale: locale)) · \(ago(d, now: now))"
  }

  /// How many of the reader's days ago a day or a time the server sends was: "today", "yesterday", "8 days ago"
  /// (counted in his calendar days, not in 24-hour spans); nil when it is not one.
  public static func daysAgo(_ iso: String, now: Date = Date(), calendar: Calendar = .autoupdatingCurrent) -> String? {
    guard let d = localDay(iso, calendar: calendar),
          let n = calendar.dateComponents([.day], from: calendar.startOfDay(for: d), to: calendar.startOfDay(for: now)).day else { return nil }
    switch n {
    case ..<1: return String(localized: "today")
    case 1: return String(localized: "yesterday")
    default: return String(localized: "\(n) days ago")
    }
  }

  // MARK: days the server writes

  /// A day the server writes as "2026-11-06" (a dossier's last contact, the date of a fact's source), or a time it
  /// writes with "Z" or an offset ("2026-11-06T23:30:00Z"), as people write it here: "Nov 6", with the year when it is
  /// another one. A day stays that calendar day; a time is the reader's day of it. Anything else is shown as it came.
  public static func isoDay(_ s: String, now: Date = Date(), calendar: Calendar = .autoupdatingCurrent,
                            locale: Locale = .autoupdatingCurrent) -> String {
    localDay(s, calendar: calendar).map { monthDay($0, now: now, calendar: calendar, locale: locale) } ?? s
  }

  /// The start of the reader's day a server day or time falls on (in [calendar]'s zone); nil when [s] is neither.
  /// "2026-11-06" is that calendar day; a time with "Z" or an offset is moved into the zone; a time without one is the
  /// wall-clock time it says, so its own date.
  public static func localDay(_ s: String, calendar: Calendar = .autoupdatingCurrent) -> Date? {
    let t = s.trimmingCharacters(in: .whitespaces)
    if let instant = instant(t) { return calendar.startOfDay(for: instant) }
    let p = t.prefix(10).split(separator: "-", omittingEmptySubsequences: false).compactMap { Int($0) }
    guard t.count >= 10, p.count == 3, t.count == 10 || ["T", " "].contains(t.dropFirst(10).prefix(1)),
          (1...12).contains(p[1]), (1...31).contains(p[2]) else { return nil }
    return calendar.date(from: DateComponents(year: p[0], month: p[1], day: p[2]))
  }

  /// [d]'s day in [timeZone], written as the server writes days ("2026-11-06", Gregorian whatever the reader's own
  /// calendar is): what a request sends, never what a screen shows.
  public static func ymd(_ d: Date, timeZone: TimeZone = .autoupdatingCurrent) -> String {
    var g = Calendar(identifier: .gregorian)
    g.timeZone = timeZone
    let c = g.dateComponents([.year, .month, .day], from: d)
    return String(format: "%04d-%02d-%02d", c.year ?? 1970, c.month ?? 1, c.day ?? 1)
  }

  /// A time with "Z" or an offset ("2026-11-06T23:30:00Z", "…+05:30", Python's microseconds too), nil otherwise.
  public static func instant(_ s: String) -> Date? {
    var t = s.trimmingCharacters(in: .whitespaces)
    guard t.count > 10 else { return nil }
    if t[t.index(t.startIndex, offsetBy: 10)] == " " { t.replaceSubrange(t.index(t.startIndex, offsetBy: 10)...t.index(t.startIndex, offsetBy: 10), with: "T") }
    t = t.replacingOccurrences(of: #"(T\d\d:\d\d:\d\d)\.\d+"#, with: "$1", options: .regularExpression)
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime]
    return f.date(from: t)
  }

  /// A day the server sends as "YYYY-MM-DD" and the app keeps as its UTC midnight (a release's day): that calendar
  /// day, "Dec 5, 2026", whatever the reader's zone.
  public static func serverDay(_ utcMidnight: Date, locale: Locale = .autoupdatingCurrent) -> String {
    var utc = Calendar(identifier: .gregorian)
    utc.timeZone = TimeZone(identifier: "UTC") ?? .gmt
    return date(utcMidnight, calendar: utc, locale: locale)
  }

  /// A wall-clock time the server writes as "HH:MM" with no day or zone (a meeting note's own time, as it was lived):
  /// the same hour and minute in the reader's 12/24-hour setting ("3:05 PM"); anything else as it came.
  public static func wallClock(_ hhmm: String, locale: Locale = .autoupdatingCurrent) -> String {
    let p = hhmm.split(separator: ":").compactMap { Int($0) }
    var utc = Calendar(identifier: .gregorian)
    utc.timeZone = TimeZone(identifier: "UTC") ?? .gmt
    guard p.count >= 2, (0..<24).contains(p[0]), (0..<60).contains(p[1]),
          let d = utc.date(from: DateComponents(year: 2000, month: 1, day: 1, hour: p[0], minute: p[1])) else { return hhmm }
    return time(d, calendar: utc, locale: locale)
  }

  // MARK: schedules

  /// A job's schedule in words: `every` seconds ("Every 30 minutes", "Every hour", "Every day"), or `daily` at the
  /// times of day of its next runs (epoch seconds, "Daily at 12:00 and 18:00", in the reader's zone and 12/24-hour
  /// setting, earliest first); more than `listedTimes` a day as how many and the next one ("7 times a day · next at
  /// 16:45"); nil with neither.
  public static func schedule(every: Double? = nil, daily: [Double] = [], calendar: Calendar = .autoupdatingCurrent,
                              locale: Locale = .autoupdatingCurrent) -> String? {
    if let every, every > 0 {
      let s = Int(every.rounded())
      if s % 86_400 == 0 { let n = s / 86_400; return n == 1 ? String(localized: "Every day") : String(localized: "Every \(n) days") }
      if s % 3_600 == 0 { let n = s / 3_600; return n == 1 ? String(localized: "Every hour") : String(localized: "Every \(n) hours") }
      if s < 60 { return String(localized: "Every \(s) seconds") }
      let n = max(1, Int((Double(s) / 60).rounded()))
      return n == 1 ? String(localized: "Every minute") : String(localized: "Every \(n) minutes")
    }
    guard !daily.isEmpty else { return nil }
    // One word per time of day (two runs at 12:00 are one), earliest in the day first, not the next run first.
    var seen = Set<Int>()
    let times = daily.map { Date(timeIntervalSince1970: $0) }
      .map { d -> (Int, Date) in let c = calendar.dateComponents([.hour, .minute], from: d); return ((c.hour ?? 0) * 60 + (c.minute ?? 0), d) }
      .sorted { $0.0 < $1.0 }
      .filter { seen.insert($0.0).inserted }
      .map { time($0.1, calendar: calendar, locale: locale) }
    if times.count > listedTimes, let next = daily.min() {
      let at = time(Date(timeIntervalSince1970: next), calendar: calendar, locale: locale)
      return String(localized: "\(times.count) times a day") + " · " + String(localized: "next at \(at)")
    }
    let list = times.formatted(.list(type: .and).locale(locale))
    return String(localized: "Daily at \(list)")
  }
}
