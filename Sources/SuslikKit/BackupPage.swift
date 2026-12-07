import Foundation

// feature: settings.backups
/// Settings ▸ Backups, worked out from the server's `BackupSummary` and nothing else (the gateway's docs/API.md
/// "BackupSummary"; the design's "Revision 3: build spec", whose words these are, the same as the Android app's): the
/// banner, the status lines, where backups go, Back up now and the backup key. Pure: the page draws what this says,
/// and the tests read every state from invented summaries.
public struct BackupPage: Equatable, Sendable {
  public enum Tone: Sendable { case good, warn, bad, quiet }

  /// What the banner says, first that applies: the server's `problem`, then the key, then the second copy, then fine.
  public enum BannerKind: String, Sendable, CaseIterable {
    case notSetUp, failed, restoreFailed, notVerified, outOfDate, unknown, keyNotConfirmed, mirrorRefused, mirrorUnchecked, working
  }

  public struct Banner: Equatable, Sendable {
    public var kind: BannerKind
    /// The page's sentence.
    public var text: String
    /// The Settings row's few words.
    public var short: String
    public var tone: Tone
  }

  /// One line of the page: what it is, its value, and a second line under it when there is one.
  public struct Line: Equatable, Sendable {
    public var title: String
    public var value: String
    public var detail: String?
    public var tone: Tone
    public init(title: String, value: String, detail: String? = nil, tone: Tone = .quiet) {
      self.title = title; self.value = value; self.detail = detail; self.tone = tone
    }
  }

  /// Back up now, when the server offers it.
  public struct BackUpNow: Equatable, Sendable {
    public var enabled: Bool
    /// Why it cannot be pressed now (a button that cannot be pressed says why); nil when it can.
    public var why: String?
    public var footnote: String
  }

  /// The backup key's part.
  public struct Key: Equatable, Sendable {
    public var status: String
    public var tone: Tone
    /// Why the key can't be shown now (`keyProblem`).
    public var problem: String?
    /// The button's title; nil when the key can't be shown here.
    public var button: String?
  }

  public var banner: Banner
  public var lastBackup: Line
  /// The "Running" row while a backup or its restore test runs: "Since 14:02".
  public var running: Line?
  public var restoreTest: Line
  /// "Proven restorable: the backup of …" when a restore test proved one.
  public var proven: String?
  /// The "Where backups go" row: the place itself (its title is the section's). nil: the server does not say (older).
  public var destination: Line?
  /// "Change where backups go", or "Set up backups" when there is no place yet; nil: the server can't change it.
  public var changeDestination: String?
  public var mainCopy: Line
  public var secondCopy: Line
  /// nil: not offered (an older server, the old layout, or no place to back up to).
  public var backUpNow: BackUpNow?
  /// nil: not offered (an older server or the old layout).
  public var key: Key?
  /// The Copies section, one row per copy of the backup (his add-ons); nil from an older server: no section, and the
  /// second copy is the line above.
  public var copies: [CopyRow]?
  /// "Add a copy" and its places; nil when it is not offered (four copies, or an older server).
  public var addCopy: [CopyKind]?

  public init(_ s: Extensions.BackupSummary, now: Date = Date(), calendar: Calendar = .autoupdatingCurrent, locale: Locale = .autoupdatingCurrent) {
    func at(_ t: TimeInterval) -> String { When.withAge(Date(timeIntervalSince1970: t), now: now, calendar: calendar, locale: locale) }
    banner = Self.banner(s)

    if let l = s.last {
      let result = s.lastResult ?? (l.ok ? .ok : .failed)
      lastBackup = Line(title: String(localized: "Last backup"), value: at(l.at), detail: Self.words(result), tone: result == .ok ? .good : result == .partial ? .warn : .bad)
    } else {
      lastBackup = Line(title: String(localized: "Last backup"), value: String(localized: "No backup yet"))
    }
    running = s.running.map { r in
      Line(title: String(localized: "Running"),
           value: r.since.map { String(localized: "Since \(When.clock(Date(timeIntervalSince1970: $0), now: now, calendar: calendar, locale: locale))") }
             ?? String(localized: "Now"))
    }
    restoreTest = Self.restore(s.restore, at: at)
    proven = s.verified.map { v in
      let snap = v.snapshotAt.flatMap(When.instant) ?? Date(timeIntervalSince1970: v.at)
      return String(localized: "Proven restorable: the backup of \(When.moment(snap, now: now, calendar: calendar, locale: locale)).")
    }
    mainCopy = Line(title: String(localized: "Main copy"), value: s.offServer ? String(localized: "Off this server") : String(localized: "Not set up"),
                    tone: s.offServer ? .good : .warn)
    secondCopy = Self.second(s.mirror, at: at)
    destination = s.sendsDestination ? Self.place(s.destination) : nil
    changeDestination = s.canChangeDestination
      ? (s.destination == nil ? String(localized: "Set up backups") : String(localized: "Change where backups go")) : nil

    backUpNow = s.hasPage && s.canBackUpNow ? Self.backUpNow(s, now: now, calendar: calendar, locale: locale) : nil
    key = Self.key(s, calendar: calendar, locale: locale)
    copies = s.copies.map { cs in cs.map { CopyRow(id: $0.id, line: Self.copyLine($0, now: now, calendar: calendar, locale: locale)) } }
    addCopy = s.copies != nil && s.canAddCopy && !s.copyKinds.isEmpty ? s.copyKinds : nil
  }

  // MARK: the banner

  public static func banner(_ s: Extensions.BackupSummary) -> Banner {
    func b(_ k: BannerKind, _ text: String, _ short: String, _ tone: Tone) -> Banner { Banner(kind: k, text: text, short: short, tone: tone) }
    if let p = s.problem {
      switch p {
      case .notSetUp: return b(.notSetUp, String(localized: "Backups aren't set up on this server."), String(localized: "Not set up"), .bad)
      case .failed: return b(.failed, String(localized: "The last backup failed."), String(localized: "Last backup failed"), .bad)
      case .restoreFailed: return b(.restoreFailed, String(localized: "The last restore test failed, so the backup may not restore."),
                                    String(localized: "Restore test failed"), .bad)
      case .notVerified: return b(.notVerified, String(localized: "No backup has been proven to restore yet."), String(localized: "Not proven yet"), .warn)
      case .outOfDate: return b(.outOfDate, String(localized: "No backup has been proven to restore in the last 3 days."), String(localized: "Out of date"), .warn)
      case .unknown: return b(.unknown, String(localized: "Suslik can't check the backups right now."), String(localized: "Can't check"), .warn)
      }
    }
    if keyNotConfirmed(s) {
      return b(.keyNotConfirmed, String(localized: "Backup key not confirmed. Without it, backups can't be restored."), String(localized: "Key not confirmed"), .warn)
    }
    switch s.mirror?.state {
    case .refused?: return b(.mirrorRefused, String(localized: "The second copy isn't being made."), String(localized: "Second copy refused"), .warn)
    case .unchecked?: return b(.mirrorUnchecked, String(localized: "Suslik couldn't check the second copy."), String(localized: "Second copy not checked"), .warn)
    default: return b(.working, String(localized: "Backups are working."), String(localized: "Working"), .good)
    }
  }

  /// The key can be confirmed here, or can't be read now, and the key in use is not confirmed.
  static func keyNotConfirmed(_ s: Extensions.BackupSummary) -> Bool {
    s.hasPage && (s.canConfirmKey || s.keyProblem != nil) && !s.keyConfirmed
  }

  // MARK: the lines

  static func words(_ r: Extensions.BackupSummary.LastResult) -> String {
    switch r {
    case .ok: String(localized: "Worked")
    case .partial: String(localized: "Partial: Suslik's memory was busy, so this backup left it out")
    case .failed: String(localized: "Failed")
    }
  }

  static func restore(_ r: Extensions.BackupSummary.Restore?, at: (TimeInterval) -> String) -> Line {
    let title = String(localized: "Restore test")
    guard let r else { return Line(title: title, value: String(localized: "No restore test recorded")) }
    if r.ok {
      return Line(title: title, value: r.at.map { String(localized: "Restored fine · \(at($0))") } ?? String(localized: "Restored fine"), tone: .good)
    }
    return Line(title: title, value: r.at.map { String(localized: "Failed · \(at($0))") } ?? String(localized: "Failed"), tone: .bad)
  }

  /// The second copy in fixed words per state: never the copying tool's text, an address or a path.
  static func second(_ m: Extensions.BackupSummary.Mirror?, at: (TimeInterval) -> String) -> Line {
    let title = String(localized: "Second copy")
    guard let m else { return Line(title: title, value: String(localized: "Not set up")) }
    switch m.state {
    case nil: return Line(title: title, value: String(localized: "Not checked yet"))
    case .ok?:
      let value = m.lastOk.map { String(localized: "In sync · \(at($0))") } ?? String(localized: "In sync")
      return Line(title: title, value: value, detail: m.lastFailed ? String(localized: "The last sync didn't finish; it tries again tonight") : nil,
                  tone: m.lastFailed ? .warn : .good)
    case .new?: return Line(title: title, value: String(localized: "Making the first copy"))
    case .refused?: return Line(title: title, value: String(localized: "Refused: that place holds other files or another backup, so nothing was copied"), tone: .bad)
    case .unchecked?: return Line(title: title, value: String(localized: "Couldn't check it; it tries again tonight"), tone: .warn)
    }
  }

  /// Where backups go, in fixed words: the storage's name and bucket with its host under them, the server's own name
  /// for a place made by hand, or what the other kinds mean for him.
  static func place(_ d: Extensions.BackupSummary.Destination?) -> Line {
    let title = String(localized: "Where backups go")
    switch d {
    case nil: return Line(title: title, value: String(localized: "Nowhere yet: backups are off."), tone: .warn)
    case .disk?: return Line(title: title, value: String(localized: "This server's own disk"),
                             detail: String(localized: "Protects against mistakes, not against losing the server."))
    case let .remote(label)?: return Line(title: title, value: label ?? String(localized: "A place set up on the server's command line"))
    case let .storageBox(host)?:
      return Line(title: title, value: String(localized: "Hetzner Storage Box"), detail: BackupStorage.isHost(host) ? host : nil)
    case let .s3(provider, host, bucket)?:
      // Only a bare host is shown: never something that could carry a login.
      let shownHost = BackupStorage.isHost(host) ? host : nil
      let name = BackupStorage.name(provider, host: shownHost)
      return Line(title: title, value: bucket.isEmpty ? name : String(localized: "\(name), bucket \(bucket)"), detail: shownHost)
    }
  }

  // MARK: Back up now

  public static let footnote = String(localized: "Backs up now, without the nightly restore test. During the day memory may be busy; then this backup is marked partial and tonight's backup covers the rest.")

  static func backUpNow(_ s: Extensions.BackupSummary, now: Date, calendar: Calendar, locale: Locale) -> BackUpNow {
    if s.running != nil { return BackUpNow(enabled: false, why: BackUpNowAnswer.running, footnote: note()) }
    if let after = s.backUpNowAfter, after > now.timeIntervalSince1970 {
      return BackUpNow(enabled: false, why: nil, footnote: note(after: Date(timeIntervalSince1970: after), calendar: calendar, locale: locale))
    }
    return BackUpNow(enabled: true, why: nil, footnote: note())
  }

  /// The note under Back up now, the one place its words are made: what it does, with when the next start is allowed in
  /// front while one an hour is used up.
  public static func note(after: Date? = nil, calendar: Calendar = .autoupdatingCurrent, locale: Locale = .autoupdatingCurrent) -> String {
    guard let after else { return footnote }
    return String(localized: "You can start another backup after \(When.time(after, calendar: calendar, locale: locale)).") + " " + footnote
  }

  // MARK: the backup key

  static func key(_ s: Extensions.BackupSummary, calendar: Calendar, locale: Locale) -> Key? {
    guard s.hasPage, s.canConfirmKey || s.keyProblem != nil || s.keyConfirmed else { return nil }
    let status: String
    if s.keyConfirmed {
      status = s.keyConfirmedAt.map { String(localized: "Confirmed on \(When.date(Date(timeIntervalSince1970: $0), calendar: calendar, locale: locale))") }
        ?? String(localized: "Confirmed")
    } else {
      status = String(localized: "Not confirmed yet")
    }
    let problem: String? = switch s.keyProblem {
    case .noKey?: String(localized: "There is no backup key on this server yet.")
    case .unreadable?: String(localized: "The server can't read the backup key right now.")
    case .notText?: String(localized: "This key can't be shown in the app: copy it on the server.")
    case nil: nil
    }
    let button: String? = s.canConfirmKey ? (s.keyConfirmed ? String(localized: "Show the key again") : String(localized: "Show and confirm the key")) : nil
    return Key(status: status, tone: s.keyConfirmed ? .good : .warn, problem: problem, button: button)
  }

  /// Under the key's card.
  public static let keyNote = String(localized: "The key unlocks your backups. Keep it off this server, in a password manager or on paper: without it, nobody can restore them, you included.")
}

/// What Back up now says after it was pressed (POST /api/v1/connect/backup/now): started, or why not, in plain words.
/// Never "finished": the result shows on the page when the run records it.
public enum BackUpNowAnswer {
  public static let started = String(localized: "Backup started. The result shows here when it's done.")
  public static let running = String(localized: "A backup is running now.")

  public static func tooSoon(until d: Date, calendar: Calendar = .autoupdatingCurrent, locale: Locale = .autoupdatingCurrent) -> String {
    String(localized: "A backup was started less than an hour ago. Try again after \(When.time(d, calendar: calendar, locale: locale)).")
  }

  /// A refusal in words: running, too soon (until when: the answer's wait, or the summary's `backUpNowAfter`), or the
  /// server's own sentence.
  public static func refusal(_ e: Error, after: TimeInterval?, now: Date = Date(), calendar: Calendar = .autoupdatingCurrent,
                             locale: Locale = .autoupdatingCurrent) -> String {
    guard let g = e as? GatewayError else { return PlainReason.of(e) }
    let body = g.body.flatMap { try? J.parse($0) }
    switch (g.status, body?["code"].str ?? "") {
    case (409, "running"): return running
    case (429, _):
      let wait = body?["retryAfterSec"].int ?? g.retryAfter
      let until = wait.map { now.addingTimeInterval(TimeInterval($0)) } ?? after.map { Date(timeIntervalSince1970: $0) } ?? now.addingTimeInterval(3600)
      return tooSoon(until: until, calendar: calendar, locale: locale)
    default: return PlainReason.of(e)
    }
  }
}

public extension SectionsBackend {
  /// Back up now: 202 `{started, since}`; 409 not_set_up | running, 429 too_soon, 501 on the old layout (thrown).
  func backUpNow() async throws {
    _ = try await sectionsData("POST", "api/v1/connect/backup/now", query: [], body: JSONBody.data([:]))
  }
}

// MARK: - The backup key's text

/// A key as the key sheet shows it: in groups of 8, numbered from 1, and the groups the owner types back to confirm it.
/// Generic: the backup key today, the vault key later.
public struct KeyText: Sendable {
  public static let groupSize = 8
  public static let confirmCount = 3
  public let groups: [String]

  public init(_ text: String) {
    let chars = Array(text)
    groups = stride(from: 0, to: chars.count, by: Self.groupSize).map { String(chars[$0..<min($0 + Self.groupSize, chars.count)]) }
  }

  /// Three distinct groups of [count] at random (1-based, in order), or all of them when there are fewer.
  public static func pick<G: RandomNumberGenerator>(count: Int, using rng: inout G) -> [Int] {
    guard count > 0 else { return [] }
    let all = Array(1...count)
    guard count > confirmCount else { return all }
    return Array(all.shuffled(using: &rng).prefix(confirmCount)).sorted()
  }

  /// "Type groups 2, 5 and 8 to confirm, from your copy." ("Type group 1 to confirm, from your copy." for one).
  public static func ask(_ numbers: [Int]) -> String {
    let n = numbers.map(String.init)
    switch n.count {
    case 0: return ""
    case 1: return String(localized: "Type group \(n[0]) to confirm, from your copy.")
    default: return String(localized: "Type groups \(n.dropLast().joined(separator: ", ")) and \(n[n.count - 1]) to confirm, from your copy.")
    }
  }

  /// What `backup.key.confirm` sends beside the signed payload: `{"2": "…", "5": "…", "8": "…"}` as JSON text, each
  /// group as typed without the spaces around it.
  public static func typed(_ answers: [Int: String]) -> String {
    let o = Dictionary(uniqueKeysWithValues: answers.map { (String($0.key), $0.value.trimmingCharacters(in: .whitespacesAndNewlines)) })
    let d = (try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data("{}".utf8)
    return String(decoding: d, as: UTF8.self)
  }
}
