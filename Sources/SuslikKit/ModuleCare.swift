import Foundation

// feature: connect.extensions
/// One of his own modules, as its page shows it (`care` of its row in `GET /api/v1/connect` → `more.connectors[]`,
/// module doctor): each container's processes, memory and CPU now, against its limits and what it used when it
/// started; what was done to it (newest first); and the fixes waiting for his approval. Every field is optional and
/// read leniently: a missing or mistyped value is left out, never a failure, and a row without `care` shows nothing new.
public struct ModuleCare: Hashable, Sendable {
  /// One container's resources now.
  public struct Usage: Hashable, Sendable, Identifiable {
    public var container: String
    public var pids: Int?
    public var pidsLimit: Int?
    public var pidsAtStart: Int?
    public var memMb: Double?
    public var memLimitMb: Double?
    public var memMbAtStart: Double?
    public var cpuPct: Double?
    public var startedAt: TimeInterval?
    public var at: TimeInterval?
    public var id: String { container }

    public init(container: String, pids: Int? = nil, pidsLimit: Int? = nil, pidsAtStart: Int? = nil, memMb: Double? = nil, memLimitMb: Double? = nil,
                memMbAtStart: Double? = nil, cpuPct: Double? = nil, startedAt: TimeInterval? = nil, at: TimeInterval? = nil) {
      self.container = container; self.pids = pids; self.pidsLimit = pidsLimit; self.pidsAtStart = pidsAtStart; self.memMb = memMb
      self.memLimitMb = memLimitMb; self.memMbAtStart = memMbAtStart; self.cpuPct = cpuPct; self.startedAt = startedAt; self.at = at
    }

    init?(_ j: J) {
      guard let c = j["container"].str else { return nil }
      self.init(container: c, pids: ModuleCare.count(j["pids"]), pidsLimit: ModuleCare.count(j["pidsLimit"]), pidsAtStart: ModuleCare.count(j["pidsAtStart"]),
                memMb: ModuleCare.amount(j["memMb"]), memLimitMb: ModuleCare.amount(j["memLimitMb"]), memMbAtStart: ModuleCare.amount(j["memMbAtStart"]),
                cpuPct: ModuleCare.amount(j["cpuPct"]), startedAt: ModuleCare.amount(j["startedAt"]), at: ModuleCare.amount(j["at"]))
    }

    /// Processes near the limit (over 80% of it) or more than three times as many as at the start: a leak.
    public var pidsHigh: Bool {
      guard let p = pids else { return false }
      if let l = pidsLimit, l > 0, Double(p) > 0.8 * Double(l) { return true }
      if let s = pidsAtStart, s > 0, p > 3 * s { return true }
      return false
    }

    /// Memory over 80% of its limit.
    public var memHigh: Bool {
      guard let m = memMb, let l = memLimitMb, l > 0 else { return false }
      return m > 0.8 * l
    }
  }

  /// One thing done to it: restarted, settings changed, rolled back… in the server's words.
  public struct Event: Hashable, Sendable {
    public var at: TimeInterval?
    public var container: String
    public var event: String
    public var why: String
    /// Who did it ("liveness", "owner approved").
    public var by: String

    public init(at: TimeInterval? = nil, container: String = "", event: String, why: String = "", by: String = "") {
      self.at = at; self.container = container; self.event = event; self.why = why; self.by = by
    }

    init?(_ j: J) {
      guard let e = j["event"].str else { return nil }
      self.init(at: ModuleCare.amount(j["at"]), container: j["container"].str ?? "", event: e, why: j["why"].str ?? "", by: j["by"].str ?? "")
    }
  }

  /// A fix the assistant asked for, waiting for his approval in self-administration (its id is the request's).
  public struct Fix: Hashable, Sendable, Identifiable {
    public var id: String
    public var sentence: String
    /// low | high
    public var tier: String
    public var expires: TimeInterval?
    public var high: Bool { tier == "high" }

    public init(id: String, sentence: String, tier: String = "low", expires: TimeInterval? = nil) {
      self.id = id; self.sentence = sentence; self.tier = tier; self.expires = expires
    }

    init?(_ j: J) {
      guard let id = j["id"].str, let s = j["sentence"].str else { return nil }
      self.init(id: id, sentence: s, tier: j["tier"].str ?? "low", expires: ModuleCare.amount(j["expires"]))
    }
  }

  /// The history drawn at most.
  public static let historyShown = 20

  public var usage: [Usage]
  /// Newest first, at most `historyShown`.
  public var history: [Event]
  public var pending: [Fix]

  public init(usage: [Usage] = [], history: [Event] = [], pending: [Fix] = []) {
    self.usage = usage; self.history = Array(history.prefix(Self.historyShown)); self.pending = pending
  }

  init?(_ j: J) {
    guard j.v is [String: Any] else { return nil }
    self.init(usage: j["usage"].array.compactMap(Usage.init), history: j["history"].array.compactMap(Event.init),
              pending: j["pending"].array.compactMap(Fix.init))
  }

  public var isEmpty: Bool { usage.isEmpty && history.isEmpty && pending.isEmpty }

  /// A number, not a switch (JSON's true is a number to Foundation), finite and not below zero.
  static func amount(_ j: J) -> Double? {
    // `is Bool` is true for any NSNumber of 0 or 1, so a switch is told by its CoreFoundation type.
    if let n = j.v as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() { return nil }
    guard let d = j.double, d.isFinite, d >= 0 else { return nil }
    return d
  }

  static func count(_ j: J) -> Int? { amount(j).flatMap { $0 < Double(Int.max) ? Int($0) : nil } }

  /// As the server sends it (the demo server's rows).
  var json: [String: Any] {
    func put(_ o: inout [String: Any], _ k: String, _ v: Any?) { if let v { o[k] = v } }
    return [
      "usage": usage.map { u -> [String: Any] in
        var o: [String: Any] = ["container": u.container]
        put(&o, "pids", u.pids); put(&o, "pidsLimit", u.pidsLimit); put(&o, "pidsAtStart", u.pidsAtStart); put(&o, "memMb", u.memMb)
        put(&o, "memLimitMb", u.memLimitMb); put(&o, "memMbAtStart", u.memMbAtStart); put(&o, "cpuPct", u.cpuPct)
        put(&o, "startedAt", u.startedAt); put(&o, "at", u.at)
        return o
      },
      "history": history.map { e -> [String: Any] in
        var o: [String: Any] = ["event": e.event, "container": e.container, "why": e.why, "by": e.by]
        put(&o, "at", e.at)
        return o
      },
      "pending": pending.map { f -> [String: Any] in
        var o: [String: Any] = ["id": f.id, "sentence": f.sentence, "tier": f.tier]
        put(&o, "expires", f.expires)
        return o
      },
    ]
  }
}
