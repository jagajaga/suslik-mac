import Foundation
import Testing
import UIKit
import SuslikKit
@testable import SuslikUI
@testable import Suslik

/// A reply's parts in the iPhone's chat on the demo: code and tables opened whole in the shared viewers, pictures and
/// files opened in Quick Look by the one tapped, and a whole message (pictures included) as one document to select in.
@MainActor @Suite(.serialized) struct ReplyPartsPhoneTests {
  private var budget: [MarkdownBlock] { DemoBackend.budgetChat(0).flatMap { Markdown.blocks($0.text) } }

  // feature: chat.code
  @Test func aLongCommandOpensWholeInTheCodeViewer() throws {
    var found: (language: String, code: String)?
    for b in budget { if case .code(let l, let c) = b, found == nil { found = (l, c) } }
    let code = try #require(found)
    #expect(code.language == "bash" && CodeBlockInfo.isLong(code.code))
    #expect(CodeBlockInfo.title(language: code.language) == "Bash")
    // The same block opens the same sheet (its id), another block another one.
    let a = MessageViewer.code(language: code.language, code: code.code)
    #expect(a.id == MessageViewer.code(language: code.language, code: code.code).id)
    #expect(a.id != MessageViewer.code(language: code.language, code: code.code + " ").id)
    #expect(ChatViewers.demoChat("reply-code") == 110 && ChatViewers.demoChat("chat") == nil)
  }

  // feature: chat.tables
  @Test func aTableOpensWholeAndSortsByAColumn() throws {
    var tables: [MarkdownTable] = []
    for b in budget { if case .table(let t) = b { tables.append(t) } }
    let wide = try #require(tables.last)
    #expect(wide.columns == 6)
    #expect(wide.rowsSorted(by: 3, ascending: false).map { $0[0] } == ["Item 1", "Item 3", "Item 2"], "31, 18, 12 open notes")
    #expect(wide.tsv.hasPrefix("Item\tGroup\tLines of text"))
    #expect(MessageViewer.table(wide).id != MessageViewer.table(tables[0]).id)
    #expect(ChatViewers.demoChat("reply-table") == 110)
  }

  // feature: chat.images
  @Test func aPictureOpensFullSizeWithItsMessagesOtherPictures() async throws {
    let b = DemoBackend(wordDelay: 0)
    let pictures = [Attachment(fileId: "demo-photo", name: "harbour-lofts.png", mimeType: "image/png"),
                    Attachment(fileId: "demo-plan", name: "golvik-plan.png", mimeType: "image/png")]
    let picked = try #require(await QuickLookPick.load(pictures, clicked: "demo-plan", backend: b))
    #expect(picked.items.map(\.lastPathComponent) == ["harbour-lofts.png", "golvik-plan.png"])
    #expect(picked.shown.lastPathComponent == "golvik-plan.png", "the picture tapped, not the first")
    #expect(UIImage(contentsOfFile: picked.shown.path) != nil)
    #expect(ChatViewers.demoChat("reply-picture") == 102)
  }

  // feature: chat.files
  @Test func aFileOpensInQuickLookAndIsKeptForShareAndSave() async throws {
    let b = DemoBackend(wordDelay: 0)
    let csv = Attachment(fileId: "demo-list", name: "list-1.csv", mimeType: "text/csv", size: 2_310)
    #expect(FileType.of(mime: csv.mimeType, kind: "", name: csv.name) == .document)
    let picked = try #require(await QuickLookPick.load([csv], clicked: csv.fileId, backend: b))
    #expect(picked.shown.lastPathComponent == "list-1.csv")
    #expect(try String(contentsOf: picked.shown, encoding: .utf8).hasPrefix("id,name,value,fit"))
    // Share and Save to Files hand over the same downloaded file, named as the server names it.
    let kept = try await FileCache.shared.url(for: csv, backend: b)
    #expect(kept == picked.shown)
    #expect(HandedFile(url: kept, save: true).id != HandedFile(url: kept, save: false).id)
    #expect(ChatViewers.demoChat("reply-file") == 104)
  }

  // feature: chat.selection.text
  @Test func theSelectionsWordsAreWhatCopyAndShareTake() {
    let parts = MessageText.parts("Book **Harbour Lofts**.\n\n- sauna\n- funicular")
    #expect(MessageText.plain(parts) == "Book Harbour Lofts.\n\n• sauna\n• funicular")
    let doc = SelectDocument.build(parts, images: [:], width: 375)
    #expect(doc.string == "Book Harbour Lofts.\n•\tsauna\n•\tfunicular")
    // Bold stays bold in the document.
    let font = doc.attribute(.font, at: (doc.string as NSString).range(of: "Harbour").location, effectiveRange: nil) as? UIFont
    #expect(font?.fontDescriptor.symbolicTraits.contains(.traitBold) == true)
  }

  // feature: chat.selection.document
  @Test func aMessageIsOneDocumentWithItsPicturesAndTables() throws {
    var reply = Message(id: 9, chatId: 110, role: "assistant", text: DemoBackend.budgetChat(0)[1].text, date: 0)
    reply.attachments = [Attachment(fileId: "demo-photo", name: "harbour-lofts.png", mimeType: "image/png"),
                         Attachment(fileId: "demo-list", name: "list-1.csv", mimeType: "text/csv")]
    let parts = MessageText.parts(reply.text, pictures: reply.attachments)
    let picture = UIGraphicsImageRenderer(size: CGSize(width: 800, height: 400)).image { _ in }
    let doc = SelectDocument.build(parts, images: ["demo-photo": picture], width: 375)
    var pictures: [NSTextAttachment] = []
    doc.enumerateAttribute(.attachment, in: NSRange(location: 0, length: doc.length), options: []) { v, _, _ in
      if let a = v as? NSTextAttachment { pictures.append(a) }
    }
    #expect(pictures.count == 1, "the picture is in the text; the spreadsheet stays a file row")
    #expect(try #require(pictures.first).bounds.width <= 375 - SelectDocument.inset * 2)
    #expect(doc.string.hasPrefix("\u{FFFC}\nHere is the budget"))
    #expect(doc.string.contains("Salaries"), "the table is in the same text")
    #expect(doc.string.hasSuffix("Salaries step up in month 3, when Tobias joins."))
    #expect(MessageViewer.text(reply).id == "text-110-9")
    #expect(ChatViewers.demoChat("reply-select") == 102)
  }
}
