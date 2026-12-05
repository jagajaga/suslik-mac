import Foundation
import Testing
@testable import SuslikKit

/// How much of a card the chat shows (CardFold, as the Android app's): whole, a long list folded at 8 with "Show all N",
/// answered compact with "✓ answer · time". feature: chat.cards
@Suite(.serialized) struct CardFoldTests {
  static let utc: Calendar = {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: "UTC")!
    return c
  }()
  /// 2026-11-18 11:00 UTC.
  static let now = Date(timeIntervalSince1970: 1_794_999_600)
  static let gb = Locale(identifier: "en_GB")

  static func checklist(_ id: String, _ n: Int, answer: CardAnswer? = nil) -> Card {
    var c = Card(id: id, kind: "checklist", title: "Кому набросать ответ?",
                 items: (0..<n).map { CardItem(id: "m\($0)", label: "🔴 Sender \($0)", checked: $0 < 4) }, submit: "Набросать")
    if let answer { c.state = "answered"; c.answer = answer }
    return c
  }

  /// Cards of their own: the fold store is the app's one, shared with the layout tests running beside these.
  static func uid(_ s: String) -> String { "\(s)-\(UUID().uuidString.prefix(8))" }

  @Test func shortListsShowWholeWithNoFold() {
    for n in [1, 8, 9, 10] {
      let c = Self.checklist(Self.uid("c\(n)"), n)
      #expect(!CardFold.folds(c), "n=\(n)")
      #expect(CardFold.shownItems(c, unfolded: false) == n)
      #expect(CardFold.toggle(c, unfolded: false) == nil)
      #expect(!CardFolds.shared.toggle(c))
      #expect(!CardFolds.shared.isUnfolded(c))
    }
  }

  @Test func aLongListShowsEightThenUnfoldsInTheCard() {
    let c = Self.checklist(Self.uid("pick"), 24)
    #expect(CardFold.folds(c))
    #expect(CardFold.shownItems(c, unfolded: false) == 8)
    #expect(CardFold.toggle(c, unfolded: false) == .showAll(24))
    #expect(CardFolds.shared.toggle(c))
    #expect(CardFolds.shared.isUnfolded(c))
    #expect(CardFold.shownItems(c, unfolded: true) == 24)
    #expect(CardFold.toggle(c, unfolded: true) == .showLess)
    #expect(!CardFolds.shared.toggle(c))
    #expect(!CardFolds.shared.isUnfolded(c))
    #expect(CardFold.shownItems(Self.checklist("eleven", 11), unfolded: false) == 8)
  }

  @Test func unfoldingIsPerCardAndSurvivesANewCopy() {
    let a = Self.uid("a"), b = Self.uid("b")
    CardFolds.shared.toggle(Self.checklist(a, 24))
    #expect(CardFolds.shared.isUnfolded(Self.checklist(a, 24)))
    #expect(!CardFolds.shared.isUnfolded(Self.checklist(b, 24)))
  }

  @Test func answeringFoldsBackToTheResult() {
    let id = Self.uid("pick")
    CardFolds.shared.toggle(Self.checklist(id, 24))
    let done = Self.checklist(id, 24, answer: CardAnswer(action: "submit", selected: ["m0", "m1", "m2", "m3"], summary: "✓ Набросать 4 из 24",
                                                           at: 1_794_994_320))
    #expect(CardFold.folds(done))
    #expect(!CardFolds.shared.isUnfolded(done))
    #expect(CardFold.shownItems(done, unfolded: false) == 0)
    #expect(CardFold.toggle(done, unfolded: false) == .showList(24))
    #expect(CardFolds.shared.toggle(done))
    #expect(CardFold.shownItems(done, unfolded: true) == 24)
    // Even a short answered list folds to the result.
    let short = Self.checklist(Self.uid("short"), 3, answer: CardAnswer(action: "submit", selected: ["m0"], summary: "✓ Archive 1 of 3"))
    #expect(CardFold.shownItems(short, unfolded: false) == 0)
    #expect(CardFold.toggle(short, unfolded: false) == .showList(3))
  }

  @Test func otherKindsHaveNoRowsAndNoFold() {
    let choice = Card(id: "ch", kind: "choice", title: "Which deck?", options: [CardOption(id: "a", label: "A"), CardOption(id: "b", label: "B")])
    #expect(!CardFold.folds(choice))
    #expect(CardFold.shownItems(choice, unfolded: false) == 0)
    #expect(!CardFolds.shared.toggle(choice))
  }

  @Test func theAnswerLine() {
    let a = CardAnswer(action: "submit", summary: "✓ Набросать 4 из 24", at: 1_794_994_320)
    #expect(CardAnswerLine.text(a) == "Набросать 4 из 24")
    #expect(!CardAnswerLine.cancelled(a))
    let x = CardAnswer(action: "cancel", summary: "✕ Отмена", via: "telegram")
    #expect(CardAnswerLine.text(x) == "Отмена")
    #expect(CardAnswerLine.cancelled(x))
    #expect(CardAnswerLine.text(CardAnswer(action: "option", option: "y", summary: "Draft v7")) == "Draft v7")
  }

  @Test func whenTodayThisYearAndBefore() {
    let w = { (at: Double, l: Locale) in CardAnswerLine.when(at, now: Self.now, calendar: Self.utc, locale: l) }
    #expect(w(1_794_994_320, Self.gb) == "09:32")                  // 2026-11-18 09:32 UTC
    #expect(w(1_794_956_340, Self.gb) == "17 Nov, 22:59")
    #expect(w(1_735_902_000, Self.gb) == "3 Jan 2025")
    #expect(w(0, Self.gb) == "")
    // The API's `at` is seconds; one in milliseconds (the demo's, before) is the same moment, not a date in 58 000.
    #expect(w(1_794_994_320_000, Self.gb) == "09:32")
    // The time as the system writes it: 12 hours where that is the format.
    let us = Locale(identifier: "en_US")
    let f = DateFormatter()
    f.locale = us; f.timeZone = Self.utc.timeZone; f.dateStyle = .none; f.timeStyle = .short
    let twelve = f.string(from: Date(timeIntervalSince1970: 1_794_994_320))
    #expect(twelve.contains("AM"))
    // as one unbreakable unit (When.unbreakable: a no-break space before AM/PM)
    #expect(w(1_794_994_320, us) == When.unbreakable(twelve))
    let ru = w(1_794_956_340, Locale(identifier: "ru_RU"))
    #expect(ru.hasPrefix("17 ноя") && ru.hasSuffix(", 22:59"), "\(ru)")
  }

  @Test func theCardsLanguageWordsTheSummaryAsTheGatewayDoes() {
    let ru = Self.checklist("pick", 24)
    #expect(ru.isRussian, "the title decides, not the senders")
    #expect(CardReply(action: "submit", selected: ["m0", "m1", "m2", "m3"]).summary(for: ru) == "✓ Набросать 4 из 24")
    let en = Card(id: "e", kind: "checklist", title: "Reply to Петя and the rest?", items: [CardItem(id: "a", label: "Счёт")], submit: "Draft")
    #expect(!en.isRussian)
    #expect(CardReply(action: "submit", selected: ["a"]).summary(for: en) == "✓ Draft 1 of 1")
    var tagged = Card(id: "t", kind: "checklist", title: "Q3 deck", items: [CardItem(id: "a", label: "a")], submit: "OK")
    tagged.lang = "ru"
    #expect(tagged.isRussian)
    let json = ##"{"id":"c","kind":"checklist","title":"Q3","lang":"ru","items":[{"id":"a","label":"A"}]}"##
    #expect((try? JSONDecoder().decode(Card.self, from: Data(json.utf8)))?.isRussian == true)
    #expect(Card(id: "n", kind: "checklist", title: "🔴", items: [CardItem(id: "a", label: "Ответ Пете")]).isRussian)
  }
}
