import Foundation

// feature: updates
/// Settings ▸ Updates: what the server runs, the newest release, what each release brought, and the apps' newest
/// builds (GET /api/v1/updates, owner only). A server older than the call answers 404: `UpdatesInfo.read` gives nil and
/// the page says the server doesn't report updates yet, still showing the app's own version. A `server` of null (a
/// new gateway with an older connector, or none) reads the same way, the apps' builds still shown.
public struct UpdatesInfo: Codable, Equatable, Sendable {
  public var server: Server?
  public var apps: Apps
  /// Every signed-in device with its app's version against the releases (empty from an older server).
  public var devices: [Device]
  /// Which releases the server takes, and passes on to its apps; nil from an older server (no choice shown).
  public var channel: Channel?

  public init(server: Server?, apps: Apps = Apps(), devices: [Device] = [], channel: Channel? = nil) {
    self.server = server; self.apps = apps; self.devices = devices; self.channel = channel
  }

  // feature: updates
  /// The server's update channel (`channel`; PUT /api/v1/updates/channel): stable takes the tested releases, upstream
  /// every new build as soon as it is published. The apps follow their server (it builds their update feed).
  public enum Channel: String, Codable, Sendable, CaseIterable, Identifiable {
    case stable, upstream
    public var id: String { rawValue }

    /// The body of PUT /api/v1/updates/channel.
    public var body: [String: String] { ["channel": rawValue] }

    /// The answer of PUT /api/v1/updates/channel: `{"channel": ...}`.
    public static func parse(_ d: Data) throws -> Channel {
      let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any]
      guard let raw = o?["channel"] as? String, let c = Channel(rawValue: raw) else {
        throw GatewayError(status: 500, message: String(localized: "The server's answer could not be read"))
      }
      return c
    }

    /// Why the change was refused, in plain words: the server's codes (400 bad_channel, 403 owner_only, 503
    /// connector_unreachable, 404 an older server) said as what they mean, its own sentence otherwise.
    public static func problem(_ e: Error) -> String {
      guard let g = e as? GatewayError else { return PlainReason.of(e) }
      let o = g.body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
      let code = (o?["code"] as? String) ?? (o?["error"] as? String) ?? ""
      switch (g.status, code) {
      case (403, _): return String(localized: "Only the server's owner can change the update channel.")
      case (404, _), (400, "bad_channel"): return String(localized: "Your server can't change its update channel yet. It may need an update.")
      case (503, _): return String(localized: "Your server's updater isn't answering right now. Try again in a minute.")
      default:
        // A bare code ("bad_request") is no sentence: the status's words instead.
        return g.message.range(of: #"^[a-z0-9_]+$"#, options: .regularExpression) != nil ? PlainReason.status(g.status) : PlainReason.of(g)
      }
    }
  }

  /// The device asking (`self`), if the server said which.
  public var me: Device? { devices.first { $0.isSelf } }

  /// One release's user-facing lines (New, Fixed, Security), as the release notes' "What's new" has them.
  public struct Release: Codable, Equatable, Sendable, Identifiable {
    public var version: String
    /// "YYYY-MM-DD", or nil when the tag's date is not known.
    public var date: String?
    public var new: [String]
    public var fixed: [String]
    public var security: [String]
    public var id: String { version }

    public init(version: String, date: String? = nil, new: [String] = [], fixed: [String] = [], security: [String] = []) {
      self.version = version; self.date = date; self.new = new; self.fixed = fixed; self.security = security
    }

    public init(from decoder: Decoder) throws {
      let c = try decoder.container(keyedBy: CodingKeys.self)
      version = try c.decode(String.self, forKey: .version)
      date = try c.decodeIfPresent(String.self, forKey: .date)
      new = try c.decodeIfPresent([String].self, forKey: .new) ?? []
      fixed = try c.decodeIfPresent([String].self, forKey: .fixed) ?? []
      security = try c.decodeIfPresent([String].self, forKey: .security) ?? []
    }

    /// The date as a day (nil when absent or not YYYY-MM-DD).
    public var day: Date? { UpdatesInfo.day(date) }

    public var isEmpty: Bool { new.isEmpty && fixed.isEmpty && security.isEmpty }
  }

  public struct Server: Codable, Equatable, Sendable {
    /// "v1.2.0", or "untagged" for a server built from a commit between releases.
    public var running: String
    public var commit: String?
    public var latest: String?
    public var newer: Bool
    /// When the daily check last ran (seconds since 1970).
    public var checkedAt: Double?
    /// nil, "never_checked" or "check_failed".
    public var problem: String?
    /// The releases after the running one up to the latest, newest first; empty when up to date.
    public var changes: [Release]
    /// What the running release brought.
    public var current: Release?
    /// Updating from the app (not built yet: `detail` says what to do meanwhile).
    public var updateNow: UpdateNow
    /// What a development build has that its release has not, by day; nil from an older server.
    public var whatsNew: WhatsNew?
    /// This install's own code changes, kept across updates as a declared list; nil from an older server.
    public var local: Local?

    public init(running: String, commit: String? = nil, latest: String? = nil, newer: Bool = false, checkedAt: Double? = nil,
                problem: String? = nil, changes: [Release] = [], current: Release? = nil, updateNow: UpdateNow = UpdateNow(),
                whatsNew: WhatsNew? = nil, local: Local? = nil) {
      self.running = running; self.commit = commit; self.latest = latest; self.newer = newer; self.checkedAt = checkedAt
      self.problem = problem; self.changes = changes; self.current = current; self.updateNow = updateNow; self.whatsNew = whatsNew
      self.local = local
    }

    public init(from decoder: Decoder) throws {
      let c = try decoder.container(keyedBy: CodingKeys.self)
      running = try c.decodeIfPresent(String.self, forKey: .running) ?? "untagged"
      commit = try c.decodeIfPresent(String.self, forKey: .commit)
      latest = try c.decodeIfPresent(String.self, forKey: .latest)
      newer = try c.decodeIfPresent(Bool.self, forKey: .newer) ?? false
      checkedAt = try c.decodeIfPresent(Double.self, forKey: .checkedAt)
      problem = try c.decodeIfPresent(String.self, forKey: .problem)
      changes = try c.decodeIfPresent([Release].self, forKey: .changes) ?? []
      current = try c.decodeIfPresent(Release.self, forKey: .current)
      updateNow = try c.decodeIfPresent(UpdateNow.self, forKey: .updateNow) ?? UpdateNow()
      whatsNew = try? c.decodeIfPresent(WhatsNew.self, forKey: .whatsNew)
      local = try? c.decodeIfPresent(Local.self, forKey: .local)
    }

    /// Where the server stands, for its badge and the page's words.
    public enum State: Equatable, Sendable {
      case updateAvailable(String)
      case upToDate
      /// A development build (between releases) with no newer release known: whether it is current is not known, so
      /// no badge is shown.
      case development
      /// The daily check has not run yet (a fresh install).
      case neverChecked
      /// The last check could not reach the releases; what it knew before may be stale.
      case checkFailed
    }

    /// A known newer release wins over a failed check (it is still newer); a server that never checked knows nothing.
    public var state: State {
      if problem == "never_checked" { return .neverChecked }
      if newer, let latest { return .updateAvailable(latest) }
      if problem == "check_failed" { return .checkFailed }
      if running == "untagged" && latest == nil { return .development }
      return .upToDate
    }
  }

  /// What a development build brought since its release (`since`, nil before the first), one entry per day, newest
  /// first. Days without items are dropped as they are read.
  public struct WhatsNew: Codable, Equatable, Sendable {
    public var since: String?
    public var days: [Day]

    public init(since: String? = nil, days: [Day] = []) { self.since = since; self.days = days }

    public init(from decoder: Decoder) throws {
      let c = try decoder.container(keyedBy: CodingKeys.self)
      since = try? c.decodeIfPresent(String.self, forKey: .since)
      days = ((try? c.decodeIfPresent([Day].self, forKey: .days)) ?? []).filter { !$0.items.isEmpty }
    }

    public struct Day: Codable, Equatable, Sendable, Identifiable {
      /// "YYYY-MM-DD".
      public var date: String
      public var items: [String]
      public var id: String { date }

      public init(date: String, items: [String]) { self.date = date; self.items = items }

      public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        date = try c.decodeIfPresent(String.self, forKey: .date) ?? ""
        items = ((try c.decodeIfPresent([String].self, forKey: .items)) ?? []).map(UpdatesInfo.trimmed).filter { !$0.isEmpty }
      }

      public var day: Date? { UpdatesInfo.day(date) }
    }
  }

  // feature: updates
  /// The install's local code changes (`server.local`): the declared list, in patch order, applied again on every
  /// update; the update a change holds back (`waiting`); and whether the code was changed outside the list (`drift`).
  public struct Local: Codable, Equatable, Sendable {
    public var changes: [Change]
    public var waiting: Waiting?
    public var drift: Bool

    public init(changes: [Change] = [], waiting: Waiting? = nil, drift: Bool = false) {
      self.changes = changes; self.waiting = waiting; self.drift = drift
    }

    public init(from decoder: Decoder) throws {
      let c = try decoder.container(keyedBy: CodingKeys.self)
      changes = (try? c.decodeIfPresent([Lenient<Change>].self, forKey: .changes))?.compactMap(\.value) ?? []
      waiting = try? c.decodeIfPresent(Waiting.self, forKey: .waiting)
      drift = (try? c.decodeIfPresent(Bool.self, forKey: .drift)) ?? false
    }

    /// The change named by `waiting` (the one blocking the update), if the list has it.
    public var blocking: Change? { waiting.flatMap { w in changes.first { $0.id == w.patch } } }

    public struct Change: Codable, Equatable, Sendable, Identifiable {
      public var id: String
      public var title: String
      public var reason: String
      public var state: State
      public var detail: String?
      /// "YYYY-MM-DD", or nil.
      public var date: String?

      public init(id: String, title: String, reason: String = "", state: State, detail: String? = nil, date: String? = nil) {
        self.id = id; self.title = title; self.reason = reason; self.state = state; self.detail = detail; self.date = date
      }

      public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = UpdatesInfo.trimmed((try? c.decodeIfPresent(String.self, forKey: .title)) ?? "")
        if title.isEmpty { title = id }
        reason = UpdatesInfo.trimmed((try? c.decodeIfPresent(String.self, forKey: .reason)) ?? "")
        state = State(rawValue: (try? c.decodeIfPresent(String.self, forKey: .state)) ?? "") ?? .applied
        detail = (try? c.decodeIfPresent(String.self, forKey: .detail)).flatMap { $0 }.map(UpdatesInfo.trimmed).flatMap { $0.isEmpty ? nil : $0 }
        date = try? c.decodeIfPresent(String.self, forKey: .date)
      }

      /// applied: live now; retired: the release has it now, so the patch is no longer needed; blocked: it conflicts
      /// with the next release and holds the update back; reworked: its reworked version for that release is kept, so
      /// the update can go ahead; dropped: left out at the next update (live until then). A state this app does not
      /// know reads as applied.
      public enum State: String, Codable, Sendable { case applied, retired, blocked, reworked, dropped }
    }

    public struct Waiting: Codable, Equatable, Sendable {
      /// "v1.4.0": the release held back.
      public var release: String
      /// The id of the change that conflicts with it.
      public var patch: String
      public var detail: String?
      /// The rework he asked for, as the server keeps it for every device; nil: none asked for this release.
      public var rework: Rework?
      /// The server says `rework` (null included). An older server does not: the app keeps the asking itself
      /// (LocalChangesRows' one fallback).
      public var saysRework: Bool

      public init(release: String, patch: String, detail: String? = nil, rework: Rework? = nil, saysRework: Bool = false) {
        self.release = release; self.patch = patch; self.detail = detail; self.rework = rework; self.saysRework = saysRework
      }

      enum CodingKeys: String, CodingKey { case release, patch, detail, rework }

      public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        release = try c.decode(String.self, forKey: .release)
        patch = try c.decode(String.self, forKey: .patch)
        detail = try c.decodeIfPresent(String.self, forKey: .detail)
        saysRework = c.contains(.rework)
        rework = (try? c.decodeIfPresent(Rework.self, forKey: .rework)).flatMap { $0 }
      }

      public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(release, forKey: .release)
        try c.encode(patch, forKey: .patch)
        try c.encodeIfPresent(detail, forKey: .detail)
        if saysRework { try c.encode(rework, forKey: .rework) }
      }

      /// asked: the assistant works on it in its chat "Rework: <title>" and he approves what it proposes (`at`: when he
      /// asked; nil when the server did not keep the time); ready: the reworked version is kept, the update can go ahead.
      public struct Rework: Codable, Equatable, Sendable {
        public enum State: String, Codable, Sendable { case asked, ready }
        public var state: State
        public var at: Date?

        public init(state: State, at: Date? = nil) { self.state = state; self.at = at }

        enum CodingKeys: String, CodingKey { case state, at }

        public init(from decoder: Decoder) throws {
          let c = try decoder.container(keyedBy: CodingKeys.self)
          state = try c.decode(State.self, forKey: .state)
          at = (try? c.decodeIfPresent(Double.self, forKey: .at)).flatMap { $0 }.flatMap { $0 > 0 ? Date(timeIntervalSince1970: $0) : nil }
        }

        public func encode(to encoder: Encoder) throws {
          var c = encoder.container(keyedBy: CodingKeys.self)
          try c.encode(state, forKey: .state)
          try c.encode(at?.timeIntervalSince1970, forKey: .at)
        }
      }
    }

    /// What can be done with a blocked change (POST /api/v1/updates/local/<id>).
    public enum Action: String, Sendable {
      /// Update without it: the change is left out at the next update (it stays live until then).
      case drop
      /// Ask Suslik to rework it for the new release (a self-admin proposal follows, for approval).
      case rework
    }
  }

  /// One published build of an app and what it brought, as its publisher wrote it.
  public struct AppRelease: Codable, Equatable, Sendable, Identifiable {
    public var version: String
    public var build: Int?
    /// "YYYY-MM-DD", or nil.
    public var date: String?
    public var notes: [String]
    public var id: String { "\(version)+\(build.map(String.init) ?? "")" }

    public init(version: String, build: Int? = nil, date: String? = nil, notes: [String] = []) {
      self.version = version; self.build = build; self.date = date; self.notes = notes
    }

    public init(from decoder: Decoder) throws {
      let c = try decoder.container(keyedBy: CodingKeys.self)
      version = try c.decode(String.self, forKey: .version)
      build = UpdatesInfo.lenientInt(c, .build)
      date = try? c.decodeIfPresent(String.self, forKey: .date)
      notes = ((try? c.decodeIfPresent([String].self, forKey: .notes)) ?? []).map(UpdatesInfo.trimmed).filter { !$0.isEmpty }
    }
  }

  public struct AndroidApp: Codable, Equatable, Sendable {
    public var version: String
    public var publishedAt: Double?
    /// Newest first; empty from an older server.
    public var releases: [AppRelease]
    public init(version: String, publishedAt: Double? = nil, releases: [AppRelease] = []) {
      self.version = version; self.publishedAt = publishedAt; self.releases = releases
    }

    public init(from decoder: Decoder) throws {
      let c = try decoder.container(keyedBy: CodingKeys.self)
      version = try c.decode(String.self, forKey: .version)
      publishedAt = try? c.decodeIfPresent(Double.self, forKey: .publishedAt)
      releases = (try? c.decodeIfPresent([Lenient<AppRelease>].self, forKey: .releases))?.compactMap(\.value) ?? []
    }
  }

  public struct MacApp: Codable, Equatable, Sendable {
    public var version: String
    public var build: String?
    public var publishedAt: Double?
    /// Newest first; empty from an older server.
    public var releases: [AppRelease]
    public init(version: String, build: String? = nil, publishedAt: Double? = nil, releases: [AppRelease] = []) {
      self.version = version; self.build = build; self.publishedAt = publishedAt; self.releases = releases
    }

    public init(from decoder: Decoder) throws {
      let c = try decoder.container(keyedBy: CodingKeys.self)
      version = try c.decode(String.self, forKey: .version)
      build = (try? c.decodeIfPresent(String.self, forKey: .build)) ?? UpdatesInfo.lenientInt(c, .build).map(String.init)
      publishedAt = try? c.decodeIfPresent(Double.self, forKey: .publishedAt)
      releases = (try? c.decodeIfPresent([Lenient<AppRelease>].self, forKey: .releases))?.compactMap(\.value) ?? []
    }
  }

  /// An element that may not decode: nil instead of failing the whole list.
  struct Lenient<T: Decodable>: Decodable {
    let value: T?
    init(from decoder: Decoder) throws { value = try? T(from: decoder) }
  }

  static func lenientInt<K: CodingKey>(_ c: KeyedDecodingContainer<K>, _ key: K) -> Int? {
    if let i = try? c.decodeIfPresent(Int.self, forKey: key) { return i }
    if let s = try? c.decodeIfPresent(String.self, forKey: key) { return Int(s) }
    return nil
  }

  static func trimmed(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines) }

  /// "YYYY-MM-DD" as a day (UTC midnight), nil otherwise.
  static func day(_ s: String?) -> Date? {
    guard let s else { return nil }
    let f = DateFormatter()
    f.calendar = Calendar(identifier: .gregorian)
    f.locale = Locale(identifier: "en_US_POSIX")
    f.timeZone = TimeZone(identifier: "UTC")
    f.dateFormat = "yyyy-MM-dd"
    return f.date(from: s)
  }

  public struct Apps: Codable, Equatable, Sendable {
    public var android: AndroidApp?
    public var mac: MacApp?
    public init(android: AndroidApp? = nil, mac: MacApp? = nil) { self.android = android; self.mac = mac }
  }

  public struct UpdateNow: Codable, Equatable, Sendable {
    public var available: Bool
    public var detail: String?
    public init(available: Bool = false, detail: String? = nil) { self.available = available; self.detail = detail }
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    server = try c.decodeIfPresent(Server.self, forKey: .server)
    apps = try c.decodeIfPresent(Apps.self, forKey: .apps) ?? Apps()
    devices = (try? c.decodeIfPresent([Lenient<Device>].self, forKey: .devices))?.compactMap(\.value) ?? []
    // An unknown channel reads as none: no choice shown rather than a wrong one.
    channel = (try? c.decodeIfPresent(String.self, forKey: .channel)).flatMap(Channel.init(rawValue:))
  }

  public static func parse(_ d: Data) throws -> UpdatesInfo {
    do { return try JSONDecoder().decode(UpdatesInfo.self, from: d) }
    catch { throw GatewayError(status: 500, message: String(localized: "The server's answer could not be read")) }
  }

  /// The answer of GET /api/v1/updates, or nil from a server that has no such call yet (404).
  public static func read(_ fetch: () async throws -> Data) async throws -> UpdatesInfo? {
    do { return try parse(try await fetch()) }
    catch let e as GatewayError where e.status == 404 { return nil }
  }

  /// The Mac app's newer version the server offers, if any: "2.2.0" over a running "2.1.4"; the same version with a
  /// later build (main's builds share a version) counts as newer too, said as the version.
  public func newerMac(than version: String, build: String?) -> String? {
    guard let mac = apps.mac else { return nil }
    switch Self.compare(mac.version, version) {
    case .orderedDescending: return mac.version
    case .orderedAscending: return nil
    case .orderedSame:
      guard let b = mac.build, let mine = build, let theirs = Int(b), let ours = Int(mine), theirs > ours else { return nil }
      return mac.version
    }
  }

  /// What the installed Mac app brought: the release of its version and build, else of its version (a release
  /// published without a build number); nil when the server lists none, or it has no notes.
  public func installedMacRelease(version: String, build: String?) -> AppRelease? {
    let list = apps.mac?.releases ?? []
    let same = list.filter { Self.compare($0.version, version) == .orderedSame }
    let mine = build.flatMap { Int($0) }
    let hit = same.first { $0.build != nil && $0.build == mine } ?? same.first { $0.build == nil || mine == nil }
    return hit.flatMap { $0.notes.isEmpty ? nil : $0 }
  }

  /// The notes of every Mac release after the installed one, newest first, each line once.
  public func newerMacNotes(than version: String, build: String?) -> [String] {
    let mine = build.flatMap { Int($0) }
    var seen = Set<String>(), out: [String] = []
    for r in apps.mac?.releases ?? [] {
      let newer: Bool
      switch Self.compare(r.version, version) {
      case .orderedDescending: newer = true
      case .orderedAscending: newer = false
      case .orderedSame: if let b = r.build, let mine { newer = b > mine } else { newer = false }
      }
      guard newer else { continue }
      for n in r.notes where seen.insert(n).inserted { out.append(n) }
    }
    return out
  }

  /// "v1.10.0" after "1.9.2": by numbers, a leading "v" ignored, missing parts zero.
  public static func compare(_ a: String, _ b: String) -> ComparisonResult {
    func parts(_ s: String) -> [Int] {
      let t = s.hasPrefix("v") || s.hasPrefix("V") ? String(s.dropFirst()) : s
      return t.split(separator: ".").map { Int($0.prefix { $0.isNumber }) ?? 0 }
    }
    let x = parts(a), y = parts(b)
    for i in 0..<max(x.count, y.count) {
      let l = i < x.count ? x[i] : 0, r = i < y.count ? y[i] : 0
      if l != r { return l < r ? .orderedAscending : .orderedDescending }
    }
    return .orderedSame
  }
}

// MARK: - Demo

public extension UpdatesInfo {
  /// The demo's server: v1.2.0, with v1.3.0 out (two releases to read), or up to date on v1.3.0. [app]: the Mac app's
  /// running version, so the demo offers the next one in the first case and none in the second.
  enum Demo {
    static let v130 = Release(
      version: "v1.3.0", date: "2026-11-28",
      new: ["Settings shows which version your server runs and what each update brings",
            "Ask Suslik about a meeting while it is still going on"],
      fixed: ["Voice messages longer than ten minutes are transcribed in full",
              "Search finds chats renamed in the last hour"],
      security: ["Sign-in links expire after ten minutes"])
    static let v121 = Release(
      version: "v1.2.1", date: "2026-11-19",
      new: [],
      fixed: ["Reminders set for midnight arrive on the right day",
              "The Mac app reconnects faster after sleep"],
      security: ["Updated the web server to fix a reported vulnerability"])
    static let v120 = Release(
      version: "v1.2.0", date: "2026-11-10",
      new: ["Import your Telegram and WhatsApp history into Suslik's memory",
            "Read answers aloud in the voice you choose"],
      fixed: ["Long tables in answers scroll instead of being cut off"])

    // feature: updates
    /// The demo install's own changes: one live, one the release has taken in, and one that holds v1.3.0 back.
    public static let local = Local(
      changes: [
        .init(id: "01-gmail-retry", title: "Retry Gmail sync after a timeout",
              reason: "Gmail timed out on the office network and the sync stopped until the next day",
              state: .blocked, detail: "v1.3.0 rewrote the Gmail sync this change edits", date: "2026-11-12"),
        .init(id: "02-calendar-names", title: "Show meeting rooms by their short names",
              reason: "The full room names filled the whole line on the phone", state: .applied, date: "2026-11-15"),
        .init(id: "03-voice-limit", title: "Transcribe voice messages longer than ten minutes",
              reason: "Long voice notes from the team were cut off", state: .retired, date: "2026-11-20"),
      ],
      waiting: .init(release: "v1.3.0", patch: "01-gmail-retry", detail: "v1.3.0 rewrote the Gmail sync this change edits", saysRework: true))

    public static func updateAvailable(app: String, now: Date = Date()) -> UpdatesInfo {
      UpdatesInfo(
        server: Server(running: "v1.2.0", commit: "6e67cf4", latest: "v1.3.0", newer: true, checkedAt: now.timeIntervalSince1970 - 3 * 3600,
                       changes: [v130, v121], current: v120, local: local),
        apps: Apps(android: AndroidApp(version: "1.3.0"),
                   mac: MacApp(version: nextMinor(app), build: nil, releases: [
                     AppRelease(version: nextMinor(app), date: "2026-11-29",
                                notes: ["Settings ▸ Updates shows what each version of the app brings",
                                        "Pictures you paste into a chat keep their original quality"]),
                     installed(app)])))
    }

    public static func upToDate(app: String, now: Date = Date()) -> UpdatesInfo {
      UpdatesInfo(
        server: Server(running: "v1.3.0", commit: "b41d07a", latest: "v1.3.0", newer: false, checkedAt: now.timeIntervalSince1970 - 40 * 60,
                       changes: [], current: v130),
        apps: Apps(android: AndroidApp(version: "1.3.0"), mac: MacApp(version: app, build: nil, releases: [installed(app)])))
    }

    /// A development build (between releases) with what it has that v1.2.0 has not, day by day; the app up to date.
    public static func development(app: String, now: Date = Date()) -> UpdatesInfo {
      let day = { (back: Int) -> String in
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian); f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC"); f.dateFormat = "yyyy-MM-dd"
        return f.string(from: now.addingTimeInterval(Double(-back) * 86_400))
      }
      return UpdatesInfo(
        server: Server(running: "untagged", commit: "fc726d72", latest: nil, newer: false, checkedAt: now.timeIntervalSince1970 - 9 * 3600,
                       whatsNew: WhatsNew(since: "v1.2.0", days: [
                         .init(date: day(0), items: ["Settings ▸ Updates shows what changed in your server, day by day",
                                                     "Search finds a meeting by a word said in it, even when the title doesn't have it"]),
                         .init(date: day(1), items: ["Reminders you set by voice keep the time you said, not the time you said it"]),
                         .init(date: day(3), items: ["Long answers stay readable on a small screen: tables scroll sideways instead of being cut off",
                                                     "Your Google connection reconnects by itself after you change your password",
                                                     "Faster start when you have many chats"]),
                       ]),
                       // One change, and code changed outside the list: the singular row and the warning.
                       local: Local(changes: [local.changes[1]], drift: true)),
        apps: Apps(android: AndroidApp(version: "1.3.0"), mac: MacApp(version: app, build: nil, releases: [installed(app)])))
    }

    /// The signed-in devices: this one (up to date, or 34 versions behind for the warning's pictures), a phone a
    /// version behind, and an iPhone whose builds the server does not track.
    public static func devices(app: String, behind: Bool, now: Date = Date()) -> [Device] {
      let t = now.timeIntervalSince1970
      return [
        Device(id: 1, name: "MacBook Pro", platform: "mac", isSelf: true, version: behind ? app : nextMinor(app), reportedAt: t - 600,
               latest: nextMinor(app), behind: behind ? 34 : 0, behindSince: behind ? t - 3 * 86_400 - 3600 : nil, state: behind ? .stuck : .current,
               update: Device.Check(checkedAt: t - 7200)),
        Device(id: 2, name: "Pixel 8", platform: "android", version: "1.2.9", reportedAt: t - 3600, latest: "1.3.0", behind: 1,
               behindSince: t - 5 * 3600, state: .behind),
        Device(id: 3, name: "iPhone", platform: "ios", version: "1.3.0", reportedAt: t - 86_400),
      ]
    }

    static func installed(_ app: String) -> AppRelease {
      AppRelease(version: app, date: "2026-11-24",
                 notes: ["The chat list keeps your place when you come back to it",
                         "Meetings you record on this Mac upload again by themselves after a dropped connection"])
    }


    static func nextMinor(_ v: String) -> String {
      let p = v.split(separator: ".").map { Int($0) ?? 0 }
      guard p.count >= 2 else { return "1.1.0" }
      return "\(p[0]).\(p[1] + 1).0"
    }
  }
}
