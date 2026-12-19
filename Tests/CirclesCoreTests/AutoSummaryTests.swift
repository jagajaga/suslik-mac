import Foundation
import Testing

@testable import CirclesCore

/// The day's automatic answers come as counts and sealed parts (one per release run, purpose "digest"): the app opens
/// each and merges them, and leaves out a part it cannot open or that is not this day's summary.
@Suite struct AutoSummaryTests {
  static let seed = Data(repeating: 9, count: 32)

  static func part(_ day: String, sent: [Value] = [], fell: [Value] = [], k: String = "auto_summary", purpose: String = "digest",
                   seed: Data = Self.seed) throws -> Value {
    let p: Value = ["v": 1, "k": .text(k), "day": .text(day), "sent": .array(sent), "fell_back": .array(fell)]
    return .text(try Seal.seal(to: Seal.publicKey(seed: seed), purpose: purpose, DCBOR.encode(p)))
  }

  @Test func twoPartsOpenAndMerge() throws {
    let a = try Self.part("2027-01-11", sent: [["ask": "ak_1", "person": "pe_A", "intent": "free_busy_day", "body": "Alex is mostly free on Mon 11 Jan."]])
    let b = try Self.part("2027-01-11", sent: [["ask": "ak_2", "person": "pe_B", "intent": "whereabouts", "body": "Alex is away in Freedonia."]],
                          fell: [["ask": "ak_3", "person": "pe_C", "reason": "unconfirmed"]])
    let v: Value = ["day": "2027-01-11", "sent": 2, "fell_back": 1, "sealed": [a, b]]
    let s = try #require(AutoSummary.open(v, auditSeeds: [Self.seed]))
    #expect(s.day == "2027-01-11" && s.sentCount == 2 && s.fellBackCount == 1 && s.unread == 0)
    #expect(s.sent == [.init(ask: "ak_1", person: "pe_A", intent: "free_busy_day", body: "Alex is mostly free on Mon 11 Jan."),
                       .init(ask: "ak_2", person: "pe_B", intent: "whereabouts", body: "Alex is away in Freedonia.")])
    #expect(s.fellBack == [.init(ask: "ak_3", person: "pe_C", reason: "unconfirmed")])
  }

  @Test func aPartItCannotOpenOrThatIsNotThisDaysSummaryIsLeftOut() throws {
    let good = try Self.part("2027-01-11", sent: [["ask": "ak_1", "person": "pe_A", "intent": "whereabouts", "body": "x"]])
    let others = [
      try Self.part("2027-01-10", sent: [["ask": "ak_9", "person": "pe_A", "intent": "whereabouts", "body": "another day"]]),
      try Self.part("2027-01-11", sent: [["ask": "ak_9", "person": "pe_A", "intent": "whereabouts", "body": "another kind"]], k: "digest"),
      try Self.part("2027-01-11", sent: [["ask": "ak_9", "person": "pe_A", "intent": "whereabouts", "body": "another key"]],
                    seed: Data(repeating: 4, count: 32)),
      try Self.part("2027-01-11", sent: [["ask": "ak_9", "person": "pe_A", "intent": "whereabouts", "body": "another purpose"]], purpose: "verdict"),
    ]
    let v: Value = ["day": "2027-01-11", "sent": 5, "fell_back": 0, "sealed": .array([good] + others)]
    let s = try #require(AutoSummary.open(v, auditSeeds: [Self.seed]))
    #expect(s.sent.map(\.ask) == ["ak_1"])
    #expect(s.unread == 4)
  }

  @Test func nothingInClearIsRead() throws {
    // the old clear-text shape (sent as a list, a line) shows nothing: only sealed parts are read
    let v: Value = ["day": "2027-01-11", "sent": [["ask": "ak_1", "person": "pe_A", "intent": "x", "body": "in clear"]], "line": "old"]
    let s = try #require(AutoSummary.open(v, auditSeeds: [Self.seed]))
    #expect(s.sent.isEmpty && s.fellBack.isEmpty)
  }
}
