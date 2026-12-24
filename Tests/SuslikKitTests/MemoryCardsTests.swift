import Foundation
import Testing
@testable import SuslikKit

// feature: memory.cards
/// GET /api/v1/graphs/cards read as the contract says, and the words the Memory page's cards say. All of it invented.
@Suite struct MemoryCardsTests {
  static let answer = Data("""
    {"view":"cards","subjects":[
      {"id":"boats","title":"Boats","now":1,"ended":2,"not_his":1,"cards":[
        {"id":"c1","name":"Dinghy","also":["Капля"],"status":"now","text":"Kept at the pier.","since":"2020","until":"","sure":"certain","why":"He says so.",
         "quotes":[{"text":"На воду в субботу","who":"Bo","when":"2024-02-02 09:00","link":"suslik://note/Telegram/Bo%20%26%20Co/Bo.md"}]},
        {"id":"c2","name":"Raft","also":[],"status":"ended","text":"Sold.","since":"2018","until":"2019","sure":"likely","why":"","quotes":[]},
        {"id":"c3","name":"Kayak","also":[],"status":"ended","text":"Given away.","since":"","until":"","sure":"unsure","why":"","quotes":[]},
        {"id":"c4","name":"Ferry","also":[],"status":"not_his","text":"The town's.","since":"","until":"","sure":"","why":"","quotes":[]},
        {"id":"c5","name":"Odd","status":"a new state","text":"?"}]},
      {"id":"empty","title":"Empty","now":0,"ended":0,"not_his":0,"cards":[]},
      {"id":"trees","title":"Trees","now":0,"ended":0,"not_his":1,"cards":[{"id":"c6","name":"Oak","status":"not_his","text":"In the park."}]}]}
    """.utf8)

  @Test func readsTheContract() throws {
    let all = try MemoryCards.parse(Self.answer)
    #expect(all.subjects.map(\.id) == ["boats", "trees"], "a subject with no cards is not a row")
    let boats = try #require(all.subject("boats"))
    #expect(boats.groups().map(\.status) == [.now, .ended, .notHis])
    #expect(boats.groups().map { $0.cards.map(\.id) } == [["c1"], ["c2", "c3"], ["c4"]])
    let c = try #require(all.find(card: "c1"))
    #expect(c.subject.id == "boats" && c.card.quotes.first?.from == "Bo · 2024-02-02 09:00")
    #expect(c.card.quotes.first?.link == "suslik://note/Telegram/Bo%20%26%20Co/Bo.md")
    #expect(DeepLink(string: c.card.quotes.first?.link ?? "") == .note(path: "Telegram/Bo & Co/Bo.md"))
    #expect(all.find(card: "c5") == nil, "a state this app does not know is never shown as it came")
  }

  @Test func saysItInWords() throws {
    let all = try MemoryCards.parse(Self.answer)
    #expect(all.summary == "3 cards: boats, trees")
    #expect(all.subjects.map(\.line) == ["1 now · 2 ended", "1 not yours"])
    let cards = try #require(all.subject("boats")).cards
    #expect(cards.map(\.doubt) == [nil, "Likely", "Not sure", nil])
    #expect(cards.map(\.alsoLine) == ["Also called Капля", nil, nil, nil])
    #expect(cards[0].facts.map { "\($0.title): \($0.value)" } == ["Since: 2020", "How sure: Certain", "Why: He says so."], "empty ones are left out")
    #expect(cards[3].facts.isEmpty)
    #expect(MemoryCards.Status.allCases.map(\.title) == ["Now", "Ended", "Not yours"])
  }

  @Test func searchLooksInNamesAndText() throws {
    let boats = try #require(try MemoryCards.parse(Self.answer).subject("boats"))
    #expect(boats.groups("капля").flatMap(\.cards).map(\.id) == ["c1"])
    #expect(boats.groups(" SOLD ").map(\.status) == [.ended])
    #expect(boats.groups("nothing like it").isEmpty)
    #expect(boats.groups("  ").count == 3)
  }

  /// No cards, or only ones that are not his: the Memory page says nothing of them.
  @Test func noCardsNoRow() throws {
    #expect(try MemoryCards.parse(Data(#"{"view":"cards","subjects":[]}"#.utf8)).summary == nil)
    #expect(try MemoryCards.parse(Data(#"{"subjects":[{"id":"t","title":"T","cards":[{"id":"o","name":"Oak","status":"not_his"}]}]}"#.utf8)).summary == nil)
  }

  private struct Refusing: SectionsBackend {
    let status: Int
    func sectionsData(_ method: String, _ path: String, query: [URLQueryItem], body: Data?) async throws -> Data { throw GatewayError(status: status, message: "x") }
    func audioSource(_ path: String) async -> AudioSource? { nil }
  }

  /// An older server (404), one not set up (501) and another account (403) have none; a server that is away is a problem.
  @Test func aServerWithoutTheViewHasNoCards() async throws {
    for s in [403, 404, 501] { #expect(try await Refusing(status: s).graphCards() == MemoryCards(subjects: [])) }
    for s in [0, 502, CacheRead.notKept.status] { await #expect(throws: GatewayError.self) { try await Refusing(status: s).graphCards() } }
  }

  /// The demo's cards: every message opens a note the demo has.
  @Test func theDemosMessagesOpen() async throws {
    let demo = DemoBackend(wordDelay: 0)
    let cards = try await demo.graphCards().subjects.flatMap(\.cards)
    #expect(Set(cards.map(\.id)).count == cards.count && cards.contains { $0.sure == .likely } && cards.contains { $0.sure == .unsure })
    for link in Set(cards.flatMap(\.quotes).compactMap(\.link)) {
      guard case .note(let path)? = DeepLink(string: link) else { Issue.record("\(link)"); continue }
      _ = try await demo.note(path: path)
    }
  }
}
