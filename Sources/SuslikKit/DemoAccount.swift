import Foundation

/// The demo account's devices, passkeys, server settings and Settings ▸ Secrets (DemoSecrets.swift).
public struct DemoAccount: Sendable {
  var devices: [DeviceInfo]
  var passkeys: [Passkey]
  var settings = ServerSettings(telegramMirror: .init(available: true, enabled: true))
  /// Settings' time zone: this device's, until he chooses one.
  var timeZoneOverride: String?
  var ttsUsed = 12_480
  var diagnostics: Diagnostics?
  var loggedOut = false
  var secrets = DemoSecrets()
  /// Settings ▸ Connections (DemoConnections.swift).
  var connect = DemoConnections()
  /// Memory ▸ each source's setup (DemoMemorySources.swift).
  var sources = DemoMemorySources()
  /// The Memory page's import (feature: memory.page): Gmail, as its connections have it; the captures
  /// step through the states.
  var memoryImport = MemoryImport.Demo.importingGmail
  /// The caps he set from the app, by mode (feature: memory.page): the demo's import is counted at them from then on.
  var capSet: [MemoryCap.Mode: MemoryImport.Amount] = [:]
  /// Settings ▸ Updates (feature: updates): an update waiting, or (`demoUpdates(upToDate: true)`) up to date.
  var updatesUpToDate = false
  /// A development build with what changed day by day (the pictures' third state of Settings ▸ Updates).
  var updatesDevelopment = false
  /// The demo's local changes, as the app changed them (feature: updates): nil until it does.
  var localChanges: UpdatesInfo.Local?
  /// This device far behind its releases (the pictures of the update warning).
  var updatesBehind = false
  /// The server's update channel, as the app set it (feature: updates).
  var updateChannel = UpdatesInfo.Channel.stable

  init(now: Date = Date()) {
    let t = now.timeIntervalSince1970
    devices = [
      // This device: the app's own kind, so its "This Mac" / "This iPhone" badge names the device it is on.
      DeviceInfo(id: 31, name: Self.thisDevice, method: "password", createdAt: t - 9 * 86_400, lastSeenAt: t, current: true),
      DeviceInfo(id: 27, name: "Pixel 9 Pro", method: "passkey", createdAt: t - 60 * 86_400, lastSeenAt: t - 420),
      DeviceInfo(id: 12, name: "Galaxy Tab S9", method: "password", createdAt: t - 120 * 86_400, lastSeenAt: t - 18 * 86_400),
    ]
    passkeys = [Passkey(id: "pk_pixel", name: "Pixel 9 Pro", createdAt: t - 60 * 86_400)]
  }

  static var thisDevice: String {
    #if os(iOS)
    "iPhone · Alex's iPhone"
    #else
    "Mac · Alex's MacBook Pro"
    #endif
  }
}

extension DemoBackend {
  public func logout() async throws { account.loggedOut = true }

  public func devices() async throws -> [DeviceInfo] { account.devices }

  public func revokeDevice(id: Int64) async throws {
    guard account.devices.contains(where: { $0.id == id }) else { throw GatewayError(status: 404, message: "Device not found") }
    account.devices.removeAll { $0.id == id }
  }

  public func passkeys() async throws -> [Passkey] { account.passkeys }

  /// An invented code, a quarter of an hour long (the demo has no server to sign another device in to).
  public func mintPairCode() async throws -> PairCode { PairCode(code: "K7MP4QXR", expires: Date().addingTimeInterval(15 * 60)) }
  /// The address the demo's Connect a Device shows: an example one (the demo's own is not a server).
  public static let pairServer = "https://suslik.example.com"

  public func updates() async throws -> UpdatesInfo? {
    let app = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0.0"
    var info: UpdatesInfo
    if account.updatesDevelopment { info = UpdatesInfo.Demo.development(app: app) }
    else if account.updatesUpToDate { info = UpdatesInfo.Demo.upToDate(app: app) }
    else {
      info = UpdatesInfo.Demo.updateAvailable(app: app)
      if let changed = account.localChanges { info.server?.local = changed }
      info.devices = UpdatesInfo.Demo.devices(app: app, behind: account.updatesBehind)
    }
    info.channel = account.updateChannel
    return info
  }

  public func setUpdateChannel(_ channel: UpdatesInfo.Channel) async throws -> UpdatesInfo.Channel {
    account.updateChannel = channel
    return channel
  }

  /// As the server does: only a blocked change can be dropped or reworked. Dropping it lets the update go ahead.
  public func localChange(id: String, action: UpdatesInfo.Local.Action) async throws {
    var local = account.localChanges ?? UpdatesInfo.Demo.local
    guard let i = local.changes.firstIndex(where: { $0.id == id }) else { throw GatewayError(status: 404, message: "No such local change") }
    guard local.changes[i].state == .blocked else {
      throw GatewayError(status: 409, message: String(localized: "Only a change that blocks the update can be changed"))
    }
    if action == .drop {
      local.changes[i].state = .dropped
      if local.waiting?.patch == id { local.waiting = nil }
    }
    // The server keeps the rework he asked for (and since when), for every device.
    if action == .rework, local.waiting?.patch == id { local.waiting?.rework = UpdatesInfo.Local.Waiting.Rework(state: .asked, at: Date()) }
    account.localChanges = local
  }

  /// For the captures and tests: the waiting update's rework asked for (an hour ago) or ready, or none.
  public func demoRework(_ state: UpdatesInfo.Local.Waiting.Rework.State?, now: Date = Date()) {
    var local = UpdatesInfo.Demo.local
    local.waiting?.rework = state.map { .init(state: $0, at: now.addingTimeInterval(-3600)) }
    // As the server: once its reworked version is kept, the change no longer holds the update back.
    if state == .ready, let i = local.changes.firstIndex(where: { $0.id == local.waiting?.patch }) { local.changes[i].state = .reworked }
    account.localChanges = local
  }

  /// The pictures' second state of Settings ▸ Updates.
  public func demoUpdates(upToDate: Bool, development: Bool = false, behind: Bool = false) {
    account.updatesUpToDate = upToDate; account.updatesDevelopment = development; account.localChanges = nil
    account.updatesBehind = behind
  }

  public func removePasskey(id: String) async throws {
    guard account.passkeys.contains(where: { $0.id == id }) else { throw GatewayError(status: 404, message: "Passkey not found") }
    account.passkeys.removeAll { $0.id == id }
  }

  public func serverSettings() async throws -> ServerSettings { account.settings }

  public func memoryImport() async throws -> MemoryImport? {
    var m = MemoryImport.demo(account.memoryImport)
    // A cap set from the app: the import counts at it (the time left scales as the server's does).
    if let c = demoCap(m), let set = account.capSet[c.mode] {
      m.secondsLeft = c.seconds(at: set)
      m.cap = set
    }
    return m
  }

  /// The demo's cap: its import's own (a subscription's share or the API key's dollars), with the setup's choices.
  func demoCap(_ m: MemoryImport) -> MemoryCap? {
    guard let cap = m.cap else { return nil }
    let mode: MemoryCap.Mode = m.ai == .subscription ? .subscription : .apiKey
    return MemoryCap(mode: mode, cap: cap, source: "setup", seconds: m.secondsLeft, usd: m.usdLeft, estimateCap: cap, episodesLeft: m.left)
  }

  public func memoryImportCap() async throws -> MemoryCap? {
    let m = MemoryImport.demo(account.memoryImport)
    guard var c = demoCap(m) else { return nil }
    if let set = account.capSet[c.mode] { c.seconds = c.seconds(at: set); c.cap = set; c.estimateCap = set; c.source = "owner" }
    return c
  }

  public func setMemoryImportCap(_ cap: MemoryImport.Amount) async throws -> MemoryCap {
    guard let c = demoCap(MemoryImport.demo(account.memoryImport)) else { throw GatewayError(status: 501, message: "Not available on this server") }
    if let p = c.problem(cap) {
      let words = switch p {
      case .wrongKind: c.mode == .subscription ? "A subscription's cap is a share of the week" : "An API key's cap is dollars a day or a month"
      case .notWhole: c.mode == .subscription ? "A whole percent, please" : "Whole dollars, please"
      case .tooLow, .tooHigh: c.mode == .subscription ? "Between 1% and 99%" : "Between $1 and $999999"
      }
      throw GatewayError(status: 400, message: words)
    }
    account.capSet[c.mode] = cap
    return try await memoryImportCap()!
  }

  /// Shows [demo] from now on (the captures step through them).
  public func showMemoryImport(_ demo: MemoryImport.Demo) { account.memoryImport = demo }

  public func timeZone() async throws -> TimeZoneSetting? {
    let this = account.devices.first(where: \.current).map { TimeZoneSetting.Device(id: $0.id, name: $0.name) }
    let auto = TimeZoneSetting.Automatic(zone: "Pacific/Auckland", source: .device, device: this)
    guard let o = account.timeZoneOverride else { return TimeZoneSetting(zone: auto.zone, source: .device, device: this, automatic: auto) }
    return TimeZoneSetting(zone: o, source: .manual, chosen: o, automatic: auto)
  }

  public func setTimeZone(_ zone: String?) async throws -> TimeZoneSetting {
    if let zone, TimeZone(identifier: zone) == nil { throw GatewayError(status: 400, message: "Unknown time zone") }
    account.timeZoneOverride = zone
    return try await timeZone()!
  }

  public func setTelegramMirror(_ on: Bool) async throws -> ServerSettings {
    guard account.settings.telegramMirror.available else { throw GatewayError(status: 409, message: "The Telegram mirror is not available for this account") }
    account.settings.telegramMirror.enabled = on
    return account.settings
  }

  public func ttsInfo() async throws -> TTSInfo {
    TTSInfo(available: true, defaultVoice: "EXAVITQu4vr4xnSDxMaL", voices: [
      .init(id: "EXAVITQu4vr4xnSDxMaL", name: "Sarah", gender: "female", description: "Warm, calm, clear"),
      .init(id: "Xb7hH8MSUJpSbSDYk0k2", name: "Alice", gender: "female", description: "Confident, British"),
      .init(id: "pFZP5JQG7iQjIQuC4Bku", name: "Lily", gender: "female", description: "Soft, velvety"),
      .init(id: "nPczCjzI2devNBz1zQrb", name: "Brian", gender: "male", description: "Deep, steady"),
      .init(id: "onwK4e9ZLuTAKqWW03F9", name: "Daniel", gender: "male", description: "Measured, newsreader"),
    ], limits: .init(perRequest: 5_000, perDay: 40_000), usedToday: account.ttsUsed)
  }

  /// A short two-note chime (WAV) stands in for the voice sample.
  public func ttsPreview(voice: String) async throws -> Data {
    account.ttsUsed += 74
    return DemoAudio.chime(seed: voice.unicodeScalars.reduce(0) { $0 + Int($1.value) })
  }

  public func reportDiagnostics(_ d: Diagnostics) async throws { account.diagnostics = d }

  public func exportChat(chatId: Int64) async throws -> ChatExport {
    guard let c = chatList.first(where: { $0.id == chatId }) else { throw GatewayError(status: 404, message: "Chat not found") }
    var md = "# \(c.displayTitle)\n\n"
    let f = DateFormatter()
    f.dateFormat = "yyyy-MM-dd HH:mm"
    for m in msgs[chatId] ?? [] {
      md += "**\(m.fromBot ? "Суслик" : "You")** · \(f.string(from: Date(timeIntervalSince1970: m.date)))\n\n\(m.text)\n\n"
      for a in m.attachments { md += "📎 \(a.name)\n\n" }
    }
    let day = DateFormatter()
    day.dateFormat = "yyyy-MM-dd"
    let slug = c.displayTitle.lowercased().map { $0.isLetter || $0.isNumber ? String($0) : "-" }.joined()
    return ChatExport(filename: "\(slug)-\(day.string(from: Date())).md", markdown: md)
  }

  public func regenerateAvatar(chatId: Int64) async throws {
    guard let i = chatList.firstIndex(where: { $0.id == chatId }) else { throw GatewayError(status: 404, message: "Chat not found") }
    chatList[i].avatar.fileId = "demo-photo"
    chatList[i].avatar.version += 1
    emit(.chat(chatList[i]))
  }

  public func retitleChat(chatId: Int64) async throws {
    guard let i = chatList.firstIndex(where: { $0.id == chatId }) else { throw GatewayError(status: 404, message: "Chat not found") }
    let words = (msgs[chatId] ?? []).last(where: { !$0.text.isEmpty })?.text.split(separator: " ").prefix(4).joined(separator: " ")
    chatList[i].title = words.map { String($0) } ?? "Untitled chat"
    emit(.chat(chatList[i]))
  }

  public func useEmojiAvatar(chatId: Int64) async throws {
    guard let i = chatList.firstIndex(where: { $0.id == chatId }) else { throw GatewayError(status: 404, message: "Chat not found") }
    chatList[i].avatar.fileId = nil
    chatList[i].avatar.version += 1
    emit(.chat(chatList[i]))
  }

  /// Demo only: the bot posts an inbox item now (the live event the server sends).
  public func demoInboxArrives(id: String) { emit(.inbox(id)) }
}

enum DemoAudio {
  /// 0.6 s, two soft notes, 16-bit mono PCM in a WAV container.
  static func chime(seed: Int) -> Data {
    let rate = 22_050, count = rate * 6 / 10
    let base = 523.25 * pow(2, Double(seed % 5) / 12)
    var samples = [Int16](repeating: 0, count: count)
    for i in 0..<count {
      let t = Double(i) / Double(rate)
      let f = t < 0.28 ? base : base * 1.25
      let local = t < 0.28 ? t : t - 0.28
      let env = exp(-local * 7) * min(1, local * 200)
      samples[i] = Int16(max(-1, min(1, sin(2 * .pi * f * t) * env * 0.35)) * 32_000)
    }
    var d = Data()
    func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
    func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
    let bytes = UInt32(count * 2)
    d.append(contentsOf: Array("RIFF".utf8)); u32(36 + bytes); d.append(contentsOf: Array("WAVE".utf8))
    d.append(contentsOf: Array("fmt ".utf8)); u32(16); u16(1); u16(1); u32(UInt32(rate)); u32(UInt32(rate * 2)); u16(2); u16(16)
    d.append(contentsOf: Array("data".utf8)); u32(bytes)
    for s in samples { withUnsafeBytes(of: s.littleEndian) { d.append(contentsOf: $0) } }
    return d
  }
}
