import AppKit
import Foundation
import SwiftUI
import Testing
import TGUIKit
import SuslikKit
@testable import Suslik
@testable import SuslikUI

/// A card's text (a draft reply the bot wrote) can be selected and copied as a message's text can: a press on it reaches
/// a selectable text view, a drag selects what it runs over, ⌘A selects the card's text and nothing else, ⌘C copies it
/// with its paragraphs, a link in it opens; the card's Copy button puts the whole text on the pasteboard, as plain text
/// with its paragraphs. SwiftUI's `.textSelection` on a `Text` drawn in the chat list's rows let none of it happen.
/// Offscreen windows at a narrow, a usual and a wide width. feature: chat.cards
@MainActor
@Suite(.serialized) struct CardTextSelectionTests {
  nonisolated static let widths: [CGFloat] = [567, 1180, 2057]

  static let first = "Первый абзац письма, про встречу в четверг."
  static let second = "Второй абзац: подробности на сайте клуба, ссылка ниже."
  static let text = "**Добрый день**\n\n\(first)\n\n\(second)\n\n[Сайт клуба](https://example.com/club)"
  /// What the card shows, and what Copy and ⌘A then ⌘C must give: the marks dropped, the paragraphs kept.
  static let plain = "Добрый день\n\n\(first)\n\n\(second)\n\nСайт клуба"

  static func message(_ cardId: String, kind: String = "buttons") -> Message {
    var m = Message(id: CardLayoutTests.cardMessage, chatId: ChatListTests.chat.id, role: "assistant",
                    text: "Набросал письмо.", date: 1_800_100_000)
    switch kind {
    case "confirm":
      m.card = Card(id: cardId, kind: "confirm", title: "Письмо клубу", text: text, submit: "Отправить", cancel: "Не отправлять")
    case "choice":
      m.card = Card(id: cardId, kind: "choice", title: "Письмо клубу", text: text,
                    options: [CardOption(id: "a", label: "Так"), CardOption(id: "b", label: "Иначе")], submit: "Готово")
    default:
      m.card = Card(id: cardId, kind: "buttons", title: "Письмо клубу", text: text, options: [
        CardOption(id: "send", label: "Отправить", style: "primary"), CardOption(id: "edit", label: "Поправить"),
      ])
    }
    return m
  }

  final class Opened: @unchecked Sendable { var urls: [URL] = [] }

  /// The card shown in a key window [width] wide; its row, the card's text view (the view under a press on its text)
  /// and the links the chat was asked to open.
  static func shown(width: CGFloat, kind: String = "buttons") async throws -> (ChatListTests.Harness, String, MessageRowView, MessageTextView, Opened) {
    let h = ChatListTests.Harness(width: width, height: 900)
    let opened = Opened()
    let cardId = CardLayoutTests.uid("select")
    h.config.entries = Timeline.entries(ChatListTests.messages(2) + [message(cardId, kind: kind)], firstUnread: nil)
    h.config.lastReply = CardLayoutTests.cardMessage
    h.config.scrollRequest = ScrollRequest(message: nil, animated: false)
    h.list.update(h.config, actions: ChatListActions(),
                  environment: ChatEnvironment(openURL: OpenURLAction { url in opened.urls.append(url); return .handled }))
    await h.settle(count: 3)
    h.window.makeKeyAndOrderFront(nil)
    await CardLayoutTests.draw(h)
    let (index, _) = try CardLayoutTests.row(h, CardLayoutTests.cardMessage)
    let row = try #require(h.list.table.viewNecessary(at: index) as? MessageRowView, "\(width): the card's row is drawn")
    let frame = try #require(CardView.textFrames[cardId], "\(width): the card's text was drawn")
    let content = h.window.contentView!
    let p = content.convert(window(row, CGPoint(x: frame.minX + 4, y: frame.minY + 4)), from: nil)
    let hit = content.hitTest(p)
    let tv = try #require(hit as? MessageTextView, "\(width) \(kind): a press on the card's text reaches \(hit.map { "\(type(of: $0))" } ?? "nothing"), not a selectable text view")
    return (h, cardId, row, tv, opened)
  }

  /// A point of the row's parts (the card's coordinate space) in the window.
  static func window(_ row: MessageRowView, _ p: CGPoint) -> NSPoint {
    let host = row.bottomHostForTesting!
    return host.convert(NSPoint(x: p.x, y: p.y), to: nil)
  }

  /// Every card kind that shows text: a press anywhere on it reaches a selectable text view showing the card's text.
  @Test(arguments: widths, ["buttons", "confirm", "choice"]) func aPressOnTheTextReachesSelectableText(width: CGFloat, kind: String) async throws {
    let (h, _, _, tv, _) = try await Self.shown(width: width, kind: kind)
    #expect(tv.isSelectable && !tv.isEditable)
    #expect(tv.textStorage?.string == Self.plain, "\(width) \(kind): the card's text, as it reads")
    let content = h.window.contentView!
    for word in ["Добрый", "четверг.", "Второй", "ниже.", "Сайт", "клуба"] {
      for end in [false, true] {
        let p = content.convert(TableSelectionTests.point(tv, word, end: end), from: nil)
        #expect(content.hitTest(p) === tv, "\(width) \(kind): \(word) is under a press")
      }
    }
  }

  /// A drag selects what it runs over; a double-click, a word; ⌘A in the card selects its text, all of it and only
  /// it; ⌘C copies that with its paragraphs. The list stays where it is.
  @Test(arguments: widths) func draggingSelectsAndCopyKeepsParagraphs(width: CGFloat) async throws {
    let (h, _, _, tv, _) = try await Self.shown(width: width)
    let y = h.clipY
    TableSelectionTests.press(h.window, from: TableSelectionTests.point(tv, "Первый"), to: TableSelectionTests.point(tv, "четверг.", end: true))
    #expect(tv.selected == Self.first, "\(width): a drag over the first paragraph")
    // A press inside a selection drags the selected text away (as in any text): start from none.
    tv.setSelectedRange(NSRange(location: 0, length: 0))
    TableSelectionTests.press(h.window, from: TableSelectionTests.point(tv, "Первый"), to: TableSelectionTests.point(tv, "ниже.", end: true))
    #expect(tv.selected == "\(Self.first)\n\n\(Self.second)", "\(width): a drag over two paragraphs")
    tv.setSelectedRange(NSRange(location: 0, length: 0))
    let p = TableSelectionTests.point(tv, "встречу")
    TableSelectionTests.press(h.window, from: p, to: p, clicks: 2)
    #expect(tv.selected == "встречу", "\(width): a double-click")
    #expect(h.clipY == y, "\(width): the list moved")
    #expect(h.window.firstResponder === tv, "\(width): the card's text has the keys (⌘A, ⌘C)")
    // ⌘A: Select All down the window's responder chain, from the card's text.
    #expect(h.window.firstResponder?.tryToPerform(#selector(NSResponder.selectAll(_:)), with: nil) == true)
    #expect(tv.selected == Self.plain, "\(width): ⌘A selects the card's text, all of it and only it")
    // A session with a pasteboard server (not an ssh one): what ⌘C puts there.
    let board = NSPasteboard(name: NSPasteboard.Name("suslik-tests-\(UUID().uuidString)"))
    defer { board.releaseGlobally() }
    board.clearContents()
    if board.setString("probe", forType: .string) {
      #expect(tv.writeSelection(to: board, types: [.string]))
      #expect(board.string(forType: .string) == Self.plain, "\(width): ⌘C copies the text with its paragraphs")
    }
  }

  /// A link in the card's text opens (through the chat, as a message's links do).
  @Test(arguments: [567, 2057] as [CGFloat]) func aLinkInTheTextOpens(width: CGFloat) async throws {
    let (h, _, _, tv, opened) = try await Self.shown(width: width)
    let p = TableSelectionTests.point(tv, "Сайт")
    TableSelectionTests.press(h.window, from: p, to: p)
    try await Task.sleep(nanoseconds: 100_000_000)
    #expect(opened.urls == [URL(string: "https://example.com/club")!], "\(width): \(opened.urls)")
  }

  /// The Copy button in the card's corner puts the whole text on the pasteboard, plain, its paragraphs kept, and says
  /// so for a moment ("Copied", its checkmark).
  @Test(arguments: widths) func theCopyButtonCopiesTheWholeText(width: CGFloat) async throws {
    let (h, cardId, row, _, _) = try await Self.shown(width: width)
    var copied: [String] = []
    let saved = CardView.pasteboard
    CardView.pasteboard = { copied.append($0) }
    defer { CardView.pasteboard = saved }
    let b = try #require(CardView.copyFrames[cardId], "\(width): the Copy button was drawn")
    let card = try #require(CardView.frames[cardId])
    #expect(b.maxX <= card.maxX - 13.5 && b.minY >= card.minY + 13.5, "\(width): Copy \(b) in the card's corner \(card)")
    let p = Self.window(row, CGPoint(x: b.midX, y: b.midY))
    TableSelectionTests.press(h.window, from: p, to: p)
    try await Task.sleep(nanoseconds: 100_000_000)
    #expect(copied == [Self.plain], "\(width): Copy put \(copied)")
  }

  /// What Copy writes: the text as it reads, its paragraphs kept, and onto the system's pasteboard by default.
  @Test func copyWritesPlainTextWithParagraphs() {
    #expect(CardView.plainText(Self.text) == Self.plain)
    #expect(CardView.plainText("a\nb\n\nc") == "a\nb\n\nc")
  }
}

/// A card's text can never again be drawn unselectable: CardView draws it only through CardText, CardText never
/// without selection, and every Mac screen that shows a CardView gives it the message text view
/// (`selectableCardText()`). feature: chat.cards
@Suite struct CardTextSelectionGuardTests {
  static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

  static func source(_ path: String) throws -> String { try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8) }

  static func swiftFiles(_ dir: String) -> [String] {
    let base = root.appendingPathComponent(dir)
    let all = FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []
    return all.filter { $0.pathExtension == "swift" }.map { String($0.path.dropFirst(root.path.count + 1)) }.sorted()
  }

  @Test func cardViewDrawsItsTextOnlyThroughCardText() throws {
    let s = try Self.source("Sources/SuslikUI/CardView.swift")
    let body = try #require(s.range(of: "public struct CardView").flatMap { a in s.range(of: "/// A card's text (a draft reply", range: a.upperBound..<s.endIndex).map { s[a.lowerBound..<$0.lowerBound] } })
    #expect(body.contains("CardText(text:"), "CardView shows card.text through CardText")
    for bad in ["Text(Markdown.inline(t", "Text(t)", "Text(card.text", "Text(Markdown.inline(card.text"] {
      #expect(!body.contains(bad), "CardView draws a card's text with \(bad): use CardText (selectable)")
    }
    let cardText = try #require(s.range(of: "public struct CardText").map { s[$0.lowerBound...] })
    let end = try #require(cardText.range(of: "\n}\n"))
    let component = cardText[..<end.lowerBound]
    #expect(component.contains(".textSelection(.enabled)"), "CardText's own text is selectable")
    #expect(component.contains("selectableText"), "CardText takes the screen's selectable text view")
  }

  @Test func everyMacScreenWithACardGivesItSelectableText() throws {
    let files = Self.swiftFiles("Sources/Suslik").filter { (try? Self.source($0).contains("CardView(card:")) == true }
    #expect(!files.isEmpty)
    for f in files {
      let s = try Self.source(f)
      #expect(s.contains(".selectableCardText()"), "\(f) shows a CardView without .selectableCardText(): its text could not be selected")
    }
  }
}
