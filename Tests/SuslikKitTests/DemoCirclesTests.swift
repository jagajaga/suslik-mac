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
    #expect(m.waitingCards.count == 6)
    #expect(d["counts"]?["ready"]?.int == Int64(m.readyCards.count))
    let counted = ["ready", "no_draft", "review", "held"].compactMap { d["counts"]?[$0]?.int }.reduce(0, +)
    #expect(counted == Int64(m.waitingCards.count))
    #expect(d["ready"]?.array?.count == m.readyCards.count)
    // its lines are desk-core's lines.<kind>, with the count they name
    let noDraft = d["counts"]?["no_draft"]?.int ?? 0
    let n = { (k: String) in Int(d["counts"]?[k]?.int ?? 0) }
    #expect(d["lines"]?.array?.compactMap { $0["text"]?.string }
            == [DemoCircles.word("lines.no_draft", n: n("no_draft")), DemoCircles.word("lines.review", n: n("review")), DemoCircles.word("lines.held", n: n("held"))])
    // the Asks row groups the cards as the digest counts them (one table, digest_groups.json): they cannot disagree
    let t = m.asksTally
    let row: [Int] = [t.ready, t.needsAnswer, t.review, t.held], digest: [Int] = [n("ready"), n("no_draft"), n("review"), n("held")]
    #expect(row == digest)
    #expect(t.needsAnswer == 2 && t.review == 1 && t.held == 1, "the demo has a card in every group")
    #expect(d["title"]?.string == DemoCircles.word("title.digest"))
    // one of them dismissed: the badge, the list and the digest all count one fewer
    let sofa = try #require(m.waitingCards.first { $0.readyCode == "no_draft" && $0.parts.first?.intent == "other" })
    await m.deny([sofa.ask])
    await m.loadAsks()
    let after = try #require(m.digest)
    #expect(m.waitingCards.count == 5 && m.openCards.count == 5)
    #expect(after["counts"]?["no_draft"]?.int == noDraft - 1)
    #expect(["ready", "no_draft", "review", "held"].compactMap { after["counts"]?[$0]?.int }.reduce(0, +) == Int64(m.waitingCards.count))
    #expect(m.asksTally.needsAnswer == Int(after["counts"]?["no_draft"]?.int ?? -1))
  }

  /// The demo's daily summary is sealed as desk-core seals it, and the model opens and merges its two parts.
  @Test func theDailySummaryIsSealedAndOpensHere() async throws {
    let m = await circlesModel()
    let raw = try #require(m.digest?["summary"])
    #expect(raw["line"] == nil && raw["sent"]?.int == 1 && raw["sealed"]?.array?.count == 2)
    let s = try #require(m.autoSummary)
    #expect(s.unread == 0 && s.sent.map(\.person) == ["pe_MARCOAAA"] && s.fellBack.map(\.reason) == ["unconfirmed", "no_approval"])
    #expect(DemoCircles.rendered.values.contains(s.sent[0].body))
  }

  /// The badge and the Asks row's line count from one tally: the line starts "{n} waiting for you" with the badge's
  /// n, and what follows counts some of those n; "No questions yet" with no cards, "All answered" once none waits.
  @Test func theBadgeAndTheAsksLineCountTheSame() async throws {
    let m = await circlesModel()
    let t = m.asksTally
    #expect(m.asksBadge == t.waiting && t.waiting == 6)
    #expect(m.asksBadge == m.waitingCards.count)
    #expect(t.ready + t.needsAnswer + t.review + t.held == t.waiting && t.needsAnswer > 0 && t.review > 0 && t.held > 0)
    #expect(m.asksRowLine == [DemoCircles.word("line.asks", n: m.asksBadge), DemoCircles.word("lines.no_draft", n: t.needsAnswer),
                              DemoCircles.word("lines.review", n: t.review), DemoCircles.word("lines.held", n: t.held)].joined(separator: " · "))
    #expect(m.asksRowLine != m.asksAnswer?["text"]?.string)
    let w = { (k: String) in DemoCircles.word(k) }, c = { (k: String, n: Int) in DemoCircles.word(k, n: n) }
    #expect(CirclesModel.asksLine(.init(cards: 0, waiting: 0), word: w, count: c) == DemoCircles.word("line.asks.none"))
    #expect(CirclesModel.asksLine(.init(cards: 3, waiting: 0), word: w, count: c) == DemoCircles.word("line.asks.allClear"))
    #expect(CirclesModel.asksLine(.init(cards: 3, waiting: 2, ready: 2), word: w, count: c) == DemoCircles.word("line.asks", n: 2))
    #expect(CirclesModel.asksLine(.init(cards: 3, waiting: 1, needsAnswer: 1), word: w, count: c) == "1 waiting for you · 1 needs your own answer")
    #expect(CirclesModel.asksLine(.init(cards: 5, waiting: 4, ready: 1, needsAnswer: 1, review: 1, held: 1), word: w, count: c)
            == "4 waiting for you · 1 needs your own answer · 1 to review · 1 is held")
    // one dismissed: the badge and the line both count one fewer
    await m.deny([try #require(m.waitingCards.first { $0.readyCode == "no_draft" }).ask])
    await m.loadAsks()
    #expect(m.asksBadge == 5 && m.asksRowLine.hasPrefix(DemoCircles.word("line.asks", n: 5)))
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

  /// A device row is titled by what it is and when it was added ("Passkey · added 7 Dec", no year this year), from one
  /// function; its fingerprint only on the second line, after its state.
  @Test func aDeviceRowSaysWhatItIsAndWhenAndItsFingerprintBelow() {
    let now = Date(timeIntervalSince1970: 1_797_000_000)   // 2026-12-10
    let at = now.addingTimeInterval(-86_400 * 3)
    let d: Value = ["line": .text(DemoCircles.word("line.device.confirmed")), "registered_at": .int(Int64(at.timeIntervalSince1970 * 1000))]
    let title = CirclesModel.deviceTitle(d, word: { DemoCircles.word($0) }, now: now)
    #expect(title == DemoCircles.word("device.passkey", ["date": When.monthDay(at, now: now)]))
    #expect(!title.contains("2026") && !title.contains("{"))
    let line = CirclesModel.deviceLine(d, credSHA256: "4f2a91c0aa")
    #expect(!title.contains("4F2A") && line.contains("4F2A 91C0"))
    #expect(line == DemoCircles.word("line.device.confirmed") + " · 4F2A 91C0")
  }

  /// Settings' lines are desk-core's own: a calendar's class or its question, the asker address with its host; an empty
  /// list says so in desk-core's words.
  @Test func settingsLinesAreDeskCoresWords() async throws {
    let m = await circlesModel()
    await m.loadSettings()
    let s = try #require(m.settingsAnswer)
    let cals = s["calendars"]?.array ?? []
    #expect(cals.compactMap { $0["line"]?.string } == [DemoCircles.word("mine"), DemoCircles.word("isThisYourCalendar")])
    #expect(s["asker_host"]?["line"]?.string == DemoCircles.word("line.askerHost", ["host": DemoCircles.host]))
    #expect(s["trips"]?.array?.isEmpty == true && !DemoCircles.word("empty.trips").isEmpty)
  }
}
