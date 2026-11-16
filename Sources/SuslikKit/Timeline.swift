import Foundation

/// One message in a chat as shown: with the day line above it when a new day starts, and the "New Messages" line
/// above the first reply he has not read.
public struct TimelineEntry: Identifiable, Hashable, Sendable {
  public let message: Message
  public let day: String?
  public let unread: Bool
  /// Background tasks that finished after this message (and before the next): their one-line rows go under it.
  public var background: [BackgroundWork] = []
  public var id: Int64 { message.id }
}

public enum Timeline {
  /// "Today", "Yesterday", "Mon 10 Nov" (the year too when it is not this year), as Messages labels its days.
  public static func dayLabel(_ t: TimeInterval, now: Date = Date(), calendar: Calendar = .current, locale: Locale = .current) -> String {
    let d = Date(timeIntervalSince1970: t)
    if calendar.isDate(d, inSameDayAs: now) { return String(localized: "Today") }
    if let y = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(d, inSameDayAs: y) { return String(localized: "Yesterday") }
    var style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone).weekday(.abbreviated).day().month(.abbreviated)
    if calendar.component(.year, from: d) != calendar.component(.year, from: now) { style = style.year() }
    return d.formatted(style)
  }

  /// The first reply after [lastRead] (what "New Messages" goes above), nil when everything is read.
  public static func firstUnread(_ messages: [Message], after lastRead: Int64) -> Int64? {
    messages.first { $0.id > lastRead && $0.fromBot && !$0.streaming }?.id
  }

  public static func entries(_ messages: [Message], firstUnread: Int64?, now: Date = Date(), calendar: Calendar = .current) -> [TimelineEntry] {
    var out: [TimelineEntry] = []
    out.reserveCapacity(messages.count)
    var lastDay: Date?
    for m in messages {
      let day = calendar.startOfDay(for: Date(timeIntervalSince1970: m.date))
      let label = m.date > 0 && day != lastDay ? dayLabel(m.date, now: now, calendar: calendar) : nil
      if m.date > 0 { lastDay = day }
      out.append(TimelineEntry(message: m, day: label, unread: m.id == firstUnread))
    }
    return out
  }
}
