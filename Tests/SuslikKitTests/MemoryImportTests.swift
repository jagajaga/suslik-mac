import Foundation
import Testing
@testable import SuslikKit

/// GET /api/v1/memory-import read as the contract says (feature: memory.import), leniently, and the demo states.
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
      case .waiting: #expect(m.state == .waiting && !m.sources.isEmpty)
      case .done: #expect(m.state == .done && m.left == 0 && m.fraction == 1)
      }
    }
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
