import Foundation

/// Account and system calls (devices, passkeys, server settings, read aloud, diagnostics, chat export and
/// pictures): the Settings window and the system integration use them. Kept apart from `Backend`'s chat calls.
public protocol AccountBackend: Sendable {
  /// Revokes this device's token on the server (Sign Out).
  func logout() async throws
  func devices() async throws -> [DeviceInfo]
  func revokeDevice(id: Int64) async throws
  func passkeys() async throws -> [Passkey]
  /// GET /api/v1/updates (feature: updates): nil from a server older than the call (404).
  func updates() async throws -> UpdatesInfo?
  /// POST /api/v1/updates/local/<id> (feature: updates): drop a blocked local change at the next update, or ask Suslik
  /// to rework it for the new release. 403 for anyone but the owner, 404 for an unknown change, 409 when the change is
  /// not blocked.
  func localChange(id: String, action: UpdatesInfo.Local.Action) async throws
  /// PUT /api/v1/updates/channel (feature: updates): the channel the server takes its releases from, as it now is. 400
  /// bad_channel, 403 owner_only, 503 connector_unreachable; 404 from a server older than the call.
  func setUpdateChannel(_ channel: UpdatesInfo.Channel) async throws -> UpdatesInfo.Channel
  func removePasskey(id: String) async throws
  /// POST /api/v1/pair/codes (feature: auth.pair): a fresh code another device signs in with (Connect a Device).
  func mintPairCode() async throws -> PairCode
  func serverSettings() async throws -> ServerSettings
  func setTelegramMirror(_ on: Bool) async throws -> ServerSettings
  /// GET /api/v1/settings/time-zone: the owner's current time zone and where it came from; nil from a server older
  /// than the call (404).
  func timeZone() async throws -> TimeZoneSetting?
  /// PUT /api/v1/settings/time-zone: his own zone ([zone], an IANA id), or automatic again (nil). 400 for a zone the
  /// server does not know.
  func setTimeZone(_ zone: String?) async throws -> TimeZoneSetting
  func ttsInfo() async throws -> TTSInfo
  /// The voice's short sample (Russian and English), as audio (MP3 by default).
  func ttsPreview(voice: String) async throws -> Data
  /// An answer read aloud in the chosen voice (nil: the server's default), as `speech(chatId:messageId:)`.
  func speech(chatId: Int64, messageId: Int64, voice: String?) async throws -> Data
  func reportDiagnostics(_ d: Diagnostics) async throws
  func exportChat(chatId: Int64) async throws -> ChatExport
  /// Queues a new picture for the chat (the chat event brings it).
  func regenerateAvatar(chatId: Int64) async throws
  /// Names the chat again from what is in it (the server's namer; its title is no longer his own).
  func retitleChat(chatId: Int64) async throws
  /// The chat's emoji on its colour, no picture.
  func useEmojiAvatar(chatId: Int64) async throws
  /// GET /api/v1/memory-import (feature: memory.page): nil when the server has none (404, an older server).
  func memoryImport() async throws -> MemoryImport?
  /// GET /api/v1/memory-import/cap (feature: memory.page): nil where it cannot be changed from the app (404, 501, an
  /// account that is not the owner): the cap is then shown read-only.
  func memoryImportCap() async throws -> MemoryCap?
  /// PUT /api/v1/memory-import/cap: applied at once; the answer is the cap and its new estimate.
  func setMemoryImportCap(_ cap: MemoryImport.Amount) async throws -> MemoryCap
  /// GET /api/v1/push (feature: notify.push): which push this server sends, and whether this device has a token.
  func pushStatus() async throws -> PushStatus
  /// PUT /api/v1/push/apns: this iPhone's APNs device token (hex). 501 while the server has no Apple key.
  func registerApplePush(token: String) async throws
  /// DELETE /api/v1/push/apns: no more Apple push for this device.
  func forgetApplePush() async throws
}

/// What GET /api/v1/push says. A server from before Apple push has no `apns` (false).
public struct PushStatus: Codable, Hashable, Sendable {
  public var fcm: Bool
  public var apns: Bool
  public var registered: Bool
  public init(fcm: Bool = false, apns: Bool = false, registered: Bool = false) { self.fcm = fcm; self.apns = apns; self.registered = registered }
  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    fcm = try c.decodeIfPresent(Bool.self, forKey: .fcm) ?? false
    apns = try c.decodeIfPresent(Bool.self, forKey: .apns) ?? false
    registered = try c.decodeIfPresent(Bool.self, forKey: .registered) ?? false
  }
  /// An APNs device token as the server wants it: lowercase hex.
  public static func hex(_ token: Data) -> String { token.map { String(format: "%02x", $0) }.joined() }
}

/// A signed-in device of this account (GET /api/v1/devices).
public struct DeviceInfo: Codable, Hashable, Sendable, Identifiable {
  public var id: Int64
  public var name: String = ""
  /// How it signed in: password, passkey, authelia.
  public var method: String = ""
  public var createdAt: TimeInterval = 0
  public var lastSeenAt: TimeInterval?
  public var current: Bool = false

  enum CodingKeys: String, CodingKey { case id, name, method, current, createdAt = "created_at", lastSeenAt = "last_seen_at" }

  public init(id: Int64, name: String, method: String = "password", createdAt: TimeInterval = 0, lastSeenAt: TimeInterval? = nil, current: Bool = false) {
    self.id = id; self.name = name; self.method = method; self.createdAt = createdAt; self.lastSeenAt = lastSeenAt; self.current = current
  }

  public init(from d: Decoder) throws {
    let c = try d.container(keyedBy: CodingKeys.self)
    id = try c.decode(Int64.self, forKey: .id)
    name = (try? c.decode(String.self, forKey: .name)) ?? ""
    method = (try? c.decode(String.self, forKey: .method)) ?? ""
    createdAt = (try? c.decode(TimeInterval.self, forKey: .createdAt)) ?? 0
    lastSeenAt = try? c.decodeIfPresent(TimeInterval.self, forKey: .lastSeenAt)
    current = (try? c.decode(Bool.self, forKey: .current)) ?? false
  }
}

public struct Passkey: Codable, Hashable, Sendable, Identifiable {
  public var id: String
  public var name: String = ""
  public var createdAt: TimeInterval = 0

  enum CodingKeys: String, CodingKey { case id, name, createdAt = "created_at" }

  public init(id: String, name: String, createdAt: TimeInterval) { self.id = id; self.name = name; self.createdAt = createdAt }

  public init(from d: Decoder) throws {
    let c = try d.container(keyedBy: CodingKeys.self)
    id = try c.decode(String.self, forKey: .id)
    name = (try? c.decode(String.self, forKey: .name)) ?? ""
    createdAt = (try? c.decode(TimeInterval.self, forKey: .createdAt)) ?? 0
  }
}

/// Account settings kept on the server (GET/PATCH /api/v1/settings).
public struct ServerSettings: Codable, Hashable, Sendable {
  public struct Mirror: Codable, Hashable, Sendable {
    /// Offered at all (the owner, with the mirror set up on the server).
    public var available: Bool = false
    public var enabled: Bool = false
    public init(available: Bool, enabled: Bool) { self.available = available; self.enabled = enabled }
    public init(from d: Decoder) throws {
      let c = try d.container(keyedBy: CodingKeys.self)
      available = (try? c.decode(Bool.self, forKey: .available)) ?? false
      enabled = (try? c.decode(Bool.self, forKey: .enabled)) ?? false
    }
  }
  public var telegramMirror = Mirror(available: false, enabled: false)

  public init(telegramMirror: Mirror) { self.telegramMirror = telegramMirror }
  public init(from d: Decoder) throws {
    let c = try d.container(keyedBy: CodingKeys.self)
    telegramMirror = (try? c.decode(Mirror.self, forKey: .telegramMirror)) ?? Mirror(available: false, enabled: false)
  }
}

/// GET /api/v1/tts/voices: the ElevenLabs voices the server offers and today's use against its limits.
public struct TTSInfo: Codable, Hashable, Sendable {
  public struct Voice: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var gender: String = ""
    public var description: String = ""
    public init(id: String, name: String, gender: String = "", description: String = "") {
      self.id = id; self.name = name; self.gender = gender; self.description = description
    }
    public init(from d: Decoder) throws {
      let c = try d.container(keyedBy: CodingKeys.self)
      id = try c.decode(String.self, forKey: .id)
      name = (try? c.decode(String.self, forKey: .name)) ?? id
      gender = (try? c.decode(String.self, forKey: .gender)) ?? ""
      description = (try? c.decode(String.self, forKey: .description)) ?? ""
    }
  }
  public struct Limits: Codable, Hashable, Sendable {
    public var perRequest: Int = 0
    public var perDay: Int = 0
    public init(perRequest: Int, perDay: Int) { self.perRequest = perRequest; self.perDay = perDay }
  }
  public var available: Bool = false
  public var defaultVoice: String = ""
  public var voices: [Voice] = []
  public var limits = Limits(perRequest: 0, perDay: 0)
  public var usedToday: Int = 0

  public init(available: Bool, defaultVoice: String, voices: [Voice], limits: Limits, usedToday: Int) {
    self.available = available; self.defaultVoice = defaultVoice; self.voices = voices; self.limits = limits; self.usedToday = usedToday
  }
  public init(from d: Decoder) throws {
    let c = try d.container(keyedBy: CodingKeys.self)
    available = (try? c.decode(Bool.self, forKey: .available)) ?? false
    defaultVoice = (try? c.decode(String.self, forKey: .defaultVoice)) ?? ""
    voices = (try? c.decode([Voice].self, forKey: .voices)) ?? []
    limits = (try? c.decode(Limits.self, forKey: .limits)) ?? Limits(perRequest: 0, perDay: 0)
    usedToday = (try? c.decode(Int.self, forKey: .usedToday)) ?? 0
  }

  /// Today's share of the daily limit, 0...1 (0 when there is no limit).
  public var usedFraction: Double { limits.perDay > 0 ? min(1, Double(usedToday) / Double(limits.perDay)) : 0 }
}

/// What this install tells the server about itself (POST /api/v1/devices/diagnostics). Only the gateway's known
/// fields (src/diagnostics.js) plus the flat `files` section; nothing secret.
public struct Diagnostics: Codable, Hashable, Sendable {
  public var appVersionName: String
  public var appVersionCode: Int?
  /// The Mac and its system ("MacBookPro18,2 · macOS 27.2"): the gateway has no field of its own for the system.
  public var model: String
  public var notificationsPermission: Bool
  public var notificationsEnabled: Bool
  /// The app keeps its live connection while its window is closed (it stays in the menu bar).
  public var backgroundConnection: Bool
  /// No push on the Mac: replies come over the live connection.
  public var pushActive: Bool = false
  public var files: [String: JSONValue] = [:]
  /// The app's own update check (flat: checkedAt, problem, pending, available), so the server can say why an install
  /// keeps an old version (src/update-health.js). Empty: not sent.
  public var updates: [String: JSONValue] = [:]

  public init(appVersionName: String, appVersionCode: Int?, model: String, notificationsPermission: Bool, notificationsEnabled: Bool,
              backgroundConnection: Bool, files: [String: JSONValue] = [:], updates: [String: JSONValue] = [:]) {
    self.appVersionName = appVersionName; self.appVersionCode = appVersionCode; self.model = model
    self.notificationsPermission = notificationsPermission; self.notificationsEnabled = notificationsEnabled
    self.backgroundConnection = backgroundConnection; self.files = files; self.updates = updates
  }

  enum CodingKeys: String, CodingKey {
    case appVersionName, appVersionCode, model, notificationsPermission, notificationsEnabled, backgroundConnection, pushActive, files, updates
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    appVersionName = try c.decode(String.self, forKey: .appVersionName)
    appVersionCode = try c.decodeIfPresent(Int.self, forKey: .appVersionCode)
    model = try c.decode(String.self, forKey: .model)
    notificationsPermission = try c.decode(Bool.self, forKey: .notificationsPermission)
    notificationsEnabled = try c.decode(Bool.self, forKey: .notificationsEnabled)
    backgroundConnection = try c.decode(Bool.self, forKey: .backgroundConnection)
    pushActive = try c.decodeIfPresent(Bool.self, forKey: .pushActive) ?? false
    files = try c.decodeIfPresent([String: JSONValue].self, forKey: .files) ?? [:]
    updates = try c.decodeIfPresent([String: JSONValue].self, forKey: .updates) ?? [:]
  }

  public func encode(to encoder: Encoder) throws {
    var c = encoder.container(keyedBy: CodingKeys.self)
    try c.encode(appVersionName, forKey: .appVersionName)
    try c.encodeIfPresent(appVersionCode, forKey: .appVersionCode)
    try c.encode(model, forKey: .model)
    try c.encode(notificationsPermission, forKey: .notificationsPermission)
    try c.encode(notificationsEnabled, forKey: .notificationsEnabled)
    try c.encode(backgroundConnection, forKey: .backgroundConnection)
    try c.encode(pushActive, forKey: .pushActive)
    try c.encode(files, forKey: .files)
    if !updates.isEmpty { try c.encode(updates, forKey: .updates) }
  }

  /// The body as sent (stable key order, so an unchanged report is recognised).
  public var body: Data {
    let e = JSONEncoder()
    e.outputFormatting = [.sortedKeys]
    return (try? e.encode(self)) ?? Data()
  }
}

/// Sends the diagnostics report when it changed, or again after [resend] (as the phone does).
public struct DiagnosticsGate: Sendable {
  public var resend: TimeInterval
  public private(set) var lastBody: Data?
  public private(set) var lastAt: Date?
  public init(resend: TimeInterval = 6 * 3600) { self.resend = resend }

  public func due(_ d: Diagnostics, now: Date = Date()) -> Bool {
    guard let lastBody, let lastAt else { return true }
    return lastBody != d.body || now.timeIntervalSince(lastAt) >= resend
  }

  public mutating func sent(_ d: Diagnostics, at now: Date = Date()) { lastBody = d.body; lastAt = now }
}

/// Sends this install's report (settings.diagnostics) (each app collects its own: the Mac's model and update check, the iPhone's push): on
/// launch and activation when it changed or is due again (`report`), or now from Settings (`sendNow`).
@MainActor public enum DiagnosticsSender {
  private static var gate = DiagnosticsGate()
  private static var sending = false

  /// Settings' Send Now: the report now, whatever was sent before; throws what stopped it.
  public static func sendNow(_ d: Diagnostics, to backend: AccountBackend) async throws {
    try await backend.reportDiagnostics(d)
    gate.sent(d)
  }

  /// The report collected now, sent when it changed or is due again ([force]: always).
  public static func report(to backend: AccountBackend?, force: Bool = false, collect: @escaping @MainActor () async -> Diagnostics) {
    guard let backend, !sending else { return }
    sending = true
    Task {
      defer { sending = false }
      let d = await collect()
      guard force || gate.due(d) else { return }
      if (try? await backend.reportDiagnostics(d)) != nil { gate.sent(d) }
    }
  }
}

public struct ChatExport: Codable, Hashable, Sendable {
  public var filename: String
  public var markdown: String
  public init(filename: String, markdown: String) { self.filename = filename; self.markdown = markdown }
}

/// A backend without these calls (test doubles) answers "not available".
public extension AccountBackend {
  private func none() -> GatewayError { GatewayError(status: 501, message: String(localized: "Not available on this server")) }
  func logout() async throws { throw none() }
  func devices() async throws -> [DeviceInfo] { throw none() }
  func revokeDevice(id: Int64) async throws { throw none() }
  func passkeys() async throws -> [Passkey] { throw none() }
  func updates() async throws -> UpdatesInfo? { nil }
  func localChange(id: String, action: UpdatesInfo.Local.Action) async throws { throw none() }
  func setUpdateChannel(_ channel: UpdatesInfo.Channel) async throws -> UpdatesInfo.Channel { throw none() }
  func removePasskey(id: String) async throws { throw none() }
  func mintPairCode() async throws -> PairCode { throw none() }
  func serverSettings() async throws -> ServerSettings { throw none() }
  func setTelegramMirror(_ on: Bool) async throws -> ServerSettings { throw none() }
  func timeZone() async throws -> TimeZoneSetting? { nil }
  func setTimeZone(_ zone: String?) async throws -> TimeZoneSetting { throw none() }
  func ttsInfo() async throws -> TTSInfo { throw none() }
  func ttsPreview(voice: String) async throws -> Data { throw none() }
  func speech(chatId: Int64, messageId: Int64, voice: String?) async throws -> Data {
    guard let b = self as? Backend else { throw none() }
    return try await b.speech(chatId: chatId, messageId: messageId)
  }
  func reportDiagnostics(_ d: Diagnostics) async throws { throw none() }
  func exportChat(chatId: Int64) async throws -> ChatExport { throw none() }
  func regenerateAvatar(chatId: Int64) async throws { throw none() }
  func retitleChat(chatId: Int64) async throws { throw none() }
  func useEmojiAvatar(chatId: Int64) async throws { throw none() }
  func memoryImport() async throws -> MemoryImport? { nil }
  func memoryImportCap() async throws -> MemoryCap? { nil }
  func setMemoryImportCap(_ cap: MemoryImport.Amount) async throws -> MemoryCap { throw none() }
  func pushStatus() async throws -> PushStatus { PushStatus() }
  func registerApplePush(token: String) async throws { throw none() }
  func forgetApplePush() async throws {}
}
