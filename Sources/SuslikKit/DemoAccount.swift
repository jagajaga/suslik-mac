import Foundation

/// The demo account's devices, passkeys, server settings and Settings ▸ Secrets (DemoSecrets.swift).
public struct DemoAccount: Sendable {
  var devices: [DeviceInfo]
  var passkeys: [Passkey]
  var settings = ServerSettings(telegramMirror: .init(available: true, enabled: true))
  var ttsUsed = 12_480
  var diagnostics: Diagnostics?
  var loggedOut = false
  var secrets = DemoSecrets()
  /// Settings ▸ Connections (DemoConnections.swift).
  var connect = DemoConnections()
  /// The Memory page's import (feature: memory.import, memory.page): Gmail, as its connections have it; the captures
  /// step through the states.
  var memoryImport = MemoryImport.Demo.importingGmail

  init(now: Date = Date()) {
    let t = now.timeIntervalSince1970
    devices = [
      DeviceInfo(id: 31, name: "Mac · Alex's MacBook Pro", method: "password", createdAt: t - 9 * 86_400, lastSeenAt: t, current: true),
      DeviceInfo(id: 27, name: "Pixel 9 Pro", method: "passkey", createdAt: t - 60 * 86_400, lastSeenAt: t - 420),
      DeviceInfo(id: 12, name: "Galaxy Tab S9", method: "password", createdAt: t - 120 * 86_400, lastSeenAt: t - 18 * 86_400),
    ]
    passkeys = [Passkey(id: "pk_pixel", name: "Pixel 9 Pro", createdAt: t - 60 * 86_400)]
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

  public func removePasskey(id: String) async throws {
    guard account.passkeys.contains(where: { $0.id == id }) else { throw GatewayError(status: 404, message: "Passkey not found") }
    account.passkeys.removeAll { $0.id == id }
  }

  public func serverSettings() async throws -> ServerSettings { account.settings }

  public func memoryImport() async throws -> MemoryImport? { MemoryImport.demo(account.memoryImport) }

  /// Shows [demo] from now on (the captures step through them).
  public func showMemoryImport(_ demo: MemoryImport.Demo) { account.memoryImport = demo }

  public func setTelegramMirror(_ on: Bool) async throws -> ServerSettings {
    guard account.settings.telegramMirror.available else { throw GatewayError(status: 409, message: "The Telegram mirror is not available for this account") }
    account.settings.telegramMirror.enabled = on
    return account.settings
  }

  public func ttsInfo() async throws -> TTSInfo {
    TTSInfo(available: true, defaultVoice: "EXAVITQu4vr4xnSDxMaL", voices: [
      .init(id: "EXAVITQu4vr4xnSDxMaL", name: "Sarah", gender: "female", description: "Warm, calm, clear", descriptionRu: "Тёплый, спокойный, чёткий"),
      .init(id: "Xb7hH8MSUJpSbSDYk0k2", name: "Alice", gender: "female", description: "Confident, British", descriptionRu: "Уверенный, британский"),
      .init(id: "pFZP5JQG7iQjIQuC4Bku", name: "Lily", gender: "female", description: "Soft, velvety", descriptionRu: "Мягкий, бархатный"),
      .init(id: "nPczCjzI2devNBz1zQrb", name: "Brian", gender: "male", description: "Deep, steady", descriptionRu: "Низкий, ровный"),
      .init(id: "onwK4e9ZLuTAKqWW03F9", name: "Daniel", gender: "male", description: "Measured, newsreader", descriptionRu: "Размеренный, дикторский"),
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
