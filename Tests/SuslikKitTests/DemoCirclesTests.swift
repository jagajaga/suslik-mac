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

  // (Every word the screens read is vendored: CirclesWordsGuardTests.)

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

  /// The demo's daily summary is sealed as desk-core seals it, and the model opens and merges its two parts.
  @Test func theDailySummaryIsSealedAndOpensHere() async throws {
    let m = await circlesModel()
    let raw = try #require(m.digest?["summary"])
    #expect(raw["line"] == nil && raw["sent"]?.int == 1 && raw["sealed"]?.array?.count == 2)
    let s = try #require(m.autoSummary)
    #expect(s.unread == 0 && s.sent.map(\.person) == ["pe_MARCOAAA"] && s.fellBack.map(\.reason) == ["unconfirmed"])
    #expect(DemoCircles.rendered.values.contains(s.sent[0].body))
  }

  /// The badge and the Asks row's line count from one tally: the line starts "{n} waiting for you" with the badge's
  /// n, and what follows counts some of those n; "No questions yet" with no cards, "All answered" once none waits.
  @Test func theBadgeAndTheAsksLineCountTheSame() async throws {
    let m = await circlesModel()
    let t = m.asksTally
    #expect(m.asksBadge == t.waiting && t.waiting == 4)
    #expect(m.asksBadge == m.waitingCards.count)
    #expect(t.noDraft > 0 && t.noDraft <= t.waiting)
    #expect(m.asksRowLine == DemoCircles.word("line.asks", ["n": String(m.asksBadge)]) + " · "
            + DemoCircles.word("lines.no_draft", ["n": String(t.noDraft)]))
    #expect(m.asksRowLine != m.asksAnswer?["text"]?.string)
    let w = { (k: String) in DemoCircles.word(k) }
    #expect(CirclesModel.asksLine(.init(cards: 0, waiting: 0, noDraft: 0), word: w) == DemoCircles.word("line.asks.none"))
    #expect(CirclesModel.asksLine(.init(cards: 3, waiting: 0, noDraft: 0), word: w) == DemoCircles.word("line.asks.allClear"))
    #expect(CirclesModel.asksLine(.init(cards: 3, waiting: 2, noDraft: 0), word: w) == DemoCircles.word("line.asks", ["n": "2"]))
    // one dismissed: the badge and the line both count one fewer
    await m.deny([try #require(m.waitingCards.first { $0.readyCode == "no_draft" }).ask])
    await m.loadAsks()
    #expect(m.asksBadge == 3 && m.asksRowLine.hasPrefix(DemoCircles.word("line.asks", ["n": "3"])))
  }

  /// An invite's row says what it is and when: "Invite link: Joined on <day>", the day the reader's own.
  @Test func anInviteSaysItIsALinkAndWhenItWasUsed() throws {
    let opened = Date(timeIntervalSince1970: 1_799_625_600)   // 2027-01-11, UTC
    let inv: Value = ["state": "used", "opened_at": .int(1_799_625_600_000), "line": .text(DemoCircles.word("line.invite.used"))]
    let line = CirclesModel.inviteLine(inv, word: { DemoCircles.word($0) }, now: opened)
    #expect(line == DemoCircles.word("inviteLink", ["link": DemoCircles.word("line.invite.used", ["date": When.monthDay(opened, now: opened)])]))
    #expect(!line.contains("{"))
    let unopened: Value = ["state": "not_opened", "opened_at": .null, "line": .text(DemoCircles.word("line.invite.not_opened"))]
    #expect(CirclesModel.inviteLine(unopened, word: { DemoCircles.word($0) }) == DemoCircles.word("inviteLink", ["link": DemoCircles.word("line.invite.not_opened")]))
  }

  /// A device row names the device (its key's fingerprint) and says its state and when, as the rest of the app says a
  /// moment: no year this year.
  @Test func aDeviceRowSaysWhichAndWhen() {
    let now = Date(timeIntervalSince1970: 1_797_000_000)   // 2026-12-10
    let at = now.addingTimeInterval(-86_400 * 3)
    let d: Value = ["line": .text(DemoCircles.word("line.device.confirmed")), "registered_at": .int(Int64(at.timeIntervalSince1970 * 1000))]
    #expect(CirclesModel.deviceLine(d, now: now) == DemoCircles.word("line.device.confirmed") + " · " + When.dayAndTime(at, now: now))
    #expect(!CirclesModel.deviceLine(d, now: now).contains("2026"))
    #expect(CirclesModel.deviceTitle("4f2a91c0aa") == "4F2A 91C0")
  }
}
