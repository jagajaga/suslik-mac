import CirclesCore
import Foundation
import Testing
@testable import SuslikKit

// feature: asks.list
// feature: asks.digest
// The demo's desk-core says what production says: desk-core's own words (frontdesk/core_words.json), the bodies its
// renderer writes (frontdesk/vectors/render.json), and counts that agree with the cards it lists. Every screenshot is
// taken against it, so a word or a number it invents reaches the owner as if the server had said it.

private let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
private func vector(_ name: String) throws -> Value {
  try Value.parse(json: Data(contentsOf: root.appendingPathComponent("Tests/CirclesCoreTests/Vectors/\(name)")))
}

@MainActor @Suite(.serialized) struct DemoCirclesTests {
  /// The words in the code are desk-core's file as vendored (scripts/sync-circles-vectors.sh writes both).
  @Test func theWordsAreDeskCoresOwn() throws {
    let vendored = try vector("core_words.json")
    #expect(try Value.parse(json: Data(DemoCoreWordsData.json.utf8)) == vendored)
    #expect(DemoCircles.words == vendored["en"]?.object)
  }

  /// Every word the screens ask the server for is one desk-core sends: a key it lacks shows as nothing in production.
  @Test func everyWordTheScreensReadIsOneTheServerSends() throws {
    let words = try vector("core_words.json")["en"]?.object ?? [:]
    let dirs = ["Sources/SuslikUI", "Sources/Suslik", "iOS/App"].map { root.appendingPathComponent($0) }
    let pattern = try Regex(#"word\("([A-Za-z_.]+)"\)"#)
    var missing: [String: String] = [:]
    for dir in dirs {
      for case let f as URL in FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil)! where f.pathExtension == "swift" {
        let text = try String(contentsOf: f, encoding: .utf8)
        for m in text.matches(of: pattern) {
          let key = String(m.output[1].substring ?? "")
          if words[key] == nil { missing[key] = f.lastPathComponent }
        }
      }
    }
    #expect(missing.isEmpty, "keys desk-core does not send: \(missing)")
  }

  /// Each card's body, and each previous answer's, is one render.json case's body, over that case's parts.
  @Test func theBodiesAreTheRenderersOwn() async throws {
    let cases = try vector("render.json")["cases"]?.array?.filter { $0["lang"]?.string == "en" } ?? []
    let m = await circlesModel()
    #expect(!m.cards.isEmpty)
    for c in m.cards {
      if let body = c.body {
        let hit = try #require(cases.first { $0["body"]?.string == body }, "\(c.person)'s body is not one desk-core renders: \(body)")
        let want = (hit["parts"]?.array ?? []).map { "\($0["intent"]?.string ?? "") \($0["precision"]?.string ?? "") \($0["range"]?["from"]?.string ?? "")..\($0["range"]?["to"]?.string ?? "")" }
        let have = c.parts.map { "\($0.intent) \($0.precision) \($0.from ?? "")..\($0.to ?? "")" }
        #expect(have == want, "\(hit["name"]?.string ?? "")")
        #expect(c.preview == hit["preview"]?.string)
      }
      if let prev = c.previous?["body"]?.string {
        #expect(cases.contains { $0["body"]?.string == prev }, "previous answer not rendered by desk-core: \(prev)")
      }
    }
  }

  /// The Asks badge counts the cards waiting, as the list shows them; the digest's counts and lines agree with them.
  @Test func theBadgeAndTheDigestCountTheCardsShown() async throws {
    let m = await circlesModel()
    let d = try #require(m.digest)
    #expect(m.waitingCards.count == m.openCards.count)
    #expect(m.waitingCards.count == 4)
    #expect(d["counts"]?["ready"]?.int == Int64(m.readyCards.count))
    let counted = ["ready", "no_draft", "held"].compactMap { d["counts"]?[$0]?.int }.reduce(0, +)
    #expect(counted == Int64(m.waitingCards.count))
    #expect(d["ready"]?.array?.count == m.readyCards.count)
    // its lines are desk-core's lines.<kind>, with the count they name
    let noDraft = d["counts"]?["no_draft"]?.int ?? 0
    #expect(d["lines"]?.array?.compactMap { $0["text"]?.string } == [DemoCircles.word("lines.no_draft", ["n": String(noDraft)])])
    #expect(d["title"]?.string == DemoCircles.word("title.digest"))
    // one of them dismissed: the badge, the list and the digest all count one fewer
    let sofa = try #require(m.waitingCards.first { $0.readyCode == "no_draft" && $0.parts.first?.intent == "other" })
    await m.deny([sofa.ask])
    await m.loadAsks()
    let after = try #require(m.digest)
    #expect(m.waitingCards.count == 3 && m.openCards.count == 3)
    #expect(after["counts"]?["no_draft"]?.int == noDraft - 1)
    #expect(["ready", "no_draft", "held"].compactMap { after["counts"]?[$0]?.int }.reduce(0, +) == Int64(m.waitingCards.count))
  }

  /// The Asks row's line is short and desk-core's: the digest's first line while cards wait, "No questions waiting."
  /// once none do; never the page's intro (a sidebar row cut it at 900 and 1180).
  @Test func theAsksRowSaysWhatWaitsInAFewWords() async throws {
    let m = await circlesModel()
    let first = try #require(m.digest?["lines"]?.array?.first?["text"]?.string)
    #expect(m.asksRowLine == first)
    #expect(m.asksRowLine != m.asksAnswer?["text"]?.string)
    await m.deny(m.waitingCards.map(\.ask))
    await m.loadAsks()
    #expect(m.waitingCards.isEmpty)
    #expect(m.asksRowLine == DemoCircles.word("empty.asks"))
  }
}
