import AppKit
import Foundation
import Testing
import SuslikKit
@testable import Suslik
@testable import SuslikUI

/// His message with pictures, a file and text is ONE bubble in the Mac's list (owner: they were "still separate"):
/// the bubble the list draws holds the pictures and the file (the top part, BubbleMediaView, drawn at the size
/// MessageBubble fixes) and the text right under them, at every width.
@MainActor
@Suite(.serialized) struct OneBubbleLayoutTests {
  static func mixed() -> Message {
    let files = [
      SuslikKit.Attachment(fileId: "one-bubble-a", name: "a.png", mimeType: "image/png", size: 1000, width: 1200, height: 900),
      SuslikKit.Attachment(fileId: "one-bubble-b", name: "b.png", mimeType: "image/png", size: 1000, width: 900, height: 1200),
      SuslikKit.Attachment(fileId: "one-bubble-r", name: "Quarterly report.pdf", mimeType: "application/pdf", size: 4000),
    ]
    return Message(id: 900_001, chatId: ChatListTests.chat.id, role: "user", text: "What is in these two pictures, and does the report agree?",
                   date: 1_800_000_100, attachments: files)
  }

  @Test func aMixedMessageIsOneBubble() async throws {
    for width in [567, 900, 1400] as [CGFloat] {
      let h = ChatListTests.Harness(width: width, height: 700)
      var messages = ChatListTests.messages(6).map { var m = $0; m.attachments = []; return m }
      messages.append(OneBubbleLayoutTests.mixed())
      await h.show(messages)
      let it = try #require(h.messageItems.first { $0.message.id == 900_001 })
      #expect(it.model.parts(.top).contains { if case .bubbleMedia = $0 { true } else { false } }, "\(width)")
      #expect(!it.model.parts(.top).contains { if case .tiles = $0 { true } else { false } }, "\(width): no tiles apart from the bubble")
      let g = it.geometry
      let bubble = try #require(g.bubble, "\(width)")
      let top = try #require(g.top, "\(width)")
      let text = try #require(g.text, "\(width)")
      let media = MessageBubble.mediaHeight(it.message)
      #expect(abs(top.height - media) < 1, "\(width): the pictures and the file are drawn at the size the bubble is made for (\(top.height) vs \(media))")
      #expect(bubble.width == MessageBubble.width, "\(width)")
      #expect(abs(bubble.minY - (top.maxY - media)) < 0.5, "\(width): the bubble starts at the pictures")
      #expect(bubble.contains(text), "\(width): the text is in the same bubble")
      #expect(abs(bubble.maxX - top.maxX) < 0.5, "\(width): the bubble's right edge is the pictures' right edge")
      #expect(text.minY - top.maxY < ListMetrics.partSpacing, "\(width): no gap between the files and the text")
      #expect(text.minX >= bubble.minX + ListMetrics.bubblePadX - 0.5, "\(width)")
      if let bottom = g.bottom { #expect(bottom.minY >= bubble.maxY, "\(width): one time, under the bubble") }
    }
  }
}
