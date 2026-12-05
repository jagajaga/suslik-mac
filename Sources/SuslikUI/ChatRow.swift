import SwiftUI
import SuslikKit

// feature: chats.list
public struct ChatRow: View {
  public let chat: Chat
  public let typing: Bool
  public var thinking: Bool = false
  /// The bot runs a task in the background for this chat (feature: chat.background_work).
  public var background: Bool = false
  /// What he has typed here and not sent (shown as Mail shows a draft, in red).
  public var draft: ChatDraft? = nil
  /// A combine is still making this chat: "summarising…" instead of its first message (feature: chats.folders.tidy.background).
  public var combining: String? = nil
  /// A change made offline waits for the server (a quiet clock before the time). feature: offline.cache
  public var pending: Bool = false

  private var unread: Bool { chat.unreadCount > 0 || chat.markedUnread }

  public var body: some View {
    HStack(spacing: 6) {
      // Unread as in Mail and Messages: a dot before the row (grey when muted), not a count bubble.
      Circle().fill(unread ? (chat.muted ? Color.secondary : Color.accentColor) : Color.clear)
        .frame(width: 8, height: 8)
        .accessibilityLabel(unread ? String(localized: "Unread") : "")
      AvatarView(avatar: chat.avatar, title: chat.displayTitle, size: 40)
        .padding(.trailing, 4)
      VStack(alignment: .leading, spacing: 2) {
        HStack {
          Text(chat.displayTitle).font(.headline.weight(unread ? .bold : .semibold)).lineLimit(1)
          // feature: chats.telegram
          if chat.isTelegram {
            Image(systemName: "paperplane.fill").font(.caption2).foregroundStyle(.secondary)
              .help("A Telegram chat").accessibilityLabel("Telegram")
          }
          if chat.muted { Image(systemName: "bell.slash.fill").font(.caption2).foregroundStyle(.secondary) }
          if chat.pinned {
            Image(systemName: "pin.fill").font(.caption2).foregroundStyle(.secondary).help("Pinned").accessibilityLabel("Pinned")
          }
          Spacer(minLength: 4)
          if pending { PendingMark() }
          Text(Dates.short(chat.updatedAt)).font(.caption).foregroundStyle(.secondary)
        }
        HStack(alignment: .top) {
          Group {
            if thinking { Text("thinking…").foregroundStyle(Color.accentColor) }
            else if typing { Text("typing…").foregroundStyle(Color.accentColor) }
            else if let combining { Text(combining).foregroundStyle(Color.accentColor) }
            else if background { Text("working in background…").foregroundStyle(Color.accentColor) }
            else if let draft { Text("Draft: ").foregroundStyle(.red) + Text(draft.preview).foregroundStyle(.secondary) }
            else { previewText.foregroundStyle(.secondary) }
          }
          .font(.subheadline).lineLimit(2)
          Spacer(minLength: 0)
        }
      }
    }
    .padding(.vertical, 4)
  }

  /// The last message: "You: " for his own, a photo or file symbol before one with attachments.
  private var previewText: Text {
    guard let m = chat.lastMessage else { return Text("") }
    var t = Text(m.fromBot ? "" : "You: ")
    if let a = m.attachments.first {
      let photos = m.attachments.allSatisfy(\.isImage)
      t = t + Text(Image(systemName: photos ? "photo" : "doc")) + Text(" ")
      if m.text.isEmpty {
        let n = m.attachments.count
        return t + Text(photos ? String(localized: "\(n) photos") : (n == 1 ? a.name : String(localized: "\(n) files")))
      }
    }
    return t + Text(Markdown.preview(m.text))
  }

  public init(chat: Chat, typing: Bool, thinking: Bool = false, background: Bool = false, draft: ChatDraft? = nil, combining: String? = nil,
              pending: Bool = false) {
    self.chat = chat
    self.typing = typing
    self.thinking = thinking
    self.background = background
    self.draft = draft
    self.combining = combining
    self.pending = pending
  }
}

public enum Dates {
  public static func short(_ t: TimeInterval) -> String {
    guard t > 0 else { return "" }
    let d = Date(timeIntervalSince1970: t)
    let cal = Calendar.current
    if cal.isDateInToday(d) { return d.formatted(date: .omitted, time: .shortened) }
    if let days = cal.dateComponents([.day], from: d, to: Date()).day, days < 7 { return d.formatted(.dateTime.weekday(.abbreviated)) }
    return d.formatted(.dateTime.day().month(.abbreviated))
  }
}

public enum When {
  /// "Mon, Nov 11 · 15:00".
  public static func long(_ d: Date?) -> String {
    guard let d else { return "" }
    let sameYear = Calendar.current.isDate(d, equalTo: Date(), toGranularity: .year)
    return sameYear ? d.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day().hour().minute())
      : d.formatted(.dateTime.year().month(.abbreviated).day().hour().minute())
  }

  /// A moment as a clock says it on this device, in its own time zone: "18:25" today, else as `long` ("Mon, Nov 11 ·
  /// 15:00"). The server sends unix times; the zone is always the device's, never the server's.
  public static func clock(_ d: Date?, now: Date = Date()) -> String {
    guard let d else { return "" }
    return Calendar.current.isDate(d, inSameDayAs: now) ? d.formatted(date: .omitted, time: .shortened) : long(d)
  }

  /// "Today", "Yesterday", "Mon, Nov 11".
  public static func day(_ d: Date) -> String {
    let cal = Calendar.current
    if cal.isDateInToday(d) { return String(localized: "Today") }
    if cal.isDateInYesterday(d) { return String(localized: "Yesterday") }
    let sameYear = cal.isDate(d, equalTo: Date(), toGranularity: .year)
    return sameYear ? d.formatted(.dateTime.weekday(.wide).month(.wide).day()) : d.formatted(.dateTime.year().month(.wide).day())
  }

  /// The list's short date (time today, weekday this week, else day and month).
  public static func short(_ d: Date?) -> String { d.map { Dates.short($0.timeIntervalSince1970) } ?? "" }

  /// A Meetings row's time: its start as `short` says; with no start yet, the day it reached the server ("Nov 24"),
  /// never a time of day.
  public static func listTime(_ r: Recording) -> String {
    guard let t = r.listTime else { return "" }
    return t.dateOnly ? t.date.formatted(.dateTime.day().month(.abbreviated)) : short(t.date)
  }

  /// A day the server writes as "2026-11-06" (a dossier's last contact, the date of a fact's source), as people write
  /// it here: "Nov 6", with the year when it is another one. Anything else is shown as it came.
  /// "Nov 11" (this year) or "Nov 11, 2025", on this device's calendar.
  public static func day(of d: Date, now: Date = Date()) -> String {
    Calendar.current.isDate(d, equalTo: now, toGranularity: .year) ? d.formatted(.dateTime.month(.abbreviated).day())
      : d.formatted(.dateTime.year().month(.abbreviated).day())
  }

  public static func isoDay(_ s: String) -> String {
    let parts = s.prefix(10).split(separator: "-").compactMap { Int($0) }
    guard s.count >= 10, parts.count == 3,
          let d = Calendar.current.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])) else { return s }
    let sameYear = Calendar.current.isDate(d, equalTo: Date(), toGranularity: .year)
    return sameYear ? d.formatted(.dateTime.month(.abbreviated).day()) : d.formatted(.dateTime.year().month(.abbreviated).day())
  }
}
