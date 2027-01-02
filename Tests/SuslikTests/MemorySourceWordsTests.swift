import Foundation
import Testing
@testable import Suslik
@testable import SuslikKit
@testable import SuslikUI

/// A source's words (feature: memory.sources): a Feed Now's line tells the truth through the whole run, in this device's
/// own time zone; one set of status words for the sheet, Data health and the phone; the sentences the server and the
/// demo give are whole (no newline in the middle of one: the apps wrap them to the screen).
@MainActor @Suite(.serialized) struct MemorySourceWordsTests {
  typealias R = MemorySource.Request

  /// Today at [h]:[m] on this device's clock.
  static func today(_ h: Int, _ m: Int) -> Date {
    Calendar.current.date(bySettingHour: h, minute: m, second: 0, of: Date())!
  }

  static func line(_ r: R, now: Date) -> String {
    let a = ActionStatus(r.outcome(run: nil, now: now))
    return a.text(now: now)
  }

  @Test func aFeedNowSaysWhatReallyHappens() {
    let now = Self.today(18, 30)
    let asked = Self.today(18, 24), began = Self.today(18, 25), ended = Self.today(18, 26)
    let clock = { (d: Date) in d.formatted(date: .omitted, time: .shortened) }
    #expect(Self.line(R(id: "a", state: .queued, at: Self.today(18, 29)), now: now) == "Queued, starts within a minute")
    #expect(Self.line(R(id: "a", state: .queued, at: asked), now: now).hasPrefix("Still queued after 6 minutes"))
    #expect(Self.line(R(id: "a", state: .running, at: began, started: began), now: now) == "Running since \(clock(began))")
    #expect(Self.line(R(id: "a", state: .done, message: "added 12", at: ended, started: began, added: 12), now: now) == "Done \(clock(ended)) · added 12")
    #expect(Self.line(R(id: "a", state: .done, message: "nothing new", at: ended, started: began, added: 0), now: now) == "Done \(clock(ended)) · nothing new")
    #expect(Self.line(R(id: "a", state: .done, message: "nothing added: the cap is reached", at: ended, added: 0), now: now)
            == "Done \(clock(ended)) · nothing added: the cap is reached")
    // Done with nothing to say what it brought is not done yet: it is followed until its run ends (ActionStatus).
    #expect(Self.line(R(id: "a", state: .done, message: "", at: ended), now: now) == "Running since \(clock(ended))")
    #expect(Self.line(R(id: "a", state: .failed, message: "the graph is down", at: ended), now: now) == "Failed \(clock(ended)): the graph is down")
    // An older server's "done · started" only means it was asked to start: never "Done".
    #expect(Self.line(R(id: "a", state: .done, message: "started", at: ended), now: now) == "Running since \(clock(ended))")
    // With the server's unit and reason.
    #expect(Self.line(R(id: "a", state: .done, message: "added 3", at: ended, added: 3, unit: "day"), now: now) == "Done \(clock(ended)) · added 3 days")
    #expect(Self.line(R(id: "a", state: .done, message: "nothing new", at: ended, added: 0, unit: "day", reason: "Garmin has no full day yet."), now: now)
            == "Done \(clock(ended)) · nothing new: Garmin has no full day yet.")
    #expect(Self.line(R(id: "a", state: .failed, message: "failed", at: ended, reason: "Garmin refused the sign-in."), now: now)
            == "Failed \(clock(ended)): Garmin refused the sign-in.")
    // A run that did not say how much (result: null): when it ended, nothing else; "nothing new" only for a known 0.
    var unsaid = R(id: "a", state: .done, message: "done", at: ended)
    unsaid.resultSaid = true
    #expect(Self.line(unsaid, now: now) == "Done \(clock(ended))")
    #expect(Self.line(R(id: "a", state: .running, message: "removing", at: began), now: now) == "Running since \(clock(began))")
  }

  /// The server sends unix times; the line shows them on this device's clock (its own zone), never the server's.
  @Test func timesAreTheDevicesOwn() {
    // A moment the server sends as unix seconds; the server's own zone is another one (here: UTC+14).
    let at = Date(timeIntervalSince1970: 1_796_437_500)
    let text = When.clock(at, now: at.addingTimeInterval(60))
    func shows(_ zone: TimeZone) -> Bool {
      var cal = Calendar(identifier: .gregorian)
      cal.timeZone = zone
      let h = cal.component(.hour, from: at), m = cal.component(.minute, from: at)
      return text.contains(String(format: ":%02d", m)) && [h, h % 12 == 0 ? 12 : h % 12].contains { text.hasPrefix("\($0):") || text.hasPrefix(String(format: "%02d:", $0)) }
    }
    #expect(shows(.current), "\(text) on this device's clock")
    let server = TimeZone(identifier: "Pacific/Kiritimati")!
    if TimeZone.current.secondsFromGMT(for: at) != server.secondsFromGMT(for: at) {
      #expect(!shows(server), "\(text): the server's zone")
    }
    // Another day: the day is said too.
    let later = at.addingTimeInterval(3 * 86_400)
    #expect(When.clock(at, now: later) == When.long(at, now: later))
  }

  @Test func oneSetOfStatusWords() {
    #expect(HealthWords.status("ok").text == "Up to date")
    #expect(HealthWords.status("stale").text == "Behind")
    #expect(HealthWords.status("waiting").text == "Not in memory yet")
    #expect(HealthWords.status("off").text == "Off")
    // The graph's `manual`: imported once by hand, the same words as the state's (Android's too).
    #expect(HealthWords.status("manual").text == "Imported once · not updated automatically")
    #expect(HealthWords.status("manual", id: "assistant").text == HealthWords.feed(.onSave).text)
    #expect(HealthWords.status("outside").text == "Looked up when you ask")
    #expect(HealthWords.status("stale", inGraph: false).text == "Not in memory yet")
    // A word this app does not know yet is never "Up to date".
    #expect(HealthWords.status("pending").text != "Up to date")
    for s in ["ok", "stale", "waiting", "off", "manual", "outside"] {
      #expect(!["As written", "Manual", "Not in the graph yet"].contains(HealthWords.status(s).text))
    }
    #expect(HealthWords.source("other") == "Everything else in memory")
    // The memory state's words: never the graph's "manual", never "As written".
    #expect(HealthWords.feed(.waiting).text == "Not in memory yet" && HealthWords.feed(.onSave).text == "Added as you chat · always up to date")
    #expect(HealthWords.feed(.upload).text == "Imported once · not updated automatically")
    for f: MemorySource.FeedState.Feed in [.off, .waiting, .running, .current, .behind, .failed, .upload, .onSave, .direct] {
      #expect(!["As written", "Added as written", "Manual", "No schedule"].contains(HealthWords.feed(f).text), "\(f)")
    }
    #expect(HealthWords.count(3, "day") == "3 days" && HealthWords.count(2, "conversation") == "2 conversations")
    // The sheet's "why" for each state, and none where there is nothing to explain.
    typealias F = MemorySource.FeedState
    #expect(MemorySourceSheet.why(F(feed: .waiting, why: "Nothing is in memory yet.", fix: .feedNow))?.reason == "waiting")
    #expect(MemorySourceSheet.why(F(feed: .failed, why: "The last run failed."))?.reason == "failed")
    #expect(MemorySourceSheet.why(F(feed: .current, why: "x")) == nil && MemorySourceSheet.why(F(feed: .off, why: "Switched off.")) == nil)
  }

  /// Every sentence a source page shows (its how, notes, why it is behind, its rules; the catalogue's memory notes) is
  /// whole: a newline inside one is a line broken mid-sentence on every screen but the one it was typed for.
  @Test func noSentenceHasANewlineInside() throws {
    #expect(Self.broken(Self.sentences(try MemorySourceList.parse(Data(DemoMemorySources.neutral.utf8)))).isEmpty)
    let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("Sources/SuslikKit/Resources/connect/catalog.json")
    let cat = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    var texts: [String] = []
    func walk(_ v: Any) {
      if let s = v as? String { texts.append(s) } else if let a = v as? [Any] { a.forEach(walk) } else if let o = v as? [String: Any] { o.values.forEach(walk) }
    }
    for e in cat["extensions"] as? [[String: Any]] ?? [] {
      for k in ["blurb", "reads", "steps", "memory"] { if let v = e[k] { walk(v) } }
    }
    #expect(texts.count > 5)
    #expect(Self.broken(texts).isEmpty)
    // The guard itself catches one.
    #expect(Self.broken(["Fetched by its connector; its episodes go into the graph only while its\nmemory switch is on."]).count == 1)
  }

  static func sentences(_ l: MemorySourceList) -> [String] {
    l.sources.flatMap { s in [s.how] + s.notes + [s.behind?.text ?? ""] + s.scope.compactMap(\.rule) + s.filter.compactMap(\.rule) }
  }

  static func broken(_ texts: [String]) -> [String] { texts.filter { $0.contains("\n") || $0.contains("\r") } }

  /// One title for a source's last run, on the source's page both Apple apps show (MemorySourceSheet), from HealthWords (the same words
  /// as Android's MemorySources.lastRunTitle): the Mac said "Last fed" where Android said "Last run" (5 Dec 2026).
  @Test func theLastRunRowHasOneTitle() throws {
    #expect(HealthWords.lastRunTitle(.feed) == "Last fed")
    #expect(HealthWords.lastRunTitle(.backup) == "Last backup")
    #expect(HealthWords.lastRunTitle(.sync) == "Last sync")
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    for f in ["Sources/SuslikUI/MemorySourceSheet.swift"] {
      let text = try String(contentsOf: root.appendingPathComponent(f), encoding: .utf8)
      for word in ["\"Last fed\"", "\"Last run\"", "\"Last backup\"", "\"Last sync\""] {
        #expect(!text.contains(word), "\(f) writes \(word) itself: use HealthWords.lastRunTitle")
      }
      #expect(text.contains("HealthWords.lastRunTitle(.feed)"), "\(f) has no last-fed row from HealthWords")
    }
  }
}
