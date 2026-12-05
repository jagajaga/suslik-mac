import AppKit
import Foundation
import Testing
import TGUIKit
import SuslikKit
@testable import Suslik
@testable import SuslikUI

/// A card carrying a draft (a reply the bot wrote, to copy or send): its text wraps inside the card, with the card's
/// padding on every side, at every width; nothing of it runs past the card's left or right edge (owner, 2026-12-02:
/// the first letters of every line of a long draft were cut off at the card's left edge). feature: chat.cards
@MainActor
@Suite(.serialized) struct CardTextLayoutTests {
  nonisolated static let widths: [CGFloat] = [567, 640, 900, 1180, 1600]

  static let draft = """
    **Борис, про книжный клуб в четверг**

    Предлагаю перенести встречу на семь вечера и взять большую комнату на втором этаже, там поместятся все. Если \
    удобно, напишу остальным до среды; если нет — подберём другой день на следующей неделе.

    Положу ответ черновиком в чат клуба, отправлю после вашего «да».
    """

  /// The shapes a draft card comes in: short options; options and buttons whose labels are longer than a narrow
  /// card is wide (the bot writes them); a confirm with long submit and cancel labels.
  enum Shape: String, CaseIterable, Sendable { case short, longOptions, longConfirm }

  static func message(_ cardId: String, _ shape: Shape = .short) -> Message {
    var m = Message(id: CardLayoutTests.cardMessage, chatId: ChatListTests.chat.id, role: "assistant",
                    text: "Набросал ответ. Положу его черновиком в чат клуба.", date: 1_800_100_000)
    switch shape {
    case .short:
      m.card = Card(id: cardId, kind: "buttons", title: "Клуб в четверг?", text: draft, options: [
        CardOption(id: "send", label: "Отправить", style: "primary"), CardOption(id: "edit", label: "Поправить"),
      ])
    case .longOptions:
      m.card = Card(id: cardId, kind: "buttons", title: "Клуб в четверг?", text: draft, options: [
        CardOption(id: "send", label: "Положить черновиком в чат клуба и отправить после вашего подтверждения", style: "primary"),
        CardOption(id: "edit", label: "Поправить время встречи и номер комнаты на втором этаже перед отправкой"),
      ])
    case .longConfirm:
      m.card = Card(id: cardId, kind: "confirm", title: "Клуб в четверг?", text: draft,
                    submit: "Положить ответ черновиком в чат клуба и отправить после подтверждения",
                    cancel: "Не отправлять, сначала обсудить другой день для встречи ещё раз")
    }
    return m
  }

  @Test(arguments: widths, Shape.allCases) func draftTextStaysInsideTheCard(width: CGFloat, shape: Shape) async throws {
    let h = ChatListTests.Harness(width: width, height: 900)
    let cardId = CardLayoutTests.uid("draft")
    await h.show(ChatListTests.messages(2) + [Self.message(cardId, shape)], request: ScrollRequest(message: nil, animated: false))
    await CardLayoutTests.draw(h)
    let card = try CardLayoutTests.checkWhole(h, CardLayoutTests.cardMessage, cardId, "\(width) \(shape)")
    let cardInParts = try #require(CardView.frames[cardId])
    let text = try #require(CardView.textFrames[cardId], "\(width): the draft's text was drawn")
    // The card's padding is 14 on each side: the text lies inside it, and is as wide as the card leaves it.
    #expect(text.minX >= cardInParts.minX + 13.5, "\(width): text \(text) starts left of the card's padding \(cardInParts)")
    #expect(text.maxX <= cardInParts.maxX - 13.5, "\(width): text \(text) ends right of the card's padding \(cardInParts)")
    #expect(text.maxY <= cardInParts.maxY - 13.5, "\(width): text \(text) runs below the card \(cardInParts)")
    #expect(card.width > 200)
    // Every button lies inside the card's padding. One as wide as the row has wrapped its label onto more lines
    // (the system's button can't wrap, and cut the label to "…").
    let buttons = CardView.buttonFrames.filter { $0.key.hasPrefix(cardId + "/") }
    #expect(buttons.count == 2, "\(width): \(buttons.keys.sorted())")
    for (key, b) in buttons {
      #expect(b.minX >= cardInParts.minX + 13.5 && b.maxX <= cardInParts.maxX - 13.5, "\(width) \(key): \(b) in \(cardInParts)")
      #expect(b.maxY <= cardInParts.maxY - 13.5, "\(width) \(key): \(b) runs below the card \(cardInParts)")
      if b.width >= cardInParts.width - 28 - 1 { #expect(b.height > 30, "\(width) \(key): a full-width button of one line \(b)") }
    }
    if shape != .short && width < 640 { #expect(buttons.values.contains { $0.height > 30 }, "\(width): a long label wrapped") }
  }

  /// `SUSLIK_SNAPSHOTS=DIR swift test --filter CardTextLayoutTests/snapshots`: the draft card, light and dark.
  @Test func snapshots() async throws {
    guard let dir = ProcessInfo.processInfo.environment["SUSLIK_SNAPSHOTS"] else { return }
    try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    for (look, name) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
      for width in Self.widths {
        for shape in Shape.allCases {
          let h = ChatListTests.Harness(width: width, height: 900)
          h.window.appearance = NSAppearance(named: look)
          await h.show(ChatListTests.messages(2) + [Self.message(CardLayoutTests.uid("snap"), shape)], request: ScrollRequest(message: nil, animated: false))
          await CardLayoutTests.draw(h)
          try CardLayoutTests.render(h, to: "\(dir)/draft-\(shape.rawValue)-\(name)-\(Int(width)).png")
        }
      }
    }
  }
}
