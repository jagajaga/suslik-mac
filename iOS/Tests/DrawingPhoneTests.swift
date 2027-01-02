import SwiftUI
import Testing
import UIKit
@testable import Suslik
import SuslikKit
@testable import SuslikUI

/// An answer's drawings on the iPhone. feature: chat.markdown, chat.selection.document
@MainActor @Suite struct DrawingPhoneTests {
  static let text = "Before.\n\n```view\n<title>A map</title>\n<text>Left part</text>\n```\n\nAfter."

  @Test func opensWholeAsItself() {
    let blocks = Markdown.blocks(DemoBackend.drawingAnswers[2])
    let drawings = blocks.compactMap { if case .drawing(let d) = $0 { d } else { nil } }
    #expect(drawings.count == 1)
    #expect(MessageViewer.drawing(drawings[0]).id != MessageViewer.drawing(DrawingSource(code: "<text>x</text>")).id)
  }

  /// In Select Text it is a picture of its own size, and its title when copied as words.
  @Test(arguments: [320, 430] as [CGFloat]) func selectedWithTheText(width: CGFloat) {
    let parts = MessageText.parts(Self.text)
    let s = SelectDocument.build(parts, images: [:], width: width)
    var size = CGSize.zero
    s.enumerateAttribute(.attachment, in: NSRange(location: 0, length: s.length)) { a, _, _ in if let a = a as? NSTextAttachment { size = a.bounds.size } }
    #expect(size.width == width - 2 * SelectDocument.inset && size.height > 15)
    #expect(SelectDocument.words(s, NSRange(location: 0, length: s.length)) == "Before.\n[A map]\nAfter.")
  }

  /// A chat's column as wide as the smallest and the largest iPhone: the block is as high as its drawing, and no wider.
  @Test(arguments: [296, 416] as [CGFloat]) func theBlockIsItsDrawing(width: CGFloat) throws {
    for d in DemoBackend.drawingAnswers.flatMap({ Markdown.blocks($0) }).compactMap({ if case .drawing(let d) = $0 { d } else { nil } }) {
      let host = UIHostingController(rootView: DrawingBlock(source: d).environment(\.dynamicTypeSize, .large))
      let size = host.sizeThatFits(in: CGSize(width: width, height: 10_000))
      #expect(size.width <= width && abs(size.height - DrawingCache.drawing(d, width: width).size.height) < 1)
    }
  }
}
