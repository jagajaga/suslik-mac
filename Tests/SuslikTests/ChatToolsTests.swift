import Foundation
import Testing
import SuslikKit
@testable import SuslikUI

/// The chat and message tools both apps share (SuslikUI): the chat's picture and export (ChatTools), a failed
/// message given up on, a star, and a Favourites row.
@MainActor @Suite struct ChatToolsTests {
  func store(_ b: DemoBackend = DemoBackend(wordDelay: 0)) -> Store {
    Store(session: Session(server: "demo", token: "demo", ownerName: "A", botName: "B"), backend: b, outbox: Outbox(url: nil))
  }

  // feature: chat.export
  @Test func exportIsTheServersMarkdownInAFileOfItsOwn() async throws {
    let b = DemoBackend(wordDelay: 0)
    let url = try await ChatTools.exportFile(b, chatId: 101)
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    let e = try await b.exportChat(chatId: 101)
    #expect(url.lastPathComponent == e.filename)
    #expect(try String(contentsOf: url, encoding: .utf8) == e.markdown)
    // Two exports never share a folder.
    let again = try await ChatTools.exportFile(b, chatId: 101)
    defer { try? FileManager.default.removeItem(at: again.deletingLastPathComponent()) }
    #expect(again.deletingLastPathComponent() != url.deletingLastPathComponent())
  }

  // feature: chat.export
  @Test func anExportTheServerRefusesSaysWhy() async {
    do { _ = try await ChatTools.exportFile(DemoBackend(wordDelay: 0), chatId: 999_999); Issue.record("exported a chat that does not exist") }
    catch { #expect(ChatTools.exportFailure(error).title == String(localized: "The chat could not be exported")) }
  }

  // feature: chats.picture
  @Test func newPictureAndEmojiOnly() async throws {
    let b = DemoBackend(wordDelay: 0)
    #expect(await ChatTools.newPicture(b, chatId: 101) == nil)
    let s = store(b)
    await s.refresh()
    let chat = try #require(s.chat(101))
    #expect(chat.avatar.fileId != nil)
    #expect(ChatTools.canUseEmoji(chat) && ChatTools.canNewPicture(chat))
    #expect(await ChatTools.useEmoji(b, chatId: 101) == nil)
    await s.refresh()
    #expect(ChatTools.canUseEmoji(s.chat(101)) == false)
    #expect(ChatTools.canNewPicture(nil) == false)
    // A chat that is not there: the alert's words, not a silent nothing.
    #expect(await ChatTools.newPicture(b, chatId: 999_999)?.title == String(localized: "No new picture"))
  }

  /// A message the server refused is given up on: out of the chat and the outbox.

  // feature: chat.outbox.delete_failed
  @Test func aFailedMessageIsDeleted() async throws {
    let b = DemoBackend(wordDelay: 0)
    let s = store(b)
    await s.refresh()
    await s.open(101)
    await b.refuseNextSend("This message is too long to send.")
    s.send(chatId: 101, text: "Can you book the table for Friday?", files: [])
    for _ in 0..<50 where s.timeline(101).last?.delivery != "failed" { try await Task.sleep(for: .milliseconds(50)) }
    let failed = try #require(s.timeline(101).last)
    #expect(failed.delivery == "failed" && failed.deliveryError?.error == "This message is too long to send.")
    s.discard(clientId: try #require(failed.clientId))
    #expect(!s.timeline(101).contains { $0.clientId == failed.clientId })
    #expect(s.outbox.all.isEmpty)
  }

  /// Starred from a message's menu, in Favourites; and its row's words.

  // feature: chat.favourites
  @Test func starringPutsItInFavourites() async throws {
    let s = store()
    await s.refresh()
    await s.open(102)
    let m = try #require(s.timeline(102).first { $0.id > 0 && !$0.favourite })
    await s.setFavourite(m, true)
    await s.loadFavourites()
    let f = try #require(s.favourites.first { $0.chatId == 102 && $0.message.id == m.id })
    #expect(FavouriteRow.preview(f.message).isEmpty == false)
    if !m.fromBot { #expect(FavouriteRow.preview(f.message).hasPrefix(String(localized: "You: "))) }
    await s.setFavourite(f.message, false)
    await s.loadFavourites()
    #expect(!s.favourites.contains { $0.chatId == 102 && $0.message.id == m.id })
  }

  /// The chat list's message search asks the server for every chat.
  // feature: chats.search
  @Test func messageSearchFindsEveryChat() async throws {
    let hits = try await DemoBackend(wordDelay: 0).search(query: "scale", chatId: nil, limit: 50)
    #expect(!hits.isEmpty && hits.allSatisfy { Search.matches($0.text, "scale") })
    #expect(Search.snippet(hits[0].text, query: "scale").localizedCaseInsensitiveContains("scale"))
  }
}
