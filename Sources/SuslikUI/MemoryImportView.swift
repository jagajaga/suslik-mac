import CryptoKit
import SwiftUI
import SuslikKit

// feature: memory.page
/// The memory import's status, the one look for it (on the Memory page, feature: memory.page): what it is doing in a
/// line, a bar of done/total, how much is left in time and money, why and until when it is paused, the cap he chose. No
/// container of its own: the host puts it in its card (MemoryImportGuardTests).
public struct MemoryImportStatus: View {
  public let status: MemoryImport
  public var now: Date = Date()
  /// The live rows' clock runs (the page); a fixed [now] (the tests, the looks) holds it still.
  private var ticks = true
  /// Your Cap…, at the end of the cap's line (the Memory page, where the owner can change it; nil: read-only).
  public var changeCap: (() -> Void)? = nil

  public var body: some View {
    let t = MemoryImportText(status: status, now: now)
    VStack(alignment: .leading, spacing: 6) {
      HStack(alignment: .firstTextBaseline, spacing: 8) {
        icon.frame(width: 18)
        Text(t.headline)
          .font(.headline)
          .foregroundStyle(status.state == .off ? AnyShapeStyle(.secondary)
                           : status.state == .stalled ? AnyShapeStyle(SecretsBadge.badText) : AnyShapeStyle(.primary))
          .fixedSize(horizontal: false, vertical: true)
          .contrastProbe("memory import headline")
          .frame(maxWidth: .infinity, alignment: .leading)
        if let p = t.percent {
          Text(p).font(.callout).monospacedDigit().foregroundStyle(SecretsBadge.quietText).contrastProbe("memory import percent")
            .contentTransition(.numericText()).animation(.default, value: p)
        }
      }
      // Stalled: why, in the same red, right under it (never a time left).
      if let why = t.stalledWhy {
        Text(why).font(.callout).foregroundStyle(SecretsBadge.badText)
          .fixedSize(horizontal: false, vertical: true).contrastProbe("memory import stalled")
          .frame(maxWidth: .infinity, alignment: .leading)
      }
      if let f = t.bar {
        ProgressView(value: f)
          .tint(status.state == .paused || status.state == .stalled ? Color.secondary : Color.accentColor)
          .accessibilityLabel(Text(t.headline))
          .accessibilityValue(Text(t.progress ?? ""))
      }
      if let p = t.progress { line(p, font: .callout, probe: "progress") }
      if t.liveShown {
        // The import as it goes, while the page is open (MemoryImportFeed.watch, every few seconds): its rows are
        // always there in these states, the values change in place, so nothing below them moves.
        if ticks {
          TimelineView(.periodic(from: .now, by: 1)) { ctx in liveRows(MemoryImportText(status: status, now: ctx.date)) }
        } else {
          liveRows(t)
        }
      }
      if let c = t.cap {
        if let changeCap {
          // On the cap's own line, not a row of its own under the card's words (an empty strip, 2026-11-26): the
          // words wrap before it, the button keeps its place at the line's end.
          HStack(alignment: .center, spacing: 10) {
            line(c, font: .caption, probe: "cap")
            Button("Your Cap…", action: changeCap).controlSize(.small).fixedSize()
              .help(String(localized: "Change how much the import may use"))
          }
        } else {
          line(c, font: .caption, probe: "cap")
        }
      }
      if let s = t.sources { line(s, font: .caption, probe: "sources") }
    }
    .padding(.vertical, 2)
  }

  /// One block, flush left wherever it is put (a TimelineView centres loose views).
  private func liveRows(_ t: MemoryImportText) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      line(t.sendingNow, font: .callout, probe: "now")
      // Label and value near each other on a wide page, not a window's width apart.
      VStack(alignment: .leading, spacing: 3) {
        row(String(localized: "Last added"), t.lastAddedAgo, probe: "last added")
        row(String(localized: "Per hour"), t.rate, probe: "rate")
        row(String(localized: "Next run"), t.nextRunAt, probe: "next run")
      }
      .frame(maxWidth: 460, alignment: .leading)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  /// A label and its value on one line, the value's digits all one width and changing in place.
  private func row(_ label: String, _ value: String, probe: String) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 8) {
      Text(label).foregroundStyle(SecretsBadge.quietText).lineLimit(1).contrastProbe("memory import \(probe) label")
      Spacer(minLength: 8)
      Text(value).monospacedDigit().lineLimit(1).contentTransition(.numericText()).animation(.default, value: value)
        .contrastProbe("memory import \(probe)")
    }
    .font(.callout)
  }

  /// "about 3 weeks left", "$5 a day", "35% of your weekly limit": the status's own words, for the cap's sheet
  /// (MemoryCapSheet), so the two never say it differently.
  public static func timeLeft(_ seconds: Double) -> String { MemoryImportText(status: MemoryImport(state: .off)).timeLeft(seconds) }
  public static func amount(_ a: MemoryImport.Amount) -> String { MemoryImportText(status: MemoryImport(state: .off)).amount(a) }
  public static func percent(_ share: Double) -> String { MemoryImportText(status: MemoryImport(state: .off)).percent(share) }

  /// The import in a few words, for the Memory list's line under "Memory import": "Importing · 28%", "Paused · 28%".
  public static func summary(_ status: MemoryImport) -> String {
    let t = MemoryImportText(status: status)
    switch status.state {
    case .importing: return [String(localized: "Importing"), t.percent].compactMap { $0 }.joined(separator: " · ")
    case .paused: return [String(localized: "Paused"), t.percent].compactMap { $0 }.joined(separator: " · ")
    case .stalled: return [String(localized: "Stalled"), t.percent].compactMap { $0 }.joined(separator: " · ")
    case .done: return String(localized: "Imported")
    case .waiting, .off: return t.headline
    }
  }

  /// A detail line; when it wraps, it wraps after a "·", never before one (a line does not start with the separator),
  /// and a short part stays whole ("about 2 months" / "left" read as two thoughts, at 900x640).
  /// In the page's second-rank grey (SecretsBadge.quietText): the system's secondary read under 4.5:1 on a light card.
  private func line(_ text: String, font: Font, probe: String) -> some View {
    let parts = text.components(separatedBy: " · ").map { $0.count <= 28 ? $0.replacingOccurrences(of: " ", with: "\u{00A0}") : $0 }
    return Text(parts.joined(separator: "\u{00A0}· ")).font(font).foregroundStyle(SecretsBadge.quietText).monospacedDigit()
      .fixedSize(horizontal: false, vertical: true).contrastProbe("memory import \(probe)")
      .frame(maxWidth: .infinity, alignment: .leading)
  }

  @ViewBuilder private var icon: some View {
    switch status.state {
    case .waiting: ProgressView().controlSize(.mini)
    case .importing: Image(systemName: "square.and.arrow.down.on.square").foregroundStyle(Color.accentColor)
    case .paused: Image(systemName: "pause.circle.fill").foregroundStyle(.orange)
    case .stalled: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(SecretsBadge.badText)
    case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
    case .off: Image(systemName: "brain").foregroundStyle(.secondary)
    }
  }

  /// [now]: a fixed time to say it as of (the tests); nil, the clock's, ticking.
  public init(status: MemoryImport, now: Date? = nil, changeCap: (() -> Void)? = nil) {
    self.status = status
    self.now = now ?? Date()
    self.ticks = now == nil
    self.changeCap = changeCap
  }
}

/// What the status says, in his language (the catalog's plural forms) and his Mac's locale and time zone. The bundle
/// and locale are the tests' (the compiled catalog's en/ru), the app's own otherwise.
public struct MemoryImportText {
  public let status: MemoryImport
  public var now: Date = Date()
  public var locale: Locale = Locale.current
  public var calendar: Calendar = Calendar.current
  public var bundle: Bundle = Bundle.main

  private var b: Bundle { bundle }
  private var l: Locale { locale }

  public var headline: String {
    switch status.state {
    case .waiting: String(localized: "Counting what to import…", bundle: b, locale: l)
    case .importing: String(localized: "Importing your history into memory", bundle: b, locale: l)
    case .paused: pause
    case .stalled: status.stalledSince.map { String(localized: "Stalled since \(since($0))", bundle: b, locale: l) }
      ?? String(localized: "Stalled", bundle: b, locale: l)
    case .done: String(localized: "Your history is in memory", bundle: b, locale: l)
    case .off: String(localized: "Memory is off", bundle: b, locale: l)
    }
  }

  /// done/total for the bar, once there is a count.
  public var bar: Double? {
    guard status.state != .off, status.state != .waiting, status.total > 0 else { return nil }
    return status.fraction
  }

  /// "28%" beside the line while it imports or waits for the cap.
  public var percent: String? {
    guard [.importing, .paused, .stalled].contains(status.state), let f = bar else { return nil }
    // Under 1% but started: "<1%", not a "0%" that reads as stuck.
    if f > 0 && f < 0.005 { return "<" + 0.01.formatted(.percent.precision(.fractionLength(0)).locale(l)) }
    return f.formatted(.percent.precision(.fractionLength(0)).locale(l))
  }

  /// "3,400 of 12,000 conversation-days · about 2 months left · about $172 more".
  public var progress: String? {
    switch status.state {
    case .off, .waiting: return nil
    case .done:
      return status.total > 0 ? String(localized: "\(status.total) conversation-days imported", bundle: b, locale: l) : nil
    case .importing, .paused, .stalled:
      guard status.total > 0 else { return nil }
      var parts = [String(localized: "\(status.done) of \(status.total) conversation-days", bundle: b, locale: l)]
      // A time left only while it moves: never paused or stalled, never while nothing goes in.
      let timed = status.moving(at: now)
      if status.left > 0 {
        if !timed {}  // nothing moves: no time left, not even an unknown one
        else if let s = status.secondsLeft { parts.append(timeLeft(s)) }
        // no rate yet: no time left at all, never a sentence about not knowing it (the owner, 2026-12-02)
        if status.ai != .subscription, let usd = status.usdLeft, usd > 0 { parts.append(String(localized: "about \(money(usd)) more", bundle: b, locale: l)) }
      }
      return parts.joined(separator: " · ")
    }
  }

  /// "Cap: $5 a day · $1.24 used today".
  public var cap: String? {
    guard status.state != .off, let cap = status.cap else { return nil }
    var parts = [String(localized: "Cap: \(amount(cap))", bundle: b, locale: l)]
    if status.state != .done, let spent = status.spent { parts.append(used(spent)) }
    return parts.joined(separator: " · ")
  }

  /// "Sources: Telegram, WhatsApp and Gmail".
  public var sources: String? {
    guard status.state != .off, !status.sources.isEmpty else { return nil }
    let names = status.sources.map { source($0.id) }
    return String(localized: "Sources: \(names.formatted(.list(type: .and).locale(l)))", bundle: b, locale: l)
  }

  // MARK: live (the import as it goes)

  /// The live rows show while it imports or is stalled, on a server that tells (an older one says none of it).
  public var liveShown: Bool {
    (status.state == .importing || status.state == .stalled) && (status.live != nil || status.lastEpisodeAt != nil)
  }

  /// Stalled: why, and when it tries again.
  public var stalledWhy: String? {
    guard status.state == .stalled else { return nil }
    if let n = status.nextRun, n > now {
      return String(localized: "Nothing has gone into memory since then; Suslik tries again at \(until(n)).", bundle: b, locale: l)
    }
    return String(localized: "Nothing has gone into memory since then; Suslik tries again at its next run.", bundle: b, locale: l)
  }

  /// "Sending Telegram · 41 conversation-days in this round · on Nov 26", or why nothing goes in right now.
  public var sendingNow: String {
    let sending = status.live?.sending ?? []
    guard !sending.isEmpty else {
      return switch status.state {
      case .off: String(localized: "Memory is off, so nothing goes in", bundle: b, locale: l)
      case .paused: String(localized: "Paused, so nothing goes in until it resumes", bundle: b, locale: l)
      case .done: String(localized: "Everything so far is in; new days go in as they come", bundle: b, locale: l)
      case .waiting: String(localized: "Nothing goes in until the count is done", bundle: b, locale: l)
      case .importing, .stalled: String(localized: "Nothing is going in right now: waiting for the next round", bundle: b, locale: l)
      }
    }
    var seen: [String] = []
    for s in sending where !seen.contains(s.source) { seen.append(s.source) }
    let names = seen.map(source).formatted(.list(type: .and).locale(l))
    var parts = [String(localized: "Sending \(names)", bundle: b, locale: l),
                 String(localized: "\(sending.reduce(0) { $0 + $1.episodes }) conversation-days in this round", bundle: b, locale: l)]
    if let d = sending.compactMap(\.day).max(), let day = isoDay(d) { parts.append(String(localized: "on \(day)", bundle: b, locale: l)) }
    return parts.joined(separator: " · ")
  }

  /// "12 s ago", "5 min ago", "3 h ago", "6 days ago"; "Nothing yet" before the first.
  public var lastAddedAgo: String {
    guard let at = status.lastAdded else { return String(localized: "Nothing yet", bundle: b, locale: l) }
    let s = max(0, Int(now.timeIntervalSince(at)))
    if s < 60 { return String(localized: "\(s) s ago", bundle: b, locale: l) }
    if s < 3600 { return String(localized: "\(s / 60) min ago", bundle: b, locale: l) }
    if s < 86_400 { return String(localized: "\(s / 3600) h ago", bundle: b, locale: l) }
    return String(localized: "\(s / 86_400) days ago", bundle: b, locale: l)
  }

  /// "52 last hour · 12.5 day average": conversation-days an hour, now and over the last day.
  public var rate: String {
    let live = status.live ?? MemoryImport.Live()
    let avg = live.dayAverage.formatted(.number.precision(.fractionLength(0...1)).locale(l))
    return [String(localized: "\(live.lastHour) last hour", bundle: b, locale: l),
            String(localized: "\(avg) day average", bundle: b, locale: l)].joined(separator: " · ")
  }

  /// "continuous" while a feeder goes on round after round; "17:00", "Thu 17:00"; "Not planned yet" when the server
  /// has none (paused, done, or not counted yet).
  public var nextRunAt: String {
    status.continuous ? String(localized: "continuous", bundle: b, locale: l)
      : status.nextRun.map(until) ?? String(localized: "Not planned yet", bundle: b, locale: l)
  }

  /// "Nov 26" from "2026-11-26", in his locale.
  func isoDay(_ iso: String) -> String? {
    When.localDay(iso, calendar: calendar).map { When.monthDay($0, now: now, calendar: calendar, locale: l) }
  }

  /// "13:00" today, "Nov 26" before (the year when it is another's).
  func since(_ d: Date) -> String { When.since(d, now: now, calendar: calendar, locale: l) }

  // MARK: parts

  /// [status]'s pause without the "Paused" in front, for a source's row (only this file reads MemoryImportText).
  public static func pauseReason(_ status: MemoryImport) -> String { MemoryImportText(status: status).pauseReason }

  /// Why and until when the import is paused, with "Paused" in front (the import's own card).
  public var pause: String { pauseWords.full }

  /// The same without the "Paused" in front, for a row that says "Paused" in its badge; "" when nothing says why.
  public var pauseReason: String { pauseWords.reason }

  /// Both wordings come from this one place, so the reasons and the times are never said twice.
  private var pauseWords: (full: String, reason: String) {
    let until = status.pausedUntil.flatMap { $0 > now ? self.until($0) : nil }
    switch (status.pausedReason, until) {
    case (.cap, let u?):
      return (String(localized: "Paused by your cap until \(u)", bundle: b, locale: l), String(localized: "Your cap is reached until \(u)", bundle: b, locale: l))
    case (.cap, nil):
      return (String(localized: "Paused by your cap", bundle: b, locale: l), String(localized: "Your cap is reached", bundle: b, locale: l))
    case (.monthlyLimit, let u?):
      return (String(localized: "Paused: your monthly AI limit is reached until \(u)", bundle: b, locale: l),
              String(localized: "Your monthly AI limit is reached until \(u)", bundle: b, locale: l))
    case (.monthlyLimit, nil):
      return (String(localized: "Paused: your monthly AI limit is reached", bundle: b, locale: l),
              String(localized: "Your monthly AI limit is reached", bundle: b, locale: l))
    // The subscription's whole week used up (its limit, before the import's share of it): said as that, not as the
    // import's share.
    case (.subscription, let u?) where weekUsedUp:
      return (String(localized: "Paused until \(u): your Claude subscription's weekly limit is used up", bundle: b, locale: l),
              String(localized: "Your Claude subscription's weekly limit is used up until \(u)", bundle: b, locale: l))
    case (.subscription, nil) where weekUsedUp:
      return (String(localized: "Paused: your Claude subscription's weekly limit is used up", bundle: b, locale: l),
              String(localized: "Your Claude subscription's weekly limit is used up", bundle: b, locale: l))
    case (.subscription, let u?):
      if case .share(let s)? = status.cap {
        return (String(localized: "Paused: the import used its \(percent(s)) of this week until \(u)", bundle: b, locale: l),
                String(localized: "The import used its \(percent(s)) of this week until \(u)", bundle: b, locale: l))
      }
      return (String(localized: "Paused: the import used its share of this week until \(u)", bundle: b, locale: l),
              String(localized: "The import used its share of this week until \(u)", bundle: b, locale: l))
    case (.subscription, nil):
      if case .share(let s)? = status.cap {
        return (String(localized: "Paused: the import used its \(percent(s)) of this week", bundle: b, locale: l),
                String(localized: "The import used its \(percent(s)) of this week", bundle: b, locale: l))
      }
      return (String(localized: "Paused: the import used its share of this week", bundle: b, locale: l),
              String(localized: "The import used its share of this week", bundle: b, locale: l))
    case (nil, let u?): return (String(localized: "Paused until \(u)", bundle: b, locale: l), String(localized: "Until \(u)", bundle: b, locale: l))
    case (nil, nil): return (String(localized: "Paused", bundle: b, locale: l), "")
    }
  }

  /// A subscription's pause with the import's share not used up: the week's limit itself is (or the subscription
  /// refused); with its share used up (or nothing said of it), the import's own share.
  private var weekUsedUp: Bool {
    guard case .share(let cap)? = status.cap, case .share(let used)? = status.spent else { return false }
    return used < cap - 0.005
  }

  /// "19:00" today, "Mon 19:00" within the week, "1 Dec" for a day's start or further off (in his locale and zone).
  public func until(_ d: Date) -> String { When.until(d, now: now, calendar: calendar, locale: l) }

  /// "about 2 months left": the unit that reads best, rounded.
  public func timeLeft(_ seconds: Double) -> String {
    let hour = 3600.0, day = 86_400.0
    if seconds < hour { return String(localized: "less than an hour left", bundle: b, locale: l) }
    if seconds < 36 * hour { return String(localized: "about \(Int((seconds / hour).rounded())) hours left", bundle: b, locale: l) }
    if seconds < 14 * day { return String(localized: "about \(Int((seconds / day).rounded())) days left", bundle: b, locale: l) }
    if seconds < 56 * day { return String(localized: "about \(Int((seconds / (7 * day)).rounded())) weeks left", bundle: b, locale: l) }
    if seconds < 690 * day { return String(localized: "about \(Int((seconds / (30.44 * day)).rounded())) months left", bundle: b, locale: l) }
    return String(localized: "about \(Int((seconds / (365.25 * day)).rounded())) years left", bundle: b, locale: l)
  }

  /// "$172", "$1.24", "$5": cents only where they say something.
  public func money(_ usd: Double) -> String {
    let whole = usd >= 100 || usd == usd.rounded()
    return usd.formatted(.currency(code: "USD").precision(.fractionLength(whole ? 0 : 2)).locale(l))
  }

  public func percent(_ share: Double) -> String { share.formatted(.percent.precision(.fractionLength(0)).locale(l)) }

  /// The cap he chose: "$5 a day", "$40 a month", "20% of your weekly limit".
  public func amount(_ a: MemoryImport.Amount) -> String {
    switch a {
    case .usd(let v, .day): String(localized: "\(money(v)) a day", bundle: b, locale: l)
    case .usd(let v, .month): String(localized: "\(money(v)) a month", bundle: b, locale: l)
    case .share(let s): String(localized: "\(percent(s)) of your weekly limit", bundle: b, locale: l)
    }
  }

  /// What the import used in the cap's window: "$1.24 used today", "7% used this week".
  public func used(_ a: MemoryImport.Amount) -> String {
    switch a {
    case .usd(let v, .day): String(localized: "\(money(v)) used today", bundle: b, locale: l)
    case .usd(let v, .month): String(localized: "\(money(v)) used this month", bundle: b, locale: l)
    case .share(let s): String(localized: "\(percent(s)) used this week", bundle: b, locale: l)
    }
  }

  public func source(_ id: String) -> String { Self.name(id, bundle: b, locale: l) }

  /// A source by its import id: "Telegram", "Gmail", "Recorded meetings" (its one name, HealthWords.name).
  /// An extension's is its description's title (cx-oura: Oura's).
  public static func name(_ id: String, bundle: Bundle = .main, locale: Locale = .current) -> String {
    if let title = Extensions.described(id)?.title, !title.isEmpty { return title }
    return switch id {
    // the built-in sources' one name (HealthWords.name); the import calls the Maps timeline "maps"
    case "telegram", "whatsapp", "gmail", "meetings": HealthWords.name(id, bundle: bundle, locale: locale)
    case "maps": HealthWords.name("location", bundle: bundle, locale: locale)
    // A connector's source (cx-oura, cx-my-weather) without its title at hand: its id, as a name.
    case let c where c.hasPrefix("cx-"):
      name(String(c.dropFirst(3).hasPrefix("my-") ? c.dropFirst(6) : c.dropFirst(3)), bundle: bundle, locale: locale)
    default: id.prefix(1).uppercased() + id.dropFirst()
    }
  }

  public init(status: MemoryImport, now: Date = Date(), locale: Locale = Locale.current, calendar: Calendar = Calendar.current, bundle: Bundle = Bundle.main) {
    self.status = status
    self.now = now
    self.locale = locale
    self.calendar = calendar
    self.bundle = bundle
  }
}

/// Each source's state as the Memory page last read it (MemoryImportFeed's sources list), for the screens that show a
/// source's memory without following the feed themselves: Connections, the Graphs pulse.
public enum MemorySourceStates {
  @MainActor public static var current: MemorySourceList? { MemoryImportFeed.shared.sources }

  /// The service [s] comes from (its Settings ▸ Connections title), when that connection is not connected.
  @MainActor public static func unconnected(_ s: MemorySource) -> String? {
    guard let link = s.connection, let c = MemoryImportFeed.shared.connections?[link.id], ConnectionRow.badge(c).tone != .good else { return nil }
    return link.title
  }

  /// [id]'s history still being read in by the memory import (done of total), when it is.
  @MainActor public static func reading(_ id: String) -> (done: Int, total: Int)? {
    MemoryImportFeed.shared.status?.sources.first { $0.id == id }.flatMap { $0.total > 0 && $0.done < $0.total ? ($0.done, $0.total) : nil }
  }
}

/// The server's answer, kept fresh while the main window is open (the sidebar's Memory badge reads it): fetched at
/// once, then every minute (it is cheap). One for the app, so the badge and the Memory page say the same thing.
@MainActor @Observable
public final class MemoryImportFeed {
  public static let shared = MemoryImportFeed()
  public static let interval: Duration = .seconds(60)

  /// The last answer; nil before it, on a server without the import (404) and after signing in elsewhere.
  public private(set) var status: MemoryImport?
  /// The cap as the owner can change it (feature: memory.page); nil where it is read-only (501, not the owner).
  public private(set) var cap: MemoryCap?
  /// The connections, for the Memory page's sources (their history, the keys they lack); nil on a server without
  /// them, or for an account that is not the owner.
  public private(set) var connections: Connections?
  /// Each source's setup (feature: memory.sources), kept on this Mac with the changes made offline: what Data
  /// health's cards open, at once and offline too. Its list is nil on a server without it (501) or for an account that
  /// is not the owner, where Data health stays read-only.
  public private(set) var sourceCache = MemorySourceCache(url: nil)
  public var sources: MemorySourceList? { sourceCache.list }
  @ObservationIgnored private var account: String?
  /// How fresh the Memory page is (the one indicator). feature: offline.cache
  public let freshness = Freshness()

  /// The status to show, when there is one to show.
  public var shown: MemoryImport? { status?.shown == true ? status : nil }

  /// Fetches now and every minute until the calling view's task is cancelled. [account] tells a new sign-in from the
  /// same one: another account's status is not shown for a moment. [sources]: the account's own source cache, made by
  /// the app with its session (the Mac: in the account's folder, with its own server for life); nil (the iPhone, until
  /// it has its own) keeps them as before, in the one shared file.
  public func follow(_ backend: AccountBackend, account: String, sources: MemorySourceCache? = nil) async {
    // A follow cancelled before it runs (its window closed at once) changes nothing: emptied for another account
    // without reading it, the feed showed nothing until something read it again.
    guard !Task.isCancelled else { return }
    if self.account != account || (sources != nil && sources !== sourceCache) {
      if self.account != account { status = nil; connections = nil; cap = nil; freshness.reset() }
      self.account = account
      if let sources {
        sourceCache = sources
      } else {
        // The demo keeps nothing on disk; a server's sources are kept for its account (a tag of the token, not the token).
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Suslik")
        sourceCache = MemorySourceCache(url: backend is DemoBackend ? nil : dir.appendingPathComponent("memory-sources.json"),
                                        account: Self.tag(account), backend: backend as? SectionsBackend)
      }
    }
    // Read at least once: an account started afresh is read before the follow can end.
    repeat {
      await refresh(backend)
      try? await Task.sleep(for: Self.interval)
    } while !Task.isCancelled
  }

  /// How often the Memory page reads the status while it is open and the app is not in the background.
  public static let liveInterval: Duration = .seconds(5)

  /// The import as it goes (feature: memory.page): the status alone, every few seconds, until the calling view's task
  /// is cancelled (the page closes, or the app goes to the background). The connections, the cap and the sources stay
  /// on the minute's follow.
  public func watch(_ backend: AccountBackend) async {
    while !Task.isCancelled {
      try? await Task.sleep(for: Self.liveInterval)
      guard !Task.isCancelled else { return }
      do { status = try await backend.memoryImport() }
      catch let e as GatewayError where (400..<500).contains(e.status) { status = nil }
      catch {}  // offline for a moment: the last answer stays (the minute's follow says so)
    }
  }

  public func refresh(_ backend: AccountBackend) async {
    freshness.onRetry { [weak self] in await self?.refresh(backend) }
    // What this Mac kept, at once; then the server's (offline: the kept answers stay). feature: offline.cache
    if (backend as? SectionsBackend)?.keepsAnswers == true, status == nil && connections == nil {
      let kept = CacheRead.Log()
      _ = await CacheRead.$mode.withValue(.cacheOnly) { await CacheRead.$log.withValue(kept) { await read(backend) } }
      if let at = kept.keptSince { freshness.showKept(at: at) }
    }
    freshness.began()
    let log = CacheRead.Log()
    let unreachable = await CacheRead.$mode.withValue(.fallBack) { await CacheRead.$log.withValue(log) { await read(backend) } }
    // No answer and nothing kept to fall back on: offline (or the page's problem); else as the reads went.
    if let unreachable, log.failure == nil { freshness.failed(unreachable) } else { freshness.answered(log) }
    // Each source's setup (feature: memory.sources): its own kept copy, refreshed after the page's reads.
    // A feed never followed (a test's, a capture's): its sources from this backend, kept in memory.
    if !sourceCache.hasBackend, let sections = backend as? SectionsBackend { sourceCache = MemorySourceCache(url: nil, backend: sections) }
    await sourceCache.refresh()
  }

  /// Reads the three; a refusal clears its part, no answer keeps the last one. The first "no answer", if any.
  private func read(_ backend: AccountBackend) async -> GatewayError? {
    var unreachable: GatewayError?
    func note(_ e: Error) { if let g = e as? GatewayError, g.isNetwork, unreachable == nil { unreachable = g } }
    do { status = try await backend.memoryImport() }
    catch let e as GatewayError where (400..<500).contains(e.status) { status = nil }
    catch { note(error) }  // offline for a moment: the last answer stays
    do { cap = status == nil ? nil : try await backend.memoryImportCap() }
    catch let e as GatewayError where (400..<600).contains(e.status) && e.status != 502 && e.status != 503 { cap = nil }
    catch { note(error) }
    guard let sections = backend as? SectionsBackend else { return unreachable }
    do { connections = try await sections.connections() }
    catch let e as GatewayError where (400..<600).contains(e.status) && e.status != 502 && e.status != 503 { connections = nil }
    catch { note(error) }
    return unreachable
  }

  /// An account's tag for the kept sources: its token's hash, never the token.
  static func tag(_ account: String) -> String { MemorySourceCache.tag(account) }

  /// The tests' and the captures' own status (and connections).
  public func show(_ s: MemoryImport?, connections c: Connections? = nil, cap k: MemoryCap? = nil, sources l: MemorySourceList? = nil) {
    status = s; if let c { connections = c }; if let k { cap = k }; if let l { sourceCache.show(l) }
  }
}

// feature: connect.google_setup
/// Google is a connection of this server (its owner signed in) and is not connected yet, as the memory import's feed
/// last read the connections: the Data health cards of Gmail, Calendar and Contacts offer the guided setup.
@MainActor public enum GoogleSetupNeed {
  public static var shown: Bool { MemoryImportFeed.shared.connections?["google"].map { $0.state != .connected } ?? false }
}
