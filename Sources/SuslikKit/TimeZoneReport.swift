import Foundation

/// The device's time zone, told to the server on every request to its API (`X-Suslik-Time-Zone`), so the server knows
/// where its owner is now (a reminder at 9 in the morning is 9 where he is). Read again for each request: a flight's
/// new zone is picked up without a restart.
public enum TimeZoneReport {
  public static let header = "X-Suslik-Time-Zone"

  /// The header's value for [zone]: its IANA id when it names a place (`Area/City`, `America/Argentina/Salta`);
  /// nil for anything else (`GMT`, `UTC`, `Etc/GMT+3`, a fixed offset), which says nothing of where he is.
  public static func value(_ zone: TimeZone = .autoupdatingCurrent) -> String? {
    looksLikeAPlace(zone.identifier) ? zone.identifier : nil
  }

  /// `Area/City`: two or more parts, the first of letters, each of letters, digits, `_`, `-` or `+`; not `Etc/…`.
  public static func looksLikeAPlace(_ id: String) -> Bool {
    guard id.count <= 64 else { return false }
    let parts = id.split(separator: "/", omittingEmptySubsequences: false)
    guard parts.count >= 2, let area = parts.first, area != "Etc", area.allSatisfy({ $0.isASCII && $0.isLetter }) else { return false }
    return parts.allSatisfy { p in !p.isEmpty && p.allSatisfy { c in c.isASCII && (c.isLetter || c.isNumber || c == "_" || c == "-" || c == "+") } }
  }

  /// Puts the header on [r] when it goes to the server's API ([api]: its address with `/api/v1/`) and the device's zone
  /// names a place.
  static func mark(_ r: inout URLRequest, api: String, zone: TimeZone = .autoupdatingCurrent) {
    guard let url = r.url?.absoluteString, url.hasPrefix(api), let v = value(zone) else { return }
    r.setValue(v, forHTTPHeaderField: header)
  }
}

/// GET/PUT /api/v1/settings/time-zone: the owner's current time zone as the server has it, where it came from, and
/// his own choice if he made one.
public struct TimeZoneSetting: Codable, Hashable, Sendable {
  /// Where a zone came from, as the server says it.
  public enum Source: Hashable, Sendable, Codable {
    /// He chose it.
    case manual
    /// A device of his reported it (`device` says which).
    case device
    /// His calendar's zone.
    case calendar
    /// The last one known, no device reporting now.
    case last
    /// The server's own default.
    case server
    /// A word this app does not know: shown as no source at all, never as it came.
    case other

    public init(_ raw: String) {
      switch raw {
      case "manual": self = .manual
      case "device": self = .device
      case "calendar": self = .calendar
      case "last": self = .last
      case "server": self = .server
      default: self = .other
      }
    }
    public init(from d: Decoder) throws { self.init((try? d.singleValueContainer().decode(String.self)) ?? "") }
    public func encode(to e: Encoder) throws {
      var c = e.singleValueContainer()
      try c.encode(raw)
    }
    var raw: String {
      switch self {
      case .manual: "manual"
      case .device: "device"
      case .calendar: "calendar"
      case .last: "last"
      case .server: "server"
      case .other: ""
      }
    }
  }

  /// The device a zone came from.
  public struct Device: Codable, Hashable, Sendable {
    public var id: Int64
    public var name: String
    enum CodingKeys: String, CodingKey { case id, name }
    public init(id: Int64, name: String) { self.id = id; self.name = name }
    public init(from d: Decoder) throws {
      let c = try d.container(keyedBy: CodingKeys.self)
      id = try c.decode(Int64.self, forKey: .id)
      name = (try? c.decode(String.self, forKey: .name)) ?? ""
    }
  }

  /// The zone the server would use with no choice of his.
  public struct Automatic: Codable, Hashable, Sendable {
    public var zone: String
    public var source: Source
    public var device: Device?
    enum CodingKeys: String, CodingKey { case zone, source, device }
    public init(zone: String, source: Source, device: Device? = nil) { self.zone = zone; self.source = source; self.device = device }
    public init(from d: Decoder) throws {
      let c = try d.container(keyedBy: CodingKeys.self)
      zone = try c.decode(String.self, forKey: .zone)
      source = (try? c.decode(Source.self, forKey: .source)) ?? .other
      device = try? c.decodeIfPresent(Device.self, forKey: .device)
    }
  }

  public var zone: String
  public var source: Source
  public var device: Device?
  /// Since when it has been this zone (unix seconds).
  public var since: TimeInterval?
  /// His own choice (`override`); nil: automatic.
  public var chosen: String?
  public var automatic: Automatic

  enum CodingKeys: String, CodingKey { case zone, source, device, since, chosen = "override", automatic }

  public init(zone: String, source: Source, device: Device? = nil, since: TimeInterval? = nil, chosen: String? = nil, automatic: Automatic) {
    self.zone = zone; self.source = source; self.device = device; self.since = since; self.chosen = chosen; self.automatic = automatic
  }

  public init(from d: Decoder) throws {
    let c = try d.container(keyedBy: CodingKeys.self)
    zone = try c.decode(String.self, forKey: .zone)
    source = (try? c.decode(Source.self, forKey: .source)) ?? .other
    device = try? c.decodeIfPresent(Device.self, forKey: .device)
    since = try? c.decodeIfPresent(TimeInterval.self, forKey: .since)
    chosen = try? c.decodeIfPresent(String.self, forKey: .chosen)
    automatic = (try? c.decodeIfPresent(Automatic.self, forKey: .automatic)) ?? Automatic(zone: zone, source: source, device: device)
  }

  /// Where a zone came from, in his words: "from this Mac" when [device] is this one ([thisDevice]: its id, when the
  /// app knows it; [deviceKind]: "Mac" / "iPhone"), "from <its name>" for another, "from your calendar", "last known",
  /// "server default", "set by you". nil for a source this app does not know.
  public static func words(_ source: Source, device: Device?, thisDevice: Int64?, deviceKind: String) -> String? {
    switch source {
    case .manual: return String(localized: "set by you")
    case .device:
      if let device, let thisDevice, device.id == thisDevice { return String(localized: "from this \(deviceKind)") }
      if let name = device?.name.trimmingCharacters(in: .whitespaces), !name.isEmpty { return String(localized: "from \(name)") }
      return String(localized: "from one of your devices")
    case .calendar: return String(localized: "from your calendar")
    case .last: return String(localized: "last known")
    case .server: return String(localized: "server default")
    case .other: return nil
    }
  }

  /// A zone's id as it reads: "America/New York" for America/New_York.
  public static func name(_ zone: String) -> String { zone.replacingOccurrences(of: "_", with: " ") }

  /// The zone and where it came from, as one line: "Pacific/Auckland · from this Mac".
  public func summary(thisDevice: Int64?, deviceKind: String) -> String {
    let n = Self.name(zone)
    return Self.words(source, device: device, thisDevice: thisDevice, deviceKind: deviceKind).map { "\(n) · \($0)" } ?? n
  }

  /// The chooser's first choice: "Automatic (Pacific/Auckland, from this Mac)".
  public func automaticChoice(thisDevice: Int64?, deviceKind: String) -> String {
    let n = Self.name(automatic.zone)
    guard let w = Self.words(automatic.source, device: automatic.device, thisDevice: thisDevice, deviceKind: deviceKind) else {
      return String(localized: "Automatic (\(n))")
    }
    return String(localized: "Automatic (\(n), \(w))")
  }
}
