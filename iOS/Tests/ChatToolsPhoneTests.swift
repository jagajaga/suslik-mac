import Foundation
import Testing
import SuslikKit
@testable import SuslikUI
@testable import Suslik

/// The iPhone chat's own tools on the demo: the chat list's message search, a Favourites row opening its chat at the
/// message, the chat's picture and export through the shared ChatTools, Read Aloud, and a refused message deleted.
@MainActor @Suite(.serialized) struct ChatToolsPhoneTests {
  private func demo() -> (PhoneModel, Store, DemoBackend) {
    let b = DemoBackend(wordDelay: 0)
    let m = PhoneModel()
    m.open(Session(server: "demo", token: "demo", ownerName: "A", botName: "B"), backend: b, persist: false)
    return (m, m.store!, b)
  }

  // feature: chats.search
  @Test func theChatListAsksTheServerForTwoLettersOrMore() async throws {
    #expect(ChatsScreen.searchWords("  s ", archived: false) == "")
    #expect(ChatsScreen.searchWords(" scale ", archived: false) == "scale")
    #expect(ChatsScreen.searchWords("scale", archived: true) == "", "Archived Chats searches titles only")
    let (_, store, _) = demo()
    let hits = try await store.backend.search(query: ChatsScreen.searchWords("scale", archived: false), chatId: nil, limit: 50)
    #expect(!hits.isEmpty)
    #expect(hits.allSatisfy { $0.text.localizedCaseInsensitiveContains("scale") })
  }

  /// A Favourites row (or a search hit) opens its chat at the message.

  // feature: chat.favourites
  @Test func aFavouriteOpensItsChatAtTheMessage() async throws {
    let (model, store, _) = demo()
    await store.refresh()
    await store.loadFavourites()
    let f = try #require(store.favourites.first)
    ChatScreen.focus = [:]
    model.openMessage(chatId: f.chatId, messageId: f.message.id)
    #expect(model.chatRequest == f.chatId)
    #expect(ChatScreen.focus[f.chatId] == f.message.id)
    ChatScreen.focus = [:]
  }

  // feature: chats.picture, chat.export
  @Test func thePictureAndTheExportFromTheChatsMenu() async throws {
    let (_, store, b) = demo()
    await store.refresh()
    let chat = try #require(store.chats(inFolder: nil).first { $0.avatar.fileId != nil })
    #expect(ChatTools.canNewPicture(chat) && ChatTools.canUseEmoji(chat))
    #expect(await ChatTools.useEmoji(b, chatId: chat.id) == nil)
    await store.refresh()
    #expect(!ChatTools.canUseEmoji(store.chat(chat.id)))
    // The share sheet gets a file named as the server names it, holding the whole chat as text.
    let url = try await ChatTools.exportFile(b, chatId: chat.id)
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    let e = try await b.exportChat(chatId: chat.id)
    #expect(url.lastPathComponent == e.filename)
    #expect(try String(contentsOf: url, encoding: .utf8) == e.markdown)
  }

  /// A reply's button: it starts loading the server's voice, and a second tap while it loads stops it. Nothing is spoken
  /// (the voice is asked for on the main actor, after the tap; a test that speaks waits on the simulator's voices).
  // feature: chat.read_aloud
  @Test func readAloudStartsAndATapWhileLoadingStops() async throws {
    let (_, store, _) = demo()
    await store.refresh()
    let chat = try #require(store.chats(inFolder: nil).first)
    await store.open(chat.id)
    let reply = try #require(store.timeline(chat.id).last { $0.fromBot && !$0.text.isEmpty })
    let other = try #require(store.timeline(chat.id).first { $0.id != reply.id })
    let saved = Prefs.shared.readAloud
    defer { Prefs.shared.readAloud = saved }
    Prefs.shared.readAloud = ReadAloudChoice(engine: .elevenLabs)
    let r = ReadAloud.shared
    r.toggle(reply, backend: store.backend)
    #expect(r.phase(of: reply) == .loading)
    #expect(r.phase(of: other) == .idle, "one reply at a time")
    r.toggle(reply, backend: store.backend)
    #expect(r.phase(of: reply) == .idle)
  }

  /// A message the server refused: Delete takes it out of the chat and the outbox.

  // feature: chat.outbox.delete_failed
  @Test func aRefusedMessageIsDeleted() async throws {
    let (_, store, b) = demo()
    await store.refresh()
    let chat = try #require(store.chats(inFolder: nil).first)
    await store.open(chat.id)
    await b.refuseNextSend("This message is too long to send.")
    store.send(chatId: chat.id, text: "Can you book the table for Friday?", files: [])
    for _ in 0..<100 where store.timeline(chat.id).last?.delivery != "failed" { try await Task.sleep(for: .milliseconds(50)) }
    let failed = try #require(store.timeline(chat.id).last)
    #expect(failed.delivery == "failed")
    store.discard(clientId: try #require(failed.clientId))
    #expect(!store.timeline(chat.id).contains { $0.clientId == failed.clientId })
    #expect(store.outbox.all.isEmpty)
  }
}
