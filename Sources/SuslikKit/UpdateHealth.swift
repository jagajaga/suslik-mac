import Foundation

// feature: updates
/// Whether an app keeps up with its releases. An app that stops updating says nothing by itself (a Mac could sit on one
/// build for dozens of releases without anyone noticing), so the server judges each signed-in device on what it last
/// reported (`devices` of GET /api/v1/updates, src/update-health.js) and this app adds what only it knows: what its
/// updater last said, an update downloaded and waiting, a copy that cannot replace itself. The words never say
/// "stuck": a count, how long, why, and what to do.
public extension UpdatesInfo {
  struct Device: Codable, Equatable, Sendable, Identifiable {
    public var id: Int
    public var name: String
    /// "mac", "android", "ios", or nil when it has not said.
    public var platform: String?
    /// The device asking.
    public var isSelf: Bool
    public var version: String?
    public var reportedAt: Double?
    public var latest: String?
    public var behind: Int
    public var behindSince: Double?
    public var state: State
    /// What its app said about its own update check.
    public var update: Check?

    /// A state this app does not know reads as unknown: nothing is said about it.
    public enum State: String, Codable, Sendable { case current, behind, stuck, unknown }

    public struct Check: Codable, Equatable, Sendable {
      public var checkedAt: Double?
      public var problem: String?
      public var pending: Bool?
      public var available: String?
      public init(checkedAt: Double? = nil, problem: String? = nil, pending: Bool? = nil, available: String? = nil) {
        self.checkedAt = checkedAt; self.problem = problem; self.pending = pending; self.available = available
      }
    }

    enum CodingKeys: String, CodingKey { case id, name, platform, isSelf = "self", version, reportedAt, latest, behind, behindSince, state, update }

    public init(id: Int, name: String, platform: String? = nil, isSelf: Bool = false, version: String? = nil, reportedAt: Double? = nil,
                latest: String? = nil, behind: Int = 0, behindSince: Double? = nil, state: State = .unknown, update: Check? = nil) {
      self.id = id; self.name = name; self.platform = platform; self.isSelf = isSelf; self.version = version; self.reportedAt = reportedAt
      self.latest = latest; self.behind = behind; self.behindSince = behindSince; self.state = state; self.update = update
    }

    public init(from decoder: Decoder) throws {
      let c = try decoder.container(keyedBy: CodingKeys.self)
      id = try c.decode(Int.self, forKey: .id)
      name = UpdatesInfo.trimmed((try? c.decodeIfPresent(String.self, forKey: .name)) ?? "")
      platform = (try? c.decodeIfPresent(String.self, forKey: .platform)).flatMap { $0 }
      isSelf = (try? c.decodeIfPresent(Bool.self, forKey: .isSelf)) ?? false
      version = (try? c.decodeIfPresent(String.self, forKey: .version)).flatMap { $0 }
      reportedAt = (try? c.decodeIfPresent(Double.self, forKey: .reportedAt)).flatMap { $0 }
      latest = (try? c.decodeIfPresent(String.self, forKey: .latest)).flatMap { $0 }
      behind = max(0, (try? c.decodeIfPresent(Int.self, forKey: .behind)).flatMap { $0 } ?? 0)
      behindSince = (try? c.decodeIfPresent(Double.self, forKey: .behindSince)).flatMap { $0 }
      state = State(rawValue: (try? c.decodeIfPresent(String.self, forKey: .state)).flatMap { $0 } ?? "") ?? .unknown
      update = (try? c.decodeIfPresent(Check.self, forKey: .update)).flatMap { $0 }
    }

    /// "34 versions behind", "1 version behind".
    public var behindText: String {
      String(localized: "\(behind) versions behind")
    }
  }
}

/// The words and the warning of update health, shared by Settings ▸ Updates and the app's own banner.
public enum UpdateHealth {
  /// What this app knows of its own updater (the Mac's Sparkle).
  public struct Local: Equatable, Sendable {
    /// What its last check or install said went wrong, in plain words.
    public var problem: String?
    /// An update downloaded and waiting for the app to restart: since when, and its version.
    public var pendingSince: Date?
    public var pendingVersion: String?
    /// Why this copy cannot replace itself (run from the disk image, a folder it cannot write), nil when it can.
    public var location: String?
    /// The automatic checks are on.
    public var automatic: Bool

    public init(problem: String? = nil, pendingSince: Date? = nil, pendingVersion: String? = nil, location: String? = nil, automatic: Bool = true) {
      self.problem = problem; self.pendingSince = pendingSince; self.pendingVersion = pendingVersion; self.location = location
      self.automatic = automatic
    }
  }

  /// An update downloaded this long ago and still not installed is said.
  public static let pendingTooLong: TimeInterval = 6 * 3600

  public struct Warning: Equatable, Sendable {
    public var title: String
    public var detail: String
    /// The disk image is offered too: the updater may not be able to do it.
    public var offersDownload: Bool
  }

  /// "3 days", "5 hours": how long newer versions have been out.
  public static func duration(_ seconds: TimeInterval) -> String {
    let h = max(1, Int(seconds / 3600))
    if h < 48 { return String(localized: "\(h) hours") }
    return String(localized: "\(h / 24) days")
  }

  /// Why updates have not been installing, from what this app knows; nil when it knows nothing wrong.
  public static func reason(_ l: Local, now: Date) -> String? {
    if let location = l.location { return location }
    if let p = l.problem { return p }
    if let since = l.pendingSince, now.timeIntervalSince(since) > pendingTooLong {
      return l.pendingVersion.map { String(localized: "Version \($0) is downloaded and waits for Suslik to restart.") }
        ?? String(localized: "An update is downloaded and waits for Suslik to restart.")
    }
    if !l.automatic { return String(localized: "Automatic update checks are off (Settings ▸ General).") }
    return nil
  }

  /// The warning this app shows about itself, nil when there is nothing to say. `me`: the server's word on this device;
  /// `newer`: a newer version the server offers. [device]: "Mac" or "phone".
  public static func warning(me: UpdatesInfo.Device?, newer: String?, local: Local, device: String = "Mac", now: Date = Date()) -> Warning? {
    let why = reason(local, now: now)
    if let me, me.state == .stuck, me.behind > 0 {
      let title = device == "Mac" ? String(localized: "This Mac is \(me.behindText).") : String(localized: "This phone is \(me.behindText).")
      let out = me.behindSince.map { String(localized: "Newer versions have been out for \(duration(now.timeIntervalSince1970 - $0)).") }
      let detail = [out, why ?? String(localized: "Updates haven't been installing by themselves. Install this one now, or download it.")]
        .compactMap { $0 }.joined(separator: " ")
      return Warning(title: title, detail: detail, offersDownload: true)
    }
    guard let newer else { return nil }
    if let location = local.location ?? local.problem {
      return Warning(title: String(localized: "Suslik can't install version \(newer)."), detail: location, offersDownload: true)
    }
    if let since = local.pendingSince, now.timeIntervalSince(since) > pendingTooLong {
      return Warning(title: String(localized: "Version \(local.pendingVersion ?? newer) is ready to install."),
                     detail: String(localized: "It's downloaded and waits for Suslik to restart."), offersDownload: false)
    }
    return nil
  }

  /// A device's row on Settings ▸ Updates: its badge (nil: none) and the lines under it.
  public enum Tone: Sendable { case good, busy, warn }

  public static func row(_ d: UpdatesInfo.Device, now: Date = Date()) -> (badge: (text: String, tone: Tone)?, lines: [String]) {
    var lines: [String] = [d.version.map { String(localized: "Version \($0)") } ?? String(localized: "Version not reported")]
    let badge: (text: String, tone: Tone)?
    switch d.state {
    case .current: badge = (String(localized: "Up to date"), .good)
    case .behind:
      badge = (d.latest.map { String(localized: "Update available (\($0))") } ?? String(localized: "Update available"), .busy)
    case .stuck:
      badge = (d.behindText, .warn)
      if let since = d.behindSince {
        lines.append(String(localized: "Newer versions have been out for \(duration(now.timeIntervalSince1970 - since))."))
      }
      if let p = d.update?.problem { lines.append(p) }
    case .unknown: badge = nil
    }
    return (badge, lines)
  }

  /// The Mac app's disk image of the newest release, for when its updater cannot install it.
  public static let macDownload = URL(string: "https://github.com/jagajaga/suslik-mac/releases/latest/download/Suslik.dmg")!
}
