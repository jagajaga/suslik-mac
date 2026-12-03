import Foundation

// feature: memory.page
/// How far the server is in feeding his chat history (Telegram, WhatsApp, mail…) into the memory graph with his AI
/// provider: what is left, what it costs, the cap he chose and whether the cap has paused it
/// (GET /api/v1/memory-import; a server without it answers 404 and the app shows nothing).
public struct MemoryImport: Equatable, Sendable {
  /// stalled: work is left, nothing pauses it, and no source sent anything for a day (the server's `stalled_since`).
  public enum State: String, Sendable { case waiting, importing, paused, stalled, done, off }
  public enum AI: String, Sendable { case apiKey = "api-key", subscription }
  public enum Period: String, Sendable { case day, month }
  /// What he chose at setup, or what the import used in the cap's current window.
  public enum Amount: Equatable, Sendable {
    case usd(Double, Period)
    /// A share of the subscription's weekly limit, 0…1.
    case share(Double)
  }
  public enum PauseReason: String, Sendable { case cap, monthlyLimit = "monthly-limit", subscription }

  /// One source's conversation-days (or mail threads).
  public struct Source: Equatable, Sendable, Identifiable {
    public var id: String
    public var total: Int
    public var done: Int
    public init(id: String, total: Int, done: Int) { self.id = id; self.total = total; self.done = done }
  }

  public var state: State
  public var ai: AI?
  public var cap: Amount?
  public var sources: [Source]
  /// Episodes: one conversation-day, or one mail thread.
  public var total: Int
  public var done: Int
  public var left: Int
  /// The time left at the chosen cap; nil while it is not known (a subscription before it has measured its rate): none shows.
  public var secondsLeft: Double?
  /// What is left costs, on an API key; nil on a subscription.
  public var usdLeft: Double?
  public var spent: Amount?
  public var pausedUntil: Date?
  public var pausedReason: PauseReason?
  /// Stalled: when the last episode went in (only in that state).
  public var stalledSince: Date?
  /// When the last episode any source sent went in; nil on an older server or before the first.
  public var lastEpisodeAt: Date?
  /// The next import run; nil while `continuous`.
  public var nextRun: Date?
  /// A feeder goes on round after round while it has history left: there is no next run to wait for.
  public var continuous: Bool
  /// What the feeders send right now; nil on an older server, or while the host's minute job is not running.
  public var live: Live?
  public var updated: Date?

  /// One source the feeders are sending now: its passes running, the episodes this pass started, the day it is on.
  public struct Sending: Equatable, Sendable {
    public var source: String
    public var passes: Int
    public var episodes: Int
    /// "YYYY-MM-DD", the day of the conversation it is on.
    public var day: String?
    public init(source: String, passes: Int = 1, episodes: Int = 0, day: String? = nil) {
      self.source = source; self.passes = passes; self.episodes = episodes; self.day = day
    }
  }

  /// The import as it goes, rewritten by the host every minute (counts and days only, never a chat or a name).
  public struct Live: Equatable, Sendable {
    public var sending: [Sending]
    public var lastEpisodeAt: Date?
    /// Episodes in the last hour.
    public var lastHour: Int
    /// Episodes an hour, averaged over the last day.
    public var dayAverage: Double
    public var updated: Date?
    public init(sending: [Sending] = [], lastEpisodeAt: Date? = nil, lastHour: Int = 0, dayAverage: Double = 0, updated: Date? = nil) {
      self.sending = sending; self.lastEpisodeAt = lastEpisodeAt; self.lastHour = lastHour; self.dayAverage = dayAverage; self.updated = updated
    }
  }

  public init(state: State, ai: AI? = nil, cap: Amount? = nil, sources: [Source] = [], total: Int = 0, done: Int = 0, left: Int? = nil,
              secondsLeft: Double? = nil, usdLeft: Double? = nil, spent: Amount? = nil, pausedUntil: Date? = nil,
              pausedReason: PauseReason? = nil, stalledSince: Date? = nil, lastEpisodeAt: Date? = nil, nextRun: Date? = nil,
              continuous: Bool = false, live: Live? = nil, updated: Date? = nil) {
    self.state = state; self.ai = ai; self.cap = cap; self.sources = sources; self.total = total; self.done = done
    self.left = left ?? max(0, total - done); self.secondsLeft = secondsLeft; self.usdLeft = usdLeft; self.spent = spent
    self.pausedUntil = pausedUntil; self.pausedReason = pausedReason; self.stalledSince = stalledSince
    self.lastEpisodeAt = lastEpisodeAt; self.nextRun = nextRun; self.live = live; self.updated = updated
    self.continuous = continuous && state != .done && state != .off
  }

  /// The last episode that went in, as the newest of the two answers say it.
  public var lastAdded: Date? { [lastEpisodeAt, live?.lastEpisodeAt].compactMap { $0 }.max() }

  /// Whether the import is moving at [now]: importing, and a source is sending or the last episode went in within the
  /// hour. A server that says neither (older than the live view) counts as moving, as it always did. Only then is a
  /// time left shown: a "2 months left" over an import that sends nothing reads as a promise it does not keep.
  public func moving(at now: Date) -> Bool {
    guard state == .importing else { return false }
    if live == nil && lastEpisodeAt == nil { return true }
    if live?.sending.isEmpty == false { return true }
    return lastAdded.map { now.timeIntervalSince($0) < 3600 } ?? false
  }

  /// Whether the app shows it: once a source is connected, or the server is past waiting for one.
  public var shown: Bool { !(state == .waiting && sources.isEmpty) }

  /// done / total, 0…1; nil before the first count.
  public var fraction: Double? {
    guard total > 0 else { return state == .done ? 1 : nil }
    return min(1, max(0, Double(done) / Double(total)))
  }

  /// Read leniently (as the Android app does): a missing or mistyped field is nil. A state this app does not know is an
  /// error, so the caller shows nothing rather than a guess.
  public static func parse(_ d: Data) throws -> MemoryImport {
    let j = try J.parse(d)
    guard let state = j["state"].str.flatMap(State.init(rawValue:)) else {
      throw GatewayError(status: 500, message: "The server's answer could not be read")
    }
    let e = j["episodes"]
    let total = max(0, e["total"].int ?? 0), done = max(0, e["done"].int ?? 0)
    return MemoryImport(
      state: state, ai: j["ai"].str.flatMap(AI.init(rawValue:)), cap: amount(j["cap"]),
      sources: j["sources"].array.compactMap { s in
        s["id"].str.map { Source(id: $0, total: max(0, s["total"].int ?? 0), done: max(0, s["done"].int ?? 0)) }
      },
      total: total, done: done, left: e["left"].int.map { max(0, $0) },
      secondsLeft: j["estimate"]["seconds"].double.flatMap { $0 >= 0 ? $0 : nil },
      usdLeft: j["estimate"]["usd"].double.flatMap { $0 >= 0 ? $0 : nil },
      spent: amount(j["spent"]),
      pausedUntil: j["paused_until"].double.map { Date(timeIntervalSince1970: $0) },
      pausedReason: j["paused_reason"].str.flatMap(PauseReason.init(rawValue:)),
      stalledSince: state == .stalled ? time(j["stalled_since"]) : nil,
      lastEpisodeAt: time(j["last_episode_at"]), nextRun: time(j["next_run"]), continuous: j["continuous"].v as? Bool == true,
      live: live(j["live"]),
      updated: j["updated"].double.map { Date(timeIntervalSince1970: $0) })
  }

  /// A unix time in seconds (a JSON number); anything else (a string, a bool, 0, before 2001) is nil.
  static func time(_ j: J) -> Date? {
    guard j.int != nil, let t = j.double, t.isFinite, t > 1_000_000_000 else { return nil }
    return Date(timeIntervalSince1970: t)
  }

  /// `live`, field by field: a source must be a short lower-case id, counts whole and not negative, a day YYYY-MM-DD.
  static func live(_ j: J) -> Live? {
    guard !j.object.isEmpty else { return nil }
    func count(_ v: J) -> Int { max(0, v.int ?? 0) }  // a JSON number only: J.int reads no strings
    let sending: [Sending] = j["sending"].array.compactMap { e in
      let s = e["source"].string
      guard !s.isEmpty, s.count <= 40, s.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }) else { return nil }
      let day = e["day"].str.flatMap { d in d.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil ? d : nil }
      return Sending(source: s, passes: count(e["passes"]), episodes: count(e["episodes"]), day: day)
    }
    let avg = j["per_hour"]["last_day"].int != nil ? (j["per_hour"]["last_day"].double ?? 0) : 0
    return Live(sending: sending, lastEpisodeAt: time(j["last_episode_at"]), lastHour: count(j["per_hour"]["last_hour"]),
                dayAverage: avg.isFinite ? max(0, avg) : 0, updated: time(j["updated"]))
  }

  static func amount(_ j: J) -> Amount? {
    if let usd = j["usd"].double, usd >= 0 { return .usd(usd, j["period"].str.flatMap(Period.init(rawValue:)) ?? .day) }
    if let share = j["share"].double, share >= 0 { return .share(min(1, share)) }
    return nil
  }
}

// MARK: demo and fixtures

extension MemoryImport {
  /// The states the demo, the looks tests and the screenshots show, as the server writes them.
  public enum Demo: String, CaseIterable, Sendable {
    /// Importing on an API key: the backlog, the time at a $5-a-day cap, the cost of what is left.
    case importingAPIKey = "importing-api-key"
    /// Importing Gmail alone, Telegram's and WhatsApp's history still off: the demo's own state (its connections say
    /// the same; feature: memory.page).
    case importingGmail = "importing-gmail"
    /// Paused by the daily cap until 19:00 (today, or tomorrow once it is past 19:00).
    case pausedByCap = "paused-cap"
    /// On a subscription, before its first hour: no estimate yet.
    case subscriptionUnknownTime = "subscription-unknown-time"
    /// Paused: the subscription's weekly share is used up until a day later this week.
    case pausedSubscription = "paused-subscription"
    /// Paused by the monthly AI limit until the 1st.
    case pausedMonthlyLimit = "paused-monthly-limit"
    /// Importing and moving, as the live view shows it: Telegram sending, the last episode seconds ago, the rate.
    case importingLive = "importing-live"
    /// Importing, but nothing is going in now (the last episode three hours ago): no time left is said.
    case importingIdle = "importing-idle"
    /// Paused: the Claude subscription's weekly limit is used up (before the import's own share of it).
    case pausedSubscriptionWeek = "paused-subscription-week"
    /// Stalled: nothing went in for six days, with work left and nothing pausing it.
    case stalled
    /// Sources connected, the first count not in yet.
    case waiting
    case done
  }

  /// [demo]'s JSON as the server would answer at [now] (pause times are "today 19:00" and so on in [calendar]).
  public static func json(_ demo: Demo, now: Date = Date(), calendar: Calendar = .current) -> Data {
    let t = Int(now.timeIntervalSince1970)
    func at(_ hour: Int, daysAhead: Int = 0) -> Int {
      let day = calendar.date(byAdding: .day, value: daysAhead, to: calendar.startOfDay(for: now)) ?? now
      var d = calendar.date(bySettingHour: hour, minute: 0, second: 0, of: day) ?? day
      // Past that hour today (a capture run in the evening): the same hour tomorrow, so the pause is still ahead.
      if d <= now { d = calendar.date(byAdding: .day, value: 1, to: d) ?? d }
      return Int(d.timeIntervalSince1970)
    }
    // The live view: the last episode a few seconds ago (counting up to 16 s, then another goes in), and the day a
    // pass is on, six days back.
    let tick = t - t % 17
    let pass = 41 + (t / 17) % 30
    let sixDaysAgo = calendar.date(byAdding: .day, value: -6, to: now) ?? now
    let day = String(format: "%04d-%02d-%02d", calendar.component(.year, from: sixDaysAgo), calendar.component(.month, from: sixDaysAgo),
                     calendar.component(.day, from: sixDaysAgo))
    let stalledAt = Int(calendar.date(bySettingHour: 13, minute: 0, second: 0, of: sixDaysAgo)?.timeIntervalSince1970 ?? Double(t))
    func live(_ source: String) -> String {
      #""last_episode_at":\#(tick),"next_run":\#(at(17)),"live":{"sending":[{"source":"\#(source)","passes":3,"episodes":\#(pass),"day":"\#(day)"}],"last_episode_at":\#(tick),"per_hour":{"last_hour":52,"last_day":12.5},"updated":\#(t)}"#
    }
    let sources = #"[{"id":"telegram","total":7400,"done":2100},{"id":"whatsapp","total":2900,"done":800},{"id":"gmail","total":1700,"done":500}]"#
    let s: String = switch demo {
    case .importingAPIKey:
      #"{"state":"importing","ai":"api-key","cap":{"usd":5,"period":"day"},"sources":\#(sources),"episodes":{"total":12000,"done":3400,"left":8600},"estimate":{"seconds":5184000,"usd":172.4},"spent":{"usd":1.24,"period":"day"},"paused_until":null,"paused_reason":null,"updated":\#(t)}"#
    case .importingGmail:
      #"{"state":"importing","ai":"api-key","cap":{"usd":5,"period":"day"},"sources":[{"id":"gmail","total":1700,"done":500}],"episodes":{"total":1700,"done":500,"left":1200},"estimate":{"seconds":777600,"usd":24},"spent":{"usd":1.1,"period":"day"},"paused_until":null,"paused_reason":null,\#(live("gmail")),"updated":\#(t)}"#
    case .importingLive:
      #"{"state":"importing","ai":"api-key","cap":{"usd":5,"period":"day"},"sources":\#(sources),"episodes":{"total":12000,"done":3400,"left":8600},"estimate":{"seconds":5184000,"usd":172.4},"spent":{"usd":1.24,"period":"day"},"paused_until":null,"paused_reason":null,\#(live("telegram")),"updated":\#(t)}"#
    case .importingIdle:
      #"{"state":"importing","ai":"api-key","cap":{"usd":5,"period":"day"},"sources":\#(sources),"episodes":{"total":12000,"done":3400,"left":8600},"estimate":{"seconds":5184000,"usd":172.4},"spent":{"usd":1.24,"period":"day"},"paused_until":null,"paused_reason":null,"last_episode_at":\#(t - 3 * 3600),"next_run":\#(at(17)),"live":{"sending":[],"last_episode_at":\#(t - 3 * 3600),"per_hour":{"last_hour":0,"last_day":9.4},"updated":\#(t)},"updated":\#(t)}"#
    case .stalled:
      #"{"state":"stalled","ai":"api-key","cap":{"usd":5,"period":"day"},"sources":\#(sources),"episodes":{"total":12000,"done":3400,"left":8600},"estimate":{"seconds":null,"usd":172.4},"spent":{"usd":0,"period":"day"},"paused_until":null,"paused_reason":null,"stalled_since":\#(stalledAt),"last_episode_at":\#(stalledAt),"next_run":\#(at(17)),"live":{"sending":[],"last_episode_at":\#(stalledAt),"per_hour":{"last_hour":0,"last_day":0},"updated":\#(t)},"updated":\#(t)}"#
    case .pausedSubscriptionWeek:
      #"{"state":"paused","ai":"subscription","cap":{"share":0.2},"sources":\#(sources),"episodes":{"total":12000,"done":5200,"left":6800},"estimate":{"seconds":2419200,"usd":null},"spent":{"share":0.08},"paused_until":\#(at(19, daysAhead: 4)),"paused_reason":"subscription","next_run":\#(at(19, daysAhead: 4)),"live":null,"updated":\#(t)}"#
    case .pausedByCap:
      #"{"state":"paused","ai":"api-key","cap":{"usd":5,"period":"day"},"sources":\#(sources),"episodes":{"total":12000,"done":3400,"left":8600},"estimate":{"seconds":5184000,"usd":172.4},"spent":{"usd":5,"period":"day"},"paused_until":\#(at(19)),"paused_reason":"cap","updated":\#(t)}"#
    case .subscriptionUnknownTime:
      #"{"state":"importing","ai":"subscription","cap":{"share":0.2},"sources":\#(sources),"episodes":{"total":12000,"done":40,"left":11960},"estimate":{"seconds":null,"usd":null},"spent":{"share":0.01},"paused_until":null,"paused_reason":null,"updated":\#(t)}"#
    case .pausedSubscription:
      #"{"state":"paused","ai":"subscription","cap":{"share":0.2},"sources":\#(sources),"episodes":{"total":12000,"done":5200,"left":6800},"estimate":{"seconds":2419200,"usd":null},"spent":{"share":0.2},"paused_until":\#(at(19, daysAhead: 4)),"paused_reason":"subscription","updated":\#(t)}"#
    case .pausedMonthlyLimit:
      #"{"state":"paused","ai":"api-key","cap":{"usd":40,"period":"month"},"sources":\#(sources),"episodes":{"total":12000,"done":9100,"left":2900},"estimate":{"seconds":1209600,"usd":58},"spent":{"usd":40,"period":"month"},"paused_until":\#(Int(nextMonth(now, calendar).timeIntervalSince1970)),"paused_reason":"monthly-limit","updated":\#(t)}"#
    case .waiting:
      #"{"state":"waiting","ai":"api-key","cap":{"usd":5,"period":"day"},"sources":[{"id":"telegram","total":0,"done":0},{"id":"gmail","total":0,"done":0}],"episodes":{"total":0,"done":0,"left":0},"estimate":{"seconds":null,"usd":null},"spent":null,"paused_until":null,"paused_reason":null,"updated":\#(t)}"#
    case .done:
      #"{"state":"done","ai":"api-key","cap":{"usd":5,"period":"day"},"sources":[{"id":"telegram","total":7400,"done":7400},{"id":"whatsapp","total":2900,"done":2900},{"id":"gmail","total":1700,"done":1700}],"episodes":{"total":12000,"done":12000,"left":0},"estimate":{"seconds":0,"usd":0},"spent":{"usd":0.4,"period":"day"},"paused_until":null,"paused_reason":null,"updated":\#(t)}"#
    }
    return Data(s.utf8)
  }

  /// [demo] parsed, as the app gets it.
  public static func demo(_ demo: Demo, now: Date = Date(), calendar: Calendar = .current) -> MemoryImport {
    try! parse(json(demo, now: now, calendar: calendar))
  }

  static func nextMonth(_ now: Date, _ calendar: Calendar) -> Date {
    let first = calendar.date(from: calendar.dateComponents([.year, .month], from: now)) ?? now
    return calendar.date(byAdding: .month, value: 1, to: first) ?? now
  }
}
