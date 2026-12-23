import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Suslik
@testable import SuslikUI
@testable import SuslikKit

/// The memory import's status (feature: memory.page): what it says, from the compiled catalog
/// (plural forms, his locale's numbers, money and times), and how it draws: every demo state at Settings' width and a
/// narrow card's, light and dark. `SUSLIK_SNAPSHOTS=DIR swift test --filter MemoryImportLooksTests` writes the pictures.
@MainActor @Suite(.serialized) struct MemoryImportLooksTests {
  /// Wed 25 Nov 2026, 16:20 in Berlin.
  static let now = Date(timeIntervalSince1970: 1_795_620_000)
  static let calendar: Calendar = {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: "Europe/Berlin")!
    return c
  }()

  static func text(_ d: MemoryImport.Demo) throws -> MemoryImportText {
    MemoryImportText(status: .demo(d, now: now, calendar: calendar), now: now,
                     locale: Locale(identifier: "en_US"), calendar: calendar, bundle: try PluralGuardTests.lproj("en"))
  }

  /// The formatter's spaces (a narrow one before PM, a no-break one in "12 000") read as plain ones here.
  static func plain(_ s: String?) -> String? {
    s?.replacingOccurrences(of: "\u{202F}", with: " ").replacingOccurrences(of: "\u{00A0}", with: " ")
  }

  @Test func saysItInEnglish() throws {
    let api = try Self.text(.importingAPIKey)
    #expect(api.headline == "Importing your history into memory")
    #expect(api.percent == "28%")
    #expect(api.progress == "3,400 of 12,000 conversation-days · about 2 months left · about $172 more")
    #expect(api.cap == "Cap: $5 a day · $1.24 used today")
    #expect(api.sources == "Sources: Telegram, WhatsApp, and Gmail")

    let cap = try Self.text(.pausedByCap)
    #expect(Self.plain(cap.headline) == "Paused by your cap until 7:00 PM")
    #expect(cap.cap == "Cap: $5 a day · $5 used today")

    let sub = try Self.text(.subscriptionUnknownTime)
    // No rate yet: no time left at all, never a sentence about not knowing it (the owner).
    #expect(sub.progress == "40 of 12,000 conversation-days")
    #expect(sub.cap == "Cap: 20% of your weekly limit · 1% used this week")
    #expect(sub.percent == "<1%")

    #expect(Self.plain(try Self.text(.pausedSubscription).headline) == "Paused until Sun 7:00 PM · Memory imports reached their weekly limit")
    let month = try Self.text(.pausedMonthlyLimit)
    #expect(month.headline == "Paused: your monthly AI limit is reached until Dec 1")
    // Paused: nothing moves, so no time left.
    #expect(month.progress == "9,100 of 12,000 conversation-days · about $58 more")
    #expect(month.cap == "Cap: $40 a month · $40 used this month")

    let done = try Self.text(.done)
    #expect(done.headline == "Your history is in memory" && done.percent == nil)
    #expect(done.progress == "12,000 conversation-days imported" && done.cap == "Cap: $5 a day")

    let waiting = try Self.text(.waiting)
    #expect(waiting.headline == "Counting what to import…" && waiting.bar == nil && waiting.progress == nil)
    #expect(waiting.sources == "Sources: Telegram and Gmail")
  }

  /// The import as it goes: what is sent now, when the last went in, the rate, the next run; a time left only while it
  /// moves; stalled in plain words with no time left; a weekly pause without guessing the provider.
  @Test func saysTheLiveImport() throws {
    let live = try Self.text(.importingLive)
    let pass = 41 + (1_795_620_000 / 17) % 30
    #expect(live.liveShown && live.headline == "Importing your history into memory")
    #expect(live.sendingNow == "Sending Telegram · \(pass) conversation-days in this round · on Nov 19")
    #expect(live.lastAddedAgo == "\(1_795_620_000 % 17) s ago")
    #expect(live.rate == "52 last hour · 12.5 day average")
    #expect(Self.plain(live.nextRunAt) == "5:00 PM")
    // A feeder going on round after round: no next run to wait for.
    var going = MemoryImport.demo(.importingLive, now: Self.now, calendar: Self.calendar)
    going.continuous = true
    #expect(MemoryImportText(status: going, now: Self.now, locale: Locale(identifier: "en_US"), calendar: Self.calendar,
                             bundle: try PluralGuardTests.lproj("en")).nextRunAt == "continuous")
    #expect(live.progress == "3,400 of 12,000 conversation-days · about 2 months left · about $172 more")
    // (The list's summary is in this Mac's own locale: "28 %" in some.)
    #expect(MemoryImportStatus.summary(MemoryImport.demo(.importingLive, now: Self.now, calendar: Self.calendar)).hasPrefix("Importing · 28"))

    // Importing, but nothing went in for three hours: no time left.
    let idle = try Self.text(.importingIdle)
    #expect(idle.sendingNow == "Nothing is going in right now: waiting for the next round" && idle.lastAddedAgo == "3 h ago")
    #expect(idle.progress == "3,400 of 12,000 conversation-days · about $172 more")
    #expect(idle.stalledWhy == nil)

    let stalled = try Self.text(.stalled)
    #expect(stalled.headline == "Stalled since Nov 19")
    #expect(Self.plain(stalled.stalledWhy) == "Nothing has gone into memory since then; Suslik tries again at 5:00 PM.")
    #expect(stalled.progress == "3,400 of 12,000 conversation-days · about $172 more")
    #expect(stalled.percent == "28%" && stalled.lastAddedAgo == "6 days ago" && stalled.rate == "0 last hour · 0 day average")
    #expect(MemoryImportStatus.summary(MemoryImport.demo(.stalled, now: Self.now, calendar: Self.calendar)).hasPrefix("Stalled · 28"))
    // Without a next run, still a why and no time.
    var noRun = MemoryImport.demo(.stalled, now: Self.now, calendar: Self.calendar)
    noRun.nextRun = nil
    #expect(MemoryImportText(status: noRun, now: Self.now, locale: Locale(identifier: "en_US"), calendar: Self.calendar,
                             bundle: try PluralGuardTests.lproj("en")).stalledWhy == "Nothing has gone into memory since then; Suslik tries again at its next run.")

    let week = try Self.text(.pausedSubscriptionWeek)
    #expect(Self.plain(week.headline) == "Paused until Sun 7:00 PM · Memory imports reached their weekly limit")
    #expect(Self.plain(week.pauseReason) == "Memory imports reached their weekly limit · resumes Sun 7:00 PM")
    #expect(!week.liveShown)
    var noReset = week.status
    noReset.pausedUntil = nil
    let undated = MemoryImportText(status: noReset, now: Self.now, locale: week.locale,
                                   calendar: Self.calendar, bundle: week.bundle)
    #expect(undated.headline == "Paused · Memory imports reached their weekly limit")
    #expect(undated.pauseReason == "Memory imports reached their weekly limit")

    // An older server (no live view, no last episode): no live rows, the time left as before.
    let old = try Self.text(.importingAPIKey)
    #expect(!old.liveShown && old.progress?.contains("about 2 months left") == true)
  }

  /// Memory behind (the backup has newer data, or the import stopped writing) or the backup behind (it brought nothing
  /// newer), named as what lags.
  @Test func saysMemoryOrBackupBehind() {
    let tg = GraphHealth.Source(id: "telegram", label: "Telegram chats", newest: "2026-11-17T10:00:00Z", lastWrite: "2026-11-25T13:00:00Z",
                                ageDays: 0.2, dataAgeDays: 8, status: "stale")
    // Data health alone: the import wrote today and found nothing newer, so it is the backup.
    #expect(HealthWords.behind(tg) == "Telegram backup is 8 days behind")
    // The import has not written for days: memory.
    var stopped = tg
    stopped.ageDays = 6
    #expect(HealthWords.behind(stopped) == "Telegram memory is 8 days behind")
    // The backup has newer days than memory: memory.
    let backed = MemorySource(id: "telegram", label: "Telegram", backup: .init(newest: "2026-11-25"))
    #expect(HealthWords.behind(tg, setup: backed) == "Telegram memory is 8 days behind")
    // The backup's newest is as old as memory's: the backup.
    let oldBackup = MemorySource(id: "telegram", label: "Telegram", backup: .init(newest: "2026-11-17"))
    #expect(HealthWords.behind(stopped, setup: oldBackup) == "Telegram backup is 8 days behind")
    // The server's own reason wins.
    let notFed = MemorySource(id: "telegram", label: "Telegram", backup: .init(newest: "2026-11-17"), behind: .init(reason: "not-fed", text: ""))
    #expect(HealthWords.behind(tg, setup: notFed) == "Telegram memory is 8 days behind")
    let failed = MemorySource(id: "telegram", label: "Telegram", backup: .init(newest: "2026-11-25"), behind: .init(reason: "backup-failed", text: ""))
    #expect(HealthWords.behind(stopped, setup: failed) == "Telegram backup is 8 days behind")
    // Nothing to go by: the backup, as before.
    #expect(HealthWords.behind(GraphHealth.Source(id: "telegram", label: "Telegram chats", dataAgeDays: 3, status: "stale")) == "Telegram backup is 3 days behind")
  }

  /// Each count in its plural form.
  @Test func countsVaryByPlural() throws {
    func t(total: Int, seconds: Double) throws -> MemoryImportText {
      MemoryImportText(status: MemoryImport(state: .importing, ai: .apiKey, total: total, done: 1, secondsLeft: seconds), now: Self.now,
                       locale: Locale(identifier: "en_US"), calendar: Self.calendar, bundle: try PluralGuardTests.lproj("en"))
    }
    let day = 86_400.0
    let en = try t(total: 1, seconds: 0)
    #expect(en.timeLeft(3600) == "about 1 hour left" && en.timeLeft(5 * 3600) == "about 5 hours left")
    #expect(en.timeLeft(2 * day) == "about 2 days left" && en.timeLeft(7 * 7 * day) == "about 7 weeks left")
    #expect(en.timeLeft(31 * day * 12) == "about 12 months left" && en.timeLeft(800 * day) == "about 2 years left")
    #expect(en.timeLeft(600) == "less than an hour left")
    #expect(try t(total: 1, seconds: 0).progress == "1 of 1 conversation-day")
    #expect(try t(total: 2, seconds: 0).progress?.hasPrefix("1 of 2 conversation-days ") == true)
  }

  /// "until 7:00 PM" today, with the weekday this week, the date further off or at a day's start.
  @Test func pauseTimesSayTheDayWhenItIsNotToday() throws {
    let t = try Self.text(.pausedByCap)
    let cal = Self.calendar
    let today19 = cal.date(bySettingHour: 19, minute: 0, second: 0, of: Self.now)!
    #expect(Self.plain(t.until(today19)) == "7:00 PM")
    #expect(Self.plain(t.until(cal.date(byAdding: .day, value: 1, to: today19)!)) == "Thu 7:00 PM")
    #expect(Self.plain(t.until(cal.date(byAdding: .day, value: 9, to: today19)!)) == "Dec 4 at 7:00 PM")
    #expect(Self.plain(t.until(cal.date(from: DateComponents(year: 2027, month: 1, day: 1))!)) == "Jan 1, 2027")
    // A pause that is already over says no time.
    var past = MemoryImport.demo(.pausedByCap, now: Self.now, calendar: cal)
    past.pausedUntil = Self.now.addingTimeInterval(-60)
    #expect(MemoryImportText(status: past, now: Self.now, locale: Locale(identifier: "en_US"), calendar: cal,
                             bundle: try PluralGuardTests.lproj("en")).headline == "Paused by your cap")
  }

  // MARK: looks

  static let looks: [(NSAppearance.Name, String)] = [(.aqua, "light"), (.darkAqua, "dark")]

  /// Each state draws its line, its bar where there is one and its details, whole: the details' text is not cut at
  /// Settings' width (640, a Form row) nor at a narrow card's (360, Data Health in a 900-wide window).
  @Test(arguments: [640, 360] as [CGFloat]) func everyStateDraws(width: CGFloat) async throws {
    let dir = ProcessInfo.processInfo.environment["SUSLIK_SNAPSHOTS"]
    if let dir { try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true) }
    for (look, name) in Self.looks {
      for d in MemoryImport.Demo.allCases {
        let status = MemoryImport.demo(d, now: Self.now, calendar: Self.calendar)
        let view = Form { Section("Memory import") { MemoryImportStatus(status: status, now: Self.now) } }.formStyle(.grouped)
        // As tall as it wants at this width: the Form's own fitting height.
        let host = NSHostingView(rootView: MemoryImportStatus(status: status, now: Self.now).frame(width: width - 80))
        let wants = host.fittingSize.height
        // The live rows (importing on a server that says them, stalled) add four lines.
        #expect(wants >= 40 && wants < 260, "\(d) \(width): \(wants) tall")
        let rep = try #require(await Offscreen.draw(view, size: NSSize(width: width, height: 320), look: look, settle: 0.5))
        #expect(Offscreen.ink(rep, in: CGRect(x: 30, y: 40, width: width - 60, height: 60)) > 0.01, "\(d) \(width) \(name): the status")
        if let dir { try Offscreen.write(rep, "\(dir)/memory-import-\(d.rawValue)-\(Int(width))-\(name).png") }
      }
    }
  }

  /// The bar shows done/total while it imports or waits for the cap, full when done, none before the first count.
  @Test func theBarFollowsTheState() {
    func bar(_ d: MemoryImport.Demo) -> Double? { MemoryImportText(status: .demo(d, now: Self.now, calendar: Self.calendar), now: Self.now).bar }
    #expect(bar(.importingAPIKey) == 3400.0 / 12000 && bar(.pausedByCap) == 3400.0 / 12000)
    #expect(bar(.done) == 1 && bar(.waiting) == nil)
    #expect(MemoryImportText(status: MemoryImport(state: .off, total: 10, done: 3)).bar == nil)
  }
}

/// The memory import has one look (MemoryImportStatus): the Memory page shows that, never words or a bar of its own,
/// and only MemoryImportStatus reads MemoryImportText (restyling copies one at a time leaves some behind). The badge's
/// answers are followed once, for the window (RootView), not by each page that shows them.
@Suite struct MemoryImportGuardTests {
  @Test func oneComponentShowsIt() throws {
    let files = try SelectionSummaryGuardTests.swiftFiles().map { ($0.lastPathComponent, try String(contentsOf: $0, encoding: .utf8)) }
    let readers = files.filter { $0.1.contains("MemoryImportText(") }.map(\.0)
    #expect(readers == ["MemoryImportView.swift"], "MemoryImportText outside the component: \(readers)")
    let hosts = files.filter { $0.0 != "MemoryImportView.swift" && $0.1.contains("MemoryImportFeed") }
    #expect(Set(hosts.map(\.0)) == ["MemoryView.swift", "RootView.swift", "Support.swift"], "\(hosts.map(\.0))")
    let page = try #require(files.first { $0.0 == "MemoryView.swift" }?.1)
    #expect(page.contains("MemoryImportStatus(status:"), "the Memory page shows the feed through MemoryImportStatus")
    let follows = files.filter { $0.1.contains("MemoryImportFeed.shared.follow(") || $0.1.contains("memory.follow(") || $0.1.contains("feed.follow(") }.map(\.0)
    #expect(follows == ["RootView.swift"], "one follower for the window: \(follows)")
  }
}
