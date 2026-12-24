import Foundation
import Testing
@testable import Suslik
@testable import SuslikKit
@testable import SuslikUI

/// The Memory page made simple (feature: memory.page): the three questions at its top (is memory working, what does it
/// know, does anything need me), Details' few explained numbers and the review screens' words, the same as Android's.
/// With the guards the owner asked for: the main page has no raw-counter jargon and never lists the problems themselves.
@MainActor @Suite struct MemoryHomeTests {
  static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
  static let zone = TimeZone(identifier: "Europe/Madrid")!
  static var calendar: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = zone; return c }
  static let en = Locale(identifier: "en_GB")
  /// Mon 7 Dec 2026, 10:00 in Madrid.
  static let now = Date(timeIntervalSince1970: 1_796_634_000)

  static func status(_ m: MemoryImport?, setup: MemorySourceList? = nil) -> MemoryHome.Status {
    MemoryHome.status(m, setup: setup, now: now, calendar: calendar, locale: en)
  }

  /// The import paused by the subscription's weekly limit until Wed 9 Dec, 19:00 in Madrid, 184 left.
  static func pausedForTheWeek() throws -> MemoryImport {
    try MemoryImport.parse(Data("""
      {"state":"paused","ai":"subscription","cap":{"share":0.3},"sources":[{"id":"telegram","total":900,"done":816}],
       "episodes":{"total":1000,"done":816,"left":184},"estimate":{"seconds":32529,"usd":null},"spent":{"share":0.3},
       "paused_until":1796839200,"paused_reason":"subscription","next_run":1796839200,"updated":1796634000}
      """.utf8))
  }

  @Test func pausedForTheWeekSaysUntilWhenWhyAndWhatWaits() throws {
    let s = Self.status(try Self.pausedForTheWeek())
    #expect(s.title == "Paused until Wed 9 Dec, 19:00")
    #expect(s.detail == "Memory imports reached their weekly limit. 184 more to read in; nothing is lost.")
    #expect(s.tone == .paused && s.opens == .details)
  }

  @Test func eachImportStateHasOneTrueLine() {
    let cap = Self.status(MemoryImport.demo(.pausedByCap, now: Self.now, calendar: Self.calendar))
    #expect(cap.opens == .cap)
    #expect(!cap.title.contains("until at"), "\(cap.title)")
    #expect(Self.status(MemoryImport.demo(.stalled, now: Self.now, calendar: Self.calendar)).title.hasPrefix("Not reading anything new since "))
    #expect(Self.status(MemoryImport.demo(.done, now: Self.now, calendar: Self.calendar)).title == "Up to date")
    #expect(Self.status(MemoryImport.demo(.waiting, now: Self.now, calendar: Self.calendar)).title == "Counting what to read in…")
    let moving = Self.status(MemoryImport.demo(.importingLive, now: Self.now, calendar: Self.calendar))
    #expect(moving.title.hasPrefix("Reading in your history · ") && moving.bar != nil, "\(moving.title)")
    #expect(Self.status(nil).title == "Checking memory…")
  }

  @Test func namesAreListedThenCounted() {
    #expect(MemoryHome.names(["Telegram"]) == "Telegram")
    #expect(MemoryHome.names(["Telegram", "Gmail"]) == "Telegram and Gmail")
    #expect(MemoryHome.names(["A", "B", "C", "D", "E", "F"]) == "A, B, C and 3 more")
  }

  /// The demo's answers, as the page reads them.
  static func demo() async throws -> (MemoryOverview, MemorySourceList?, GraphHealth, GraphIssues) {
    let d = DemoBackend(wordDelay: 0)
    let setup = try await d.memorySources()
    let health = try await d.graphHealth()
    let issues = try await d.graphIssues()
    let o = MemoryOverview(memoryImport: MemoryImport.demo(.pausedSubscription), connections: try await d.connections(), health: health, setup: setup)
    return (o, setup, health, issues)
  }

  // feature: memory.cards
  /// With cards the row says how many and about what, and opens them; without, it is the row it was.
  @Test func whatItKnowsIsItsCardsWhereTheServerHasThem() async throws {
    let (_, setup, health, _) = try await Self.demo()
    let cards = try await DemoBackend(wordDelay: 0).graphCards()
    let with = try #require(MemoryHome.knows(health, setup: setup, cards: cards))
    #expect(with == .init(title: "What Suslik knows", from: "14 cards: vehicles, home, work, languages, travel and holidays", cards: true))
    let without = MemoryHome.knows(health, setup: setup)
    #expect(without != nil && without?.cards == false)
    #expect(MemoryHome.knows(health, setup: setup, cards: MemoryCards(subjects: [])) == without)
  }

  @Test func needsAreOnlyWhatHeCanActOn() async throws {
    let (o, setup, _, issues) = try await Self.demo()
    let needs = MemoryHome.needs(o, setup: setup, issues: issues)
    // the import paused: a source behind because of it is said by the status, never a row of its own
    #expect(!needs.contains { $0.kind == "source" && setup?[$0.source ?? ""]?.state.feed == .behind })
    // the review kinds in this order; a pause he cannot act on, unnamed groups and housekeeping never
    #expect(needs.filter(\.isReview).map(\.kind) == ["duplicate", "junk_person", "bad_date"])
    #expect(needs.first { $0.kind == "bad_date" }?.title == "2 facts with dates that look wrong")
    #expect(!needs.contains { ["unnamed_group", "stray_namespace", "stale_source"].contains($0.kind) })
  }

  /// Words of the old page that meant nothing to him: none may come back on the main page.
  static let jargon = ["Groups in memory", "Entries", "Linked to a person", "Known by name only", "registry", "Merged", "Ties",
                       "Undated", "Dated in the future", "before 1990", "End before start", "namespace", "episode", "graph",
                       "Data Health", "Junk", "Wrong Dates"]

  @Test func theMainPageHasNoCounterJargon() async throws {
    let (o, setup, health, issues) = try await Self.demo()
    var texts = [MemoryHome.askTitle, MemoryHome.askHint, MemoryHome.needsHeader, MemoryHome.nothingNeedsYou, MemoryHome.sourcesHeader,
                 MemoryHome.detailsTitle, MemoryHome.detailsHint]
    for d in MemoryImport.Demo.allCases {
      let s = Self.status(MemoryImport.demo(d, now: Self.now, calendar: Self.calendar), setup: setup)
      texts += [s.title, s.detail].compactMap { $0 }
    }
    if let k = MemoryHome.knows(health, setup: setup) { texts += [k.title, k.from].compactMap { $0 } }
    for n in MemoryHome.needs(o, setup: setup, issues: issues) { texts += [n.title, n.detail].compactMap { $0 } }
    for t in texts { for bad in Self.jargon { #expect(!t.localizedCaseInsensitiveContains(bad), "«\(t)» says «\(bad)»") } }
  }

  @Test func theMainPageNeverListsTheProblemsThemselves() async throws {
    let (o, setup, _, issues) = try await Self.demo()
    var many = issues
    let date = try #require(issues.items.first { $0.kind == "bad_date" })
    for i in 0..<200 { var x = date; x.id = "bad_date:f\(i)"; x.title = "fact number \(i)"; many.items.append(x) }
    many.counts["bad_date"] = 203
    let needs = MemoryHome.needs(o, setup: setup, issues: many)
    #expect(needs.filter { $0.kind == "bad_date" }.count == 1)
    #expect(needs.first { $0.kind == "bad_date" }?.title == "203 facts with dates that look wrong")
    #expect(!needs.contains { $0.title.contains("fact number") || ($0.detail ?? "").contains("«") })
  }

  /// The page's code draws none of the old lists: no problem rows, no counters, no second list of sources.
  @Test func theMainPageCodeDrawsNoProblemListAndNoCounters() throws {
    for path in ["Sources/Suslik/Sections/MemoryView.swift", "iOS/App/MemoryScreen.swift"] {
      let src = try String(contentsOf: Self.root.appendingPathComponent(path), encoding: .utf8)
      for banned in ["issues.items", "byKind", "kindTitle", "IssueRow", "DataHealthSection", ".totals", ".registry", ".network", "SourceCard(",
                     "CatalogCard(", "SourceStateLinks"] {
        #expect(!src.contains(banned), "\(path) draws «\(banned)»")
      }
    }
  }

  @Test func detailsHaveFewExplainedNumbers() async throws {
    let (_, _, health, _) = try await Self.demo()
    let counts = MemoryHome.details(health).flatMap(\.counts)
    #expect(counts.count == 9)
    // what is kept as history, said as such (never something to fix)
    #expect(counts.contains { $0.title == "\(9_820.formatted()) facts that have ended" }
              && counts.contains { $0.title == "\(1_240.formatted()) plans whose day has passed" },
            "\(counts.map(\.title))")
    for c in counts {
      #expect(!c.about.isEmpty)
      for bad in Self.jargon { #expect(!(c.title + " " + c.about).localizedCaseInsensitiveContains(bad), "\(c.title)") }
    }
  }

  @Test func aWrongDateSaysWhyInPlainWords() async throws {
    let (_, _, _, issues) = try await Self.demo()
    let dates = issues.items.filter { $0.kind == "bad_date" }
    // a plan dated ahead is never asked about; an older server's such item still reads plainly
    #expect(!dates.contains { MemoryHome.cardDetail($0).contains("more than a year from now") })
    let far = GraphIssue(id: "bad_date:f", kind: "bad_date", severity: "low", title: "t", detail: "x; in Kick-off meeting",
                         subject: .fact(uuid: "f", fact: "The team offsite", validAt: "2031-03-24", invalidAt: nil, place: nil))
    #expect(MemoryHome.cardDetail(far, now: Self.now, calendar: Self.calendar, locale: Self.en)
            == "This date looks wrong: it is dated 24 Mar 2031, more than a year from now.\nFrom Kick-off meeting")
    let ends = try #require(dates.first { MemoryHome.cardTitle($0).contains("boat") })
    #expect(MemoryHome.cardDetail(ends, now: Self.now, calendar: Self.calendar, locale: Self.en).hasPrefix("This date looks wrong: it ends ("))
    #expect(MemoryHome.cardTitle(far).hasPrefix("«"))
  }
}
