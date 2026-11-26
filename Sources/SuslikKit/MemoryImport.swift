import Foundation

// feature: memory.import
/// How far the server is in feeding his chat history (Telegram, WhatsApp, mail…) into the memory graph with his AI
/// provider: what is left, what it costs, the cap he chose and whether the cap has paused it
/// (GET /api/v1/memory-import; a server without it answers 404 and the app shows nothing).
public struct MemoryImport: Equatable, Sendable {
  public enum State: String, Sendable { case waiting, importing, paused, done, off }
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
  /// The time left at the chosen cap; nil while it is not known (a subscription before its first hour of importing).
  public var secondsLeft: Double?
  /// What is left costs, on an API key; nil on a subscription.
  public var usdLeft: Double?
  public var spent: Amount?
  public var pausedUntil: Date?
  public var pausedReason: PauseReason?
  public var updated: Date?

  public init(state: State, ai: AI? = nil, cap: Amount? = nil, sources: [Source] = [], total: Int = 0, done: Int = 0, left: Int? = nil,
              secondsLeft: Double? = nil, usdLeft: Double? = nil, spent: Amount? = nil, pausedUntil: Date? = nil,
              pausedReason: PauseReason? = nil, updated: Date? = nil) {
    self.state = state; self.ai = ai; self.cap = cap; self.sources = sources; self.total = total; self.done = done
    self.left = left ?? max(0, total - done); self.secondsLeft = secondsLeft; self.usdLeft = usdLeft; self.spent = spent
    self.pausedUntil = pausedUntil; self.pausedReason = pausedReason; self.updated = updated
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
      updated: j["updated"].double.map { Date(timeIntervalSince1970: $0) })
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
    let sources = #"[{"id":"telegram","total":7400,"done":2100},{"id":"whatsapp","total":2900,"done":800},{"id":"gmail","total":1700,"done":500}]"#
    let s: String = switch demo {
    case .importingAPIKey:
      #"{"state":"importing","ai":"api-key","cap":{"usd":5,"period":"day"},"sources":\#(sources),"episodes":{"total":12000,"done":3400,"left":8600},"estimate":{"seconds":5184000,"usd":172.4},"spent":{"usd":1.24,"period":"day"},"paused_until":null,"paused_reason":null,"updated":\#(t)}"#
    case .importingGmail:
      #"{"state":"importing","ai":"api-key","cap":{"usd":5,"period":"day"},"sources":[{"id":"gmail","total":1700,"done":500}],"episodes":{"total":1700,"done":500,"left":1200},"estimate":{"seconds":777600,"usd":24},"spent":{"usd":1.1,"period":"day"},"paused_until":null,"paused_reason":null,"updated":\#(t)}"#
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
