import Foundation

extension GatewayClient {
  public func logout() async throws { _ = try await call(try request("api/v1/auth/logout", method: "POST", json: [String: Any]())) }

  public func devices() async throws -> [DeviceInfo] { try decode([DeviceInfo].self, try await call(try request("api/v1/devices")), key: "devices") }

  public func revokeDevice(id: Int64) async throws { _ = try await call(try request("api/v1/devices/\(id)", method: "DELETE")) }

  public func passkeys() async throws -> [Passkey] { try decode([Passkey].self, try await call(try request("api/v1/passkeys")), key: "passkeys") }

  public func removePasskey(id: String) async throws {
    let safe = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))) ?? id
    _ = try await call(try request("api/v1/passkeys/\(safe)", method: "DELETE"))
  }

  public func serverSettings() async throws -> ServerSettings { try decode(ServerSettings.self, try await call(try request("api/v1/settings"))) }

  public func setTelegramMirror(_ on: Bool) async throws -> ServerSettings {
    try decode(ServerSettings.self, try await call(try request("api/v1/settings", method: "PATCH", json: ["telegramMirror": on])))
  }

  public func timeZone() async throws -> TimeZoneSetting? {
    do { return try decode(TimeZoneSetting.self, try await call(try request("api/v1/settings/time-zone"))) }
    catch let e as GatewayError where e.status == 404 { return nil }
  }

  public func setTimeZone(_ zone: String?) async throws -> TimeZoneSetting {
    let body: [String: Any] = ["override": zone.map { $0 as Any } ?? NSNull()]
    return try decode(TimeZoneSetting.self, try await call(try request("api/v1/settings/time-zone", method: "PUT", json: body)))
  }

  public func ttsInfo() async throws -> TTSInfo { try decode(TTSInfo.self, try await call(try request("api/v1/tts/voices"))) }

  public func ttsPreview(voice: String) async throws -> Data {
    try await call(try request("api/v1/tts/preview", method: "POST", json: ["voice": voice]), limit: timeouts.transfer)
  }

  public func speech(chatId: Int64, messageId: Int64, voice: String?) async throws -> Data {
    var body: [String: Any] = ["chatId": chatId, "messageId": messageId]
    if let voice, !voice.isEmpty { body["voice"] = voice }
    return try await call(try request("api/v1/tts", method: "POST", json: body), limit: timeouts.transfer)
  }

  public func pushStatus() async throws -> PushStatus { try decode(PushStatus.self, try await call(try request("api/v1/push"))) }

  public func registerApplePush(token: String) async throws {
    _ = try await call(try request("api/v1/push/apns", method: "PUT", json: ["token": token]))
  }

  public func forgetApplePush() async throws { _ = try await call(try request("api/v1/push/apns", method: "DELETE")) }

  public func reportDiagnostics(_ d: Diagnostics) async throws {
    var r = try request("api/v1/devices/diagnostics", method: "POST")
    r.setValue("application/json", forHTTPHeaderField: "Content-Type")
    r.httpBody = d.body
    _ = try await call(r)
  }

  public func exportChat(chatId: Int64) async throws -> ChatExport {
    try decode(ChatExport.self, try await call(try request("api/v1/chats/\(chatId)/export")))
  }

  public func regenerateAvatar(chatId: Int64) async throws {
    _ = try await call(try request("api/v1/chats/\(chatId)/avatar/regenerate", method: "POST", json: [String: Any]()))
  }

  public func retitleChat(chatId: Int64) async throws {
    _ = try await call(try request("api/v1/chats/\(chatId)/avatar/regenerate", method: "POST", json: ["retitle": true]))
  }

  public func useEmojiAvatar(chatId: Int64) async throws {
    _ = try await call(try request("api/v1/chats/\(chatId)/avatar/emoji", method: "POST", json: [String: Any]()))
  }

  public func updates() async throws -> UpdatesInfo? {
    try await UpdatesInfo.read { try await call(try request("api/v1/updates")) }
  }

  public func localChange(id: String, action: UpdatesInfo.Local.Action) async throws {
    var safe = CharacterSet.urlPathAllowed; safe.remove("/")
    let path = id.addingPercentEncoding(withAllowedCharacters: safe) ?? id
    _ = try await call(try request("api/v1/updates/local/\(path)", method: "POST", json: ["action": action.rawValue]))
  }

  public func setUpdateChannel(_ channel: UpdatesInfo.Channel) async throws -> UpdatesInfo.Channel {
    try UpdatesInfo.Channel.parse(try await call(try request("api/v1/updates/channel", method: "PUT", json: channel.body)))
  }

  public func memoryImport() async throws -> MemoryImport? {
    do { return try MemoryImport.parse(try await call(try request("api/v1/memory-import"))) }
    catch let e as GatewayError where e.status == 404 || e.status == 501 { return nil }
  }

  public func memoryImportCap() async throws -> MemoryCap? {
    do { return try MemoryCap.parse(try await call(try request("api/v1/memory-import/cap"))) }
    catch let e as GatewayError where [403, 404, 501].contains(e.status) { return nil }
  }

  public func setMemoryImportCap(_ cap: MemoryImport.Amount) async throws -> MemoryCap {
    try MemoryCap.parse(try await call(try request("api/v1/memory-import/cap", method: "PUT", json: MemoryCap.body(cap))))
  }
}
