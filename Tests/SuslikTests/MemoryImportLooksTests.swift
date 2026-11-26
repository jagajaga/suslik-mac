import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Suslik
@testable import SuslikUI
@testable import SuslikKit

/// The memory import's status (feature: memory.import): what it says in English and Russian, from the compiled catalog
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

  static func text(_ d: MemoryImport.Demo, _ lang: String) throws -> MemoryImportText {
    MemoryImportText(status: .demo(d, now: now, calendar: calendar), now: now,
                     locale: Locale(identifier: lang == "ru" ? "ru_RU" : "en_US"), calendar: calendar, bundle: try PluralGuardTests.lproj(lang))
  }

  /// The formatter's spaces (a narrow one before PM, a no-break one in "12 000") read as plain ones here.
  static func plain(_ s: String?) -> String? {
    s?.replacingOccurrences(of: "\u{202F}", with: " ").replacingOccurrences(of: "\u{00A0}", with: " ")
  }

  @Test func saysItInEnglish() throws {
    let api = try Self.text(.importingAPIKey, "en")
    #expect(api.headline == "Importing your history into memory")
    #expect(api.percent == "28%")
    #expect(api.progress == "3,400 of 12,000 conversation-days · about 2 months left · about $172 more")
    #expect(api.cap == "Cap: $5 a day · $1.24 used today")
    #expect(api.sources == "Sources: Telegram, WhatsApp, and Gmail")

    let cap = try Self.text(.pausedByCap, "en")
    #expect(Self.plain(cap.headline) == "Paused by your cap until 7:00 PM")
    #expect(cap.cap == "Cap: $5 a day · $5 used today")

    let sub = try Self.text(.subscriptionUnknownTime, "en")
    #expect(sub.progress == "40 of 12,000 conversation-days · time left is known after the first hour of importing")
    #expect(sub.cap == "Cap: 20% of your weekly limit · 1% used this week")
    #expect(sub.percent == "<1%")

    #expect(Self.plain(try Self.text(.pausedSubscription, "en").headline) == "Paused: the import used its 20% of this week until Sun 7:00 PM")
    let month = try Self.text(.pausedMonthlyLimit, "en")
    #expect(month.headline == "Paused: your monthly AI limit is reached until Dec 1")
    #expect(month.progress == "9,100 of 12,000 conversation-days · about 2 weeks left · about $58 more")
    #expect(month.cap == "Cap: $40 a month · $40 used this month")

    let done = try Self.text(.done, "en")
    #expect(done.headline == "Your history is in memory" && done.percent == nil)
    #expect(done.progress == "12,000 conversation-days imported" && done.cap == "Cap: $5 a day")

    let waiting = try Self.text(.waiting, "en")
    #expect(waiting.headline == "Counting what to import…" && waiting.bar == nil && waiting.progress == nil)
    #expect(waiting.sources == "Sources: Telegram and Gmail")
  }

  @Test func saysItInRussian() throws {
    let api = try Self.text(.importingAPIKey, "ru")
    #expect(api.headline == "Переношу историю в память")
    #expect(Self.plain(api.progress) == "3 400 из 12 000 дней переписки · осталось около 2 месяцев · ещё около 172 $")
    #expect(Self.plain(api.cap) == "Лимит: 5 $ в день · сегодня потрачено 1,24 $")
    #expect(api.sources == "Источники: Telegram, WhatsApp и Gmail")
    #expect(try Self.text(.pausedByCap, "ru").headline == "На паузе из-за вашего лимита до 19:00")
    #expect(Self.plain(try Self.text(.pausedSubscription, "ru").headline) == "На паузе до вс 19:00: импорт израсходовал свои 20 % этой недели")
    #expect(Self.plain(try Self.text(.pausedMonthlyLimit, "ru").headline) == "На паузе до 1 дек.: месячный лимит ИИ исчерпан")
    #expect(Self.plain(try Self.text(.done, "ru").progress) == "Перенесено 12 000 дней переписки")
  }

  /// Each count in its language's plural form: 1, 2, 5, 11, 21, 22.
  @Test func countsVaryByPlural() throws {
    func t(_ lang: String, total: Int, seconds: Double) throws -> MemoryImportText {
      MemoryImportText(status: MemoryImport(state: .importing, ai: .apiKey, total: total, done: 1, secondsLeft: seconds), now: Self.now,
                       locale: Locale(identifier: lang == "ru" ? "ru_RU" : "en_US"), calendar: Self.calendar, bundle: try PluralGuardTests.lproj(lang))
    }
    let day = 86_400.0
    let en = try t("en", total: 1, seconds: 0)
    #expect(en.timeLeft(3600) == "about 1 hour left" && en.timeLeft(5 * 3600) == "about 5 hours left")
    #expect(en.timeLeft(2 * day) == "about 2 days left" && en.timeLeft(7 * 7 * day) == "about 7 weeks left")
    #expect(en.timeLeft(31 * day * 12) == "about 12 months left" && en.timeLeft(800 * day) == "about 2 years left")
    #expect(en.timeLeft(600) == "less than an hour left")
    let ru = try t("ru", total: 1, seconds: 0)
    for (n, want) in [(1, "осталось около 1 часа"), (2, "осталось около 2 часов"), (5, "осталось около 5 часов"), (21, "осталось около 21 часа"), (22, "осталось около 22 часов")] {
      #expect(ru.timeLeft(Double(n) * 3600) == want)
    }
    #expect(ru.timeLeft(2 * day) == "осталось около 2 дней" && ru.timeLeft(3 * 7 * day) == "осталось около 3 недель")
    #expect(ru.timeLeft(31 * day) == "осталось около 4 недель" && ru.timeLeft(61 * day) == "осталось около 2 месяцев")
    #expect(ru.timeLeft(5 * 365.25 * day) == "осталось около 5 лет")
    let ofTotal = [1: "1 из 1 дня переписки", 2: "1 из 2 дней переписки", 5: "1 из 5 дней переписки", 11: "1 из 11 дней переписки",
                   21: "1 из 21 дня переписки", 22: "1 из 22 дней переписки"]
    for (n, want) in ofTotal {
      #expect(try t("ru", total: n, seconds: 0).progress?.hasPrefix(want) == true, "\(n)")
    }
    #expect(try t("en", total: 1, seconds: 0).progress == "1 of 1 conversation-day")
    #expect(try t("en", total: 2, seconds: 0).progress?.hasPrefix("1 of 2 conversation-days ") == true)
  }

  /// "until 19:00" today, with the weekday this week, the date further off or at a day's start.
  @Test func pauseTimesSayTheDayWhenItIsNotToday() throws {
    let t = try Self.text(.pausedByCap, "ru")
    let cal = Self.calendar
    let today19 = cal.date(bySettingHour: 19, minute: 0, second: 0, of: Self.now)!
    #expect(t.until(today19) == "19:00")
    #expect(t.until(cal.date(byAdding: .day, value: 1, to: today19)!) == "чт 19:00")
    #expect(Self.plain(t.until(cal.date(byAdding: .day, value: 9, to: today19)!)) == "4 дек., 19:00")
    #expect(Self.plain(t.until(cal.date(from: DateComponents(year: 2027, month: 1, day: 1))!)) == "1 янв. 2027 г.")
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
        #expect(wants >= 40 && wants < 200, "\(d) \(width): \(wants) tall")
        let rep = try #require(await Offscreen.draw(view, size: NSSize(width: width, height: 260), look: look, settle: 0.5))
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
