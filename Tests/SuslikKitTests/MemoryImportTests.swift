import Foundation
import Testing
@testable import SuslikKit

/// GET /api/v1/memory-import read as the contract says (feature: memory.page), leniently, and the demo states.
@Suite struct MemoryImportTests {
  /// The contract's own example.
  static let example = #"""
    {"state":"importing","ai":"api-key","cap":{"usd":5,"period":"day"},
     "sources":[{"id":"telegram","total":12000,"done":3400}],
     "episodes":{"total":12000,"done":3400,"left":8600},"estimate":{"seconds":5184000,"usd":172.4},
     "spent":{"usd":1.24,"period":"day"},"paused_until":null,"paused_reason":null,"updated":1795620000}
    """#

  @Test func readsTheContract() throws {
    let m = try MemoryImport.parse(Data(Self.example.utf8))
    #expect(m.state == .importing && m.ai == .apiKey)
    #expect(m.cap == .usd(5, .day) && m.spent == .usd(1.24, .day))
    #expect(m.sources == [.init(id: "telegram", total: 12000, done: 3400)])
    #expect(m.total == 12000 && m.done == 3400 && m.left == 8600)
    #expect(m.secondsLeft == 5_184_000 && m.usdLeft == 172.4)
    #expect(m.pausedUntil == nil && m.pausedReason == nil)
    #expect(m.updated == Date(timeIntervalSince1970: 1_795_620_000))
    #expect(m.shown && m.fraction == 3400.0 / 12000)
  }

  @Test func readsPausesSharesAndMonths() throws {
    let m = try MemoryImport.parse(Data(#"""
      {"state":"paused","ai":"subscription","cap":{"share":0.2},"sources":[],"episodes":{"total":10,"done":4,"left":6},
       "estimate":{"seconds":null,"usd":null},"spent":{"share":0.07},"paused_until":1795629600,"paused_reason":"subscription","updated":1}
      """#.utf8))
    #expect(m.state == .paused && m.ai == .subscription && m.cap == .share(0.2) && m.spent == .share(0.07))
    #expect(m.secondsLeft == nil && m.usdLeft == nil)
    #expect(m.pausedUntil == Date(timeIntervalSince1970: 1_795_629_600) && m.pausedReason == .subscription)
    let month = try MemoryImport.parse(Data(#"{"state":"paused","cap":{"usd":40,"period":"month"},"paused_reason":"monthly-limit"}"#.utf8))
    #expect(month.cap == .usd(40, .month) && month.pausedReason == .monthlyLimit)
  }

  /// A newer server's extra or odd fields never break the app; a state it does not know is not guessed at.
  @Test func readsLeniently() throws {
    let m = try MemoryImport.parse(Data(#"{"state":"done","ai":"something-new","cap":{"tokens":3},"episodes":{"total":"x"},"extra":[1]}"#.utf8))
    #expect(m.state == .done && m.ai == nil && m.cap == nil && m.total == 0 && m.left == 0 && m.sources.isEmpty)
    #expect(m.fraction == 1)
    #expect(throws: GatewayError.self) { try MemoryImport.parse(Data(#"{"state":"thinking"}"#.utf8)) }
    #expect(throws: GatewayError.self) { try MemoryImport.parse(Data("<html>".utf8)) }
    // "left" missing: worked out.
    #expect(try MemoryImport.parse(Data(#"{"state":"importing","episodes":{"total":10,"done":4}}"#.utf8)).left == 6)
  }

  /// Shown once a source is connected or the server is past waiting; hidden while it waits with none.
  @Test func shownOnlyWithSourcesOrPastWaiting() throws {
    #expect(!MemoryImport(state: .waiting).shown)
    #expect(MemoryImport(state: .waiting, sources: [.init(id: "gmail", total: 0, done: 0)]).shown)
    #expect(MemoryImport(state: .off).shown)
    #expect(MemoryImport(state: .importing).shown)
    #expect(MemoryImport(state: .importing).fraction == nil)
  }

  /// Every demo state reads back as what it stands for (the looks tests and the captures show them).
  @Test func theDemoStatesParse() throws {
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = TimeZone(identifier: "Europe/Berlin")!
    let now = Date(timeIntervalSince1970: 1_795_620_000)  // Wed 25 Nov 2026, 16:20 in Berlin
    for d in MemoryImport.Demo.allCases {
      let m = MemoryImport.demo(d, now: now, calendar: cal)
      #expect(m.shown, "\(d)")
      switch d {
      case .importingAPIKey: #expect(m.state == .importing && m.ai == .apiKey && m.usdLeft == 172.4 && m.secondsLeft == 5_184_000)
      case .importingGmail: #expect(m.state == .importing && m.sources.map(\.id) == ["gmail"] && m.left == 1200)
      case .pausedByCap:
        #expect(m.state == .paused && m.pausedReason == .cap)
        #expect(cal.dateComponents([.day, .hour], from: m.pausedUntil!) == DateComponents(day: 25, hour: 19))
      case .subscriptionUnknownTime: #expect(m.ai == .subscription && m.secondsLeft == nil && m.usdLeft == nil)
      case .pausedSubscription: #expect(m.pausedReason == .subscription && cal.component(.day, from: m.pausedUntil!) == 29)
      case .pausedMonthlyLimit:
        #expect(m.pausedReason == .monthlyLimit && cal.dateComponents([.month, .day, .hour], from: m.pausedUntil!) == DateComponents(month: 12, day: 1, hour: 0))
      case .importingLive:
        #expect(m.state == .importing && m.live?.sending.map(\.source) == ["telegram"] && m.live?.sending.first?.day == "2026-11-19")
        #expect(m.moving(at: now) && m.nextRun != nil && m.live?.lastHour == 52)
      case .importingIdle: #expect(m.state == .importing && m.live?.sending == [] && !m.moving(at: now))
      case .stalled:
        #expect(m.state == .stalled && m.secondsLeft == nil && m.stalledSince != nil && m.stalledSince == m.lastAdded)
        #expect(!m.moving(at: now))
      case .pausedSubscriptionWeek: #expect(m.pausedReason == .subscription && m.spent == .share(0.08) && m.live == nil)
      case .waiting: #expect(m.state == .waiting && !m.sources.isEmpty)
      case .done: #expect(m.state == .done && m.left == 0 && m.fraction == 1)
      }
    }
  }

  // MARK: the live view (state "stalled", last_episode_at, next_run, live)

  @Test func readsTheLiveView() throws {
    let m = try MemoryImport.parse(Data(#"""
      {"state":"importing","episodes":{"total":12000,"done":3400,"left":8600},"last_episode_at":1795619970,"next_run":1795629600,
       "live":{"sending":[{"source":"telegram","passes":3,"episodes":41,"day":"2026-11-26"},{"source":"gmail","passes":1,"episodes":2,"day":null}],
               "last_episode_at":1795619990,"per_hour":{"last_hour":52,"last_day":12.5},"updated":1795619995},
       "updated":1795620000}
      """#.utf8))
    #expect(m.lastEpisodeAt == Date(timeIntervalSince1970: 1_795_619_970) && m.nextRun == Date(timeIntervalSince1970: 1_795_629_600))
    #expect(m.stalledSince == nil)
    let live = try #require(m.live)
    #expect(live.sending == [.init(source: "telegram", passes: 3, episodes: 41, day: "2026-11-26"), .init(source: "gmail", passes: 1, episodes: 2)])
    #expect(live.lastHour == 52 && live.dayAverage == 12.5 && live.updated == Date(timeIntervalSince1970: 1_795_619_995))
    // The newer of the two times.
    #expect(m.lastAdded == Date(timeIntervalSince1970: 1_795_619_990))
    let stalled = try MemoryImport.parse(Data(#"{"state":"stalled","stalled_since":1795100000,"estimate":{"seconds":null}}"#.utf8))
    #expect(stalled.state == .stalled && stalled.stalledSince == Date(timeIntervalSince1970: 1_795_100_000) && stalled.secondsLeft == nil)
  }

  /// An older server says none of it; null and garbage are dropped field by field, never guessed at.
  @Test func readsTheLiveViewLeniently() throws {
    let old = try MemoryImport.parse(Data(Self.example.utf8))
    #expect(old.live == nil && old.lastEpisodeAt == nil && old.nextRun == nil && old.stalledSince == nil && old.lastAdded == nil)
    let nulls = try MemoryImport.parse(Data(#"{"state":"importing","last_episode_at":null,"next_run":null,"stalled_since":null,"live":null}"#.utf8))
    #expect(nulls.live == nil && nulls.lastEpisodeAt == nil && nulls.nextRun == nil)
    let junk = try MemoryImport.parse(Data(#"""
      {"state":"importing","last_episode_at":"soon","next_run":true,"stalled_since":1795100000,
       "live":{"sending":[{"source":"telegram","passes":"3","episodes":-4,"day":"26 Nov"},{"source":7},{"source":""},{"source":"a b"},"x",
                          {"source":"whatsapp","passes":2.0,"episodes":9,"day":"2026-11-2"}],
               "last_episode_at":0,"per_hour":{"last_hour":"many","last_day":"x"},"updated":[]}}
      """#.utf8))
    #expect(junk.lastEpisodeAt == nil && junk.nextRun == nil)
    #expect(junk.stalledSince == nil, "stalled_since only means something in the stalled state")
    let live = try #require(junk.live)
    #expect(live.sending == [.init(source: "telegram", passes: 0, episodes: 0, day: nil), .init(source: "whatsapp", passes: 2, episodes: 9, day: nil)])
    #expect(live.lastEpisodeAt == nil && live.lastHour == 0 && live.dayAverage == 0 && live.updated == nil)
    for odd in [#""live":"x""#, #""live":[]"#, #""live":{}"#, #""live":7"#] {
      #expect(try MemoryImport.parse(Data("{\"state\":\"importing\",\(odd)}".utf8)).live == nil, "\(odd)")
    }
  }

  /// Moving: a source sending, or the last episode within the hour; an older server (none of it said) as it was.
  @Test func movingIsSendingOrRecent() {
    let now = Date(timeIntervalSince1970: 1_795_620_000)
    #expect(MemoryImport(state: .importing).moving(at: now))
    #expect(MemoryImport(state: .importing, live: .init(sending: [.init(source: "telegram")])).moving(at: now))
    #expect(MemoryImport(state: .importing, lastEpisodeAt: now.addingTimeInterval(-600), live: .init()).moving(at: now))
    #expect(!MemoryImport(state: .importing, lastEpisodeAt: now.addingTimeInterval(-7200), live: .init()).moving(at: now))
    #expect(!MemoryImport(state: .importing, live: .init()).moving(at: now))
    #expect(!MemoryImport(state: .importing, lastEpisodeAt: now.addingTimeInterval(-7200)).moving(at: now))
    #expect(!MemoryImport(state: .stalled, live: .init(sending: [.init(source: "telegram")])).moving(at: now))
    #expect(!MemoryImport(state: .paused).moving(at: now))
  }

  /// The demo backend answers with the state it is told to show; a backend without the call has none.
  @Test func backendsAnswer() async throws {
    let demo = DemoBackend()
    #expect(try await demo.memoryImport()?.state == .importing)
    await demo.showMemoryImport(.done)
    #expect(try await demo.memoryImport()?.state == .done)
    struct Bare: AccountBackend {}
    #expect(try await Bare().memoryImport() == nil)
  }
}
