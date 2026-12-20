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

  /// Each card's body, and each previous answer's, is one render.json case's body, over that case's parts; its preview
  /// is that case's for the owner's language (owner_lang), where render.json has one, and the body's own otherwise.
  @Test(arguments: ["en", "ru"]) func theBodiesAreTheRenderersOwn(owner: String) async throws {
    let cases = try vector("render.json")["cases"]?.array?.filter { $0["lang"]?.string == "en" } ?? []
    let m = await circlesModel(CirclesServer(lang: owner))
    #expect(!m.cards.isEmpty)
    var owners: Set<String> = []
    for c in m.cards {
      if let body = c.body {
        let same = cases.filter { $0["body"]?.string == body }
        // the owner's language's case, else the body's own (owner_lang its lang; absent before e7800330)
        let hit = try #require(same.first { $0["owner_lang"]?.string == owner }
                                 ?? same.first { ($0["owner_lang"]?.string ?? $0["lang"]?.string) == $0["lang"]?.string },
                               "\(c.person)'s body is not one desk-core renders: \(body)")
        owners.insert(hit["owner_lang"]?.string ?? "en")
        let want = (hit["parts"]?.array ?? []).map { "\($0["intent"]?.string ?? "") \($0["precision"]?.string ?? "") \($0["range"]?["from"]?.string ?? "")..\($0["range"]?["to"]?.string ?? "")" }
        let have = c.parts.map { "\($0.intent) \($0.precision) \($0.from ?? "")..\($0.to ?? "")" }
        #expect(have == want, "\(hit["name"]?.string ?? "")")
        #expect(c.preview == hit["preview"]?.string)
      }
      if let prev = c.previous?["body"]?.string {
        #expect(cases.contains { $0["body"]?.string == prev }, "previous answer not rendered by desk-core: \(prev)")
      }
    }
    // a Russian owner reads some answers to English askers in his language
    #expect(owners.contains(owner))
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

  /// His own text the draft check held holds its card (check_held, digest_groups.json: held) until he confirms it: the
  /// card says so in its own line, and the Asks row and the digest count it as held alike.
  @Test func anOwnTextTheCheckHeldHoldsItsCard() async throws {
    let m = await circlesModel()
    let sofa = try #require(m.waitingCards.first { $0.readyCode == "no_draft" && $0.parts.first?.intent == "other" })
    let body = try #require(await m.checkOwnerBody(sofa, text: "Sorry, I'm at the clinic with Marco Rossi that morning.", lang: "en").checking)
    let v = try #require(await m.verdict(sofa, body: body))
    #expect(v.held)
    await m.loadAsks()
    let held = try #require(m.waitingCards.first { $0.ask == sofa.ask })
    #expect(held.readyCode == "check_held" && !held.ready)
    #expect(m.readyLine(held) == m.local("ready.check_held") && !m.readyLine(held).isEmpty)
    let d = try #require(m.digest)
    let n = { (k: String) in Int(d["counts"]?[k]?.int ?? 0) }
    let t = m.asksTally
    let row: [Int] = [t.ready, t.needsAnswer, t.review, t.held], digest: [Int] = [n("ready"), n("no_draft"), n("review"), n("held")]
    #expect(row == digest)
    #expect(t.held == 2 && t.needsAnswer == 1, "the held own text moved from needing an answer to held")
  }

  /// A device desk-gate refused a sign-in from (its passkey may have been copied) is flagged on its row, in desk-core's
  /// words; its Re-invite and Revoke (destructive) are in the action menu, whose header names the passkey and why; the
  /// others are not.
  @Test func aCopiedPasskeyIsFlaggedOnItsRow() async throws {
    let m = await circlesModel()
    await m.loadAskers()
    let devices = (m.askersAnswer?["people"]?.array ?? []).flatMap { p in (p["devices"]?.array ?? []).map { (p["id"]?.string ?? "", $0) } }
    #expect(devices.filter { CirclesModel.deviceCopied($0.1) }.map(\.0) == ["pe_DANAAAAA"])
    let dana = try #require(devices.first { $0.0 == "pe_DANAAAAA" }?.1)
    #expect(CirclesModel.deviceLine(dana, credSHA256: dana["cred_sha256"]!.string!).hasPrefix(DemoCircles.word("line.device.copied")))
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let src = try String(contentsOf: root.appendingPathComponent("Sources/SuslikUI/CirclesViews.swift"), encoding: .utf8)
    let menu = try #require(src.range(of: "MoreMenu(model.word(\"more\"), header: CirclesModel.copiedHeader(d, word: model.word, locale: model.wordsLocale)) {")
      .map { String(src[$0.upperBound...].prefix(400)) }, "the copied passkey's actions in the action menu, headed")
    #expect(menu.contains("Button(model.word(\"asker.reinvite\")) { Task { link = await model.invite(id) } }"), "Re-invite: its asker's token replaced")
    #expect(menu.contains("Button(model.word(\"revoke\"), role: .destructive)"), "Revoke, destructive")
    let header = CirclesModel.copiedHeader(dana, word: { DemoCircles.word($0) })
    #expect(header.hasSuffix(": " + DemoCircles.word("line.device.copied")) && header.hasPrefix(String(DemoCircles.word("device.passkey").prefix(4))))
  }

  /// The demo has a phone added with the recovery code: its row is marked provisional and says until when, in the
  /// owner's language, while this Mac approves normally.
  @Test func theDemosPhoneIsProvisional() async throws {
    let m = await circlesModel()
    await m.loadSettings()
    let st = try #require(m.ledger.state)
    let phone = try #require(st.approvers.keys.first { m.ledger.approverName($0) == "Alex's iPhone" })
    #expect(m.approverMark(phone) == "provisional")
    #expect(m.approverLine(phone)?.hasPrefix("Added with the recovery code") == true)
    #expect(m.approverMark(try #require(m.device.keyID)) == nil && m.canApprove && m.banner == nil)
    // the genesis adds both devices at once: this device stays first, the phone next, the recovery code last
    let keys = m.approverKeys
    #expect(keys.count == 3 && keys.first == m.device.keyID && keys[1] == phone && st.approvers[keys[2]]?.kind == "recovery", "\(keys)")
    // on fixed keys, whatever order they come in: mine first though its key sorts last, then by seq, then by key
    // k_b and k_d tie on seq (the genesis adds both): only their keys order them, whichever comes first here
    let all: [(key: String, kind: String, added: Int)] = [("k_z", "hardware", 0), ("k_a", "recovery", 0), ("k_c", "hardware", 3),
                                                          ("k_b", "hardware", 0), ("k_d", "hardware", 0)]
    for shuffled in [all, Array(all.reversed()), [all[2], all[4], all[0], all[3], all[1]]] {
      #expect(CirclesModel.approverOrder(shuffled, mine: "k_z") == ["k_z", "k_b", "k_d", "k_c", "k_a"])
    }
  }

  /// A date inside desk-core's words is in the words' language: a Russian owner's provisional phone reads its day in
  /// Russian ("17 дек."), never the app's English ("Dec 17"), and an English owner's in English.
  @Test(arguments: ["en", "ru"]) func aDateInTheOwnersWordsIsInTheirLanguage(owner: String) async throws {
    let m = CirclesModel(backend: CirclesServer(lang: owner), device: ApproverDevice(service: "test", demo: true), local: LocalWords(lang: owner))
    await m.loadState()
    await m.loadAsks()
    await m.loadSettings()
    let st = try #require(m.ledger.state)
    let phone = try #require(st.approvers.keys.first { m.ledger.approverName($0) == "Alex's iPhone" })
    let until = Date(timeIntervalSince1970: Double(try #require(m.approverStanding(phone)?.until)) / 1000)
    let line = try #require(m.approverLine(phone))
    let now = Date(timeIntervalSince1970: Double(m.now()) / 1000)
    let other = owner == "ru" ? "en_US" : "ru"
    #expect(line.contains(When.monthDay(until, now: now, locale: CirclesModel.deskCoreLocale(owner))), "\(line)")
    #expect(!line.contains(When.monthDay(until, now: now, locale: Locale(identifier: other))), "\(line)")
    #expect(m.wordsLocale.language.languageCode?.identifier == owner)
    // one style on a card: a day the app sets reads as desk-core's own days do (render.json: "Thu 14 Jan", "чт, 14 янв")
    var utc = Calendar(identifier: .gregorian)
    utc.timeZone = TimeZone(identifier: "UTC")!
    let thu = try #require(utc.date(from: DateComponents(year: 2027, month: 1, day: 14, hour: 12)))
    let day = When.weekdayDay(thu, calendar: utc, locale: m.wordsLocale)
    // English exactly as desk-core writes it. Russian in its order only: Foundation writes "Чт, 14 янв." where desk-core
    // writes "чт, 14 янв"; the apps take desk-core's own formats once #140 publishes them in the words
    #expect(owner == "ru" ? day.lowercased().hasPrefix("чт, 14 янв") : day == "Thu 14 Jan", "\(day)")
    #expect(When.time(thu, calendar: utc, locale: m.wordsLocale) == "12:00", "desk-core's times are 24-hour in both")
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let views = try String(contentsOf: root.appendingPathComponent("Sources/SuslikUI/CirclesViews.swift"), encoding: .utf8)
      + String(contentsOf: root.appendingPathComponent("Sources/SuslikUI/AsksViews.swift"), encoding: .utf8)
    for call in ["CirclesModel.inviteLine(inv, word: model.word, locale: model.wordsLocale)", "CirclesModel.deviceTitle(d, word: model.word, locale: model.wordsLocale)"] {
      #expect(views.contains(call), "\(call)")
    }
    // every date the asks and circles screens write is in the owner's words' language
    let unlocalized = views.split(separator: "\n").filter { $0.contains("When.") && !$0.contains("locale: model.wordsLocale") && !$0.contains("locale: locale") }
    #expect(unlocalized.isEmpty, "\(unlocalized)")
  }

  /// A Russian owner's own contours are named in Russian, as he would name them: a held answer's "Затрагивает:
  /// {contours}" never reads an English "Health" inside a Russian line.
  @Test func aRussianOwnersContoursAreNamedInRussian() async throws {
    let ru = try #require(try await DemoBackend(wordDelay: 0, circlesLang: "ru").contours())
    let en = try #require(try await DemoBackend(wordDelay: 0, circlesLang: "en").contours())
    #expect(ru.contours.first { $0.id == "ct_hq4m7xke" }?.name == "Здоровье")
    #expect(en.contours.first { $0.id == "ct_hq4m7xke" }?.name == "Health")
    #expect(ru.contours.allSatisfy { $0.name.unicodeScalars.contains { (0x0400...0x04FF).contains($0.value) } }, "\(ru.contours.map(\.name))")
  }

  /// The layout guards' long pseudo-language: each of desk-core's English words at least a third longer, its
  /// {placeholders} untouched, so the screens still fill them in.
  @Test func thePseudoLanguageIsLongAndKeepsItsPlaceholders() {
    let en = DemoCircles.words("en"), xa = DemoCircles.words(DemoCircles.pseudoLang)
    #expect(xa.count == en.count && xa["lang"]?.string == "en")
    for (k, v) in en where k != "lang" {
      guard let e = v.string, e.contains(where: \.isLetter), let x = xa[k]?.string else { continue }
      #expect(x.count * 3 >= e.count * 4, "\(k): \(x)")
      let holes = { (s: String) in s.matches(of: #/\{[a-z_]+\}/#).map { String(s[$0.range]) } }
      #expect(holes(x) == holes(e), "\(k): \(x)")
    }
  }

  /// Re-invite reads desk-core's asker.reinvite: a placeholder in the owner's language until fd-core sends it, and
  /// desk-core's own word the moment an answer carries it.
  @Test func reinviteIsDeskCoresWordOnceItComes() async throws {
    for lang in ["en", "ru"] {
      let m = CirclesModel(backend: CirclesServer(lang: lang), device: ApproverDevice(service: "test", demo: true), local: LocalWords(lang: lang))
      await m.loadState()
      let served = try #require(DemoCircles.words(lang)["asker.reinvite"]?.string, "desk-core sends asker.reinvite (89a42951)")
      #expect(m.word("asker.reinvite") == served && CirclesModel.pendingWords["asker.reinvite"] == nil)
    }
    let m = await circlesModel()
    m.learn(["words": ["asker.reinvite": "Invite again (desk-core)", "lang": "en"]])
    #expect(m.word("asker.reinvite") == "Invite again (desk-core)", "desk-core's word replaces the placeholder")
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
    // the demo's one trip is one Suslik found (design 07b), not one he signed: the trips he signed are still none
    #expect(s["trips"]?.array?.compactMap { $0["id"]?.string } == ["tf_5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a"] && m.ledger.trips.isEmpty)
    #expect(!DemoCircles.word("empty.trips").isEmpty)
  }
}
