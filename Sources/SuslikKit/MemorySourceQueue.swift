import CryptoKit
import Foundation
import Observation

// MARK: offline (the owner: "all apps must be fast and work offline with cache")
//
// Every change and action of a source's sheet is an item here: saved, then sent with an Idempotency-Key that stays the
// same on every retry, online or offline, until the server says what became of it (the design note,
// Revision 2). The gateway keeps each keyed answer for 24 hours (suslik idempotency.js) and the sources keep an
// action's key with its request (sources.js `act`), so a retry never runs it twice. What could have run but is not
// confirmed is never sent again by itself: it is held, with a line that says so, until he chooses again.

/// The owner's open questions (design note, "Owner questions"), each built with the note's default and switched here.
public enum MemorySourceChoices {
  /// Remove while offline: false keeps it online-only (the note's default); true lets it wait like the other changes.
  public static let removeWaitsOffline = false
  /// A setting changed on another device while this one's waited: false holds it and asks (the default); true lets this
  /// Mac's latest choice win.
  public static let latestChoiceWins = false
  /// Signing out with changes not yet sent: false drops them silently, as other offline changes are (the default);
  /// true says how many were not sent on the sign-in screen.
  public static let sayUnsentAtSignOut = false
}

/// A change or an action of a source, from his click until the server says what became of it.
public struct MemorySourcePending: Codable, Equatable, Sendable {
  public enum Kind: String, Codable, Sendable { case memory, since, priority, backup, backupAccount, backupNow = "backup-now", feedNow = "feed-now", remove }
  public enum State: String, Codable, Sendable {
    /// Sent (or to be sent) under its key until the server answers.
    case waiting
    /// A setting not sent, or sent and not confirmed: never sent by itself; choosing it again sends a new one.
    case held
    /// An action that may have run: never asked for again by itself.
    case mayHaveStarted
  }
  /// Why a setting is held: its line.
  public enum Hold: String, Codable, Sendable { case changedElsewhere, notConfirmed }

  public var source: String
  public var kind: Kind
  public var account: String?
  public var on: Bool?
  /// since's day ("" = everything), priority's word.
  public var text: String?
  /// When he clicked.
  public var at: Date
  /// The Idempotency-Key, made at the click and the same on every try. nil: left by a release before keys.
  public var key: String?
  /// A setting's value on the server when he chose (and values it may have from this Mac's own earlier choices): sent
  /// only while the server still has one of them.
  public var was: [String]?
  /// Set before a try that may reach the server, and kept once one may have: the gateway's 24 hours count from the
  /// first arrival. nil: it never reached the server.
  public var reachedAt: Date?
  public var state: State?
  public var hold: Hold?
  /// Remove: the episodes he saw, and `other`'s namespaces.
  public var episodes: Int?
  public var namespaces: [String]?
  /// A newer choice of the same setting came while this one may have reached the server: it is settled first, under its
  /// own key, and never drawn.
  public var replaced: Bool?

  public init(source: String, change: MemorySourceChange, at: Date = Date(), key: String = UUID().uuidString.lowercased()) {
    self.source = source; self.at = at; self.key = key; state = .waiting
    switch change {
    case .memory(let v): kind = .memory; on = v
    case .backupAccount(let label, let v): kind = .backupAccount; account = label; on = v
    case .backup(let v): kind = .backup; on = v
    case .since(let d): kind = .since; text = d ?? ""
    case .priority(let p): kind = .priority; text = p.rawValue
    }
  }

  /// Back Up Now, Feed Now or Remove (with what he saw when he confirmed it).
  public init?(source: String, action: MemorySource.Action, at: Date = Date(), key: String = UUID().uuidString.lowercased(),
               episodes: Int? = nil, namespaces: [String]? = nil) {
    switch action {
    case .backupNow: kind = .backupNow
    case .feedNow: kind = .feedNow
    case .remove:
      kind = .remove; self.episodes = episodes; self.namespaces = namespaces
    }
    self.source = source; self.at = at; self.key = key; state = .waiting
  }

  /// What it sets: a newer item of the same slot replaces it.
  public var slot: String { "\(source):\(kind.rawValue)" + (account.map { ":" + $0 } ?? "") }
  public var current: State { state ?? .held }
  public var isWaiting: Bool { current == .waiting }
  public var isSetting: Bool { change != nil }

  public var change: MemorySourceChange? {
    switch kind {
    case .memory: on.map(MemorySourceChange.memory)
    case .backupAccount: account.flatMap { label in on.map { .backupAccount(label: label, enabled: $0) } }
    case .backup: on.map(MemorySourceChange.backup)
    case .since: .since(text.flatMap { $0.isEmpty ? nil : $0 })
    case .priority: text.flatMap(MemorySource.Priority.init(rawValue:)).map(MemorySourceChange.priority)
    case .backupNow, .feedNow, .remove: nil
    }
  }

  public var action: MemorySource.Action? {
    switch kind {
    case .backupNow: .backupNow
    case .feedNow: .feedNow
    case .remove: .remove
    case .memory, .since, .priority, .backup, .backupAccount: nil
    }
  }

  /// The setting's value as one string, the way `was` keeps it.
  public var value: String? {
    switch kind {
    case .memory, .backup, .backupAccount: on.map { $0 ? "on" : "off" }
    case .since, .priority: text
    case .backupNow, .feedNow, .remove: nil
    }
  }

  /// [kind]'s value on [s] (nil: not offered there, so nothing to compare).
  public static func value(_ kind: Kind, of s: MemorySource, account: String? = nil) -> String? {
    switch kind {
    case .memory: s.memory?.on.map { $0 ? "on" : "off" }
    case .backupAccount: s.backup?.accountChoices?.first { $0.label == account }.map { $0.enabled ? "on" : "off" }
    case .backup: s.backup.map { $0.on ? "on" : "off" }
    case .since: s.memory.map { $0.since ?? "" }
    case .priority: s.memory?.priority?.rawValue
    case .backupNow, .feedNow, .remove: nil
    }
  }

  /// A value as he reads it ("High", "On", "Mar 1, 2019", "Everything").
  public static func words(_ kind: Kind, _ value: String) -> String {
    switch kind {
    case .memory, .backup, .backupAccount: value == "on" ? String(localized: "On") : String(localized: "Off")
    case .since:
      value.isEmpty ? String(localized: "Everything") : When.isoDay(value)
    case .priority:
      switch MemorySource.Priority(rawValue: value) {
      case .high: String(localized: "High")
      case .low: String(localized: "Low")
      default: String(localized: "Normal")
      }
    case .backupNow, .feedNow, .remove: value
    }
  }

  /// The line under its control while it is held or may have started (nil while it waits: the sheet's own words).
  /// [server]: the source as the server last said it.
  public func line(server: MemorySource?) -> String? {
    switch current {
    case .waiting: return nil
    case .mayHaveStarted: return Self.mayHaveStartedLine
    case .held:
      let mine = value.map { Self.words(kind, $0) } ?? ""
      if hold == .changedElsewhere, let s = server, let theirs = Self.value(kind, of: s, account: account) {
        return String(localized: "Changed elsewhere to \(Self.words(kind, theirs)). Your choice, \(mine), wasn't sent. Choose it again to send it.")
      }
      return String(localized: "Not confirmed: \(mine). Choose it again to send it.")
    }
  }

  public static let mayHaveStartedLine = String(localized: "Not confirmed. It may have started. Look at its state before you ask for it again.")
  /// The same beside a "Not confirmed" badge, which says its first words.
  public static let mayHaveStartedDetail = String(localized: "It may have started. Look at its state before you ask for it again.")
}

public extension GatewayError {
  /// The server could not be reached (no network, or its proxy had no answer from it).
  var unreachable: Bool { isNetwork || [502, 503, 504].contains(status) }
}

/// The sources as the server last said them, kept for one account on this Mac (AccountFiles.memorySources; nil url keeps
/// them in memory), so Data health and each sheet open at once, offline too; and the queue of his changes and actions,
/// sent one at a time by this cache only, to its own server only.
@MainActor @Observable
public final class MemorySourceCache {
  /// The last answer, as the server gave it.
  public private(set) var server: MemorySourceList?
  /// When this Mac got it.
  public private(set) var savedAt: Date?
  /// The last try to reach the server failed.
  public private(set) var offline = false
  /// Changes and actions, oldest first: waiting, held, may have started.
  public private(set) var pending: [MemorySourcePending] = []
  /// What the server refused, or what was not sent and is dropped, by source: its words.
  public private(set) var refused: [String: String] = [:]
  @ObservationIgnored private let url: URL?
  /// The account it is for (a tag of its token, never the token): a file of another account's is not read.
  @ObservationIgnored public let account: String
  /// The account's own server: nothing here is ever sent anywhere else.
  @ObservationIgnored private let backend: SectionsBackend?
  @ObservationIgnored private let now: () -> Date
  @ObservationIgnored private var closed = false
  /// The one sender: each flush runs after the one before it ends.
  @ObservationIgnored private var tail: Task<Void, Never>?
  /// A replayed answer or one without the source: read the list again after this flush.
  @ObservationIgnored private var readAgain = false
  /// What waited at this cache's last save that worked (or in the file it opened). Only for what the sheet says.
  private var saved: [MemorySourcePending] = []
  /// Items not sent because the save before their first try failed: the sheet says they are not saved.
  private var blocked: Set<String> = []

  /// An answer this old is said to be ("updated 2 hours ago").
  public static let fresh: TimeInterval = 15 * 60
  /// An item that may have reached the server is sent again under its key only this long after: the gateway keeps an
  /// answer 24 hours from the key's first arrival, an hour is the margin.
  public static let keyLife: TimeInterval = 23 * 3600
  /// An action that never reached the server is dropped this long after he asked (settings still go, however old).
  public static let actionLife: TimeInterval = 24 * 3600
  /// Failures that never left this Mac: a try that ends so did not reach the server.
  public static let neverReached: Set<URLError.Code> = [.notConnectedToInternet, .cannotFindHost, .cannotConnectToHost]

  struct Saved: Codable {
    var account: String
    var savedAt: Date?
    var list: MemorySourceList?
    var pending: [MemorySourcePending]
  }

  /// An account's tag for its kept sources: its token's hash, never the token.
  public static func tag(_ account: String) -> String {
    SHA256.hash(data: Data(account.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
  }

  /// It has a server to send to and read from.
  public var hasBackend: Bool { backend != nil }

  /// [url]: its file (nil: memory only, the demo). [account]: the account's tag. [backend]: its server, for life.
  public init(url: URL?, account: String = "", backend: SectionsBackend? = nil, now: @escaping () -> Date = { Date() }) {
    self.url = url; self.account = account; self.backend = backend; self.now = now
    guard let url, FileManager.default.fileExists(atPath: url.path) else { return }
    guard let d = try? Data(contentsOf: url), let s = try? JSONDecoder().decode(Saved.self, from: d) else {
      Self.moveAside(url)
      return
    }
    guard s.account == account else { return }
    savedAt = s.savedAt; server = s.list
    // Left by a release before keys: it may already have gone, so it is never sent by itself.
    pending = s.pending.map { p in
      guard p.key == nil || p.state == nil else { return p }
      var p = p
      if p.key == nil { p.key = UUID().uuidString.lowercased() }
      p.state = p.isSetting ? .held : .mayHaveStarted
      if p.isSetting { p.hold = .notConfirmed }
      return p
    }
    saved = pending
    if s.pending != pending { save() }
  }

  /// A file that cannot be read goes aside as `<name>.unreadable-<n>` (never over another), and is not read back.
  static func moveAside(_ url: URL) {
    let fm = FileManager.default
    for n in 1...1000 {
      let to = url.deletingLastPathComponent().appendingPathComponent("\(url.lastPathComponent).unreadable-\(n)")
      if fm.fileExists(atPath: to.path) { continue }
      try? fm.moveItem(at: url, to: to)
      return
    }
  }

  /// The file every account shared before this release (Application Support/Suslik/memory-sources.json): moved into
  /// [to] once when it is [account]'s, else removed (no one reads it any more). Never over a file already there.
  public static func adopt(shared: URL, into to: URL, account: String) {
    let fm = FileManager.default
    guard fm.fileExists(atPath: shared.path) else { return }
    let mine = (try? Data(contentsOf: shared)).flatMap { try? JSONDecoder().decode(Saved.self, from: $0) }?.account == account
    if mine, !fm.fileExists(atPath: to.path) {
      try? fm.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
      if (try? fm.moveItem(at: shared, to: to)) != nil { return }
    }
    try? fm.removeItem(at: shared)
  }

  /// Signed out: nothing is saved or sent from now on (its folder is about to go; a save would bring it back).
  public func close() {
    closed = true
  }

  /// What to draw: the server's answer with the changes still on their way (held ones are not: the server's value is
  /// what is set, and their line says so).
  public var list: MemorySourceList? {
    guard var l = server else { return nil }
    for p in pending where p.isWaiting && p.replaced != true {
      guard var s = l[p.source], let c = p.change else { continue }
      s = c.applied(to: s)
      if case .memory(false) = c { s.status = "off"; var st = s.feedState; st.feed = .off; st.on = false; s.given = st }
      l = l.replacing(s)
    }
    return l
  }

  /// Changes can wait here: an account whose server has the sources (not 403 or 501: no list) and a server to send to.
  public var queues: Bool { server != nil && backend != nil && !closed }

  public func pending(_ source: String) -> [MemorySourcePending] { pending.filter { $0.source == source } }
  /// It waits to be sent or confirmed (its control stays as drawn).
  public func isPending(_ source: String, _ kind: MemorySourcePending.Kind, account: String? = nil) -> Bool {
    pending.contains { $0.source == source && $0.kind == kind && $0.account == account && $0.isWaiting && $0.replaced != true }
  }
  /// Held or may have started: what its line says (its control stays enabled: choosing again sends a new one).
  public func unconfirmed(_ source: String, _ kind: MemorySourcePending.Kind, account: String? = nil) -> MemorySourcePending? {
    pending.last { $0.source == source && $0.kind == kind && $0.account == account && !$0.isWaiting && $0.replaced != true }
  }
  /// The line for [kind] of [source] when it is held or may have started.
  public func line(_ source: String, _ kind: MemorySourcePending.Kind, account: String? = nil) -> String? {
    unconfirmed(source, kind, account: account)?.line(server: server?[source])
  }
  /// It waits, but the last save by this cache that worked (or the file it opened) did not have it, or its first try
  /// was not sent because that save failed. Only for what the sheet says.
  public func isUnsaved(_ source: String, _ kind: MemorySourcePending.Kind, account: String? = nil) -> Bool {
    url != nil && pending.contains { $0.source == source && $0.kind == kind && $0.account == account && $0.isWaiting && (!saved.contains($0) || blocked.contains($0.key ?? "")) }
  }
  /// Waiting, not yet confirmed by the server (what signing out drops).
  public var unsent: Int { pending.filter { $0.isWaiting && $0.replaced != true }.count }

  /// Offline, or the answer is older than `fresh`: the sheet says when it is from.
  public func dated(now: Date = Date()) -> Bool {
    offline || savedAt.map { now.timeIntervalSince($0) > Self.fresh } == true
  }

  /// Reads the sources, then sends what waits (checked against what was just read), then reads again if an answer
  /// did not show the source; offline, what is kept stays.
  public func refresh(now at: Date? = nil) async {
    guard backend != nil, !closed else { return }
    await read(at)
    await flush()
    if readAgain { readAgain = false; await read(at) }
  }

  private func read(_ at: Date?) async {
    guard let backend, !closed else { return }
    do {
      server = try await backend.memorySources()
      savedAt = at ?? now()
      offline = false
      settle()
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

  /// Held and may-have-started items the server's word now settles: a held setting whose value the server shows, an
  /// action whose run is this item's own (`actions[kind].key`).
  private func settle() {
    guard let server else { return }
    let before = pending.count
    pending.removeAll { p in
      guard !p.isWaiting, let s = server[p.source] else { return false }
      if p.isSetting { return p.value != nil && MemorySourcePending.value(p.kind, of: s, account: p.account) == p.value }
      return p.action.flatMap { s.actions[$0]?.key } == p.key && p.key != nil
    }
    if pending.count != before { save() }
  }

  /// Keeps [p] and saves it (its key, its `was`): a newer choice of the same setting replaces a waiting one, unless that
  /// one may have reached the server (then it is settled first, under its own key). Nothing is kept for an account
  /// without the sources. → whether it is kept.
  @discardableResult
  public func enqueue(_ p: MemorySourcePending) -> Bool {
    guard server != nil, !closed else { return false }
    var p = p
    if p.key == nil { p.key = UUID().uuidString.lowercased() }
    p.state = .waiting
    p.at = now()
    if p.isSetting, p.was == nil, let s = server?[p.source], let v = MemorySourcePending.value(p.kind, of: s, account: p.account) { p.was = [v] }
    for i in pending.indices.reversed() where pending[i].slot == p.slot && pending[i].replaced != true {
      if pending[i].isWaiting, pending[i].reachedAt != nil {
        pending[i].replaced = true
        // Once it lands the server has its value: the newer one still goes.
        if let v = pending[i].value, p.was?.contains(v) == false { p.was?.append(v) }
      } else {
        pending.remove(at: i)
      }
    }
    pending.append(p)
    save()
    return true
  }

  /// Sends what waits, oldest first, one at a time; stops at the first that has to wait for the server.
  public func flush() async {
    guard backend != nil, !closed else { return }
    let before = tail
    let mine = Task { @MainActor [weak self] in
      await before?.value
      await self?.sendWaiting()
    }
    tail = mine
    await mine.value
  }

  private enum Answer {
    case ok(J, replayed: Bool)
    case unreadable
    case failed(GatewayError)
  }

  private func sendWaiting() async {
    guard let backend else { return }
    var tried = Set<String>()
    while !closed {
      // Looked up again before each send: a replaced or removed item is never sent from an old copy.
      guard let i = pending.firstIndex(where: { $0.isWaiting && !tried.contains($0.key ?? "") }), let key = pending[i].key else { return }
      tried.insert(key)
      let p = pending[i]
      // A newer choice of a slot goes only after the replaced ones before it are settled.
      if pending[..<i].contains(where: { $0.slot == p.slot && $0.isWaiting }) { continue }
      guard let ready = prepare(p) else { continue }
      let firstTry = ready.reachedAt != p.reachedAt
      if firstTry {
        pending[i] = ready
        guard save() else {
          // Not on disk: never sent (a crash would leave the older item in the file, without this try).
          pending[i] = p
          blocked.insert(key)
          return
        }
      }
      let answer = await send(ready, key: key, backend)
      guard !closed else { return }
      if !take(answer, key: key, firstTry: firstTry) { return }
    }
  }

  /// [p] ready to send (its `reachedAt` set for this try), or nil when it is settled here without sending.
  private func prepare(_ p: MemorySourcePending) -> MemorySourcePending? {
    let t = now()
    let theirs = p.isSetting ? server?[p.source].flatMap { MemorySourcePending.value(p.kind, of: $0, account: p.account) } : nil
    // The server shows it: done, sent or not.
    if let theirs, theirs == p.value { done(p); return nil }
    if let reached = p.reachedAt, t.timeIntervalSince(reached) > Self.keyLife {
      // The gateway may have forgotten its key: sending again could run it twice.
      unconfirmed(p, hold: .notConfirmed)
      return nil
    }
    if p.reachedAt == nil, p.action != nil, t.timeIntervalSince(p.at) > Self.actionLife {
      remove(p)
      if p.replaced != true { refused[p.source] = Self.tooOld(p) }
      return nil
    }
    if let theirs {
      if !MemorySourceChoices.latestChoiceWins, let was = p.was, !was.contains(theirs) {
        if p.replaced == true { remove(p) } else { unconfirmed(p, hold: .changedElsewhere) }
        return nil
      }
    }
    var r = p
    if r.reachedAt == nil { r.reachedAt = t }
    return r
  }

  private func send(_ p: MemorySourcePending, key: String, _ backend: SectionsBackend) async -> Answer {
    let seg = GraphQuery.seg(p.source)
    let method: String, path: String, body: [String: Any]
    if let c = p.change {
      (method, path, body) = ("PUT", "api/v1/memory/sources/\(seg)", c.body)
    } else if let a = p.action {
      var b: [String: Any] = [:]
      if let e = p.episodes { b["episodes"] = e }
      if let ns = p.namespaces { b["namespaces"] = ns }
      (method, path, body) = ("POST", "api/v1/memory/sources/\(seg)/\(a.rawValue)", b)
    } else {
      return .failed(GatewayError(status: 400, message: String(localized: "This change could not be read.")))
    }
    let told = Idempotency.Answer()
    do {
      let data = try await Idempotency.$key.withValue(key) {
        try await Idempotency.$answer.withValue(told) { try await backend.sectionsData(method, path, query: [], body: JSONBody.data(body)) }
      }
      guard let o = try? JSONSerialization.jsonObject(with: data) else { return .unreadable }
      return .ok(J(o), replayed: told.replayed)
    } catch let e as GatewayError {
      return .failed(e)
    } catch {
      return .failed(GatewayError(status: 0, message: PlainReason.of(error)))
    }
  }

  /// What became of the item [key] (docs: the design note's table). → false: stop here, the rest waits too.
  private func take(_ answer: Answer, key: String, firstTry: Bool) -> Bool {
    guard let i = pending.firstIndex(where: { $0.key == key }) else { return true }
    let p = pending[i]
    switch answer {
    case .ok(let j, let replayed):
      offline = false
      if replayed {
        // Its source may be a day old: read again instead.
        done(p)
        readAgain = true
        return true
      }
      if p.isSetting {
        guard j["id"].str == p.source else { unconfirmed(p, hold: .notConfirmed); readAgain = true; return true }
        done(p)
        if j["label"].exists { update(MemorySource(j)) } else { readAgain = true }
      } else {
        guard j["request"]["id"].str != nil else { unconfirmed(p, hold: .notConfirmed); readAgain = true; return true }
        done(p)
        if j["source"]["id"].str == p.source { update(MemorySource(j["source"])) } else { readAgain = true }
      }
      return true
    case .unreadable:
      offline = false
      unconfirmed(p, hold: .notConfirmed)
      readAgain = true
      return true
    case .failed(let e):
      if Self.waits(e) {
        offline = e.unreachable
        // It never left this Mac: it did not reach the server, so its 24 hours have not begun.
        let neverReached = e.urlCode.map { Self.neverReached.contains($0) } == true
        // Remove is clicked only with the server there (MemorySourceChoices.removeWaitsOffline): found away at its first
        // try, it is not kept. One that may have reached the server waits, the same key.
        if firstTry, p.kind == .remove, !MemorySourceChoices.removeWaitsOffline, neverReached || [502, 503, 504].contains(e.status) {
          remove(p)
          refused[p.source] = String(localized: "Removing needs a connection to your server.")
          return false
        }
        if firstTry, neverReached {
          pending[i].reachedAt = nil
          save()
        }
        return false
      }
      offline = false
      if (500..<600).contains(e.status) {
        // Nothing is known: it may have been done.
        if p.replaced == true { next(after: p); remove(p) } else { unconfirmed(p, hold: .notConfirmed) }
      } else {
        // Refused (a source that no longer offers it, an action whose switch is off): dropped, its words kept.
        remove(p)
        if p.replaced != true { refused[p.source] = PlainReason.of(e) }
      }
      return true
    }
  }

  /// The answers that mean "try again later, the same key": no answer, signed out for now, too many, the proxy has no
  /// server, the first try of the key still running.
  static func waits(_ e: GatewayError) -> Bool {
    if e.status == 0 || [401, 408, 429, 502, 503, 504].contains(e.status) { return true }
    guard e.status == 409 else { return false }
    return (e.body.flatMap { try? J.parse($0) }?["error"].str ?? e.message) == "idempotency_in_progress"
  }

  static func tooOld(_ p: MemorySourcePending) -> String {
    switch p.kind {
    case .feedNow: String(localized: "Feed Now wasn't sent: it was asked for more than a day ago.")
    case .remove: String(localized: "Remove wasn't sent: it was asked for more than a day ago.")
    default: String(localized: "Back Up Now wasn't sent: it was asked for more than a day ago.")
    }
  }

  /// Confirmed: gone from the queue; a newer choice of its slot may now go, with its value as the server's.
  private func done(_ p: MemorySourcePending) {
    if p.replaced == true { next(after: p) }
    remove(p)
  }

  /// The newer item of [p]'s slot: the server has [p]'s value now (or may have it), as well as what it had (a replayed
  /// answer leaves the kept list as it was).
  private func next(after p: MemorySourcePending) {
    guard let v = p.value, let i = pending.firstIndex(where: { $0.slot == p.slot && $0.key != p.key && $0.replaced != true }) else { return }
    if pending[i].was?.contains(v) == false { pending[i].was?.append(v) }
  }

  private func unconfirmed(_ p: MemorySourcePending, hold: MemorySourcePending.Hold) {
    guard let i = pending.firstIndex(where: { $0.key == p.key }) else { return }
    if p.replaced == true { remove(p); return }
    pending[i].state = p.isSetting ? .held : .mayHaveStarted
    pending[i].hold = p.isSetting ? hold : nil
    save()
  }

  private func remove(_ p: MemorySourcePending) {
    pending.removeAll { $0.key == p.key }
    blocked.remove(p.key ?? "")
    save()
  }

  /// The server's word on one source.
  public func update(_ s: MemorySource) {
    guard !s.id.isEmpty, !closed else { return }
    server = server?.replacing(s)
    offline = false
    settle()
    save()
  }

  public func forgetRefusal(_ source: String) { refused[source] = nil }

  /// The captures' own: [p] as it is (held, may have started), never sent.
  public func keep(_ p: MemorySourcePending) { pending.append(p) }

  /// The tests' and the captures' own answer.
  public func show(_ l: MemorySourceList?, savedAt: Date? = Date(), offline: Bool = false) {
    server = l; self.savedAt = savedAt; self.offline = offline
  }

  /// → whether it is on disk (always true without a file).
  @discardableResult
  private func save() -> Bool {
    guard let url else { return true }
    guard !closed else { return false }
    do {
      try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      let d = try JSONEncoder().encode(Saved(account: account, savedAt: savedAt, list: server, pending: pending))
      try d.write(to: url, options: .atomic)
      saved = pending
      blocked = []
      return true
    } catch {
      return false  // the next save tries again; until then the sheet says what is not saved
    }
  }
}
