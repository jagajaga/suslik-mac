import Foundation
import Testing
import SuslikKit
@testable import SuslikUI
@testable import Suslik

/// The iPhone chat's message box and message menu on the demo: reply, edit the last message, mentions, forward,
/// comments, find, delete, voice, widgets, background work and a message's export.
@MainActor @Suite(.serialized) struct ChatComposerPhoneTests {
  private func demo() -> (PhoneModel, Store, DemoBackend) {
    let b = DemoBackend(wordDelay: 0)
    let m = PhoneModel()
    m.open(Session(server: "demo", token: "demo", ownerName: "A", botName: "B"), backend: b, persist: false)
    return (m, m.store!, b)
  }

  /// The first chat with a reply, opened.
  private func openChat(_ store: Store) async throws -> (Chat, Message) {
    await store.refresh()
    let chat = try #require(store.chats(inFolder: nil).first)
    await store.open(chat.id)
    let reply = try #require(store.timeline(chat.id).last { $0.fromBot && !$0.text.isEmpty && $0.id > 0 })
    return (chat, reply)
  }

  private func waitSent(_ store: Store, _ chatId: Int64, _ text: String) async throws -> Message {
    for _ in 0..<100 where !store.timeline(chatId).contains(where: { $0.text == text && $0.id > 0 }) { try await Task.sleep(for: .milliseconds(50)) }
    return try #require(store.timeline(chatId).last { $0.text == text && $0.id > 0 })
  }

  // feature: chat.reply
  @Test func aReplyGoesWithWhatItQuotes() async throws {
    let (_, store, _) = demo()
    let (chat, reply) = try await openChat(store)
    store.send(chatId: chat.id, text: "Which is cheaper?", replyTo: ReplyTo(messageId: reply.id, quote: "the budget"))
    let sent = try await waitSent(store, chat.id, "Which is cheaper?")
    #expect(sent.replyTo == ReplyTo(messageId: reply.id, quote: "the budget"))
  }

  // feature: chat.edit_last
  @Test func theLastMessageComesBackToCorrect() async throws {
    let (_, store, _) = demo()
    let (chat, _) = try await openChat(store)
    store.send(chatId: chat.id, text: "Book the table for Fridya")
    _ = try await waitSent(store, chat.id, "Book the table for Fridya")
    let last = try #require(store.takeBackLastWithMentions(chat.id))
    #expect(last.text == "Book the table for Fridya")
    #expect(!last.takenBack, "a sent message is copied, not taken back")
  }

  // feature: chat.mentions
  @Test func aPickedMentionReplacesTheAtAndKeepsTheOthers() throws {
    let greg = Mention(ref: "person:p_greg", label: "Greg", offset: 0, length: 5)
    let text = "@Greg and @an"
    let at = try #require(MentionTrigger.active(in: text, caret: (text as NSString).length, tokens: [greg.range]))
    #expect(at.query == "an")
    let item = MentionItem(find: FindItem(type: "person", ref: "person:p_anna", title: "Anna Berg"))
    let put = ChatScreen.inserting(item, at: at.range, in: text, mentions: [greg])
    #expect(put.text == "@Greg and @Anna Berg ")
    #expect(put.mentions.map(\.ref) == ["person:p_greg", "person:p_anna"])
    #expect(put.mentions.last?.offset == 10)
    #expect(put.caret == (put.text as NSString).length)
    #expect(MentionText.markdown(put.text, mentions: put.mentions).contains("](suslik://person/p_anna)"))
  }

  // feature: chat.forward
  @Test func aForwardedMessageLandsInTheOtherChat() async throws {
    let (_, store, _) = demo()
    let (chat, reply) = try await openChat(store)
    let other = try #require(store.chats(inFolder: nil).first { $0.id != chat.id && !$0.readOnly })
    await store.open(other.id)
    store.forward([reply], to: [other.id])
    _ = try await waitSent(store, other.id, reply.text)
  }

  // feature: chat.comments.selection
  @Test func commentsGoWithTheNextMessage() async throws {
    let (_, store, _) = demo()
    let (chat, reply) = try await openChat(store)
    let quote = String(reply.text.prefix(20))
    store.addComment(TextComment(chatId: chat.id, messageId: reply.id, quote: quote, text: "Is this right?", messageDate: reply.date, fromBot: true))
    #expect(store.comments[chat.id]?.count == 1)
    store.send(chatId: chat.id, text: "Thanks")
    #expect(store.comments[chat.id] == nil, "sent with the message")
    let shown = TextComment.displayText([TextComment(chatId: chat.id, messageId: reply.id, quote: quote, text: "Is this right?",
                                                     messageDate: reply.date, fromBot: true)], note: "Thanks")
    _ = try await waitSent(store, chat.id, shown)
  }

  // feature: chat.find
  @Test func findInChatStepsThroughTheMatches() async throws {
    let (_, store, _) = demo()
    let (chat, reply) = try await openChat(store)
    let word = try #require(reply.text.split(separator: " ").first { $0.count > 4 }.map(String.init))
    let find = FindModel()
    find.query = word
    await find.run(chatId: chat.id, held: store.timeline(chat.id), backend: store.backend)
    #expect(find.hits.contains(reply.id))
    #expect(find.current == find.hits.last, "it starts at the newest")
    find.step(1)
    #expect(find.current == find.hits.first, "and wraps around")
  }

  // feature: chat.delete
  @Test func aDeletedMessageLeavesTheChat() async throws {
    let (_, store, _) = demo()
    let (chat, _) = try await openChat(store)
    store.send(chatId: chat.id, text: "Delete me")
    let sent = try await waitSent(store, chat.id, "Delete me")
    await store.deleteMessages(chatId: chat.id, ids: [sent.id])
    #expect(!store.timeline(chat.id).contains { $0.id == sent.id })
  }

  // feature: chat.voice
  @Test func aVoiceMessageIsPlayedNotListed() {
    let voice = Attachment(fileId: "v", name: "Voice.ogg", mimeType: "audio/ogg", size: 9_800)
    let pdf = Attachment(fileId: "p", name: "Report.pdf", mimeType: "application/pdf", size: 1_000)
    #expect(MessageBubble.isVoice(voice))
    #expect(!MessageBubble.isVoice(pdf))
    var m = Message(id: 1, chatId: 1, role: "user", text: "", date: 0)
    m.attachments = [voice, pdf]
    #expect(MessageBubble.files(m).map(\.fileId) == ["p"], "the voice note is not a file row")
    #expect(VoiceRecorder.shared.state == .idle)
    #expect(VoiceAttachmentView.placeholder("v") == VoiceAttachmentView.placeholder("v"), "the same bars every time")
  }

  // feature: chat.widgets
  @Test func aWidgetUnderItsReplyLoads() async throws {
    let (_, store, _) = demo()
    await store.refresh()
    var found: (Int64, WidgetInfo)?
    for c in store.chats(inFolder: nil) where found == nil {
      await store.open(c.id)
      if let m = store.timeline(c.id).first(where: { WidgetInfo($0.widget) != nil }) { found = (c.id, WidgetInfo(m.widget)!) }
    }
    let (chatId, w) = try #require(found)
    #expect(w.title == "Budget split")
    let html = try await WidgetDocuments.shared.html(chatId: chatId, widgetId: w.id, backend: store.backend)
    #expect(!html.isEmpty)
  }

  // feature: chat.background_work, chat.thinking
  @Test func backgroundWorkHasCardsAndFinishedLines() async throws {
    let (_, store, _) = demo()
    await store.refresh()
    await store.open(111)
    // Opening asks for the chat's tasks in a task of its own: waited for here, not raced.
    await store.loadBackground(chatId: 111)
    #expect(store.runningBackground(111).map(\.id) == ["bg_demo_deck"])
    let entries = Timeline.attach(store.backgroundTasks(111), to: Timeline.entries(store.timeline(111), firstUnread: nil))
    let lines = Set(entries.flatMap(\.background).map(\.id))
    #expect(!lines.isEmpty && lines.isSubset(of: ["bg_demo_first", "bg_demo_october"]), "the finished ones go where they finished")
    #expect(await store.cancelBackground("bg_demo_deck") == nil)
    #expect(store.runningBackground(111).isEmpty)
  }

  // feature: chat.export
  @Test func aMessageExportsAsMarkdown() async throws {
    let (_, store, _) = demo()
    let (chat, reply) = try await openChat(store)
    let url = try #require(ChatScreen.markdownFile(reply, chat: chat.displayTitle))
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    #expect(url.pathExtension == "md")
    #expect(url.lastPathComponent.hasPrefix(String(chat.displayTitle.prefix(10))))
    let body = try String(contentsOf: url, encoding: .utf8)
    #expect(body.contains(reply.text.prefix(30)))
    #expect(ChatScreen.fileName("a/b: c", ext: "png") == "a-b- c – message.png")
  }
}
