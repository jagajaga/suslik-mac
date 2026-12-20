@testable import CirclesCore
import Foundation
import Testing
@testable import SuslikKit

// feature: asks.list
// feature: asks.decide
// feature: asks.dismiss
// feature: asks.undo
// The Questions tab (design 07, 07b; suslik-android#65) against the demo's desk-core: what Suslik wrote, shown only as
// the drafter signed it for this ask and asker; Send signing exactly that text, draft-checked first; the quiet Decline
// with "Tell {name} no"; the "Goes automatically" time from desk-core's `auto`; the intro only when nothing can go by
// itself; and a trip Suslik found with its "Not right?". Every name is invented.
@MainActor @Suite(.serialized) struct QuestionsTabTests {
  static let dinner = "ak_DEMO0AAAAAAAAAAA", marco = "ak_DEMO1AAAAAAAAAAA", priya = "ak_DEMO2AAAAAAAAAAA", noor = "ak_DEMO5AAAAAAAAAAA"

  func card(_ m: CirclesModel, _ ask: String) throws -> AskCard { try #require(m.cards.first { $0.ask == ask }) }

  /// The decision.sender leaves of every decision posted, in order.
  func senders(_ server: CirclesServer) -> [Value] {
    server.bodies("api/v1/asks/decisions").flatMap { b in (b["leaves"]?.array ?? []).compactMap(\.self["leaf"]).filter { $0["t"]?.string == "decision.sender" } }
  }

  /// The asks answer with [f] applied to the item of [ask], its card signed again by the demo's desk-core.
  func tamper(_ server: CirclesServer, _ ask: String, item: @escaping @Sendable (Value) -> Value = { $0 },
              card: @escaping @Sendable (Value) -> Value = { $0 }) async {
    let demo = await server.demo.account.circles
    server.tamper { d in
      guard let v = try? Value.parse(json: d), let cards = v["cards"]?.array else { return d }
      return v.setting("cards", .array(cards.map { c in
        guard c["card"]?["obj"]?["ask"]?.string == ask, let o = c["card"]?["obj"] else { return c }
        let o2 = card(o)
        return item(c.setting("card", demo.signed("desk-core", "card", o2)).setting("card_sha256", .text((try? Bytes.dhash(o2)) ?? "")))
      })).jsonData
    }
  }

  /// Every card of the demo shows what Suslik wrote, as the drafter signed it: the answer, where it came from, and what
  /// the circle does not share; Edit starts from it.
  @Test func aCardShowsWhatSuslikWrote() async throws {
    let m = await circlesModel(CirclesServer(lang: "en"))
    let c = try card(m, Self.dinner)
    #expect(c.showsSuggestion && c.suggestion?.text?.hasPrefix("Tuesday is full for me") == true && c.suggestion?.kind == "answer")
    #expect(m.suggestionFrom(c) == "Suslik wrote this from your calendar")
    #expect(c.editStart == c.suggestion?.text && c.editLang == "en")
    // Work learns free or busy by the day: said so
    let marco = try card(m, Self.marco)
    #expect(m.suggestionFrom(marco) == "Suslik wrote this from your calendar, as free/busy")
    // Priya's answer waits: nothing of his own words is shared with her circle, and it says so
    let p = try card(m, Self.priya)
    let pSuggestion = try #require(p.suggestion)
    #expect(p.suggestion?.kind == "holding" && m.suggestionMissing(pSuggestion) == ["Your own words aren't shared with this circle"])
    #expect(m.suggestionFrom(p) == "Suslik wrote this")
    #expect(m.openCards.allSatisfy { $0.showsSuggestion })
  }

  /// A reply the drafter did not sign for this very ask and asker is never shown: failed, "model". One that is not in
  /// its canonical form, too long, or holds a link, is failed as unsafe text.
  @Test(arguments: ["asker", "ask", "text", "key", "canonical", "long", "link"])
  func aReplyThatDoesNotVerifyIsNotShown(_ how: String) async throws {
    let server = CirclesServer(lang: "en"), m = await circlesModel(server)
    let demo = await server.demo.account.circles
    await tamper(server, Self.dinner, card: { o in
      guard let s = o["suggestion"], var d = s["signed"]?["obj"] else { return o }
      switch how {
      case "asker": d = d.setting("asker", "as_MARCOAAA")
      case "ask": d = d.setting("ask_sha256", .text(String(repeating: "ab", count: 32)))
      case "canonical": d = d.setting("text", "Tuesday is full.\n")
      case "long": d = d.setting("text", .text(String(repeating: "a", count: AskCard.Suggestion.longest + 1)))
      case "link": d = d.setting("text", "Here: https://example.net/x")
      default: break
      }
      var signed = demo.signed(how == "key" ? "desk-core" : "desk-llm-proxy", "draft", d)
      if how == "key" { signed = signed.setting("by", "desk-llm-proxy") }
      // signed over the old text: the text changed after the drafter signed it
      if how == "text", let old = s["signed"] { signed = old.setting("obj", d.setting("text", "Yes, every day.")) }
      return o.setting("suggestion", s.setting("signed", signed))
    })
    await m.loadAsks()
    let c = try card(m, Self.dinner)
    #expect(c.verified, "the card itself still checks out")
    #expect(!c.showsSuggestion && c.suggestion?.state == "failed")
    #expect(c.suggestion?.why == (["canonical", "long", "link"].contains(how) ? "unsafe_text" : "model"), "\(how)")
    #expect(c.cardSend != .suggestion(""), "nothing of it is sent")
    if case .suggestion = c.cardSend { Issue.record("\(how): Send would sign a reply that did not verify") }
    #expect(m.suggestionState(c.suggestion) != nil)
  }

  /// Send signs exactly the text the card shows: what Suslik wrote, as his own words, after draft-check read exactly it.
  @Test func sendSignsExactlyTheShownText() async throws {
    let server = CirclesServer(lang: "ru"), m = await circlesModel(server)
    let c = try card(m, Self.dinner)
    let shown = try #require(c.suggestion?.text)
    #expect(c.cardSend == .suggestion(shown))
    #expect(await m.sendSuggestion(c) == .sent)
    // the text draft-check was asked to read, and the one signed
    let check = try #require(server.bodies("api/v1/asks/\(Self.dinner)/check").last)
    #expect(check["text"]?.string == shown && check["lang"]?.string == "en")
    let sent = try #require(senders(server).last)
    #expect(sent["kind"]?.string == "owner" && sent["body"]?["text"]?.string == shown && sent["ask"]?.string == Self.dinner)
    let shownSHA = try AskCard.textSHA(shown)
    #expect(sent["body_sha256"]?.string == shownSHA && sent["check"]?.string != nil)
    #expect(m.cards.first { $0.ask == Self.dinner }?.decided?["state"]?.string == "queued")
    // a suspended asker's card shows what Suslik wrote and has no Send
    let noor = try card(m, Self.noor)
    #expect(noor.showsSuggestion && noor.cardSend == nil)
  }

  /// What Suslik wrote that draft-check holds (it names someone) is not signed by Send: its own screen says why first.
  @Test func aHeldReplyIsNotSentByItsSend() async throws {
    let server = CirclesServer(lang: "en"), m = await circlesModel(server)
    let demo = await server.demo.account.circles
    await tamper(server, Self.dinner, card: { o in
      guard let s = o["suggestion"], let d = s["signed"]?["obj"] else { return o }
      return o.setting("suggestion", s.setting("signed", demo.signed("desk-llm-proxy", "draft", d.setting("text", "Yes, with Marco Rossi too."))))
    })
    await m.loadAsks()
    let c = try card(m, Self.dinner)
    #expect(c.cardSend == .suggestion("Yes, with Marco Rossi too."))
    #expect(await m.sendSuggestion(c) == .held)
    let dinner = try card(m, Self.dinner)
    #expect(senders(server).isEmpty && !m.answered(dinner), "nothing signed")
  }

  /// A card with nothing written sends the template it shows, in one tap; one still being written says so.
  @Test func aCardWithNothingWrittenSendsItsTemplate() async throws {
    // a case of the demo is a server of its own: shown before the model first reads it
    let server = CirclesServer(lang: "en")
    await server.demo.show(.drafting)
    let m = await circlesModel(server)
    let dinner = try card(m, Self.dinner)
    #expect(!dinner.showsSuggestion && dinner.suggestion?.state == "failed")
    #expect(dinner.cardSend == .drafted && dinner.editStart == dinner.body)
    #expect(m.suggestionState(dinner.suggestion) == "No suggested answer yet: your Claude allowance is paused. It is written when it reopens.")
    let priya = try card(m, Self.priya)
    #expect(m.suggestionState(priya.suggestion) == "Writing a suggested answer…")
    #expect(!m.showsIntro, "not every question shows what Suslik wrote")
  }

  /// Decline is quiet: unsigned, nothing sent. The card stays, declined, with "Tell {person} no", which signs the polite
  /// no as one decision; desk-core takes nothing else on it.
  @Test func declineIsQuietAndTellNoIsTheOneThingLeft() async throws {
    let server = CirclesServer(lang: "en"), m = await circlesModel(server)
    let c = try card(m, Self.dinner)
    await m.deny([c.ask])
    #expect(server.writes.map(\.path) == ["api/v1/asks/dismiss"], "nothing signed")
    #expect(!m.openCards.contains { $0.ask == c.ask } && !m.waitingCards.contains { $0.ask == c.ask })
    let d = try #require(m.declinedCards.first { $0.ask == c.ask })
    #expect(d.declined(now: m.now())?["tell_no"]?.string == "Tell {person} no")
    let no = try #require(m.proposal(d, .refusal))
    #expect(await m.send(no, of: d))
    let sent = try #require(senders(server).last)
    #expect(sent["kind"]?.string == "refusal" && sent["ask"]?.string == c.ask)
    await m.loadAsks()
    #expect(!m.cards.contains { $0.ask == c.ask } && m.declinedCards.contains { $0.ask == c.ask }, "gone from the server, still said here")
  }

  /// "Goes automatically at 19:45 unless you answer first", from desk-core's `auto`; then the intro is not there.
  @Test func anAnswerThatGoesByItselfSaysWhen() async throws {
    var m = await circlesModel(CirclesServer(lang: "en"))
    #expect(m.showsIntro, "every question shows what Suslik wrote, and none goes by itself")
    #expect(m.openCards.allSatisfy { $0.autoReleaseAt == nil && m.autoLine($0) == nil })
    let automatic = CirclesServer(lang: "en")
    await automatic.demo.show(.automatic)
    m = await circlesModel(automatic)
    let marco = try card(m, Self.marco)
    let at = try #require(marco.autoReleaseAt)
    let time = When.time(Date(timeIntervalSince1970: Double(at) / 1000), locale: m.wordsLocale)
    #expect(m.autoLine(marco) == "Goes automatically at \(time) unless you answer first")
    #expect(marco.mayGoAutomatically(m.ledger))
    #expect(!m.showsIntro)
  }

  /// desk-core's `auto` says when only with `goes` true and a time: a card it says will not go has no line, and with no
  /// switch on, nothing says the intro is wrong.
  @Test(arguments: [false, true]) func autoSaysWhenOnlyWhenItGoes(goes: Bool) async throws {
    let server = CirclesServer(lang: "en"), m = await circlesModel(server)
    let at = m.now() + 3_600_000
    await tamper(server, Self.marco, item: { $0.setting("auto", ["goes": .bool(goes), "release_at": .int(at), "why": goes ? .null : "first_answer"]) })
    await m.loadAsks()
    let marco = try card(m, Self.marco)
    #expect(marco.autoReleaseAt == (goes ? at : nil))
    #expect((m.autoLine(marco) != nil) == goes)
    #expect(m.showsIntro == !goes)
    #expect(!marco.mayGoAutomatically(m.ledger), "no circle answers by itself here")
  }

  /// A trip Suslik found: where and when as he reads them, where it was found, who is told; "Not right?" signs his word
  /// on those days (a deleted trip.confirm with its days and country, no content), and the trip is not shown again.
  @Test func aFoundTripIsSaidAndNotRightIsSigned() async throws {
    let server = CirclesServer(lang: "en"), m = await circlesModel(server)
    await m.loadSettings()
    let t = try #require(m.foundTrips.first)
    #expect(m.foundTrips.count == 1 && t.place == "Varmond" && t.country == "PT" && t.source == "calendar")
    #expect(m.foundLine(t) == "You’re in Varmond, \(t.days) (from your calendar).")
    #expect(m.foundTold(t).hasPrefix("Circles that can learn your whereabouts are told “in Varmond”."))
    #expect(await m.notRight(t))
    let leaf = try #require(server.bodies("api/v1/circles/changes").last?["leaves"]?.array?.first?["leaf"])
    #expect(leaf["op"]?.string == "trip.confirm" && leaf["obj"]?.string == "trip:\(t.id)")
    let b = try #require(leaf["body"])
    #expect(b["deleted"]?.bool == true && b["sha"]?.isNull == true && b["contours"]?.array?.isEmpty == true)
    #expect(b["from"]?.string == t.from && b["to"]?.string == t.to && b["country"]?.string == "PT")
    #expect(m.foundTrips.isEmpty, "said not right: gone")
  }

  /// Only a trip Suslik found (a `tf_` id and no content of his) is shown as one: never a trip he confirmed himself.
  @Test func onlyAFoundTripIsShownAsOne() {
    #expect(CirclesModel.foundTripID("tf_5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a"))
    for no in ["tr_5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a", "tf_5a5a", "tf_5A5A5A5A5A5A5A5A5A5A5A5A5A5A5A5A", "tf_5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5az"] {
      #expect(!CirclesModel.foundTripID(no), "\(no)")
    }
  }

  /// A found trip's days in the app's short style (design 07b): "21–27 Dec", "28 Dec–3 Jan", one day once, the year
  /// only where it is not this year's.
  @Test func aTripsDaysAreShort() async throws {
    let m = await circlesModel(CirclesServer(lang: "en"))
    m.today = { "2026-12-20" }
    // each one unit a line never breaks inside (When.unbreakable)
    #expect(m.span("2026-12-21", "2026-12-27")?.contains(" ") == false)
    func plain(_ s: String?) -> String? { s?.replacingOccurrences(of: "\u{00A0}", with: " ") }
    #expect(plain(m.span("2026-12-21", "2026-12-27")) == "21–27 Dec")
    #expect(plain(m.span("2026-12-28", "2027-01-03")) == "28 Dec–3 Jan 2027")
    #expect(plain(m.span("2027-01-08", "2027-01-12")) == "8–12 Jan 2027")
    #expect(plain(m.span("2026-12-21", "2026-12-21")) == "21 Dec")
    #expect(m.span("2026-12-27", "2026-12-21") == nil && m.span("2026-13-01", "2026-13-02") == nil)
  }

  /// A card speaks of them by their first name, and says when the question came.
  @Test func theCardHeadSaysFirstNameAndHowLongAgo() async throws {
    #expect(CirclesModel.firstName("Dana Whitfield") == "Dana" && CirclesModel.firstName("  Dana   Whitfield ") == "Dana" && CirclesModel.firstName("Noor") == "Noor")
    let m = await circlesModel(CirclesServer(lang: "en"))
    let now = m.now()
    m.now = { now }
    #expect(m.ago(now - 30_000) == "just now" && m.ago(now + 60_000) == "just now")
    // whole minutes, hours, days, in the words' language, as the platform says them ("12 min ago")
    let mi = m.ago(now - 12 * 60_000 - 40_000), h = m.ago(now - 3 * 3_600_000 - 59 * 60_000), d = m.ago(now - 2 * 86_400_000 - 5 * 3_600_000)
    #expect(mi.hasPrefix("12 ") && mi.hasSuffix(" ago") && h.contains("3") && !h.contains("59") && d.contains("2") && d.contains("ago"))
    #expect(Set([mi, h, d]).count == 3)
    let ru = await circlesModel(CirclesServer(lang: "ru"))
    ru.now = { now }
    #expect(ru.ago(now - 30_000) == "только что" && ru.ago(now - 12 * 60_000).contains("назад") && ru.ago(now - 12 * 60_000).contains("12"))
    // "Dana will see this" over every answer (the card, Edit, the proposals, the checked and held screens): the first name
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let views = try String(contentsOf: root.appendingPathComponent("Sources/SuslikUI/AsksViews.swift"), encoding: .utf8)
    let willSee = views.split(separator: "\n").filter { $0.contains("\"askerWillSee\"") }
    #expect(willSee.count == 2 && willSee.allSatisfy { $0.contains("with: CirclesModel.firstName(") }, "\(willSee)")
    // one head on every card ("Dana Whitfield · Close friends", the time under it): no card draws its own
    #expect(views.components(separatedBy: "AskCardHead(model: model, card: card, person: person,").count - 1 == 2, "the question and the declined card")
    #expect(views.components(separatedBy: "Text(person).font(.headline)").count - 1 == 1, "a card drawing its own head")
  }
}
