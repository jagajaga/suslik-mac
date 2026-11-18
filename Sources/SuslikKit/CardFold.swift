import Foundation
import Observation

// feature: chat.cards
/// How much of a card the chat shows, as the Android app's CardFold (owner, 2026-11-18: "this must be extended in the
/// chat, not a popup"). A card is part of its message at full height: no inner scroll, no faded last row. A long open
/// checklist shows its first `shown` rows and "Show all 24", which unfolds the rest inside the card; a list only a
/// little longer than that shows whole. An answered card is compact, its title and "✓ answer · time", and a checklist
/// keeps "Show the list (24)" to see what was ticked, read-only, in the card too.
public enum CardFold {
  /// Rows of a long open list shown before "Show all N".
  public static let shown = 8
  /// A list of up to shown + slack rows shows whole: "Show all 9" to reveal one more row is worse than the row.
  public static let slack = 2

  /// Whether [card] has a fold at all: an open checklist longer than shown + slack, or any answered checklist.
  public static func folds(_ card: Card) -> Bool {
    guard card.kind == "checklist", !card.items.isEmpty else { return false }
    return !card.isOpen || card.items.count > shown + slack
  }

  /// How many item rows the card draws ([unfolded]: the fold is open); 0 for kinds without items.
  public static func shownItems(_ card: Card, unfolded: Bool) -> Int {
    guard card.kind == "checklist" else { return 0 }
    if !folds(card) || unfolded { return card.items.count }
    return card.isOpen ? shown : 0
  }

  /// The fold row under the list: "Show all 24" / "Show the list (24)" while folded, "Show less" when unfolded.
  public enum Toggle: Equatable, Sendable {
    case showAll(Int)
    case showList(Int)
    case showLess
  }

  public static func toggle(_ card: Card, unfolded: Bool) -> Toggle? {
    guard folds(card) else { return nil }
    if unfolded { return .showLess }
    return card.isOpen ? .showAll(card.items.count) : .showList(card.items.count)
  }

  /// Open and answered are two views of a card: answering folds the list back to the result.
  public static func key(_ card: Card) -> String { card.id + (card.isOpen ? "#open" : "#answered") }
}

/// The cards he unfolded, for as long as the app runs: a card scrolled away and back, measured off screen or laid out
/// again at a new width stays as he left it. Observed, so every view of the card follows a toggle.
@Observable
public final class CardFolds: @unchecked Sendable {
  public static let shared = CardFolds()
  private var unfolded: Set<String> = []

  public init() {}

  public func isUnfolded(_ card: Card) -> Bool { CardFold.folds(card) && unfolded.contains(CardFold.key(card)) }

  /// Unfolds or folds [card]; its new state (false, and nothing kept, for a card without a fold).
  @discardableResult
  public func toggle(_ card: Card) -> Bool {
    guard CardFold.folds(card) else { return false }
    let k = CardFold.key(card)
    if unfolded.remove(k) != nil { return false }
    unfolded.insert(k)
    return true
  }

  public func forgetAll() { unfolded = [] }
}

/// An answered card's line: "✓ Набросать 4 из 24 · 11:52", the time in the system's format.
public enum CardAnswerLine {
  /// True when the answer was a cancel (✕ instead of ✓).
  public static func cancelled(_ a: CardAnswer) -> Bool { a.action == "cancel" }

  /// The answer without the gateway's leading mark (the view draws its own): "Набросать 4 из 24", "Draft v7".
  public static func text(_ a: CardAnswer) -> String {
    var s = a.summary.trimmingCharacters(in: .whitespaces)
    for mark in ["✓", "✕", "✔", "✗"] where s.hasPrefix(mark) {
      s = String(s.dropFirst(mark.count)).trimmingCharacters(in: .whitespaces)
      break
    }
    return s
  }

  /// When it was answered, in seconds: the API's `at` (seconds); a value in milliseconds is read as such.
  public static func seconds(_ at: Double) -> Double { at > 100_000_000_000 ? at / 1000 : at }

  /// "11:52" today, "18 Nov, 11:52" this year, "3 Jan 2025" before; the time as the system writes it (12 or 24 hours,
  /// as set in System Settings), the day in the [locale]'s words. "" without a time.
  public static func when(_ at: Double, now: Date = Date(), calendar: Calendar = .autoupdatingCurrent,
                          locale: Locale = .autoupdatingCurrent) -> String {
    guard at > 0 else { return "" }
    let d = Date(timeIntervalSince1970: seconds(at))
    func formatter() -> DateFormatter {
      let f = DateFormatter()
      f.locale = locale
      f.calendar = calendar
      f.timeZone = calendar.timeZone
      return f
    }
    let time = formatter()
    time.dateStyle = .none
    time.timeStyle = .short
    if calendar.isDate(d, inSameDayAs: now) { return time.string(from: d) }
    let day = formatter()
    if calendar.isDate(d, equalTo: now, toGranularity: .year) {
      day.setLocalizedDateFormatFromTemplate("dMMM")
      return day.string(from: d) + ", " + time.string(from: d)
    }
    day.setLocalizedDateFormatFromTemplate("dMMMy")
    return day.string(from: d)
  }
}
