import Foundation
import Testing
import SuslikKit
@testable import SuslikUI

/// One message exported, the same on both apps (SuslikKit's MessageExport, SuslikUI's MessagePicture): the Mac's message
/// menu saves these files, the iPhone shares them.
@MainActor @Suite struct MessageExportTests {
  // feature: chat.export
  @Test func aMessageAsMarkdownAndAsAPicture() async throws {
    let b = DemoBackend(wordDelay: 0)
    let (page, _) = try await b.messages(chatId: 101, before: nil, limit: 50)
    let reply = try #require(page.last { $0.fromBot && $0.id > 0 && !$0.text.isEmpty })
    let url = try #require(MessageExport.markdownFile(reply, chat: "Chat A"))
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    #expect(url.lastPathComponent == "Chat A – message.md")
    let body = try String(contentsOf: url, encoding: .utf8)
    #expect(body.hasPrefix("**Суслик** · "), "who wrote it, then when")
    #expect(body == MessageExport.markdown(reply))
    #expect(MessageExport.fileName("a/b: c", ext: "png") == "a-b- c – message.png")
    // The picture: a PNG of the reply, drawn without a window.
    let png = try #require(MessagePicture.png(reply, scale: 1))
    #expect(png.starts(with: [0x89, 0x50, 0x4E, 0x47]))
    let file = try #require(MessagePicture.file(reply))
    defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
    #expect(file.lastPathComponent == "Message.png")
    // Two exports never share a folder.
    let again = try #require(MessageExport.markdownFile(reply, chat: "Chat A"))
    defer { try? FileManager.default.removeItem(at: again.deletingLastPathComponent()) }
    #expect(again.deletingLastPathComponent() != url.deletingLastPathComponent())
  }
}
