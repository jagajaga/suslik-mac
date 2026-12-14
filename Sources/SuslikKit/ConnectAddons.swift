import Foundation

/// His add-ons (docs/API.md "Connectors", `Connector.addon` and `AddonSheet`, jagajaga/suslik): small programs the
/// assistant writes in a chat ("back up my Slack texts every night"), which run on his server sealed off from
/// everything but what their description names. A row of `more.connectors` that carries `addon` is one; Settings ▸
/// Connections lists them apart ("Your add-ons"), each with its sheet (pause, resume, roll back, remove: the signed
/// changes his own connectors have, and `addon.rollback`). A proposal of one carries `addon` in its approval sheet:
/// what it reads and writes, what it can reach, and what the server checked (its tests and a trial on invented data)
/// before Approve may be pressed. An older server sends neither: its rows stay where they were.

/// `addon` of a connector: one of his add-ons, as the server words it.
public struct Addon: Hashable, Sendable {
  /// Its last run: what it did, or why it failed.
  public struct Run: Hashable, Sendable {
    public var at: TimeInterval?
    public var ok: Bool
    /// "Saved 1,240 Slack messages from 14 channels."
    public var did: String
    /// Why it failed.
    public var why: String
    public init(at: TimeInterval?, ok: Bool, did: String = "", why: String = "") { self.at = at; self.ok = ok; self.did = did; self.why = why }
    init?(_ j: J) {
      guard j.v is [String: Any] else { return nil }
      self.init(at: j["at"].double, ok: j["ok"].bool ?? false, did: j["did"].string, why: j["why"].string)
    }
  }

  /// "Every day at 03:00", "After the nightly backup": shown as it is.
  public var schedule: String
  /// Plain sentences, one per line: what it reads, what it writes where, what it can reach on the internet, the keys
  /// it holds.
  public var reads: [String]
  public var writes: [String]
  public var reach: [String]
  public var gets: [String]
  /// A reviewed recipe of Suslik's runs it ("backup-copy"), not code of the assistant's.
  public var recipe: String?
  public var lastRun: Run?
  public var lastOk: TimeInterval?
  /// nil: paused, or a recipe that runs after something else.
  public var nextRun: TimeInterval?
  /// The digest of the version before its last update: Roll back is offered with it (`addon.rollback`).
  public var previous: String?
  /// Where its notes are in his vault ("Add-ons/Slack").
  public var folder: String?
  /// How many of its own tests passed before he approved it.
  public var tests: Int?
  /// A recipe's step still to do ("Finish setting up: sign in to Dropbox").
  public var setup: String?

  public init(schedule: String, reads: [String] = [], writes: [String] = [], reach: [String] = [], gets: [String] = [], recipe: String? = nil,
              lastRun: Run? = nil, lastOk: TimeInterval? = nil, nextRun: TimeInterval? = nil, previous: String? = nil, folder: String? = nil,
              tests: Int? = nil, setup: String? = nil) {
    self.schedule = schedule; self.reads = reads; self.writes = writes; self.reach = reach; self.gets = gets; self.recipe = recipe
    self.lastRun = lastRun; self.lastOk = lastOk; self.nextRun = nextRun; self.previous = previous; self.folder = folder; self.tests = tests
    self.setup = setup
  }

  init?(_ j: J) {
    guard j.v is [String: Any] else { return nil }
    let prev = j["previous"]["digest"].string
    self.init(schedule: Self.words(j["scheduleParts"]) ?? j["schedule"].string, reads: j["reads"].strings, writes: j["writes"].strings, reach: j["reach"].strings, gets: j["gets"].strings,
              recipe: j["recipe"].str, lastRun: Run(j["lastRun"]), lastOk: j["lastOk"].double, nextRun: j["nextRun"].double,
              previous: prev.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil ? prev : nil, folder: j["folder"].str,
              tests: j["tests"].int, setup: j["setup"].str)
  }

  /// The schedule in the reader's own zone and clock format (the server's `scheduleParts`), as the next run is said:
  /// "Daily at 3:00 AM", "Every Monday at 8:00 AM", "Every 6 hours"; nil when the server sent no parts (an older one, or
  /// a recipe's "after the backup"), and its own words are shown.
  static func words(_ p: J, calendar: Calendar = .autoupdatingCurrent, locale: Locale = .autoupdatingCurrent) -> String? {
    switch p["kind"].string {
    case "daily":
      guard let at = p["at"].double else { return nil }
      return When.schedule(daily: [at], calendar: calendar, locale: locale)
    case "weekly":
      let order = ["mon", "tue", "wed", "thu", "fri", "sat", "sun"]
      let days = p["days"].strings.compactMap { order.firstIndex(of: $0) }
      guard let at = p["at"].double, !days.isEmpty else { return nil }
      return When.weekly(days: days, at: Date(timeIntervalSince1970: at), calendar: calendar, locale: locale)
    case "every":
      guard let m = p["minutes"].double, m > 0 else { return nil }
      return When.schedule(every: m * 60, calendar: calendar, locale: locale)
    default:
      return nil
    }
  }

  /// When it runs next, as the row's trailing words: "Next 03:00" within a day, "Next Mon 08:00" further off; nil when
  /// it does not say (paused, or a recipe that runs after the backup).
  public static func next(_ at: TimeInterval?, now: Date = Date(), locale: Locale = .autoupdatingCurrent, zone: TimeZone = .autoupdatingCurrent) -> String? {
    guard let at else { return nil }
    return String(localized: "Next \(when(at, now: now, locale: locale, zone: zone))")
  }

  /// "03:00" within a day of [now], else "Mon 08:00", in his locale's way of writing the time.
  public static func when(_ at: TimeInterval, now: Date = Date(), locale: Locale = .autoupdatingCurrent, zone: TimeZone = .autoupdatingCurrent) -> String {
    var calendar = Calendar.autoupdatingCurrent
    calendar.timeZone = zone
    return When.upcoming(Date(timeIntervalSince1970: at), now: now, calendar: calendar, locale: locale)
  }
}

/// `addon` of a proposal's approval sheet: what the add-on would read, write, reach and hold, and what the server
/// checked before Approve may be pressed.
public struct AddonReview: Hashable, Sendable {
  /// The server's check of the assistant's code: its own tests and a trial on invented data, in a sealed sandbox.
  public struct Proof: Hashable, Sendable {
    public enum State: String, Sendable { case checking, passed, failed }
    public struct Trial: Hashable, Sendable {
      public var ok: Bool
      /// "Would send: You ran 21.4 km in 3 runs this week."
      public var did: String
      /// Up to 5 of the files it would write, and how many in all.
      public var files: [String]
      public var count: Int
      public var messages: Int
      public var why: String
      public var message: String
      public init(ok: Bool = false, did: String = "", files: [String] = [], count: Int = 0, messages: Int = 0, why: String = "", message: String = "") {
        self.ok = ok; self.did = did; self.files = files; self.count = count; self.messages = messages; self.why = why; self.message = message
      }
    }
    public var state: State
    public var passed: Int
    public var failed: Int
    public var failure: String
    public var trial: Trial
    public init(state: State, passed: Int = 0, failed: Int = 0, failure: String = "", trial: Trial = Trial()) {
      self.state = state; self.passed = passed; self.failed = failed; self.failure = failure; self.trial = trial
    }
    init?(_ j: J) {
      guard j.v is [String: Any] else { return nil }
      let t = j["tests"], d = j["dryRun"]
      self.init(state: State(rawValue: j["state"].string) ?? .checking, passed: max(0, t["passed"].int ?? 0), failed: max(0, t["failed"].int ?? 0),
                failure: t["failure"].string,
                trial: Trial(ok: d["ok"].bool ?? false, did: d["did"].string, files: Array(d["files"].strings.prefix(5)), count: max(0, d["count"].int ?? 0),
                             messages: max(0, d["messages"].int ?? 0), why: d["why"].string, message: d["message"].string))
    }

    /// Why it failed, in the server's words: the first failing test's, else the trial's.
    public var why: String { failure.isEmpty ? trial.why : failure }
    /// The trial's files beyond the five listed.
    public var moreFiles: Int { max(0, trial.count - trial.files.count) }
  }

  public var when: String
  public var reads: [String]
  public var writes: [String]
  public var reach: [String]
  public var gets: [String]
  /// What it can't do, in one sentence.
  public var cant: String
  public var params: [String]
  /// An update: what it may now do that the installed version may not (shown first).
  public var changes: [String]
  public var recipe: String?
  public var proof: Proof?
  public var code: String?
  public var tests: String?
  /// An update: the installed version's code, to compare.
  public var previousCode: String?
  /// The invented data its tests and trial used, by file name, in name order.
  public var samples: [Sample]
  public struct Sample: Hashable, Sendable {
    public var name: String
    public var text: String
    public init(name: String, text: String) { self.name = name; self.text = text }
  }

  public init(when: String = "", reads: [String] = [], writes: [String] = [], reach: [String] = [], gets: [String] = [], cant: String = "",
              params: [String] = [], changes: [String] = [], recipe: String? = nil, proof: Proof? = nil, code: String? = nil, tests: String? = nil,
              previousCode: String? = nil, samples: [Sample] = []) {
    self.when = when; self.reads = reads; self.writes = writes; self.reach = reach; self.gets = gets; self.cant = cant; self.params = params
    self.changes = changes; self.recipe = recipe; self.proof = proof; self.code = code; self.tests = tests; self.previousCode = previousCode
    self.samples = samples
  }

  init?(_ j: J) {
    guard j.v is [String: Any] else { return nil }
    let samples = j["samples"].object.compactMap { k, v in v.v is String ? Sample(name: k, text: v.string) : nil }.sorted { $0.name < $1.name }
    self.init(when: Addon.words(j["whenParts"]) ?? j["when"].string, reads: j["reads"].strings, writes: j["writes"].strings, reach: j["reach"].strings, gets: j["gets"].strings,
              cant: j["cant"].string, params: j["params"].strings, changes: j["changes"].strings, recipe: j["recipe"].str, proof: Proof(j["proof"]),
              code: j["code"].v as? String, tests: j["tests"].v as? String, previousCode: j["previousCode"].v as? String, samples: samples)
  }

  /// Approve may be pressed: the server's check passed, or a recipe of Suslik's runs it (nothing of the assistant's
  /// to check). While it is checking, or when it failed, the server refuses anyway (409 not_proven).
  public var approvable: Bool { proof.map { $0.state == .passed } ?? (recipe != nil) }

  /// Still being checked: the sheet reads it again until it is not.
  public var checking: Bool { proof?.state == .checking }

  /// An update's code against the installed version's, line by line: "+ " added, "- " removed, "  " the same (the
  /// self-admin diff's colours draw it). nil for a new add-on or one without code.
  public var codeChanges: String? {
    guard let code, let old = previousCode else { return nil }
    return Self.lineDiff(old: old, new: code)
  }

  /// A plain line diff (longest common subsequence): the lines of [old] and [new] in order, each marked.
  public static func lineDiff(old: String, new: String) -> String {
    let a = old.components(separatedBy: "\n"), b = new.components(separatedBy: "\n")
    // Too long to compare line by line here: shown as all removed, then all added.
    guard a.count * b.count <= 4_000_000 else { return (a.map { "- " + $0 } + b.map { "+ " + $0 }).joined(separator: "\n") }
    var lcs = Array(repeating: Array(repeating: 0, count: b.count + 1), count: a.count + 1)
    for i in stride(from: a.count - 1, through: 0, by: -1) {
      for j in stride(from: b.count - 1, through: 0, by: -1) {
        lcs[i][j] = a[i] == b[j] ? lcs[i + 1][j + 1] + 1 : max(lcs[i + 1][j], lcs[i][j + 1])
      }
    }
    var out: [String] = []
    var i = 0, j = 0
    while i < a.count || j < b.count {
      if i < a.count, j < b.count, a[i] == b[j] { out.append("  " + a[i]); i += 1; j += 1 }
      else if j < b.count, i == a.count || lcs[i][j + 1] >= lcs[i + 1][j] { out.append("+ " + b[j]); j += 1 }
      else { out.append("- " + a[i]); i += 1 }
    }
    return out.joined(separator: "\n")
  }
}

public extension MoreConnections {
  /// His add-ons: "Your add-ons" lists these, apart from his connectors ([] from an older server).
  var addons: [MoreConnector] { connectors.filter { $0.addon != nil } }
  /// The proposals of add-ons, listed with them.
  var addonProposals: [ConnectorProposal.Pending] { proposals.filter(\.addon) }
  /// "Your add-ons" is drawn: he has one, or one waits for his approval.
  var hasAddons: Bool { !addons.isEmpty || !addonProposals.isEmpty }
}

public extension MoreConnector {
  /// An add-on's row: its trailing words ("Next 03:00"; a recipe's schedule; nothing while paused).
  func addonTrailing(now: Date = Date(), locale: Locale = .autoupdatingCurrent, zone: TimeZone = .autoupdatingCurrent) -> String? {
    guard let a = addon, !off, state != .off else { return nil }
    if a.recipe != nil { return a.schedule.isEmpty ? nil : a.schedule }
    return Addon.next(a.nextRun, now: now, locale: locale, zone: zone)
  }

  /// An add-on is paused: it is off, or the server says it is.
  var paused: Bool { addon != nil && (off || state == .off) }
}

// MARK: - Its signed changes

public extension ConnectorChanges {
  /// Roll back: the version before its last update again (signed `addon.rollback` with that version's digest); nil
  /// when there is none.
  static func rollback(_ c: MoreConnector) -> SecretChange? {
    guard let prev = c.addon?.previous else { return nil }
    return SecretChange("addon.rollback", ["id": c.id, "digest": prev], reason: String(localized: "roll back the add-on \(c.title)"))
  }

  /// Remove: always keeping the notes it wrote (an add-on puts nothing into memory).
  static func remove(_ c: MoreConnector) -> SecretChange {
    SecretChange("connector.delete", ["id": c.id, "data": "keep"], reason: String(localized: "remove the add-on \(c.title)"))
  }

  /// Resume: as turning his own connector on (signed `connector.on` with what is installed).
  static func resume(_ c: MoreConnector) -> SecretChange {
    SecretChange("connector.on", ["id": c.id, "digest": c.digest], reason: String(localized: "resume the add-on \(c.title)"))
  }
}

public extension ConnectorApproval {
  /// While the server checks an add-on (its tests, its trial), its sheet is read again every [every] seconds, for at
  /// most [limit] seconds; then he sees what it said, or that it is still checking.
  func watchProof(every: Double = 3, limit: Double = 120) async {
    let until = Date().addingTimeInterval(limit)
    while proposal?.addon?.checking == true, Date() < until, !Task.isCancelled {
      try? await Task.sleep(for: .seconds(every))
      if Task.isCancelled { return }
      await load()
    }
  }
}

// MARK: - "Add your add-on" (feature: addons.create_chat)

/// "Add your add-on" under Your Add-ons: POST /api/v1/addons/chat makes a new chat in which Suslik greets him and asks
/// what the add-on should do; the answer is `{chatId}`, and the app opens that chat as it opens any other. The greeting
/// is the server's: the app never writes it.
public enum AddonChat {
  public static let path = "api/v1/addons/chat"

  /// The chat in the answer (`"chatId": "123"` or `123`); nil when the answer names none.
  public static func chatId(_ data: Data) -> Int64? {
    guard let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
    let id: Int64? = switch o["chatId"] {
    case let s as String: Int64(s.trimmingCharacters(in: .whitespaces))
    case let n as NSNumber where CFGetTypeID(n) != CFBooleanGetTypeID(): n.int64Value
    default: nil
    }
    return id.flatMap { $0 > 0 ? $0 : nil }
  }
}

public extension SectionsBackend {
  /// Makes the add-on chat; its id. Throws the server's refusal as it came (the screen says it through PlainReason).
  func createAddonChat() async throws -> Int64 {
    let data = try await sectionsData("POST", AddonChat.path, query: [], body: JSONBody.data([:]))
    guard let id = AddonChat.chatId(data) else {
      throw GatewayError(status: 500, message: String(localized: "The server didn't say which chat it made. Try again."))
    }
    return id
  }
}
