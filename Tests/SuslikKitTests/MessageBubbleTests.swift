import CoreGraphics
import Foundation
import Testing
@testable import SuslikKit

/// One message is one bubble (owner: pictures and a file sent with text were "still separate"): his message with files
/// and text, or with several files, is drawn as one bubble with the pictures on top, the file rows under them and the
/// text last, at sizes fixed here for the Mac and the iPhone alike.
@Suite struct MessageBubbleTests {
  static func picture(_ id: String, _ w: Int = 1200, _ h: Int = 900) -> SuslikKit.Attachment {
    SuslikKit.Attachment(fileId: id, name: "\(id).png", mimeType: "image/png", size: 1000, width: w, height: h)
  }
  static func file(_ id: String, _ mime: String = "application/pdf") -> SuslikKit.Attachment {
    SuslikKit.Attachment(fileId: id, name: "\(id).pdf", mimeType: mime, size: 4000)
  }
  static func his(_ text: String, _ files: [SuslikKit.Attachment]) -> Message {
    Message(id: 7, chatId: 101, role: "user", text: text, date: 1_800_000_000, attachments: files)
  }

  @Test func picturesFilesAndTextAreOneBubble() {
    let m = MessageBubbleTests.his("what is in these?", [MessageBubbleTests.file("r"), MessageBubbleTests.picture("a"), MessageBubbleTests.picture("b")])
    #expect(MessageBubble.applies(m))
    #expect(MessageBubble.pictures(m).map(\.fileId) == ["a", "b"], "the pictures on top")
    #expect(MessageBubble.files(m).map(\.fileId) == ["r"], "then the file rows")
    let w = MessageBubble.innerWidth
    let cells = MessageBubble.cells(MessageBubble.pictures(m), width: w)
    #expect(cells.count == 2 && cells[0].minY == cells[1].minY && cells[0].width == cells[0].height, "two thumbnails side by side")
    #expect(cells.allSatisfy { $0.maxX <= w })
    // inset, the pictures, the gap, the row; the text follows.
    #expect(MessageBubble.mediaHeight(m) == MessageBubble.inset + cells[0].height + MessageBubble.gap + MessageBubble.fileRow)
  }

  @Test func everyMixIsOneBubble() {
    func p(_ id: String) -> SuslikKit.Attachment { MessageBubbleTests.picture(id) }
    func f(_ id: String, _ mime: String = "application/pdf") -> SuslikKit.Attachment { MessageBubbleTests.file(id, mime) }
    #expect(MessageBubble.applies(MessageBubbleTests.his("look", [p("a")])), "a picture with text")
    #expect(MessageBubble.applies(MessageBubbleTests.his("look", [f("r")])), "a file with text")
    #expect(MessageBubble.applies(MessageBubbleTests.his("", [p("a"), f("r")])), "a picture and a file")
    #expect(MessageBubble.applies(MessageBubbleTests.his("", [p("a"), p("b"), p("c"), f("r"), f("s")])))
    #expect(!MessageBubble.applies(MessageBubbleTests.his("", [p("a")])), "a lone picture is itself")
    #expect(!MessageBubble.applies(MessageBubbleTests.his("only text", [])))
    var bot = MessageBubbleTests.his("here", [p("a"), f("r")]); bot.role = "assistant"
    #expect(!MessageBubble.applies(bot), "the bot's replies are laid out as documents")
    #expect(MessageBubble.files(MessageBubbleTests.his("x", [f("v", "audio/ogg")])).isEmpty, "a voice message has its own player")
  }

  @Test func onePictureKeepsItsShapeWithinLimits() {
    let w = MessageBubble.innerWidth
    #expect(MessageBubble.cells([MessageBubbleTests.picture("a", 1200, 900)], width: w)[0].height == (w * 0.75).rounded())
    #expect(MessageBubble.cells([MessageBubbleTests.picture("s", 1440, 3120)], width: w)[0].height == (w * MessageBubble.tallest).rounded(), "a screenshot is a thumbnail")
    #expect(MessageBubble.cells([MessageBubbleTests.picture("p", 3000, 500)], width: w)[0].height == (w * MessageBubble.widest).rounded())
    let five = MessageBubble.cells((0..<5).map { MessageBubbleTests.picture("\($0)") }, width: w)
    #expect(Set(five.map(\.minY)).count == 2 && five.allSatisfy { $0.maxX <= w }, "five as a grid of three columns")
  }
}
