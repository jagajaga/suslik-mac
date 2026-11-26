import Foundation
import Testing
@testable import SuslikKit

/// The memory import's cap set from the app (feature: memory.page): GET/PUT /api/v1/memory-import/cap read as the
/// contract says, the time left scaled to a new cap, what the server takes, and the clicks from Memory to a new cap.
@MainActor @Suite struct MemoryCapTests {
  static func data(_ s: String) -> Data { Data(s.utf8) }

  @Test func readsBothModes() throws {
    let sub = try MemoryCap.parse(Self.data("""
    {"mode":"subscription","cap":{"share":0.2},"source":"setup","choices":{"shares":[0.1,0.2,0.35,0.5],"min":0.01,"max":0.99},
     "estimate":{"seconds":2419200,"usd":null,"cap":{"share":0.2}},"episodesLeft":6800}
    """))
    #expect(sub.mode == .subscription && sub.cap == .share(0.2) && sub.shares == [0.1, 0.2, 0.35, 0.5])
    #expect(sub.min == 0.01 && sub.max == 0.99 && sub.seconds == 2_419_200 && sub.usd == nil && sub.episodesLeft == 6800)
    let key = try MemoryCap.parse(Self.data("""
    {"mode":"api-key","cap":{"usd":40,"period":"month"},"source":"owner","choices":{"periods":["day","month"],"min":1,"max":999999},
     "estimate":{"seconds":1209600,"usd":58,"cap":{"usd":40,"period":"month"}},"episodesLeft":2900}
    """))
    #expect(key.mode == .apiKey && key.cap == .usd(40, .month) && key.periods == [.day, .month] && key.source == "owner")
    #expect(key.min == 1 && key.max == 999_999 && key.usd == 58)
    // Leniently: no choices are the setup's; an unknown mode, or a cap of the other mode's kind, is an error.
    #expect(try MemoryCap.parse(Self.data(#"{"mode":"subscription","cap":{"share":0.35}}"#)).shares == [0.1, 0.2, 0.35, 0.5])
    #expect(throws: GatewayError.self) { try MemoryCap.parse(Self.data(#"{"mode":"credits","cap":{"share":0.2}}"#)) }
    #expect(throws: GatewayError.self) { try MemoryCap.parse(Self.data(#"{"mode":"api-key","cap":{"share":0.2}}"#)) }
  }

  /// seconds × old rate / new rate, a rate being the share or the dollars a day (a month's over 30).
  @Test func theTimeLeftScalesWithTheCap() {
    let sub = MemoryCap(mode: .subscription, cap: .share(0.2), seconds: 5_184_000)
    #expect(sub.seconds(at: .share(0.2)) == 5_184_000)
    #expect(abs((sub.seconds(at: .share(0.5)) ?? 0) - 2_073_600) < 0.01)   // 60 days → 24 days
    #expect(abs((sub.seconds(at: .share(0.1)) ?? 0) - 10_368_000) < 0.01)
    let key = MemoryCap(mode: .apiKey, cap: .usd(5, .day), seconds: 5_184_000)
    #expect(key.seconds(at: .usd(10, .day)) == 2_592_000)
    #expect(key.seconds(at: .usd(300, .month)) == 2_592_000)   // $300 a month is $10 a day
    // Counted at another cap than the one set (the server's `estimate.cap`): scaled from that one.
    var other = key
    other.estimateCap = .usd(150, .month)
    #expect(other.seconds(at: .usd(10, .day)) == 2_592_000)
    // No estimate yet (a subscription's first hour): none at any cap.
    #expect(MemoryCap(mode: .subscription, cap: .share(0.2)).seconds(at: .share(0.5)) == nil)
  }

  @Test func onlyWhatTheServerTakes() {
    let sub = MemoryCap(mode: .subscription, cap: .share(0.2))
    #expect(sub.problem(.share(0.35)) == nil && sub.problem(.share(0.01)) == nil && sub.problem(.share(0.99)) == nil)
    #expect(sub.problem(.share(0.355)) == .notWhole)
    #expect(sub.problem(.share(0)) == .tooLow(0.01) && sub.problem(.share(1)) == .tooHigh(0.99))
    #expect(sub.problem(.usd(5, .day)) == .wrongKind)
    let key = MemoryCap(mode: .apiKey, cap: .usd(5, .day))
    #expect(key.problem(.usd(40, .month)) == nil && key.problem(.usd(1, .day)) == nil)
    #expect(key.problem(.usd(2.5, .day)) == .notWhole && key.problem(.usd(0, .day)) == .tooLow(1))
    #expect(key.problem(.usd(1_000_000, .day)) == .tooHigh(999_999) && key.problem(.share(0.2)) == .wrongKind)
    #expect(MemoryCap.body(.share(0.35))["share"] as? Double == 0.35)
    #expect(MemoryCap.body(.usd(40, .month))["usd"] as? Int == 40 && MemoryCap.body(.usd(40, .month))["period"] as? String == "month")
  }

  /// Memory, Your Cap…, 35%, Save: four clicks from the sidebar (the editor counts the three from Your Cap…), and the
  /// cap is the server's at once, its time left with it.
  @Test func aNewCapInFourClicks() async throws {
    let demo = DemoBackend(wordDelay: 0)
    await demo.showMemoryImport(.pausedSubscription)
    let cap = try #require(try await demo.memoryImportCap())
    let e = MemoryCapEditor(cap: cap) { a in try await demo.setMemoryImportCap(a) }
    #expect(e.field == .preset(0.2) && !e.canSave)
    e.pick(0.35)
    #expect(e.canSave && e.seconds == cap.seconds.map { $0 * 0.2 / 0.35 })
    #expect(await e.commit())
    #expect(e.clicks == 3, "Your Cap…, 35%, Save (and Memory in the sidebar before them: 4)")
    #expect(e.cap.cap == .share(0.35) && e.cap.source == "owner")
    let now = try #require(try await demo.memoryImport())
    #expect(now.cap == .share(0.35) && now.secondsLeft == cap.seconds.map { $0 * 0.2 / 0.35 })
  }

  /// His own percent and an API key's dollars: typing is not a click; a value the server would refuse cannot be saved.
  @Test func ownValues() async throws {
    let demo = DemoBackend(wordDelay: 0)
    await demo.showMemoryImport(.pausedSubscription)
    let sub = MemoryCapEditor(cap: try #require(try await demo.memoryImportCap())) { a in try await demo.setMemoryImportCap(a) }
    sub.pickCustom()
    sub.text = "27"
    #expect(sub.value == .share(0.27) && sub.canSave)
    sub.text = "27.5"
    #expect(sub.problem == .notWhole && !sub.canSave)
    sub.text = "120"
    #expect(sub.problem == .tooHigh(0.99) && !sub.canSave)
    await demo.showMemoryImport(.importingAPIKey)
    let key = MemoryCapEditor(cap: try #require(try await demo.memoryImportCap())) { a in try await demo.setMemoryImportCap(a) }
    #expect(key.text == "5" && key.period == .day && !key.canSave)
    key.text = "40"
    key.pick(.month)
    #expect(key.value == .usd(40, .month) && key.canSave)
    #expect(await key.commit())
    #expect(key.clicks == 3 && key.cap.cap == .usd(40, .month))
    // A server that refuses: its words, the cap as it was.
    let refusing = MemoryCapEditor(cap: key.cap) { _ in throw GatewayError(status: 400, message: "Between $1 and $999999") }
    refusing.text = "50"
    #expect(await refusing.commit() == false && refusing.failure == "Between $1 and $999999" && refusing.cap.cap == .usd(40, .month))
  }

  /// A backend without the route (an older server, another account): nothing to change, the cap shown read-only.
  @Test func readOnlyWithoutTheRoute() async throws {
    struct Bare: AccountBackend {}
    #expect(try await Bare().memoryImportCap() == nil)
    await #expect(throws: GatewayError.self) { try await Bare().setMemoryImportCap(.share(0.2)) }
  }
}
