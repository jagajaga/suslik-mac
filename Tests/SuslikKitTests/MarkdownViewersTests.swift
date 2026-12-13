import Foundation
import Testing
@testable import SuslikKit

/// What both apps' code and table viewers and the iPhone's Select Text read from a reply: long code, a table sorted by
/// a column, and a whole message as one document.
@Suite struct MarkdownViewersTests {
  private var budget: [MarkdownBlock] { DemoBackend.budgetChat(0).flatMap { Markdown.blocks($0.text) } }

  private var tables: [MarkdownTable] {
    budget.compactMap { b -> MarkdownTable? in
      if case .table(let t) = b { return t }
      return nil
    }
  }

  // feature: chat.code
  @Test func longCodeIsOfferedWholeAndNamedByItsLanguage() throws {
    let code = try #require(budget.compactMap { b -> String? in
      if case .code(_, let c) = b { return c }
      return nil
    }.first)
    #expect(CodeBlockInfo.isLong(code), "one line of 120 characters wraps out of shape")
    #expect(!CodeBlockInfo.isLong("ls -la\npwd"))
    #expect(CodeBlockInfo.isLong(Array(repeating: "x", count: 31).joined(separator: "\n")))
    #expect(CodeBlockInfo.lineCount("a\n\nb") == 3)
    #expect(CodeBlockInfo.title(language: "bash") == "Bash")
  }

  // feature: chat.tables
  @Test func aColumnSortsNumbersByValueAndWordsLast() throws {
    let money = try #require(tables.first)
    // Month 2: €18,000, €2,400, —, **€20,400**.
    let up = money.rowsSorted(by: 2).map { Markdown.plain($0[0]) }
    #expect(up == ["Item 1", "Salaries", "Total", "Item 2"])
    let down = money.rowsSorted(by: 2, ascending: false).map { Markdown.plain($0[0]) }
    #expect(down == ["Item 2", "Total", "Salaries", "Item 1"])
    #expect(money.rowsSorted(by: nil) == money.rows)
    #expect(money.rowsSorted(by: 9) == money.rows)
    let items = try #require(tables.last)
    #expect(items.rowsSorted(by: 2).map { $0[0] } == ["Item 3", "Item 1", "Item 2"], "14,200 < 22,800 and 9,400 first")
    #expect(MarkdownTable.rowText(["**a**", "b\tc"]) == "a\tb c")
    #expect(TableSortKey("€900") < TableSortKey("€1,200") && TableSortKey("12") < TableSortKey("apple"))
  }

  // feature: chat.selection.document
  @Test func aMessageIsOneDocumentWithItsPicturesFirst() {
    let pictures = [Attachment(fileId: "p1", name: "a.png", mimeType: "image/png"), Attachment(fileId: "f1", name: "b.csv", mimeType: "text/csv")]
    let text = "# Plan\n\nFirst **bold**.\n\n- one\n- two\n\n1. three\n\n| A | B |\n|---|--:|\n| x | 2 |\n\n```\ncode here\n```"
    let parts = MessageText.parts(text, pictures: pictures)
    #expect(parts.first == .picture(pictures[0]), "only pictures go in the text; other files stay rows")
    #expect(parts.count == 8)
    #expect(parts.contains(.item(marker: "•", widest: "•", text: "two", last: true)))
    #expect(parts.contains(.item(marker: "1.", widest: "1.", text: "three", last: true)))
    #expect(MessageText.plain(parts) == "Plan\n\nFirst bold.\n\n• one\n• two\n\n1. three\n\nA\tB\nx\t2\n\ncode here")
  }
}
