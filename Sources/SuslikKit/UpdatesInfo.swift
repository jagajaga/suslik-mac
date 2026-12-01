import Foundation

// feature: updates
/// Settings ▸ Updates: what the server runs, the newest release, what each release brought, and the apps' newest
/// builds (GET /api/v1/updates, owner only). A server older than the call answers 404: `UpdatesInfo.read` gives nil and
/// the page says the server doesn't report updates yet, still showing the app's own version. A `server` of null (a
/// new gateway with an older connector, or none) reads the same way, the apps' builds still shown.
public struct UpdatesInfo: Codable, Equatable, Sendable {
  public var server: Server?
  public var apps: Apps

  public init(server: Server?, apps: Apps = Apps()) {
    self.server = server; self.apps = apps
  }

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
    public var day: Date? {
      guard let date else { return nil }
      let f = DateFormatter()
      f.calendar = Calendar(identifier: .gregorian)
      f.locale = Locale(identifier: "en_US_POSIX")
      f.timeZone = TimeZone(identifier: "UTC")
      f.dateFormat = "yyyy-MM-dd"
      return f.date(from: date)
    }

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

    public init(running: String, commit: String? = nil, latest: String? = nil, newer: Bool = false, checkedAt: Double? = nil,
                problem: String? = nil, changes: [Release] = [], current: Release? = nil, updateNow: UpdateNow = UpdateNow()) {
      self.running = running; self.commit = commit; self.latest = latest; self.newer = newer; self.checkedAt = checkedAt
      self.problem = problem; self.changes = changes; self.current = current; self.updateNow = updateNow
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
    }

    /// Where the server stands, for its badge and the page's words.
    public enum State: Equatable, Sendable {
      case updateAvailable(String)
      case upToDate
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
      return .upToDate
    }
  }

  public struct AndroidApp: Codable, Equatable, Sendable {
    public var version: String
    public var publishedAt: Double?
    public init(version: String, publishedAt: Double? = nil) { self.version = version; self.publishedAt = publishedAt }
  }

  public struct MacApp: Codable, Equatable, Sendable {
    public var version: String
    public var build: String?
    public var publishedAt: Double?
    public init(version: String, build: String? = nil, publishedAt: Double? = nil) {
      self.version = version; self.build = build; self.publishedAt = publishedAt
    }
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

    public static func updateAvailable(app: String, now: Date = Date()) -> UpdatesInfo {
      UpdatesInfo(
        server: Server(running: "v1.2.0", commit: "6e67cf4", latest: "v1.3.0", newer: true, checkedAt: now.timeIntervalSince1970 - 3 * 3600,
                       changes: [v130, v121], current: v120, updateNow: soon),
        apps: Apps(android: AndroidApp(version: "1.3.0"), mac: MacApp(version: nextMinor(app), build: nil)))
    }

    public static func upToDate(app: String, now: Date = Date()) -> UpdatesInfo {
      UpdatesInfo(
        server: Server(running: "v1.3.0", commit: "b41d07a", latest: "v1.3.0", newer: false, checkedAt: now.timeIntervalSince1970 - 40 * 60,
                       changes: [], current: v130, updateNow: soon),
        apps: Apps(android: AndroidApp(version: "1.3.0"), mac: MacApp(version: app, build: nil)))
    }

    static let soon = UpdateNow(available: false, detail: "Updating from the app is coming soon. Until then, the server is updated where it runs.")

    static func nextMinor(_ v: String) -> String {
      let p = v.split(separator: ".").map { Int($0) ?? 0 }
      guard p.count >= 2 else { return "1.1.0" }
      return "\(p[0]).\(p[1] + 1).0"
    }
  }
}
