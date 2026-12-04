import AppKit
import Foundation
import Testing
import TGUIKit
import SuslikKit
@testable import Suslik
@testable import SuslikUI

/// Bot cards in the chat list, as the phone shows them (owner, 2026-11-18: "this must be extended in the chat, not a
/// popup"): whole in the message column at every width, nothing cut; "Show all 24" unfolds the list inside the card
/// and the card's top stays where it was, even at the end of the chat; "Show less" folds it with the fold row staying
/// under the pointer. Offscreen windows at the widths the owner uses. feature: chat.cards
@MainActor
@Suite(.serialized) struct CardLayoutTests {
  nonisolated static let widths: [CGFloat] = [567, 900, 1400, 2057]
  static let cardMessage: Int64 = 10_000

  /// The morning digest's pick: 24 senders, 4 suggested, a few long enough to wrap at the narrow width.
  static func pick(_ cardId: String, answered: Bool = false) -> Card {
    let senders = ["Анна Смирнова", "Person B", "Банк «Ромашка»", "LinkedIn", "Мария Петрова — бухгалтерия и закрывающие документы за октябрь",
                   "GitHub", "Олег из Org A", "Stripe", "Notion", "Маркус", "Booking.com", "Hacker Newsletter"]
    let items = (0..<24).map { i in
      CardItem(id: "m\(i)", label: "🔴 \(senders[i % senders.count])", detail: i % 3 == 0 ? "Re: item 1, the form and next week's call" : nil,
               meta: "0\(i % 10):1\(i % 6)", checked: i < 4)
    }
    var c = Card(id: cardId, kind: "checklist", title: "Кому набросать ответ?", items: items, submit: "Набросать")
    if answered {
      c.state = "answered"
      c.answer = CardAnswer(action: "submit", selected: ["m0", "m1", "m2", "m3"], summary: "✓ Набросать 4 из 24", at: Date().timeIntervalSince1970 - 600)
    }
    return c
  }

  static func message(_ card: Card, id: Int64 = cardMessage, date: TimeInterval? = nil) -> Message {
    var m = Message(id: id, chatId: ChatListTests.chat.id, role: "assistant", text: "24 письма ждут ответа. Отметил четыре, где ответ нужен сегодня.",
                    date: date ?? 1_800_100_000 + Double(id))
    m.card = card
    return m
  }

  static func uid(_ s: String) -> String { "\(s)-\(UUID().uuidString.prefix(8))" }

  /// Laid out and drawn, and SwiftUI's geometry reports landed.
  static func draw(_ h: ChatListTests.Harness) async {
    for _ in 0..<4 {
      h.list.container.layoutSubtreeIfNeeded()
      h.window.displayIfNeeded()
      try? await Task.sleep(nanoseconds: 30_000_000)
    }
  }

  static func row(_ h: ChatListTests.Harness, _ id: Int64) throws -> (Int, MessageItem) {
    let it = try #require(h.messageItems.first { $0.message.id == id })
    return (it.index, it)
  }

  static func onScreen(_ h: ChatListTests.Harness, _ index: Int) -> NSRect {
    h.list.table.view.rect(ofRow: index).offsetBy(dx: 0, dy: -h.clipY)
  }

  /// The card is in the message column, inside the parts under the text, and nothing of it is cut: the parts are as
  /// tall as they want to be. Returns the card's frame in the row.
  @discardableResult
  static func checkWhole(_ h: ChatListTests.Harness, _ id: Int64, _ cardId: String, _ what: String) throws -> NSRect {
    let (index, it) = try row(h, id)
    let v = try #require(h.list.table.viewNecessary(at: index) as? MessageRowView, "\(what): the row is drawn")
    let parts = try #require(v.bottomFrameForTesting, "\(what): parts under the text")
    let zone = it.geometry.zone
    #expect(parts.minX >= zone.minX - 0.5 && parts.maxX <= zone.maxX + 0.5, "\(what): parts \(parts) in the column \(zone)")
    #expect(parts.maxY <= v.bounds.height + 0.5, "\(what): parts \(parts) inside the row \(v.bounds)")
    let wants = try #require(v.bottomFittingHeight)
    #expect(wants <= parts.height + 0.5, "\(what): the parts want \(wants), have \(parts.height)")
    let card = try #require(CardView.frames[cardId], "\(what): the card was drawn")
    #expect(card.minX >= -0.5 && card.maxX <= parts.width + 0.5, "\(what): card \(card) across the parts \(parts.width)")
    #expect(card.minY >= -0.5 && card.maxY <= parts.height + 0.5, "\(what): card \(card) down the parts \(parts.height)")
    #expect(card.width <= 560.5, "\(what): the card keeps its width")
    return card.offsetBy(dx: parts.minX, dy: parts.minY)
  }

  /// At the end of the chat (following it): unfolding keeps the card's top, folding from the end keeps "Show less".
  @Test(arguments: widths) func unfoldsInPlaceAtTheEnd(width: CGFloat) async throws {
    let h = ChatListTests.Harness(width: width, height: 800)
    let cardId = Self.uid("pick")
    let card = Self.pick(cardId)
    await h.show(ChatListTests.messages(6) + [Self.message(card)], request: ScrollRequest(message: nil, animated: false))
    await Self.draw(h)
    #expect(h.atEnd)
    let (index, it) = try Self.row(h, Self.cardMessage)
    let folded = try Self.checkWhole(h, Self.cardMessage, cardId, "\(width) folded")

    let top = Self.onScreen(h, index).minY
    h.list.toggleFold(it, card)
    await Self.draw(h)
    #expect(CardFolds.shared.isUnfolded(card))
    #expect(abs(Self.onScreen(h, index).minY - top) < 0.5, "\(width): the card's top moved \(top) → \(Self.onScreen(h, index).minY)")
    #expect(!h.list.following, "\(width): the list no longer follows its end (it would push the card up)")
    let unfolded = try Self.checkWhole(h, Self.cardMessage, cardId, "\(width) unfolded")
    #expect(unfolded.height > folded.height + 16 * 20, "\(width): 16 more rows (\(folded.height) → \(unfolded.height))")
    #expect(abs(unfolded.minY - folded.minY) < 0.5)

    // He reads down to "Show less" at the end of the chat and folds it: the fold row stays under the pointer.
    h.list.benchScroll(to: h.list.benchRange.upperBound)
    await Self.draw(h)
    let bottom = Self.onScreen(h, index).maxY
    h.list.toggleFold(it, card)
    await Self.draw(h)
    #expect(!CardFolds.shared.isUnfolded(card))
    #expect(abs(Self.onScreen(h, index).maxY - bottom) < 0.5, "\(width): the row's end moved \(bottom) → \(Self.onScreen(h, index).maxY)")
    let again = try Self.checkWhole(h, Self.cardMessage, cardId, "\(width) folded again")
    #expect(abs(again.height - folded.height) < 1)
  }

  /// In the middle of the chat: the card's top stays, the messages under it move down by what was unfolded.
  @Test(arguments: widths) func unfoldsInPlaceMidChat(width: CGFloat) async throws {
    let h = ChatListTests.Harness(width: width, height: 800)
    let cardId = Self.uid("mid")
    let card = Self.pick(cardId)
    var messages = ChatListTests.messages(10)
    messages.insert(Self.message(card, id: Self.cardMessage, date: messages[4].date + 1), at: 5)
    let id = messages[5].id
    await h.show(messages, request: ScrollRequest(message: nil, animated: false))
    let (index, it) = try Self.row(h, id)
    h.list.benchScroll(to: h.list.table.view.rect(ofRow: index).minY - 200)
    await Self.draw(h)
    let top = Self.onScreen(h, index).minY
    #expect(abs(top - 200) < 1)
    let nextTop = Self.onScreen(h, index + 1).minY
    let height = Self.onScreen(h, index).height
    h.list.toggleFold(it, card)
    await Self.draw(h)
    #expect(abs(Self.onScreen(h, index).minY - top) < 0.5, "\(width): the card's top moved")
    let grown = Self.onScreen(h, index).height - height
    #expect(grown > 16 * 20)
    #expect(abs(Self.onScreen(h, index + 1).minY - (nextTop + grown)) < 0.5, "\(width): the next message moved down by the unfolded rows")
    try Self.checkWhole(h, id, cardId, "\(width) mid unfolded")

    // Read down to "Show less" (the row's end 600 down the view, messages under it) and fold: it stays under the
    // pointer; the card's top comes down to it.
    h.list.benchScroll(to: h.list.table.view.rect(ofRow: index).maxY - 600)
    await Self.draw(h)
    #expect(abs(Self.onScreen(h, index).maxY - 600) < 1)
    h.list.toggleFold(it, card)
    await Self.draw(h)
    #expect(abs(Self.onScreen(h, index).maxY - 600) < 0.5, "\(width): the fold row moved to \(Self.onScreen(h, index).maxY)")
    #expect(abs(Self.onScreen(h, index).height - height) < 0.5, "\(width): folded back to its height")
    try Self.checkWhole(h, id, cardId, "\(width) mid folded again")
  }

  /// Answered: the title and "✓ answer · time", compact; "Show the list (24)" opens it read-only, in place.
  @Test(arguments: widths) func answeredIsCompactAndShowsItsListInPlace(width: CGFloat) async throws {
    let h = ChatListTests.Harness(width: width, height: 800)
    let cardId = Self.uid("done")
    let card = Self.pick(cardId, answered: true)
    await h.show(ChatListTests.messages(6) + [Self.message(card)], request: ScrollRequest(message: nil, animated: false))
    await Self.draw(h)
    let compact = try Self.checkWhole(h, Self.cardMessage, cardId, "\(width) answered")
    #expect(compact.height < 130, "\(width): compact, \(compact.height)")
    let (index, it) = try Self.row(h, Self.cardMessage)
    let top = Self.onScreen(h, index).minY
    h.list.toggleFold(it, card)
    await Self.draw(h)
    #expect(abs(Self.onScreen(h, index).minY - top) < 0.5, "\(width): the card's top moved")
    let list = try Self.checkWhole(h, Self.cardMessage, cardId, "\(width) answered list")
    #expect(list.height > compact.height + 24 * 20)
  }

  /// A short list, a choice, a form and a confirm are whole when open, with no fold row; a wide window does not
  /// stretch them past the card's width.
  @Test(arguments: widths) func otherCardsAreWhole(width: CGFloat) async throws {
    let h = ChatListTests.Harness(width: width, height: 2000)
    let cards = Self.otherCards()
    let messages = cards.enumerated().map { Self.message($1, id: Self.cardMessage + Int64($0)) }
    await h.show(messages, request: ScrollRequest(message: nil, animated: false))
    h.list.benchScroll(to: h.list.benchRange.lowerBound)
    await Self.draw(h)
    for (i, c) in cards.enumerated() {
      try Self.checkWhole(h, Self.cardMessage + Int64(i), c.id, "\(width) \(c.kind)")
    }
  }

  /// Cards the gateway closed, as its cardView makes them (the same JSON as SuslikKitTests' CardTests).
  static let closedDone = ##"{"id":"c_0a0b0c0d0e0f","kind":"buttons","title":"Email to Rowan","text":"Hi Rowan,\n\nThursday at 10:00 works.","danger":false,"options":[{"id":"send","label":"Send","style":"primary"},{"id":"edit","label":"Edit","style":"default"}],"state":"done","answer":{"action":"closed","closed":"done","summary":"Sent","at":1796363461,"via":"bot"}}"##
  static let closedReplaced = ##"{"id":"c_1a1b1c1d1e1f","kind":"buttons","title":"Email to Rowan","text":"Hi Rowan,\n\nThursday at 10:00 works.","danger":false,"options":[{"id":"send","label":"Send","style":"primary"},{"id":"edit","label":"Edit","style":"default"}],"state":"replaced","answer":{"action":"cancel","closed":"replaced","summary":"Replaced by a newer card","at":1796363461,"via":"bot","replacedBy":"c_2a2b2c2d2e2f"}}"##

  static func otherCards() -> [Card] {
    let u = UUID().uuidString.prefix(6)
    return [
      Card(id: "short-\(u)", kind: "checklist", title: "Archive these emails?", items: (0..<10).map {
        CardItem(id: "e\($0)", label: "Weekly digest \($0) — Hacker Newsletter", detail: "newsletter@hn.io", meta: "Fri", checked: $0 % 2 == 0)
      }, submit: "Archive"),
      Card(id: "choice-\(u)", kind: "choice", title: "Which file goes out?", options: [
        CardOption(id: "a", label: "Draft v7", description: "The one from Tuesday with the new summary page and the sample numbers."),
        CardOption(id: "b", label: "Draft v6", description: "Before the summary page."),
        CardOption(id: "c", label: "A short memo instead"),
      ]),
      Card(id: "form-\(u)", kind: "form", title: "Book a table", fields: [
        CardField(id: "n", type: "text", label: "Name", value: .string("Алекс"), required: true),
        CardField(id: "g", type: "number", label: "Guests", value: .number(4)),
        CardField(id: "w", type: "datetime", label: "When", value: .string("2026-11-20T20:30")),
        CardField(id: "t", type: "toggle", label: "Terrace"),
      ], submit: "Book", cancel: "Not now"),
      Card(id: "confirm-\(u)", kind: "confirm", title: "Удалить 214 писем?", text: "Рассылки и уведомления старше месяца. Их можно вернуть из корзины 30 дней.",
           submit: "Удалить 214", cancel: "Отмена", danger: true),
      Card(id: "buttons-\(u)", kind: "buttons", title: "Book Harbour Lofts, Sat–Mon?", options: [
        CardOption(id: "y", label: "Book it", style: "primary"), CardOption(id: "n", label: "Show others"),
        CardOption(id: "l", label: "Open on Booking", url: "https://booking.com"),
      ]),
    ]
  }

  // MARK: looks

  /// `SUSLIK_SNAPSHOTS=DIR swift test --filter CardLayoutTests/snapshots`: the cards drawn offscreen at the four widths,
  /// light and dark: the pick folded, unfolded, answered, its list shown again, and the other kinds open.
  @Test func snapshots() async throws {
    guard let dir = ProcessInfo.processInfo.environment["SUSLIK_SNAPSHOTS"] else { return }
    try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    for (look, name) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
      for width in Self.widths {
        let w = Int(width)
        let h = ChatListTests.Harness(width: width, height: 1500)
        h.window.appearance = NSAppearance(named: look)
        let open = Self.pick(Self.uid("snap"))
        let done = Self.pick(Self.uid("snapdone"), answered: true)
        await h.show(ChatListTests.messages(2) + [Self.message(open)], request: ScrollRequest(message: nil, animated: false))
        await Self.draw(h)
        try Self.render(h, to: "\(dir)/\(name)-\(w)-1-open.png")
        let (_, it) = try Self.row(h, Self.cardMessage)
        h.list.toggleFold(it, open)
        await Self.draw(h)
        try Self.render(h, to: "\(dir)/\(name)-\(w)-2-unfolded.png")
        h.list.toggleFold(it, open)
        await h.show(ChatListTests.messages(2) + [Self.message(done)], request: ScrollRequest(message: nil, animated: false))
        await Self.draw(h)
        try Self.render(h, to: "\(dir)/\(name)-\(w)-3-answered.png")
        let (_, d) = try Self.row(h, Self.cardMessage)
        h.list.toggleFold(d, done)
        await Self.draw(h)
        try Self.render(h, to: "\(dir)/\(name)-\(w)-4-answered-list.png")
        let others = Self.otherCards()
        await h.show(others.enumerated().map { Self.message($1, id: Self.cardMessage + 1 + Int64($0)) },
                     request: ScrollRequest(message: nil, animated: false))
        h.list.benchScroll(to: h.list.benchRange.lowerBound)
        await Self.draw(h)
        try Self.render(h, to: "\(dir)/\(name)-\(w)-5-kinds.png")
        // Cards the gateway closed (jagajaga/suslik#27): an open send card with its text, then a replaced and a done one.
        let closed = try [Self.closedReplaced, Self.closedDone].map { try JSONDecoder().decode(Card.self, from: Data($0.utf8)) }
        var newer = closed[1]
        newer.id = "c_2a2b2c2d2e2f"; newer.state = "open"; newer.answer = nil
        await h.show((closed + [newer]).enumerated().map { Self.message($1, id: Self.cardMessage + 20 + Int64($0)) },
                     request: ScrollRequest(message: nil, animated: false))
        h.list.benchScroll(to: h.list.benchRange.lowerBound)
        await Self.draw(h)
        try Self.render(h, to: "\(dir)/\(name)-\(w)-6-closed.png")
      }
    }
  }

  static func render(_ h: ChatListTests.Harness, to path: String) throws {
    h.list.container.layoutSubtreeIfNeeded()
    h.window.displayIfNeeded()
    let view = h.list.container
    let scale: CGFloat = 2
    let size = view.bounds.size
    guard let ctx = CGContext(data: nil, width: Int(size.width * scale), height: Int(size.height * scale), bitsPerComponent: 8, bytesPerRow: 0,
                              space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
    ctx.scaleBy(x: scale, y: scale)
    h.window.effectiveAppearance.performAsCurrentDrawingAppearance {
      ctx.setFillColor(NSColor.windowBackgroundColor.cgColor)
      ctx.fill(CGRect(origin: .zero, size: size))
    }
    view.layer?.render(in: ctx)
    guard let image = ctx.makeImage() else { return }
    try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
  }
}

/// One card component: every place that shows a bot's card shows CardView, and only CardView draws a card's rows,
/// options or answer (a copy styled on its own is what the owner finds left behind). feature: chat.cards
@Suite struct CardComponentGuardTests {
  @Test func oneCardView() throws {
    let files = try SelectionSummaryGuardTests.swiftFiles().filter { $0.path.contains("/Sources/Suslik/") || $0.path.contains("/Sources/SuslikUI/") }
      .map { ($0.lastPathComponent, try String(contentsOf: $0, encoding: .utf8)) }
    #expect(files.count > 20)
    var own: [String] = []
    for (name, text) in files where name != "CardView.swift" {
      for (i, l) in text.components(separatedBy: "\n").enumerated() {
        if l.contains("card.items") || l.contains("card.options") || l.contains("card.fields") || l.contains("CardAnswerLine.") || l.contains("CardFold.") {
          own.append("\(name):\(i + 1): \(l.trimmingCharacters(in: .whitespaces))")
        }
      }
    }
    #expect(own.isEmpty, "Show cards with CardView:\n\(own.joined(separator: "\n"))")
    for name in ["ChatListParts.swift", "QuickAsk.swift"] {
      let text = try #require(files.first { $0.0 == name }?.1)
      #expect(text.contains("CardView(card:"), "\(name) shows its cards with CardView")
    }
  }
}
