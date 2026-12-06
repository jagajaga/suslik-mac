import Foundation

// feature: settings.backups
/// The page states the demo can show on Settings ▸ Backups (`DemoBackend.demoBackups`): each banner, each line's
/// variants and the old server. Invented data only.
public enum DemoBackupState: String, CaseIterable, Sendable {
  /// Everything fine, the key confirmed.
  case working
  /// Fine, but the key never confirmed: the demo starts here, so its key sheet can be tried.
  case keyNotConfirmed
  case notSetUp, failed, restoreFailed, notVerified, outOfDate, unknown
  case mirrorRefused, mirrorUnchecked, mirrorNew, mirrorNotChecked, mirrorLastFailed, noMirror
  /// The last backup partial (made in the day while the memory was busy).
  case partial
  /// A backup running now.
  case running
  /// Back up now pressed less than an hour ago.
  case tooSoon
  case noKey, keyUnreadable, keyNotText
  /// No restore test recorded; a failed one with no time.
  case noRestore, restoreFailedNoTime
  /// A server without the page's fields: status only.
  case oldServer
}

/// The demo's backups (GET /api/v1/connect's `backup`, POST /api/v1/connect/backup/now) and its backup key's two
/// signed changes. The key is invented and says so; nothing here is a real one.
struct DemoBackups: Sendable {
  /// The demo's backup key: 64 invented characters, 8 groups of 8.
  static let key = "Demo4Kq7NotRealXv9Lp2TswInventedm3Hc8RzeOnlyDemoWq5Bn7YdKey2026x"
  /// How long the demo's Back up now runs.
  static let runs: TimeInterval = 6

  var state: DemoBackupState = .keyNotConfirmed
  /// A Back up now's start (the last hour's).
  var started: TimeInterval?
  /// When the key was confirmed here (the demo's confirm).
  var confirmedAt: TimeInterval?

  /// BackupSummary now.
  func summary(_ t: TimeInterval) -> [String: Any] {
    let night = t - 5 * 3600 - 19 * 60
    var last: Any = ["at": Int(night), "ok": true, "result": "ok"] as [String: Any]
    var verified: Any = ["at": Int(night), "snapshotAt": NSNull()] as [String: Any]   // (no snapshot time: the note says the test's)
    var problem: Any = NSNull()
    var restore: Any = ["at": Int(night + 1200), "ok": true] as [String: Any]
    var mirror: Any = ["state": "ok", "lastOk": Int(night + 1800), "lastFailed": false] as [String: Any]
    var running: Any = NSNull()
    var after: Any = NSNull()
    var canNow = true, canKey = true
    var keyProblem: Any = NSNull()
    var confirmed = state != .keyNotConfirmed
    var confirmedWhen: Any = Int(self.confirmedAt ?? t - 9 * 86_400)
    if let s = started {
      if t - s < Self.runs { running = ["since": Int(s)] } else { last = ["at": Int(s + Self.runs), "ok": true, "result": "ok"] as [String: Any] }
      if t - s < 3600 { after = Int(s + 3600) }
    }
    if self.confirmedAt != nil { confirmed = true }
    switch state {
    case .working, .keyNotConfirmed: break
    case .notSetUp:
      last = NSNull(); verified = NSNull(); problem = "not_set_up"; restore = NSNull(); mirror = NSNull(); canNow = false
    case .failed: last = ["at": Int(night), "ok": false, "result": "failed"] as [String: Any]; problem = "failed"
    case .restoreFailed: restore = ["at": Int(night + 1200), "ok": false] as [String: Any]; problem = "restore_failed"
    case .notVerified: verified = NSNull(); restore = NSNull(); problem = "not_verified"
    case .outOfDate:
      verified = ["at": Int(night - 4 * 86_400), "snapshotAt": NSNull()] as [String: Any]
      restore = ["at": Int(night - 4 * 86_400), "ok": true] as [String: Any]
      problem = "out_of_date"
    case .unknown: last = NSNull(); problem = "unknown"
    case .mirrorRefused: mirror = ["state": "refused", "lastOk": NSNull(), "lastFailed": false] as [String: Any]
    case .mirrorUnchecked: mirror = ["state": "unchecked", "lastOk": Int(night - 86_400), "lastFailed": false] as [String: Any]
    case .mirrorNew: mirror = ["state": "new", "lastOk": NSNull(), "lastFailed": false] as [String: Any]
    case .mirrorNotChecked: mirror = ["state": NSNull(), "lastOk": NSNull(), "lastFailed": false] as [String: Any]
    case .mirrorLastFailed: mirror = ["state": "ok", "lastOk": Int(night - 86_400), "lastFailed": true] as [String: Any]
    case .noMirror: mirror = NSNull()
    case .partial: last = ["at": Int(t - 2 * 3600), "ok": true, "result": "partial"] as [String: Any]
    case .running: running = ["since": Int(t - 12 * 60)]
    case .tooSoon: after = Int(t + 41 * 60)
    case .noKey: canKey = false; keyProblem = "no_key"; confirmed = false
    case .keyUnreadable: canKey = false; keyProblem = "unreadable"; confirmed = false
    case .keyNotText: canKey = false; keyProblem = "not_text"; confirmed = false
    case .noRestore: restore = NSNull()
    case .restoreFailedNoTime: restore = ["at": NSNull(), "ok": false] as [String: Any]; problem = "restore_failed"
    case .oldServer:
      // As the server before the Backups page: #74's fields only.
      return ["keyExported": false, "offServer": true, "last": last, "verified": verified, "problem": problem,
              "vaultKey": ["state": "ok", "lostAt": NSNull(), "inBackup": true, "exported": false] as [String: Any]]
    }
    if !confirmed { confirmedWhen = NSNull() }
    return [
      "keyExported": false, "offServer": state != .notSetUp, "last": last, "verified": verified, "problem": problem,
      "vaultKey": ["state": "ok", "lostAt": NSNull(), "inBackup": true, "exported": false] as [String: Any],
      "restore": restore, "mirror": mirror, "running": running, "canBackUpNow": canNow, "backUpNowAfter": after,
      "canConfirmKey": canKey, "keyProblem": keyProblem, "keyConfirmed": confirmed, "keyConfirmedAt": confirmedWhen,
    ]
  }

  /// POST …/backup/now, as the server answers it.
  mutating func backUpNow(_ t: TimeInterval) throws -> [String: Any] {
    let s = summary(t)
    guard s["canBackUpNow"] as? Bool == true else {
      if state == .oldServer { throw Self.err(501, "not_enabled", "Back up now is not available on this server") }
      throw Self.err(409, "not_set_up", "Backups aren't set up on this server")
    }
    if !(s["running"] is NSNull) { throw Self.err(409, "running", "A backup is running now") }
    if let after = s["backUpNowAfter"] as? Int, Double(after) > t {
      throw Self.err(429, "too_soon", "One backup an hour can be started from the app", ["retryAfterSec": after - Int(t)])
    }
    if state == .running || state == .tooSoon { state = .working }
    started = t
    return ["started": true, "since": Int(t)]
  }

  /// `backup.key.export` applied: the key, or the refusal's code and fixed sentence.
  func export() -> (ok: Bool, code: String, message: String, key: String?) {
    switch state {
    case .noKey: (false, "no_key", "There is no backup key on this server yet.", nil)
    case .keyUnreadable: (false, "unreadable", "The backup key can't be read on the server just now.", nil)
    case .keyNotText: (false, "not_text", "The backup key isn't one line of plain characters, so the apps can't show it.", nil)
    case .notSetUp, .oldServer: (false, "not_enabled", "This server can't show its backup key in the app.", nil)
    default: (true, "", "This is your backup key. Keep it somewhere safe, off this server.", Self.key)
    }
  }

  /// `backup.key.confirm` applied: the groups typed back (JSON text, 1-based numbers) against the key.
  mutating func confirm(_ typed: String?, _ t: TimeInterval) -> (ok: Bool, code: String, message: String) {
    let groups = KeyText(Self.key).groups
    guard let typed, let o = (try? JSONSerialization.jsonObject(with: Data(typed.utf8))) as? [String: String], !o.isEmpty,
          o.count == min(KeyText.confirmCount, groups.count),
          o.allSatisfy({ k, v in Int(k).map { $0 >= 1 && $0 <= groups.count && groups[$0 - 1] == v } ?? false })
    else { return (false, "wrong_group", "Those groups don't match the backup key. Check your copy and try again.") }
    confirmedAt = t
    if state == .keyNotConfirmed { state = .working }
    return (true, "", "Backup key confirmed.")
  }

  static func err(_ status: Int, _ code: String, _ message: String, _ extra: [String: Any] = [:]) -> GatewayError {
    var b: [String: Any] = ["error": message, "code": code]
    b.merge(extra) { $1 }
    return GatewayError(status: status, message: message, body: try? JSONSerialization.data(withJSONObject: b),
                        retryAfter: extra["retryAfterSec"] as? Int)
  }
}

extension DemoBackend {
  /// The secrets change of the backup key that the demo's secrets took (DemoSecrets.keyChange), applied here: the
  /// answer gets its result, and an export's key goes into this one answer only, never into the change kept for polls.
  func applyBackupKeyChange(_ out: Data) -> Data {
    guard let c = account.secrets.keyChange else { return out }
    account.secrets.keyChange = nil
    guard var answer = account.secrets.changes[c.id] else { return out }
    let t = Date().timeIntervalSince1970
    var key: String?
    if c.op == "backup.key.export" {
      let r = account.connect.backups.export()
      answer["ok"] = r.ok; answer["message"] = r.message
      if !r.ok { answer["code"] = r.code }
      key = r.key
    } else {
      let r = account.connect.backups.confirm(c.secret, t)
      answer["ok"] = r.ok; answer["message"] = r.message
      if !r.ok { answer["code"] = r.code }
    }
    account.secrets.changes[c.id] = answer
    if let key { answer["key"] = key }
    return (try? JSONSerialization.data(withJSONObject: answer)) ?? out
  }

  /// For the captures and tests: Settings ▸ Backups in [state] (any Back up now or confirmation made is forgotten).
  public func demoBackups(_ state: DemoBackupState) {
    account.connect.backups = DemoBackups(state: state)
  }
}
