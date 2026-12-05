import Foundation
import Observation

// feature: memory.sources
/// Each data source's setup, as the Memory page's Data health opens it (GET /api/v1/memory/sources, docs/API.md "Memory
/// sources"): feed it into memory or not, from when, its priority; its backup on or not; what it includes (view only);
/// why it is behind and the one fix; its sign-in; removing it from memory. A source shows only what it says it offers:
/// a part that is null is not drawn, a switch that is null is not offered. The numbers are the server's, cached: the app
/// never counts or waits for a count.
public struct MemorySource: Equatable, Sendable, Identifiable, Codable {
  /// graph: fed into the knowledge graph; direct: read by Suslik directly, never fed; other: namespaces of no source.
  public enum Kind: String, Sendable, Codable { case graph, direct, other }
  public enum Priority: String, Sendable, CaseIterable, Codable { case high, normal, low }
  public enum Action: String, Sendable, CaseIterable, Codable, CodingKeyRepresentable { case backupNow = "backup-now", feedNow = "feed-now", remove }

  /// A job's last run.
  public struct Run: Equatable, Sendable, Codable {
    public var at: Date?
    public var ok: Bool
    public var running: Bool
    public var message: String
    /// Why it failed, in the server's plain words (newer servers; `message` otherwise).
    public var reason: String?
    /// While it runs: since when (newer servers).
    public var since: Date?
    public init(at: Date?, ok: Bool = true, running: Bool = false, message: String = "", reason: String? = nil, since: Date? = nil) {
      self.at = at; self.ok = ok; self.running = running; self.message = message; self.reason = reason; self.since = since
    }
    init?(_ j: J) {
      guard j.exists else { return nil }
      self.init(at: j["at"].double.map { Date(timeIntervalSince1970: $0) }, ok: j["ok"].bool ?? true, running: j["running"].bool ?? false,
                message: j["message"].str ?? "", reason: j["reason"].str.flatMap { $0.isEmpty ? nil : $0 },
                since: (j["since"].double ?? j["runningSince"].double).map { Date(timeIntervalSince1970: $0) })
    }
    /// It ran and failed (not one running now).
    public var failed: Bool { !ok && !running }
  }

  public struct Memory: Equatable, Sendable, Codable {
    /// nil: fed by hand, no switch.
    public var on: Bool?
    /// "YYYY-MM-DD": only days from then on are fed; nil: everything.
    public var since: String?
    public var sinceOffered: Bool
    /// nil: not offered.
    public var priority: Priority?
    /// The source of a higher priority it waits for.
    public var waitsFor: String?
    public var schedule: String
    public var lastRun: Run?
    public var canFeedNow: Bool
    public var canRemove: Bool
    public init(on: Bool?, since: String? = nil, sinceOffered: Bool = false, priority: Priority? = nil, waitsFor: String? = nil,
                schedule: String = "", lastRun: Run? = nil, canFeedNow: Bool = false, canRemove: Bool = false) {
      self.on = on; self.since = since; self.sinceOffered = sinceOffered; self.priority = priority; self.waitsFor = waitsFor
      self.schedule = schedule; self.lastRun = lastRun; self.canFeedNow = canFeedNow; self.canRemove = canRemove
    }
    init(_ j: J) {
      self.init(on: j["on"].bool, since: j["since"].str, sinceOffered: j["sinceOffered"].bool ?? false,
                priority: j["priority"].str.flatMap(Priority.init(rawValue:)), waitsFor: j["waitsFor"].str, schedule: j["schedule"].str ?? "",
                lastRun: Run(j["lastRun"]), canFeedNow: j["canFeedNow"].bool ?? false, canRemove: j["canRemove"].bool ?? false)
    }
    /// Something to draw in the Memory part besides removing (Notes, fed by hand, has nothing: its notes say so).
    public var hasSettings: Bool {
      on != nil || sinceOffered || priority != nil || !schedule.isEmpty || lastRun != nil || canFeedNow || waitsFor != nil
    }
  }

  /// WhatsApp: a phone whose Google Drive backup is read.
  public struct Phone: Equatable, Sendable, Identifiable, Codable {
    public var phone: String
    public var backupDate: String?
    public var needsKey: Bool
    public var id: String { phone }
    public init(phone: String, backupDate: String?, needsKey: Bool) { self.phone = phone; self.backupDate = backupDate; self.needsKey = needsKey }
  }

  public struct Backup: Equatable, Sendable, Codable {
    /// backup | sync: the apps' word for it.
    public var word: String
    public var on: Bool
    public var schedule: String
    /// Its schedule as data (`backup.plan`, the shape of `state.schedule`): shown in this device's zone; nil from an
    /// older server, whose `schedule` text is shown without its clock times.
    public var plan: SourceState.Schedule? = nil
    public var lastRun: Run?
    /// The newest backed-up day ("YYYY-MM-DD"), when the job knows it.
    public var newest: String?
    public var canRunNow: Bool
    public var phones: [Phone]
    /// Gmail: the accounts backed up.
    public var accounts: [String]
    public init(word: String = "backup", on: Bool = true, schedule: String = "", lastRun: Run? = nil, newest: String? = nil, canRunNow: Bool = false,
                phones: [Phone] = [], accounts: [String] = []) {
      self.word = word; self.on = on; self.schedule = schedule; self.lastRun = lastRun; self.newest = newest; self.canRunNow = canRunNow
      self.phones = phones; self.accounts = accounts
    }
    init(_ j: J) {
      self.init(word: j["word"].str == "sync" ? "sync" : "backup", on: j["on"].bool ?? true, schedule: j["schedule"].str ?? "",
                lastRun: Run(j["lastRun"]), newest: j["newest"].str, canRunNow: j["canRunNow"].bool ?? false,
                phones: j["phones"].array.compactMap { p in
                  p["phone"].str.map { Phone(phone: $0, backupDate: p["backupDate"].str, needsKey: p["needsKey"].bool ?? false) }
                },
                accounts: j["accounts"].array.compactMap(\.str))
      plan = SourceState.schedule(j["plan"])
    }
    public var isSync: Bool { word == "sync" }
  }

  /// One line of what a source includes: view only.
  public struct Scope: Equatable, Sendable, Identifiable, Codable {
    public struct Count: Equatable, Sendable, Codable { public var reason: String; public var threads: Int }
    public var id: String
    public var label: String
    /// "" for a paragraph (Gmail's filter: its `rule` is the text).
    public var value: String
    public var rule: String?
    public var items: [String]
    /// Gmail's threads left out, by reason.
    public var counts: [Count]
    public init(id: String, label: String, value: String = "", rule: String? = nil, items: [String] = [], counts: [Count] = []) {
      self.id = id; self.label = label; self.value = value; self.rule = rule; self.items = items; self.counts = counts
    }
    init(_ j: J) {
      self.init(id: j["id"].string, label: j["label"].str ?? j["id"].string, value: j["value"].str ?? "", rule: j["rule"].str,
                items: j["items"].array.compactMap(\.str),
                counts: j["counts"].array.compactMap { c in c["reason"].str.map { Count(reason: $0, threads: c["threads"].int ?? 0) } })
    }
    /// The mail filter's own lines (Gmail): what is kept and what is left out, drawn as a part of their own.
    public var isFilter: Bool { id == "filter" || id == "dropped" }
  }

  public struct Behind: Equatable, Sendable, Codable {
    public enum Fix: String, Sendable, Codable { case memoryOn = "memory-on", backupOn = "backup-on", backupNow = "backup-now", feedNow = "feed-now" }
    public var reason: String
    public var text: String
    /// The one fix that helps, and its button's words.
    public var fix: Fix?
    public var fixLabel: String
    public init(reason: String, text: String, fix: Fix? = nil, fixLabel: String = "") {
      self.reason = reason; self.text = text; self.fix = fix; self.fixLabel = fixLabel
    }
    init?(_ j: J) {
      guard let text = j["text"].str else { return nil }
      self.init(reason: j["reason"].string, text: text, fix: j["fix"]["action"].str.flatMap(Fix.init(rawValue:)), fixLabel: j["fix"]["label"].str ?? "")
    }
  }

  /// Its memory state, the one place the apps read it (docs/API.md "Memory sources" State): whether it is switched
  /// on, what is in memory, whether that is current, and when it runs. From an older server without `state`, built
  /// once from the old fields (`fallback`).
  public struct FeedState: Equatable, Sendable, Codable {
    public enum Feed: String, Sendable, Codable { case off, waiting, running, current, behind, failed, upload, onSave = "on_save", direct }
    public struct LastRun: Equatable, Sendable, Codable { public var at: Date; public var ok: Bool; public var reason: String? }
    public var on: Bool?
    public var feed: Feed
    public var why: String?
    public var fix: Behind.Fix?
    public var fixLabel: String
    public var count: Int
    public var unit: String
    public var newest: Date?
    public var oldest: Date?
    public var lastRun: LastRun?
    public var runningSince: Date?
    public var nextRun: Date?
    /// Every so many seconds, or its run times over the next day.
    public var every: TimeInterval?
    public var daily: [Date]
    /// From the server's `state` (false: built here from the old fields).
    public var given: Bool
    public init(on: Bool? = nil, feed: Feed, why: String? = nil, fix: Behind.Fix? = nil, fixLabel: String = "", count: Int = 0, unit: String = "item",
                newest: Date? = nil, oldest: Date? = nil, lastRun: LastRun? = nil, runningSince: Date? = nil, nextRun: Date? = nil,
                every: TimeInterval? = nil, daily: [Date] = [], given: Bool = false) {
      self.on = on; self.feed = feed; self.why = why; self.fix = fix; self.fixLabel = fixLabel; self.count = count; self.unit = unit
      self.newest = newest; self.oldest = oldest; self.lastRun = lastRun; self.runningSince = runningSince; self.nextRun = nextRun
      self.every = every; self.daily = daily; self.given = given
    }
    init?(_ j: J) {
      guard let f = j["feed"].str.flatMap(Feed.init(rawValue:)) else { return nil }
      let date = { (v: J) in v.double.flatMap { $0 > 0 ? Date(timeIntervalSince1970: $0) : nil } }
      self.init(on: j["on"].bool, feed: f, why: j["why"].str.flatMap { $0.isEmpty ? nil : $0 },
                fix: j["fix"]["action"].str.flatMap(Behind.Fix.init(rawValue:)), fixLabel: j["fix"]["label"].str ?? "",
                count: max(0, j["count"].int ?? 0), unit: j["unit"].str ?? "item", newest: date(j["newest"]), oldest: date(j["oldest"]),
                lastRun: date(j["lastRun"]["at"]).map { LastRun(at: $0, ok: j["lastRun"]["ok"].bool ?? true, reason: j["lastRun"]["reason"].str) },
                runningSince: date(j["runningSince"]), nextRun: date(j["nextRun"]),
                every: j["schedule"]["every"].double, daily: j["schedule"]["daily"].array.compactMap { date($0) }, given: true)
    }

    /// The state an older server means by its old fields (`status`, `memory`, `episodes`, `behind`): the one place
    /// they are read for it.
    static func fallback(_ s: MemorySource) -> FeedState {
      var out = FeedState(on: s.memory?.on, feed: .current, count: s.episodes, unit: Self.unit(s.id),
                          newest: SourceDay.date(s.newest), oldest: SourceDay.date(s.oldest),
                          lastRun: s.memory?.lastRun.flatMap { r in r.at.map { LastRun(at: $0, ok: !r.failed, reason: r.failed ? r.message : nil) } },
                          runningSince: s.memory?.lastRun?.running == true ? s.memory?.lastRun?.at : s.actions[.feedNow].flatMap { $0.state == .running ? ($0.started ?? $0.at) : nil })
      func set(_ f: Feed, _ why: String? = nil, _ fix: Behind.Fix? = nil, _ label: String = "") { out.feed = f; out.why = why; out.fix = fix; out.fixLabel = label }
      let b = s.behind
      // Imported once and not updated automatically (the graph's `manual`), but Suslik's own chats, added as written.
      if s.kind == .other { set(.upload) }
      else if s.memory == nil || s.kind == .direct { set(.direct) }
      else if s.memory?.on == nil { set(s.id == "assistant" ? .onSave : .upload) }
      else if s.memory?.on == false || s.status == "off" { set(.off, b?.text, b?.fix, b?.fixLabel ?? "") }
      else if out.runningSince != nil { set(.running) }
      else if s.memory?.lastRun?.failed == true { set(.failed, b?.text, b?.fix, b?.fixLabel ?? "") }
      else if s.episodes == 0 || s.status == "waiting" { set(.waiting, b?.text, b?.fix, b?.fixLabel ?? "") }
      else if s.status == "stale" { set(.behind, b?.text, b?.fix, b?.fixLabel ?? "") }
      return out
    }

    /// Why it is not in memory yet, behind or failed, and the one fix (reason "waiting", "behind" or "failed"); nil when
    /// there is nothing to explain (current, read directly, added as written, or off: its switch says that).
    public var explained: Behind? {
      guard let why, [.waiting, .behind, .failed, .upload].contains(feed) else { return nil }
      return Behind(reason: feed == .upload ? "waiting" : feed.rawValue, text: why, fix: fix, fixLabel: fixLabel)
    }

    /// What one counted thing of [id] is, for an older server that does not say (`state.unit`); an extension's own
    /// unit comes only from the server.
    static func unit(_ id: String) -> String {
      switch id {
      case "telegram", "whatsapp": "conversation"
      case "gmail": "thread"
      case "meetings": "meeting"
      case "notes": "note"
      default: "item"
      }
    }
  }

  /// Its sign-in in Settings ▸ Connections.
  public struct Link: Equatable, Sendable, Codable { public var id: String; public var title: String }

  /// Namespaces of no known source (`other` only).
  public struct Namespace: Equatable, Sendable, Identifiable, Codable {
    public var ns: String
    public var episodes: Int
    public var examples: [String]
    public var detail: String
    public var id: String { ns }
    public init(ns: String, episodes: Int, examples: [String] = [], detail: String = "") {
      self.ns = ns; self.episodes = episodes; self.examples = examples; self.detail = detail
    }
  }

  /// An action asked for and its state on the host (it does it at its next minute).
  public struct Request: Equatable, Sendable, Codable {
    public enum State: String, Sendable, Codable { case queued, running, done, failed }
    public var id: String
    public var state: State
    public var message: String
    /// queued: when he asked; running: as `started`; done or failed: when its job ended.
    public var at: Date?
    /// When its job really began (`since`; a server that follows the job; older ones never say).
    public var started: Date?
    /// What a feed put into memory (`result.count`; 0: nothing new); nil when the server does not know.
    public var added: Int?
    /// What one counted thing is (`result.unit`: "day" for Garmin), for its plural words.
    public var unit: String?
    /// The plain reason: why it failed, or why a feed added nothing.
    public var reason: String?
    /// The server says what a run put in (`result`, even null: it did not say how much), so `message` is not the words.
    public var resultSaid: Bool = false
    /// other's remove: the namespaces it removes.
    public var namespaces: [String]
    /// What it brought ("12 new days", "nothing new"), when the server says it in words.
    public var result: String?
    /// A done whose `result` object came (count may be null: not counted): followed to its end, said by its time.
    public var finished: Bool { resultSaid }
    /// Asked for and not over: queued, running, or reported done with no result yet (an older server's "started").
    public var active: Bool { state == .queued || state == .running || (state == .done && !hasResult) }
    /// It says what it brought: a result object, a count, words, or a message that is not "started".
    public var hasResult: Bool { resultSaid || added != nil || Self.isResultText(result) || Self.isResultText(message) }
    /// An older server's "done": the job was only asked to start (its message is "started"), nothing is known of its end.
    public var onlyStarted: Bool { state == .done && !hasResult && started == nil && reason == nil }
    /// When its job began, as `since` reads it.
    public var since: Date? { started }
    public init(id: String, state: State, message: String = "", at: Date? = nil, started: Date? = nil, added: Int? = nil,
                unit: String? = nil, reason: String? = nil, namespaces: [String] = [], result: String? = nil, resultSaid: Bool = false) {
      self.id = id; self.state = state; self.message = message; self.at = at; self.started = started; self.added = added
      self.unit = unit; self.reason = reason; self.namespaces = namespaces; self.result = result; self.resultSaid = resultSaid
    }

    /// Words that say what a run brought: not empty, and not "started" (an older server's done at the start).
    public static func isResultText(_ s: String?) -> Bool {
      guard let t = s?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !t.isEmpty else { return false }
      return !["started", "started.", "launched", "ok", "done", "failed"].contains(t)
    }

    /// The request as he should read it: an older server's "done · started" is still under way until [run] (the job's
    /// own last run) ends after it, and then has that run's outcome. A done with no result after 30 minutes and no
    /// run to tell is over with its result not known.
    public func outcome(run: Run?, now: Date = Date()) -> Request {
      guard state == .done, !hasResult else { return self }
      if let run, let ended = run.at, let asked = at, ended >= asked.addingTimeInterval(-1), !run.running {
        var r = self
        if run.ok { r.result = run.message.isEmpty ? Request.noCount : run.message }
        else { r.state = .failed; r.reason = run.reason ?? (run.message.isEmpty ? nil : run.message) }
        return r
      }
      if let run, run.running { var r = self; r.state = .running; r.started = run.since ?? at; return r }
      if let asked = at, now.timeIntervalSince(asked) > 30 * 60 { var r = self; r.result = Request.noCount; return r }
      var r = self; r.state = .running; r.started = at
      return r
    }

    /// A finished run whose server did not count what it brought.
    public static let noCount = String(localized: "finished; your server did not say what it brought")
  }

  public var id: String
  public var label: String
  public var kind: Kind
  /// ok | stale | manual | outside | off | waiting (off: its feeding is switched off here; waiting: on, nothing in memory
  /// yet, `behind` says why).
  public var status: String
  public var how: String
  public var episodes: Int
  public var oldest: String?
  public var newest: String?
  public var memory: Memory?
  public var backup: Backup?
  public var scope: [Scope]
  public var behind: Behind?
  public var connection: Link?
  /// A Timeline export he sends (POST /api/v1/uploads): its help.
  public var upload: String?
  public var notes: [String]
  public var namespaces: [Namespace]
  public var actions: [Action: Request]
  /// Its memory state as the server says it; nil from an older server (`feedState` then builds it).
  public var given: FeedState?
  /// What every screen reads of its memory state.
  public var feedState: FeedState { given ?? FeedState.fallback(self) }

  public init(id: String, label: String, kind: Kind = .graph, status: String = "ok", how: String = "", episodes: Int = 0, oldest: String? = nil,
              newest: String? = nil, memory: Memory? = nil, backup: Backup? = nil, scope: [Scope] = [], behind: Behind? = nil,
              connection: Link? = nil, upload: String? = nil, notes: [String] = [], namespaces: [Namespace] = [], actions: [Action: Request] = [:],
              state: FeedState? = nil) {
    self.id = id; self.label = label; self.kind = kind; self.status = status; self.how = how; self.episodes = episodes; self.oldest = oldest
    self.newest = newest; self.memory = memory; self.backup = backup; self.scope = scope; self.behind = behind; self.connection = connection
    self.upload = upload; self.notes = notes; self.namespaces = namespaces; self.actions = actions
    self.given = state
  }

  init(_ j: J) {
    id = j["id"].string
    label = j["label"].str ?? j["id"].string
    kind = j["kind"].str.flatMap(Kind.init(rawValue:)) ?? .graph
    status = j["status"].str ?? "ok"
    how = j["how"].str ?? ""
    episodes = j["episodes"].int ?? 0
    oldest = j["oldest"].str
    newest = j["newest"].str
    memory = j["memory"].exists ? Memory(j["memory"]) : nil
    backup = j["backup"].exists ? Backup(j["backup"]) : nil
    scope = j["scope"].array.map(Scope.init).filter { !$0.id.isEmpty }
    behind = Behind(j["behind"])
    connection = j["connection"]["id"].str.map { Link(id: $0, title: j["connection"]["title"].str ?? $0) }
    upload = j["upload"].exists ? (j["upload"]["help"].str ?? "") : nil
    notes = j["notes"].array.compactMap(\.str)
    namespaces = j["namespaces"].array.compactMap { n in
      n["ns"].str.map { Namespace(ns: $0, episodes: n["episodes"].int ?? 0, examples: n["examples"].array.compactMap(\.str), detail: n["detail"].str ?? "") }
    }
    var actions: [Action: Request] = [:]
    for (k, v) in j["actions"].object {
      guard let a = Action(rawValue: k), let s = v["state"].str.flatMap(Request.State.init(rawValue:)) else { continue }
      let date = { (k: String) in v[k].double.flatMap { $0 > 0 ? Date(timeIntervalSince1970: $0) : nil } }
      let count = (v["result"]["count"].int ?? v["added"].int).flatMap { $0 >= 0 ? $0 : nil }
      var r = Request(id: v["id"].string, state: s, message: v["message"].str ?? "", at: date("at"), started: date("since") ?? date("started"),
                      added: count, unit: v["result"]["unit"].str, reason: v["reason"].str.flatMap { $0.isEmpty ? nil : $0 },
                      namespaces: v["namespaces"].array.compactMap(\.str), result: v["result"].str.flatMap { $0.isEmpty ? nil : $0 })
      r.resultSaid = (v.v as? [String: Any])?["result"] != nil
      actions[a] = r
    }
    self.actions = actions
    given = FeedState(j["state"])
  }

  public static func parse(_ d: Data) throws -> MemorySource { MemorySource(try J.parse(d)) }

  /// [a]'s request as he should read it, with its job's last run (Request.outcome).
  public func outcome(_ a: Action, now: Date = Date()) -> Request? {
    let run = a == .feedNow ? memory?.lastRun : a == .backupNow ? backup?.lastRun : nil
    return actions[a]?.outcome(run: run, now: now)
  }

  // MARK: what it offers

  /// The Memory part is drawn: it is fed into memory and has something to set or say there.
  public var showsMemory: Bool { memory?.hasSettings == true }
  /// "Remove from Memory…": a named source with episodes in memory (the server's canRemove).
  public var offersRemove: Bool { kind != .other && memory?.canRemove == true }
  /// Each namespace of `other` has its own Remove.
  public var removableNamespaces: [Namespace] { kind == .other && memory?.canRemove == true ? namespaces : [] }
  /// The scope's lines, without the mail filter's (drawn as their own part).
  public var included: [Scope] { scope.filter { !$0.isFilter } }
  public var filter: [Scope] { scope.filter(\.isFilter) }

  /// Its notes, said once on its page: a note that says again what its header line (`how`) or a scope rule said goes.
  public var notesShown: [String] {
    let said = [how] + scope.compactMap(\.rule)
    return notes.filter { n in !said.contains { Self.repeats($0, n) } }
  }

  /// A scope row's rule on its page, unless it says again what its header line (`how`) said: the row then lists its items.
  public func rule(_ r: Scope) -> String? {
    guard let rule = r.rule else { return nil }
    return Self.repeats(how, rule) ? nil : rule
  }

  /// Whether `line` says `said` again: the same words (case and punctuation aside), or them as its first clause with a
  /// tail after a comma ("…every few hours, from these folders." after "…every few hours."), never a longer sentence that
  /// only starts the same ("Backed up daily and fed weekly."). The server's how, scope rule and note may each repeat the
  /// source's one sentence (Notes, 5 Dec 2026); the page says it once.
  public static func repeats(_ said: String, _ line: String) -> Bool {
    func words(_ t: Substring) -> String {
      t.lowercased().split { !$0.isLetter && !$0.isNumber }.joined(separator: " ")
    }
    let a = words(Substring(said))
    guard !a.isEmpty else { return false }
    let head = line.split(maxSplits: 1, omittingEmptySubsequences: false) { ",;:.".contains($0) }.first ?? Substring(line)
    return words(Substring(line)) == a || words(head) == a
  }
  /// An action is queued or running: the sheet reads the source again every few seconds until it is over.
  /// Its job is running too (a run he did not start, or one that goes on after the request is over).
  public var busy: Bool {
    Action.allCases.contains { outcome($0)?.active == true } || memory?.lastRun?.running == true || backup?.lastRun?.running == true
  }
  /// The last action asked for (the one the sheet shows the state of).
  public var lastAction: (action: Action, request: Request)? {
    actions.max { ($0.value.at ?? .distantPast, $0.key.rawValue) < ($1.value.at ?? .distantPast, $1.key.rawValue) }.map { ($0.key, $0.value) }
  }
  /// A remove is under way: the rest waits.
  public var removing: Bool { actions[.remove]?.active == true }
}

/// GET /api/v1/memory/sources.
public struct MemorySourceList: Equatable, Sendable, Codable {
  public var sources: [MemorySource]
  /// When the host last wrote what it knows (its scan, every minute).
  public var updated: Date?
  public init(sources: [MemorySource], updated: Date? = nil) { self.sources = sources; self.updated = updated }

  public static func parse(_ d: Data) throws -> MemorySourceList {
    let j = try J.parse(d)
    return MemorySourceList(sources: j["sources"].array.map(MemorySource.init).filter { !$0.id.isEmpty },
                            updated: j["updated"].double.map { Date(timeIntervalSince1970: $0) })
  }

  public subscript(id: String) -> MemorySource? { sources.first { $0.id == id } }

  /// The setup source a Data health source belongs to: its `catalog` when the server names it, else the catalog entry
  /// that gathers it, else by its id (Telegram's chats and groups are Telegram, the graph's email is Gmail).
  public func source(for health: GraphHealth.Source, catalog: [GraphHealth.CatalogEntry] = []) -> MemorySource? {
    if let c = health.catalog, let s = self[c] { return s }
    if let c = catalog.first(where: { $0.graphSources.contains(health.id) }), let s = self[c.id] { return s }
    return self[Self.healthToSource[health.id] ?? health.id]
  }

  static let healthToSource = ["groups": "telegram", "wagroups": "whatsapp", "email": "gmail"]

  /// The list with [s] in its place (after a change or a fresh read of one).
  public func replacing(_ s: MemorySource) -> MemorySourceList {
    var l = self
    if let i = l.sources.firstIndex(where: { $0.id == s.id }) { l.sources[i] = s } else { l.sources.append(s) }
    return l
  }
}

/// A setting changed from the sheet: one key of PUT /api/v1/memory/sources/:id.
public enum MemorySourceChange: Equatable, Sendable {
  case memory(Bool), since(String?), priority(MemorySource.Priority), backup(Bool)

  public var body: [String: Any] {
    switch self {
    case .memory(let on): ["memory": on]
    case .since(let d): ["since": d.map { $0 as Any } ?? NSNull()]
    case .priority(let p): ["priority": p.rawValue]
    case .backup(let on): ["backup": on]
    }
  }

  /// [s] as it will be once the server has it (drawn at once; the server's answer replaces it).
  public func applied(to s: MemorySource) -> MemorySource {
    var s = s
    switch self {
    case .memory(let on):
      s.memory?.on = on
      // The state as it will be: off at once; on, waiting for the server's next word on how it feeds.
      var st = s.feedState
      st.on = on
      if !on { st.feed = .off } else if st.feed == .off { st.feed = st.count > 0 ? .current : .waiting }
      s.given = st
    case .since(let d): s.memory?.since = d
    case .priority(let p): s.memory?.priority = p
    case .backup(let on): s.backup?.on = on
    }
    return s
  }
}

/// "YYYY-MM-DD" ↔ a day in his calendar (the server's days are calendar days, not instants).
public enum SourceDay {
  public static func date(_ s: String?, calendar: Calendar = .current) -> Date? {
    guard let s else { return nil }
    let p = s.prefix(10).split(separator: "-").compactMap { Int($0) }
    guard p.count == 3 else { return nil }
    return calendar.date(from: DateComponents(year: p[0], month: p[1], day: p[2]))
  }

  public static func string(_ d: Date, calendar: Calendar = .current) -> String {
    let c = calendar.dateComponents([.year, .month, .day], from: d)
    return String(format: "%04d-%02d-%02d", c.year ?? 1970, c.month ?? 1, c.day ?? 1)
  }
}

public extension SectionsBackend {
  /// GET /api/v1/memory/sources: nil where the server has none (501), or for an account that is not the owner (403):
  /// Data health then stays as it was, read-only.
  func memorySources() async throws -> MemorySourceList? {
    do { return try MemorySourceList.parse(try await sectionsData("GET", "api/v1/memory/sources", query: [], body: nil)) }
    catch let e as GatewayError where [403, 404, 501].contains(e.status) { return nil }
  }

  func memorySource(_ id: String) async throws -> MemorySource {
    try MemorySource.parse(try await sectionsData("GET", "api/v1/memory/sources/\(GraphQuery.seg(id))", query: [], body: nil))
  }

  func setMemorySource(_ id: String, _ change: MemorySourceChange) async throws -> MemorySource {
    try MemorySource.parse(try await sectionsData("PUT", "api/v1/memory/sources/\(GraphQuery.seg(id))", query: [], body: JSONBody.data(change.body)))
  }

  /// POST …/backup-now, feed-now or remove (with the episodes he saw, and for `other` the namespaces): the source as it
  /// is now, with the request queued.
  func memorySourceAction(_ id: String, _ action: MemorySource.Action, episodes: Int? = nil, namespaces: [String]? = nil) async throws -> MemorySource {
    var body: [String: Any] = [:]
    if let episodes { body["episodes"] = episodes }
    if let namespaces { body["namespaces"] = namespaces }
    let j = try J.parse(try await sectionsData("POST", "api/v1/memory/sources/\(GraphQuery.seg(id))/\(action.rawValue)", query: [], body: JSONBody.data(body)))
    return MemorySource(j["source"])
  }
}

// MARK: offline (the owner: "all apps must be fast and work offline with cache")

/// A change or an action made while the server could not be reached: sent when it can be, newest per setting.
public struct MemorySourcePending: Codable, Equatable, Sendable {
  public enum Kind: String, Codable, Sendable { case memory, since, priority, backup, backupNow = "backup-now", feedNow = "feed-now" }
  public var source: String
  public var kind: Kind
  public var on: Bool?
  /// since's day ("" = everything), priority's word.
  public var text: String?
  public var at: Date

  public init(source: String, change: MemorySourceChange, at: Date = Date()) {
    self.source = source; self.at = at
    switch change {
    case .memory(let v): kind = .memory; on = v
    case .backup(let v): kind = .backup; on = v
    case .since(let d): kind = .since; text = d ?? ""
    case .priority(let p): kind = .priority; text = p.rawValue
    }
  }

  /// Back Up Now or Feed Now (never Remove: it needs the server there and then).
  public init?(source: String, action: MemorySource.Action, at: Date = Date()) {
    switch action {
    case .backupNow: kind = .backupNow
    case .feedNow: kind = .feedNow
    case .remove: return nil
    }
    self.source = source; self.at = at
  }

  public var key: String { "\(source):\(kind.rawValue)" }

  public var change: MemorySourceChange? {
    switch kind {
    case .memory: on.map(MemorySourceChange.memory)
    case .backup: on.map(MemorySourceChange.backup)
    case .since: .since(text.flatMap { $0.isEmpty ? nil : $0 })
    case .priority: text.flatMap(MemorySource.Priority.init(rawValue:)).map(MemorySourceChange.priority)
    case .backupNow, .feedNow: nil
    }
  }

  public var action: MemorySource.Action? { kind == .backupNow ? .backupNow : kind == .feedNow ? .feedNow : nil }
}

public extension GatewayError {
  /// The server could not be reached (no network, or its proxy had no answer from it): what is asked is kept for later.
  var unreachable: Bool { isNetwork || [502, 503, 504].contains(status) }
}

/// The sources as the server last said them, kept on this Mac (Application Support/Suslik/memory-sources.json; nil url
/// keeps them in memory), so Data health and each sheet open at once, offline too; and the changes made while the server
/// could not be reached, drawn as made and sent once it can be.
@MainActor @Observable
public final class MemorySourceCache {
  /// The last answer, as the server gave it.
  public private(set) var server: MemorySourceList?
  /// When this Mac got it.
  public private(set) var savedAt: Date?
  /// The last try to reach the server failed.
  public private(set) var offline = false
  /// Waiting to be sent, oldest first.
  public private(set) var pending: [MemorySourcePending] = []
  /// A queued change the server refused once it got it, by source: its words.
  public private(set) var refused: [String: String] = [:]
  @ObservationIgnored private let url: URL?
  @ObservationIgnored private var account: String?
  @ObservationIgnored private var flushing = false
  /// What waited at this cache's last save that worked (or in the file it opened). Only for what the sheet says.
  private var saved: [MemorySourcePending] = []

  /// An answer this old is said to be ("updated 2 hours ago").
  public static let fresh: TimeInterval = 15 * 60

  struct Saved: Codable {
    var account: String
    var savedAt: Date?
    var list: MemorySourceList?
    var pending: [MemorySourcePending]
  }

  public init(url: URL?) {
    self.url = url
    if let url, let d = try? Data(contentsOf: url), let saved = try? JSONDecoder().decode(Saved.self, from: d) {
      account = saved.account; savedAt = saved.savedAt; server = saved.list; pending = saved.pending
      self.saved = saved.pending
    }
  }

  /// The account it is for (a tag, not the token): another one's sources and changes are dropped.
  public func use(account: String) {
    guard account != self.account else { return }
    if self.account != nil { server = nil; savedAt = nil; pending = []; refused = [:]; offline = false }
    self.account = account
    save()
  }

  /// What to draw: the server's answer with the changes still on their way.
  public var list: MemorySourceList? {
    guard var l = server else { return nil }
    for p in pending {
      guard var s = l[p.source] else { continue }
      if let c = p.change {
        s = c.applied(to: s)
        if case .memory(false) = c { s.status = "off"; var st = s.feedState; st.feed = .off; st.on = false; s.given = st }
      }
      l = l.replacing(s)
    }
    return l
  }

  public func pending(_ source: String) -> [MemorySourcePending] { pending.filter { $0.source == source } }
  public func isPending(_ source: String, _ kind: MemorySourcePending.Kind) -> Bool { pending.contains { $0.source == source && $0.kind == kind } }
  /// It waits, but the last save by this cache that worked (or the file it opened) did not have it. Only for what the
  /// sheet says.
  public func isUnsaved(_ source: String, _ kind: MemorySourcePending.Kind) -> Bool {
    url != nil && pending.contains { $0.source == source && $0.kind == kind && !saved.contains($0) }
  }

  /// Offline, or the answer is older than `fresh`: the sheet says when it is from.
  public func dated(now: Date = Date()) -> Bool {
    offline || savedAt.map { now.timeIntervalSince($0) > Self.fresh } == true
  }

  /// Sends what waits, then reads the sources again; offline, what is kept stays.
  public func refresh(_ backend: SectionsBackend, now: Date = Date()) async {
    await flush(backend)
    do {
      server = try await backend.memorySources()
      savedAt = now
      offline = false
      save()
    } catch let e as GatewayError where e.unreachable {
      offline = true
    } catch let e as GatewayError where (400..<600).contains(e.status) {
      offline = false
      server = nil
      save()
    } catch {
      offline = true
    }
  }

  /// Sends the changes and actions made offline, oldest first; stops at the first the server cannot be reached for.
  public func flush(_ backend: SectionsBackend) async {
    guard !flushing, !pending.isEmpty else { return }
    flushing = true
    defer { flushing = false }
    for p in pending {
      do {
        let s: MemorySource
        if let c = p.change { s = try await backend.setMemorySource(p.source, c) }
        else if let a = p.action { s = try await backend.memorySourceAction(p.source, a) }
        else { drop(p); continue }
        drop(p)
        update(s)
        offline = false
      } catch let e as GatewayError where e.unreachable {
        offline = true
        return
      } catch {
        // Refused (a source that no longer offers it, an action whose switch is off): dropped, its words kept.
        drop(p)
        refused[p.source] = PlainReason.of(error)
      }
    }
  }

  /// Keeps [p] to send later (a newer one of the same setting replaces it).
  public func enqueue(_ p: MemorySourcePending) {
    pending.removeAll { $0.key == p.key }
    pending.append(p)
    offline = true
    save()
  }

  /// The server's word on one source.
  public func update(_ s: MemorySource) {
    guard !s.id.isEmpty else { return }
    server = server?.replacing(s)
    offline = false
    save()
  }

  public func forgetRefusal(_ source: String) { refused[source] = nil }

  /// The tests' and the captures' own answer.
  public func show(_ l: MemorySourceList?, savedAt: Date? = Date(), offline: Bool = false) {
    server = l; self.savedAt = savedAt; self.offline = offline
  }

  private func drop(_ p: MemorySourcePending) {
    pending.removeAll { $0.key == p.key && $0.at == p.at }
    save()
  }

  private func save() {
    guard let url, let account else { return }
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    if let d = try? JSONEncoder().encode(Saved(account: account, savedAt: savedAt, list: server, pending: pending)) {
      do {
        try d.write(to: url, options: .atomic)
        saved = pending
      } catch {}  // the next save tries again; until then the sheet says what is not saved
    }
  }
}

/// One source's sheet: the source as last read, a change sent at once (drawn before the answer, put back if the server
/// refuses it; kept and sent later when the server cannot be reached), the actions, and reading it again every few
/// seconds while an action is queued or running.
@MainActor @Observable
public final class MemorySourceEditor {
  public private(set) var source: MemorySource
  /// The server's words when a change or an action failed.
  public private(set) var failure: String?
  /// A change or an action on its way.
  public private(set) var sending = false
  @ObservationIgnored let backend: SectionsBackend
  /// The kept answer and the changes waiting for the server (nil: none kept, a change offline fails).
  public let cache: MemorySourceCache?
  /// How often a busy source is read again, and changes made offline are tried again.
  @ObservationIgnored var interval: Duration = .seconds(3)

  public init(source: MemorySource, backend: SectionsBackend, cache: MemorySourceCache? = nil) {
    self.source = source; self.backend = backend; self.cache = cache
  }

  /// The server could not be reached the last time it was tried.
  public var offline: Bool { cache?.offline ?? false }
  public func isPending(_ k: MemorySourcePending.Kind) -> Bool { cache?.isPending(source.id, k) ?? false }
  public func isUnsaved(_ k: MemorySourcePending.Kind) -> Bool { cache?.isUnsaved(source.id, k) ?? false }

  public func set(_ change: MemorySourceChange) async {
    let before = source
    source = change.applied(to: source)
    sending = true
    defer { sending = false }
    do { take(try await backend.setMemorySource(source.id, change)) }
    catch let e as GatewayError where e.unreachable && cache != nil {
      // Kept, drawn as made, sent once the server answers again.
      cache?.enqueue(MemorySourcePending(source: source.id, change: change))
      failure = nil
    } catch { source = before; failure = Self.words(error) }
  }

  /// The fix of "why it's behind": a switch turned on or an action asked for.
  public func fix(_ f: MemorySource.Behind.Fix) async {
    switch f {
    case .memoryOn: await set(.memory(true))
    case .backupOn: await set(.backup(true))
    case .backupNow: await act(.backupNow)
    case .feedNow: await act(.feedNow)
    }
  }

  public func act(_ a: MemorySource.Action, namespaces: [String]? = nil) async {
    if a == .remove, offline {
      failure = String(localized: "Removing needs a connection to your server.")
      return
    }
    sending = true
    defer { sending = false }
    let episodes = namespaces.map { ns in source.namespaces.filter { ns.contains($0.ns) }.reduce(0) { $0 + $1.episodes } } ?? source.episodes
    do { take(try await backend.memorySourceAction(source.id, a, episodes: a == .remove ? episodes : nil, namespaces: namespaces)) }
    catch let e as GatewayError where e.unreachable {
      if let cache, let p = MemorySourcePending(source: source.id, action: a) { cache.enqueue(p); failure = nil }
      else { failure = a == .remove ? String(localized: "Removing needs a connection to your server.") : Self.words(e) }
    } catch { failure = Self.words(error) }
  }

  public func reload() async {
    do { take(try await backend.memorySource(source.id)) }
    catch {}  // offline: the kept answer stays
  }

  /// Every few seconds until the sheet goes: what waits is sent, a busy source is read again, and the kept answer (a
  /// change sent by the page meanwhile) is drawn.
  public func follow() async {
    while !Task.isCancelled {
      try? await Task.sleep(for: interval)
      if Task.isCancelled { return }
      if let cache, !cache.pending(source.id).isEmpty || cache.offline {
        await cache.flush(backend)
        if cache.offline, cache.pending.isEmpty { await reload() }
        if let r = cache.refused[source.id] { failure = r; cache.forgetRefusal(source.id) }
        if let s = cache.list?[source.id] { source = s }
      }
      if source.busy { await reload() }
    }
  }

  public func dismissFailure() { failure = nil }

  private func take(_ s: MemorySource) {
    guard !s.id.isEmpty else { return }
    cache?.update(s)
    source = cache?.list?[s.id] ?? s
    failure = nil
  }

  static func words(_ e: Error) -> String { PlainReason.of(e) }
}
