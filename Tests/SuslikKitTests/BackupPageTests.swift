// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation
import Testing
@testable import SuslikKit

/// Settings ▸ Backups worked out from invented summaries (BackupPage): every banner in its order, each line's words, Back
/// up now's state and answers, the key's part; then the summary as the server sends it, the key's groups, and the demo
/// server's page, Back up now and key changes. feature: settings.backups
@MainActor @Suite struct BackupPageTests {
  typealias S = Extensions.BackupSummary
  static let now = Date(timeIntervalSince1970: 1796464800)
  static var cal: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }
  static let en = Locale(identifier: "en_GB")
  static func page(_ s: S) -> BackupPage { BackupPage(s, now: now, calendar: cal, locale: en) }

  /// All fine: backed up and proven, a second copy in sync, Back up now offered, the key confirmed.
  static var fine: S {
    let t = now.timeIntervalSince1970
    return S(offServer: true, last: .init(at: t - 5 * 3600, ok: true), lastResult: .ok, verified: .init(at: t - 4 * 3600, snapshotAt: nil),
             problem: nil, hasPage: true, restore: .init(at: t - 4 * 3600, ok: true), mirror: .init(state: .ok, lastOk: t - 4 * 3600),
             canBackUpNow: true, canConfirmKey: true, keyConfirmed: true, keyConfirmedAt: t - 9 * 86_400)
  }

  static func with(_ f: (inout S) -> Void) -> S { var s = fine; f(&s); return s }

  // MARK: the banner

  @Test func theBannerSaysTheFirstThatApplies() {
    #expect(Self.page(Self.fine).banner.kind == .working)
    #expect(Self.page(Self.fine).banner.text == "Backups are working.")
    let problems: [(S.Problem, BackupPage.BannerKind, String, String)] = [
      (.notSetUp, .notSetUp, "Backups aren't set up on this server.", "Not set up"),
      (.failed, .failed, "The last backup failed.", "Last backup failed"),
      (.restoreFailed, .restoreFailed, "The last restore test failed, so the backup may not restore.", "Restore test failed"),
      (.notVerified, .notVerified, "No backup has been proven to restore yet.", "Not proven yet"),
      (.outOfDate, .outOfDate, "No backup has been proven to restore in the last 3 days.", "Out of date"),
      (.unknown, .unknown, "Suslik can't check the backups right now.", "Can't check"),
    ]
    for (p, kind, text, short) in problems {
      // The problem comes first, even with the key unconfirmed and the second copy refused.
      let b = Self.page(Self.with { $0.problem = p; $0.keyConfirmed = false; $0.mirror = .init(state: .refused) }).banner
      #expect(b.kind == kind && b.text == text && b.short == short)
    }
    // Then the key, before the second copy.
    let key = Self.page(Self.with { $0.keyConfirmed = false; $0.mirror = .init(state: .refused) }).banner
    #expect(key.kind == .keyNotConfirmed && key.text == "Backup key not confirmed. Without it, backups can't be restored." && key.short == "Key not confirmed")
    // A key that can't be read counts as not confirmed too.
    #expect(Self.page(Self.with { $0.keyConfirmed = false; $0.canConfirmKey = false; $0.keyProblem = .unreadable }).banner.kind == .keyNotConfirmed)
    // Then the second copy.
    let refused = Self.page(Self.with { $0.mirror = .init(state: .refused) }).banner
    #expect(refused.text == "The second copy isn't being made." && refused.short == "Second copy refused")
    let unchecked = Self.page(Self.with { $0.mirror = .init(state: .unchecked) }).banner
    #expect(unchecked.text == "Suslik couldn't check the second copy." && unchecked.short == "Second copy not checked")
    #expect(Self.page(Self.with { $0.mirror = .init(state: .new) }).banner.kind == .working)
    #expect(Self.page(Self.fine).banner.short == "Working")
  }

  /// Unknown, a summary missing its `problem` and no summary at all never read fine.
  @Test func unknownNeverReadsFine() throws {
    let old = try #require(S(J(["keyExported": false, "offServer": true, "last": ["at": 1, "ok": true]] as [String: Any])))
    #expect(old.problem == .unknown && Self.page(old).banner.kind == .unknown)
    let odd = try #require(S(J(["offServer": true, "problem": "on_fire", "last": NSNull()] as [String: Any])))
    #expect(odd.problem == .unknown && Self.page(odd).banner.tone != .good)
    let none = try #require(S(J(["offServer": true, "problem": NSNull(), "last": NSNull()] as [String: Any])))
    #expect(none.problem == nil)
    let model = BackupsModel(backend: DemoBackend(wordDelay: 0))
    #expect(model.page.banner.kind == .unknown, "nothing read yet is not fine")
  }

  // MARK: the lines

  @Test func lastBackupAndRunning() {
    let p = Self.page(Self.fine)
    #expect(p.lastBackup.title == "Last backup" && p.lastBackup.value == "05:00 · 5 h ago" && p.lastBackup.detail == "Worked")
    #expect(p.running == nil)
    #expect(Self.page(Self.with { $0.lastResult = .partial }).lastBackup.detail == "Partial: Suslik's memory was busy, so this backup left it out")
    #expect(Self.page(Self.with { $0.lastResult = .failed; $0.last?.ok = false }).lastBackup.detail == "Failed")
    // An older server without `result`: ok says it.
    #expect(Self.page(Self.with { $0.lastResult = nil; $0.last?.ok = false }).lastBackup.detail == "Failed")
    #expect(Self.page(Self.with { $0.last = nil }).lastBackup.value == "No backup yet")
    let r = Self.page(Self.with { $0.running = .init(since: Self.now.timeIntervalSince1970 - 30 * 60) }).running
    #expect(r?.title == "Running" && r?.value == "Since 09:30")
    // Earlier days: day and time, then the age.
    let old = Self.page(Self.with { $0.last = .init(at: Self.now.timeIntervalSince1970 - 7 * 86_400, ok: true) })
    #expect(old.lastBackup.value == "28 Nov, 10:00 · 7 days ago")
  }

  @Test func restoreTestWords() {
    let t = Self.now.timeIntervalSince1970
    #expect(Self.page(Self.with { $0.restore = nil }).restoreTest.value == "No restore test recorded")
    #expect(Self.page(Self.fine).restoreTest.value == "Restored fine · 06:00 · 4 h ago")
    #expect(Self.page(Self.with { $0.restore = .init(at: t - 3600, ok: false) }).restoreTest.value == "Failed · 09:00 · 1 h ago")
    #expect(Self.page(Self.with { $0.restore = .init(at: nil, ok: false) }).restoreTest.value == "Failed")
    #expect(Self.page(Self.fine).proven == "Proven restorable: the backup of 06:00.")
    #expect(Self.page(Self.with { $0.verified = nil }).proven == nil)
  }

  @Test func whereBackupsGo() {
    #expect(Self.page(Self.fine).mainCopy.value == "Off this server")
    #expect(Self.page(Self.with { $0.offServer = false }).mainCopy.value == "Not set up")
    func second(_ m: S.Mirror?) -> BackupPage.Line { Self.page(Self.with { $0.mirror = m }).secondCopy }
    #expect(second(nil).value == "Not set up")
    #expect(second(.init(state: nil)).value == "Not checked yet")
    #expect(second(.init(state: .ok, lastOk: Self.now.timeIntervalSince1970 - 600)).value == "In sync · 09:50 · 10 min ago")
    #expect(second(.init(state: .ok, lastOk: Self.now.timeIntervalSince1970 - 600)).detail == nil)
    #expect(second(.init(state: .ok, lastOk: nil, lastFailed: true)).detail == "The last sync didn't finish; it tries again tonight")
    #expect(second(.init(state: .new)).value == "Making the first copy")
    #expect(second(.init(state: .refused)).value == "Refused: that place holds other files or another backup, so nothing was copied")
    #expect(second(.init(state: .unchecked)).value == "Couldn't check it; it tries again tonight")
  }

  /// A place made by hand on the server's command line reads as the name the server gives it (trimmed), and as the
  /// fixed sentence when it gives none or only blanks.
  @Test func aPlaceMadeByHandShowsTheServersName() throws {
    func place(_ d: [String: Any]) throws -> BackupPage.Line? {
      var j = DemoBackups(state: .working).summary(Self.now.timeIntervalSince1970)
      j["destination"] = d
      return Self.page(try #require(S(J(j)))).destination
    }
    let fallback = "A place set up on the server's command line"
    #expect(try place(["kind": "remote", "label": "Dropbox"])?.value == "Dropbox")
    #expect(try place(["kind": "remote", "label": "  An SFTP server (backup.example.net)\n"])?.value == "An SFTP server (backup.example.net)")
    #expect(try place(["kind": "remote", "label": " \n "])?.value == fallback)
    #expect(try place(["kind": "remote", "label": ""])?.value == fallback)
    #expect(try place(["kind": "remote"])?.value == fallback)
    #expect(try place(["kind": "remote", "label": "Google Drive"])?.detail == nil)
    // The server's shape: the label is optional text of at most 80 characters, and nothing else rides along.
    let shape = ExtensionShape.def("backupOverview")
    func problems(_ d: [String: Any]) -> [String] {
      var j = DemoBackups(state: .working).summary(Self.now.timeIntervalSince1970)
      j["destination"] = d
      return ExtensionShape.problems(j, shape, "$")
    }
    #expect(problems(["kind": "remote"]) == [])
    #expect(problems(["kind": "remote", "label": String(repeating: "é", count: 80)]) == [])
    #expect(problems(["kind": "remote", "label": String(repeating: "a", count: 81)]) != [])
    #expect(problems(["kind": "remote", "label": 7]) != [])
    #expect(problems(["kind": "remote", "label": "Dropbox", "host": "x.example.net"]) != [])
  }

  @Test func theDemoNamesAPlaceMadeByHand() async throws {
    let demo = DemoBackend(wordDelay: 0)
    let m = BackupsModel(backend: demo)
    await demo.demoBackups(.commandLineNamed)
    await m.load()
    #expect(m.page.destination?.value == "Dropbox")
    await demo.demoBackups(.commandLine)
    await m.load()
    #expect(m.page.destination?.value == "A place set up on the server's command line")
  }

  /// The second copy's words are this app's fixed sentences for every state the server can send, whatever else came.
  @Test func mirrorWordsNeverCarryServerText() throws {
    let fixed: Set<String> = ["Not set up", "Not checked yet", "In sync", "Making the first copy",
                              "Refused: that place holds other files or another backup, so nothing was copied", "Couldn't check it; it tries again tonight"]
    for state: Any in ["ok", "new", "refused", "unchecked", "rclone: 403 Forbidden s3://bucket/path", NSNull()] {
      let s = try #require(S(J(["offServer": true, "problem": NSNull(), "canBackUpNow": true,
                                "mirror": ["state": state, "lastOk": NSNull(), "lastFailed": false, "error": "rclone: 403 Forbidden s3://bucket/path"]] as [String: Any])))
      let line = Self.page(s).secondCopy
      #expect(fixed.contains(line.value), "\(line.value)")
      #expect(!(line.value + (line.detail ?? "")).contains("rclone"))
    }
  }

  // MARK: Back up now

  @Test func backUpNowIsOfferedOnlyWhenItCanRun() {
    let b = Self.page(Self.fine).backUpNow
    #expect(b?.enabled == true && b?.why == nil)
    #expect(b?.footnote == "Backs up now, without the nightly restore test. During the day memory may be busy; then this backup is marked partial and tonight's backup covers the rest.")
    #expect(Self.page(Self.with { $0.canBackUpNow = false }).backUpNow == nil)
    let running = Self.page(Self.with { $0.running = .init(since: nil) }).backUpNow
    #expect(running?.enabled == false && running?.why == "A backup is running now.")
    let soon = Self.page(Self.with { $0.backUpNowAfter = Self.now.timeIntervalSince1970 + 41 * 60 }).backUpNow
    #expect(soon?.enabled == false && soon?.why == nil)
    #expect(soon?.footnote == "You can start another backup after 10:41. Backs up now, without the nightly restore test. During the day memory may be busy; then this backup is marked partial and tonight's backup covers the rest.")
    #expect(Self.page(Self.with { $0.backUpNowAfter = Self.now.timeIntervalSince1970 - 1 }).backUpNow?.enabled == true)
  }

  @Test func backUpNowAnswers() {
    func e(_ status: Int, _ body: [String: Any], retry: Int? = nil) -> GatewayError {
      GatewayError(status: status, message: body["error"] as? String ?? "", body: try? JSONSerialization.data(withJSONObject: body), retryAfter: retry)
    }
    #expect(BackUpNowAnswer.started == "Backup started. The result shows here when it's done.")
    #expect(!BackUpNowAnswer.started.lowercased().contains("finished"))
    #expect(BackUpNowAnswer.refusal(e(409, ["error": "busy", "code": "running"]), after: nil, now: Self.now, calendar: Self.cal, locale: Self.en)
            == "A backup is running now.")
    #expect(BackUpNowAnswer.refusal(e(429, ["error": "x", "code": "too_soon", "retryAfterSec": 1200]), after: nil, now: Self.now, calendar: Self.cal, locale: Self.en)
            == "A backup was started less than an hour ago. Try again after 10:20.")
    #expect(BackUpNowAnswer.refusal(e(429, ["error": "x", "code": "too_soon"], retry: 600), after: nil, now: Self.now, calendar: Self.cal, locale: Self.en)
            == "A backup was started less than an hour ago. Try again after 10:10.")
    #expect(BackUpNowAnswer.refusal(e(409, ["error": "Backups aren't set up on this server", "code": "not_set_up"]), after: nil) == "Backups aren't set up on this server")
  }

  // MARK: the key

  @Test func keyWords() {
    let ok = Self.page(Self.fine).key
    #expect(ok?.status == "Confirmed on 26 Nov 2026" && ok?.button == "Show the key again" && ok?.problem == nil)
    #expect(!(ok?.status.lowercased().contains("saved") ?? true))
    // "Without it, backups can't be restored." is said once: by the banner, not again on the key's row.
    let unconfirmed = Self.page(Self.with { $0.keyConfirmed = false; $0.keyConfirmedAt = nil })
    let said = [unconfirmed.banner.text, unconfirmed.key?.status ?? "", unconfirmed.key?.problem ?? "", BackupPage.keyNote]
    #expect(said.filter { $0.contains("Without it, backups can't be restored.") }.count == 1)
    let not = unconfirmed.key
    #expect(not?.status == "Not confirmed yet" && not?.button == "Show and confirm the key")
    let problems: [(S.KeyProblem, String)] = [
      (.noKey, "There is no backup key on this server yet."),
      (.unreadable, "The server can't read the backup key right now."),
      (.notText, "This key can't be shown in the app: copy it on the server."),
    ]
    for (p, words) in problems {
      let k = Self.page(Self.with { $0.keyConfirmed = false; $0.canConfirmKey = false; $0.keyProblem = p }).key
      #expect(k?.problem == words && k?.button == nil)
    }
    // The old layout offers no key and no Back up now; an older server shows status only.
    #expect(Self.page(Self.with { $0.canConfirmKey = false; $0.keyConfirmed = false }).key == nil)
    let older = Self.page(Self.with { $0.hasPage = false })
    #expect(older.key == nil && older.backUpNow == nil)
  }

  // MARK: the summary as sent

  @Test func theSummaryIsReadAsSent() throws {
    let j: [String: Any] = [
      "keyExported": false, "offServer": true, "last": ["at": 100, "ok": true, "result": "partial"], "verified": ["at": 90, "snapshotAt": "2026-12-05T04:41:00Z"],
      "problem": NSNull(), "vaultKey": ["state": "lost", "lostAt": 80, "inBackup": false, "exported": true],
      "restore": ["at": NSNull(), "ok": false], "mirror": ["state": "unchecked", "lastOk": 70, "lastFailed": true], "running": ["since": 60],
      "canBackUpNow": true, "backUpNowAfter": 3700, "canConfirmKey": false, "keyProblem": "not_text", "keyConfirmed": false, "keyConfirmedAt": NSNull(),
    ]
    let s = try #require(S(J(j)))
    #expect(s.last?.at == 100 && s.lastResult == .partial && s.verified == .init(at: 90, snapshotAt: "2026-12-05T04:41:00Z") && s.problem == nil)
    #expect(s.vaultKey == .init(state: .lost, lostAt: 80, inBackup: false, exported: true))
    #expect(s.restore == .init(at: nil, ok: false) && s.mirror == .init(state: .unchecked, lastOk: 70, lastFailed: true) && s.running == .init(since: 60))
    #expect(s.hasPage && s.canBackUpNow && s.backUpNowAfter == 3700 && !s.canConfirmKey && s.keyProblem == .notText && !s.keyConfirmed)
  }

  // MARK: the key's groups

  @Test func keyGroupsAndWhatIsTypedBack() {
    let k = KeyText("abcdefghijklmnopqrstuvwxyz")
    #expect(k.groups == ["abcdefgh", "ijklmnop", "qrstuvwx", "yz"])
    var g = SystemRandomNumberGenerator()
    for _ in 0..<50 {
      let p = KeyText.pick(count: 8, using: &g)
      #expect(p.count == 3 && Set(p).count == 3 && p == p.sorted() && p.allSatisfy { (1...8).contains($0) })
    }
    #expect(KeyText.pick(count: 2, using: &g) == [1, 2])
    #expect(KeyText.ask([2, 5, 8]) == "Type groups 2, 5 and 8 to confirm, from your copy.")
    #expect(KeyText.ask([1]) == "Type group 1 to confirm, from your copy.")
    #expect(KeyText.typed([2: " abcdefgh ", 5: "ijklmnop"]) == #"{"2":"abcdefgh","5":"ijklmnop"}"#)
  }

  // MARK: the demo

  /// Every demo state reads as the page it is for, and its summary has the server's shape.
  @Test func everyDemoStateIsReachable() async throws {
    let demo = DemoBackend(wordDelay: 0)
    let m = BackupsModel(backend: demo)
    var kinds: Set<BackupPage.BannerKind> = []
    for state in DemoBackupState.allCases {
      await demo.demoBackups(state)
      await m.load()
      let s = try #require(m.summary, "\(state)")
      kinds.insert(m.page.banner.kind)
      _ = s
      #expect(ExtensionShape.problems(DemoBackups(state: state).summary(Self.now.timeIntervalSince1970), ExtensionShape.def("backupOverview"), "$") == [],
              "\(state): the server's shape")
    }
    #expect(kinds == Set(BackupPage.BannerKind.allCases))
  }

  @Test func demoBackUpNow() async throws {
    let demo = DemoBackend(wordDelay: 0)
    // The run goes on for the whole test: its 6 s of the clock were over before the page read it again on a busy Mac
    // (run 48833976597), and "running" is what this checks.
    await demo.demoBackupRun(seconds: 3600)
    await demo.demoBackups(.working)
    let m = BackupsModel(backend: demo)
    await m.load()
    await m.backUpNow()
    #expect(m.answer?.text == "Backup started. The result shows here when it's done." && m.answer?.ok == true)
    #expect(m.summary?.running != nil && m.page.backUpNow?.enabled == false)
    await m.backUpNow()
    #expect(m.answer?.text == "A backup is running now." && m.answer?.ok == false)
    await demo.demoBackups(.tooSoon)
    await m.backUpNow()
    #expect(m.answer?.text.hasPrefix("A backup was started less than an hour ago. Try again after ") == true)
  }
}
